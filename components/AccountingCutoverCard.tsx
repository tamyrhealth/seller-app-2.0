'use client';

import { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabaseClient';
import { useTranslation } from '@/lib/i18n';
import {
  ACCOUNTING_CUTOVER_GET_RPC,
  ACCOUNTING_CUTOVER_SET_RPC,
  parseCutoverPayload,
  type AccountingCutover,
} from '@/lib/accountingCutover';

function toDatetimeLocal(iso: string | null): string {
  if (!iso) return '2026-12-01T00:00';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '2026-12-01T00:00';
  const almaty = new Date(d.toLocaleString('en-US', { timeZone: 'Asia/Almaty' }));
  const y = almaty.getFullYear();
  const m = String(almaty.getMonth() + 1).padStart(2, '0');
  const day = String(almaty.getDate()).padStart(2, '0');
  const hh = String(almaty.getHours()).padStart(2, '0');
  const mm = String(almaty.getMinutes()).padStart(2, '0');
  return `${y}-${m}-${day}T${hh}:${mm}`;
}

export default function AccountingCutoverCard() {
  const { t } = useTranslation();
  const [state, setState] = useState<AccountingCutover | null>(null);
  const [value, setValue] = useState('2026-12-01T00:00');
  const [error, setError] = useState('');
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    let cancelled = false;
    void (async () => {
      const { data, error: rpcErr } = await supabase.rpc(ACCOUNTING_CUTOVER_GET_RPC);
      if (cancelled) return;
      if (rpcErr) {
        setError(rpcErr.message);
        return;
      }
      const parsed = parseCutoverPayload(data);
      setState(parsed);
      setValue(toDatetimeLocal(parsed.cutover_at));
    })();
    return () => {
      cancelled = true;
    };
  }, []);

  async function save() {
    setSaving(true);
    setError('');
    const iso = new Date(`${value}:00+05:00`).toISOString();
    const { data, error: rpcErr } = await supabase.rpc(ACCOUNTING_CUTOVER_SET_RPC, { p_cutover_at: iso });
    setSaving(false);
    if (rpcErr) {
      setError(rpcErr.message);
      return;
    }
    const parsed = parseCutoverPayload(data);
    setState(parsed);
    setValue(toDatetimeLocal(parsed.cutover_at));
  }

  if (!state) {
    return error ? <p className="mb-4 text-sm text-red-700">{error}</p> : null;
  }

  return (
    <section className="mb-6 rounded-2xl border border-slate-200 bg-white p-4 shadow-sm" data-cutover-card>
      <h2 className="text-sm font-semibold text-slate-900">{t('cutover.title')}</h2>
      <p className="mt-1 text-sm text-slate-500">{t('cutover.hint')}</p>
      <div className="mt-3 flex flex-wrap items-end gap-2">
        <label className="text-sm">
          <span className="text-slate-500">Asia/Almaty</span>
          <input
            type="datetime-local"
            value={value}
            disabled={!state.can_edit || saving}
            onChange={(e) => setValue(e.target.value)}
            className="mt-0.5 block rounded border border-slate-300 px-2 py-1.5 disabled:bg-slate-100"
          />
        </label>
        {state.can_edit ? (
          <button
            type="button"
            disabled={saving}
            onClick={() => void save()}
            className="rounded-lg bg-slate-900 px-3 py-2 text-sm text-white disabled:opacity-50"
          >
            {t('cutover.save')}
          </button>
        ) : (
          <p className="text-sm text-slate-600">{t('cutover.locked')}</p>
        )}
      </div>
      {error ? <p className="mt-2 text-sm text-red-700">{error}</p> : null}
    </section>
  );
}