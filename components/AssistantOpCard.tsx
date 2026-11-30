'use client';

import type { AssistantOpPreview } from '@/lib/assistant/opTypes';
import { useTranslation } from '@/lib/i18n';

function money(n: number) {
  return new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 0 }).format(n);
}

type Props = {
  preview: AssistantOpPreview;
  state?: string;
  readOnly: boolean;
  busy: boolean;
  onConfirm: () => void;
  onDismiss: () => void;
};

const TONE: Record<string, string> = {
  repay_debt: 'border-emerald-200',
  fulfill_preorder: 'border-sky-200',
  seller_remittance: 'border-indigo-200',
};

export default function AssistantOpCard({ preview, state, readOnly, busy, onConfirm, onDismiss }: Props) {
  const { t } = useTranslation();
  const locked = state === 'confirmed' || state === 'dismissed' || readOnly;
  const canAct = preview.can_confirm && !locked && state !== 'blocked';
  const title =
    preview.kind === 'repay_debt'
      ? t('aiOp.repay')
      : preview.kind === 'fulfill_preorder'
        ? t('aiOp.fulfill')
        : t('aiOp.remit');

  return (
    <div className={`mt-2 overflow-hidden rounded-2xl border bg-white p-3 text-gray-900 shadow-sm ${TONE[preview.kind] || 'border-slate-200'}`}>
      <p className="text-xs font-semibold uppercase tracking-wide text-slate-500">{title}</p>
      {preview.kind === 'repay_debt' && preview.repay ? (
        <dl className="mt-2 grid grid-cols-1 gap-1 text-sm sm:grid-cols-2">
          <div>
            <dt className="text-gray-500">{t('common.client')}</dt>
            <dd className="font-medium">{preview.repay.customer_name || '—'}</dd>
          </div>
          <div>
            <dt className="text-gray-500">{t('seller.title')}</dt>
            <dd className="font-medium">{preview.repay.seller_name || '—'}</dd>
          </div>
          <div>
            <dt className="text-gray-500">{t('admin.orderNumber')}</dt>
            <dd className="font-medium">{preview.repay.order_number || '—'}</dd>
          </div>
          <div>
            <dt className="text-gray-500">{t('aiOp.remainingNow')}</dt>
            <dd className="font-medium">{money(preview.repay.remaining_now)} ₸</dd>
          </div>
          <div>
            <dt className="text-gray-500">{t('aiOp.payAmount')}</dt>
            <dd className="text-lg font-semibold tracking-tight">{money(preview.repay.pay_amount)} ₸</dd>
          </div>
          <div>
            <dt className="text-gray-500">{t('aiOp.remainingAfter')}</dt>
            <dd className="font-medium">{money(preview.repay.remaining_after)} ₸</dd>
          </div>
          <div>
            <dt className="text-gray-500">{t('common.payment')}</dt>
            <dd className="font-medium">{preview.repay.payment_type || '—'}</dd>
          </div>
        </dl>
      ) : null}
      {preview.kind === 'fulfill_preorder' && preview.fulfill ? (
        <>
          <dl className="mt-2 grid grid-cols-1 gap-1 text-sm sm:grid-cols-2">
            <div>
              <dt className="text-gray-500">{t('admin.orderNumber')}</dt>
              <dd className="font-medium">{preview.fulfill.order_number || '—'}</dd>
            </div>
            <div>
              <dt className="text-gray-500">{t('common.city')}</dt>
              <dd className="font-medium">{preview.fulfill.city_name || '—'}</dd>
            </div>
            <div>
              <dt className="text-gray-500">{t('seller.title')}</dt>
              <dd className="font-medium">{preview.fulfill.seller_name || '—'}</dd>
            </div>
            <div>
              <dt className="text-gray-500">{t('common.client')}</dt>
              <dd className="font-medium">{preview.fulfill.customer_name || '—'}</dd>
            </div>
          </dl>
          <ul className="mt-2 divide-y divide-gray-100 text-sm">
            {preview.fulfill.items.map((item, idx) => (
              <li key={`${item.name}-${idx}`} className="flex justify-between gap-2 py-1">
                <span className="truncate">{item.name} × {item.qty}</span>
                <span className="shrink-0 text-xs text-slate-500">
                  {t('stock.physical')} {item.on_hand} · {t('stock.reserved')} {item.reserved} · {t('stock.available')} {item.available}
                </span>
              </li>
            ))}
          </ul>
        </>
      ) : null}
      {preview.kind === 'seller_remittance' && preview.remit ? (
        <dl className="mt-2 grid grid-cols-1 gap-1 text-sm sm:grid-cols-2">
          <div>
            <dt className="text-gray-500">{t('seller.title')}</dt>
            <dd className="font-medium">{preview.remit.seller_name || '—'}</dd>
          </div>
          <div>
            <dt className="text-gray-500">{t('aiOp.payAmount')}</dt>
            <dd className="text-lg font-semibold tracking-tight">{money(preview.remit.amount)} ₸</dd>
          </div>
          <div>
            <dt className="text-gray-500">{t('aiOp.balanceNow')}</dt>
            <dd className="font-medium">{preview.remit.balance_now == null ? '—' : `${money(preview.remit.balance_now)} ₸`}</dd>
          </div>
          <div>
            <dt className="text-gray-500">{t('aiOp.balanceAfter')}</dt>
            <dd className="font-medium">{preview.remit.balance_after == null ? '—' : `${money(preview.remit.balance_after)} ₸`}</dd>
          </div>
        </dl>
      ) : null}
      {(preview.warnings || []).map((w) => (
        <p key={w.code} className="mt-1 text-sm text-amber-800">{w.message}</p>
      ))}
      {(preview.errors || []).map((e) => (
        <p key={e.code} className="mt-1 text-sm text-red-700">{e.message}</p>
      ))}
      {state === 'confirmed' ? (
        <p className="mt-1 text-sm text-green-800">
          {t('aiOp.done')}
          {preview.kind === 'repay_debt' && preview.repay?.order_number ? (
            <>
              {' · '}
              <a className="underline" href="/admin/orders">
                {preview.repay.order_number}
              </a>
            </>
          ) : null}
          {preview.kind === 'fulfill_preorder' && preview.fulfill?.order_number ? (
            <>
              {' · '}
              <a className="underline" href="/admin/orders">
                {preview.fulfill.order_number}
              </a>
            </>
          ) : null}
        </p>
      ) : null}
      {state === 'dismissed' ? <p className="mt-1 text-sm text-gray-600">{t('aiOp.dismissed')}</p> : null}
      {!locked ? (
        <div className="mt-3 flex flex-wrap gap-2">
          <button
            type="button"
            data-assistant-confirm="op"
            disabled={!canAct || busy}
            onClick={onConfirm}
            className="min-h-11 rounded-lg bg-[var(--app-accent)] px-3 py-2 text-sm font-medium text-white disabled:opacity-50"
          >
            {t('common.confirm')}
          </button>
          <button
            type="button"
            disabled={busy}
            onClick={onDismiss}
            className="min-h-11 rounded-lg border border-[var(--app-border)] px-3 py-2 text-sm"
          >
            {t('common.cancel')}
          </button>
        </div>
      ) : null}
    </div>
  );
}
