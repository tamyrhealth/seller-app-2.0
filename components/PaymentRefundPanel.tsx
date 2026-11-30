'use client';

import { useRef, useState } from 'react';
import { useTranslation } from '@/lib/i18n';
import { newClientOperationId } from '@/lib/exclusiveAsync';
import { type OrderPaymentLedgerRow } from '@/lib/debtPayment';
import { orderCashNet, receiptRemaining } from '@/lib/paymentRefund';

function formatMoney(n: number) {
  return new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 0 }).format(n);
}

function formatDate(s: string) {
  return new Date(s).toLocaleString('ru-KZ', {
    day: '2-digit',
    month: '2-digit',
    year: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
  });
}

export default function PaymentRefundPanel(props: {
  payments: OrderPaymentLedgerRow[];
  busy?: boolean;
  viewOnly?: boolean;
  onRefund?: (sourceId: string, amount: number, operationId: string) => Promise<boolean>;
}) {
  const { t } = useTranslation();
  const net = orderCashNet(props.payments);
  const receipts = props.payments.filter((p) => !p.kind || p.kind === 'receipt');
  const [sourceId, setSourceId] = useState(receipts[0]?.id || '');
  const [amount, setAmount] = useState('');
  const opRef = useRef<string | null>(null);

  const selected = receipts.find((r) => r.id === sourceId) || receipts[0];
  const remain = selected ? receiptRemaining(selected, props.payments) : 0;

  const hint =
    net <= 0 && remain <= 0
      ? t('refunds.alreadyReturned')
      : `${t('refunds.netCash')}: ${formatMoney(net)} ₸ · ${t('refunds.thisReceiptRemain')}: ${formatMoney(remain)} ₸`;

  async function submit() {
    if (!selected || remain <= 0) return;
    const value = Number(String(amount).replace(',', '.'));
    if (!Number.isFinite(value) || value <= 0 || value > remain) return;
    const refund = props.onRefund;
    if (!refund) return;
    if (!opRef.current) opRef.current = newClientOperationId();
    const ok = await refund(selected.id, value, opRef.current);
    if (ok) {
      opRef.current = null;
      setAmount('');
    }
  }

  if (props.payments.length === 0) return null;

  return (
    <div className="mt-3 space-y-2 rounded-lg border border-slate-200 bg-slate-50 p-3">
      <p className="text-sm font-medium text-gray-900">{t('refunds.title')}</p>
      <p className="text-xs text-slate-600">{t('refunds.hint')}</p>
      <ul className="space-y-1 text-sm text-gray-900">
        {props.payments.map((p) => (
          <li key={p.id}>
            {formatDate(p.paid_at)} · {p.kind === 'refund' ? t('refunds.kindRefund') : p.kind === 'reversal' ? t('refunds.kindReversal') : t('refunds.kindReceipt')} · {formatMoney(Number(p.amount))} ₸ · {p.method === 'cash' ? t('common.cash') : p.method || '—'}
          </li>
        ))}
      </ul>
      <p className="text-sm text-gray-900">{hint}</p>
      {!props.viewOnly && remain > 0 && props.onRefund ? (
        <>
          {receipts.length > 1 ? (
            <select
              className="w-full min-h-11 rounded-lg border border-gray-300 bg-white px-3 py-2 text-gray-900"
              value={selected?.id || ''}
              onChange={(e) => setSourceId(e.target.value)}
            >
              {receipts.map((r) => (
                <option key={r.id} value={r.id}>
                  {formatDate(r.paid_at)} · {formatMoney(Number(r.amount))} ₸
                </option>
              ))}
            </select>
          ) : null}
          <input
            type="number"
            min="0"
            step="1"
            inputMode="decimal"
            className="w-full min-h-11 rounded-lg border border-gray-300 bg-white px-3 py-2 text-gray-900"
            placeholder={t('refunds.amount')}
            value={amount}
            onChange={(e) => setAmount(e.target.value)}
          />
          <button
            type="button"
            disabled={props.busy}
            onClick={() => void submit()}
            className="w-full rounded-lg bg-slate-800 py-2 text-white disabled:opacity-50"
          >
            {props.busy ? t('refunds.processing') : t('refunds.submit')}
          </button>
        </>
      ) : null}
    </div>
  );
}
