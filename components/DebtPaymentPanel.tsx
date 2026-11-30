'use client';

import { useEffect, useMemo, useRef, useState } from 'react';
import { clearFormDraft, formDraftKey, readFormDraft, writeFormDraft } from '@/lib/formDraftStorage';
import { useTranslation } from '@/lib/i18n';
import { newClientOperationId } from '@/lib/exclusiveAsync';
import {
  debtRemaining,
  type OrderPaymentLedgerRow,
} from '@/lib/debtPayment';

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

export default function DebtPaymentPanel(props: {
  totalSum: number;
  payments: OrderPaymentLedgerRow[];
  method: string;
  onMethod: (value: string) => void;
  methods: Array<{ value: string; label: string }>;
  paying: boolean;
  onPay: (amount: number, operationId: string) => Promise<boolean>;
  allowFullClose?: boolean;
  onFullClose?: () => void;
  persistEntity?: string;
}) {
  const { t } = useTranslation();
  const remaining = debtRemaining(props.totalSum, props.payments);
  const amountKey = props.persistEntity
    ? formDraftKey({ userId: 'session', role: 'order', form: 'debt-pay', entity: props.persistEntity })
    : null;
  const [amount, setAmount] = useState(() =>
    amountKey ? readFormDraft<{ amount?: string; method?: string }>(amountKey)?.amount || '' : ''
  );
  const opRef = useRef<string | null>(null);

  useEffect(() => {
    if (!amountKey) return;
    const saved = readFormDraft<{ amount?: string; method?: string }>(amountKey);
    const method = String(saved?.method || '').trim();
    if (!method) return;
    if (!props.methods.some((m) => m.value === method)) return;
    if (method !== props.method) props.onMethod(method);
    // Restore once per draft key; parent onMethod identity is not a restore trigger.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [amountKey]);

  useEffect(() => {
    if (!amountKey) return;
    const method = String(props.method || '').trim();
    if (!amount.trim() && !method) {
      clearFormDraft(amountKey);
      return;
    }
    writeFormDraft(amountKey, { amount, method });
  }, [amount, amountKey, props.method]);

  const hint = useMemo(() => {
    if (remaining <= 0) return t('debts.alreadyPaid');
    return `${t('debts.remaining')}: ${formatMoney(remaining)} ₸`;
  }, [remaining, t]);

  async function pay(kind: 'partial' | 'remaining') {
    const value = kind === 'remaining' ? remaining : Number(String(amount).replace(',', '.'));
    if (!Number.isFinite(value) || value <= 0) return;
    if (value > remaining) return;
    if (!opRef.current) opRef.current = newClientOperationId();
    const operationId = opRef.current;
    const ok = await props.onPay(value, operationId);
    if (ok) {
      opRef.current = null;
      setAmount('');
      if (amountKey) clearFormDraft(amountKey);
    }
  }

  return (
    <div className="mt-3 space-y-2">
      <p className="text-sm font-medium text-gray-900">{hint}</p>
      {props.payments.length > 0 && (
        <ul className="text-sm text-gray-900 space-y-1">
          {props.payments.map((p) => (
            <li key={p.id}>
              {formatDate(p.paid_at)} · {formatMoney(Number(p.amount))} ₸ · {p.method || '—'}
            </li>
          ))}
        </ul>
      )}
      {remaining > 0 && (
        <>
          <label className="block text-sm font-medium mb-1 text-gray-900">{t('debts.payMethodLabel')}</label>
          <select
            data-debt-method
            value={props.method}
            onChange={(e) => props.onMethod(e.target.value)}
            className="w-full px-3 py-2 border border-gray-300 rounded-lg bg-white text-gray-900 min-h-11"
          >
            {props.methods.map((m) => (
              <option key={m.value} value={m.value}>
                {m.label}
              </option>
            ))}
          </select>
          <label className="block text-sm font-medium mb-1 text-gray-900">{t('debts.payAmount')}</label>
          <input
            data-debt-amount
            type="number"
            min="0"
            step="1"
            value={amount}
            onChange={(e) => setAmount(e.target.value)}
            placeholder={String(remaining)}
            className="w-full px-3 py-2 border border-gray-300 rounded-lg bg-white text-gray-900 min-h-11"
          />
          <button
            type="button"
            onClick={() => void pay('partial')}
            disabled={props.paying}
            className="w-full py-2.5 bg-blue-600 text-white rounded-lg disabled:opacity-50 min-h-11 text-sm"
          >
            {props.paying ? t('debts.payProcessing') : t('debts.payPartial')}
          </button>
          <button
            type="button"
            onClick={() => {
              if (props.allowFullClose && props.onFullClose) {
                props.onFullClose();
                return;
              }
              void pay('remaining');
            }}
            disabled={props.paying}
            className="w-full py-2.5 bg-green-600 text-white rounded-lg disabled:opacity-50 min-h-11 text-sm"
          >
            {props.paying ? t('debts.payProcessing') : t('debts.payRemaining')}
          </button>
        </>
      )}
    </div>
  );
}
