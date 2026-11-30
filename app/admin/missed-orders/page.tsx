'use client';

import { useCallback, useEffect, useState } from 'react';
import Protected from '@/components/Protected';
import NavAdmin from '@/components/NavAdmin';
import { supabase } from '@/lib/supabaseClient';
import { isSessionError } from '@/lib/supabaseHelpers';
import { useAuth } from '@/lib/auth';

type MissedRequest = {
  id: string;
  created_at: string;
  status: string;
  reason: string;
  sold_at: string;
  order_id: string | null;
  review_note: string | null;
};

export default function AdminMissedOrdersPage() {
  const { signOut } = useAuth();
  const [rows, setRows] = useState<MissedRequest[]>([]);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback(async () => {
    const { data, error: qErr } = await supabase
      .from('missed_order_requests')
      .select('id, created_at, status, reason, sold_at, order_id, review_note')
      .order('created_at', { ascending: false })
      .limit(200);
    if (qErr) {
      if (isSessionError(qErr)) signOut('Сессия истекла');
      setError(qErr.message);
      return;
    }
    setRows((data || []) as MissedRequest[]);
  }, [signOut]);

  useEffect(() => {
    void load();
  }, [load]);

  async function post(id: string, ackWac: boolean, ackClosed: boolean) {
    setBusy(id);
    setError(null);
    const { error: rpcError } = await supabase.rpc('admin_missed_order_post', {
      p_request_id: id,
      p_ack_current_wac: ackWac,
      p_ack_closed_period: ackClosed,
      p_note: ackWac ? 'admin ack current WAC' : ackClosed ? 'admin ack closed period' : null,
    });
    setBusy(null);
    if (rpcError) {
      setError(rpcError.message);
      return;
    }
    await load();
  }

  async function reject(id: string) {
    setBusy(id);
    setError(null);
    const { error: rpcError } = await supabase.rpc('admin_missed_order_reject', {
      p_request_id: id,
      p_note: 'rejected from admin queue',
    });
    setBusy(null);
    if (rpcError) {
      setError(rpcError.message);
      return;
    }
    await load();
  }

  return (
    <Protected role="admin">
      <div className="min-h-screen pb-24 md:pb-4 bg-white">
        <div className="p-4 max-w-5xl">
          <h1 className="text-xl font-bold mb-2 text-gray-900">Пропущенные заказы</h1>
          <p className="text-sm text-gray-600 mb-4">
            Очередь заявок, которые нельзя провести автоматически: поздний WAC, продажа до открытия WAC или закрытый период.
            Проведение с текущим WAC не пересчитывает уже сохранённые снимки себестоимости.
          </p>
          {error ? <div className="mb-3 text-sm text-red-600">{error}</div> : null}
          <div className="space-y-3">
            {rows.length === 0 ? <p className="text-sm text-gray-500">Нет заявок</p> : null}
            {rows.map((row) => (
              <div key={row.id} className="border border-gray-200 rounded-xl p-3 text-sm text-gray-900">
                <div>Статус: {row.status}</div>
                <div>Причина: {row.reason}</div>
                <div>Продажа: {new Date(row.sold_at).toLocaleString('ru-RU')}</div>
                <div>Заявка: {new Date(row.created_at).toLocaleString('ru-RU')}</div>
                {row.order_id ? <div>Заказ: {row.order_id}</div> : null}
                {row.status === 'pending_review' ? (
                  <div className="flex flex-wrap gap-2 mt-2">
                    <button
                      type="button"
                      disabled={busy === row.id}
                      onClick={() => void post(row.id, false, false)}
                      className="px-3 py-2 rounded-lg bg-green-600 text-white disabled:opacity-50"
                    >
                      Провести, если безопасно
                    </button>
                    <button
                      type="button"
                      disabled={busy === row.id}
                      onClick={() => void post(row.id, true, false)}
                      className="px-3 py-2 rounded-lg bg-amber-600 text-white disabled:opacity-50"
                    >
                      Провести текущим WAC
                    </button>
                    <button
                      type="button"
                      disabled={busy === row.id}
                      onClick={() => void post(row.id, false, true)}
                      className="px-3 py-2 rounded-lg bg-slate-700 text-white disabled:opacity-50"
                    >
                      Провести в закрытом периоде
                    </button>
                    <button
                      type="button"
                      disabled={busy === row.id}
                      onClick={() => void reject(row.id)}
                      className="px-3 py-2 rounded-lg bg-red-600 text-white disabled:opacity-50"
                    >
                      Отклонить
                    </button>
                  </div>
                ) : null}
              </div>
            ))}
          </div>
        </div>
        <NavAdmin />
      </div>
    </Protected>
  );
}
