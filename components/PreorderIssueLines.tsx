'use client';

import {
  canIssuePreorderLine,
  preorderExtraNeed,
  preorderIssueBlockReason,
  type StockReading,
} from '@/lib/preorderFulfillUi';
import type { OrderItem } from '@/lib/types';

function money(n: number) {
  return new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 0 }).format(n);
}

export function PreorderIssueLines(props: {
  items: OrderItem[] | null | undefined;
  stockByProduct: Map<string, StockReading>;
  paymentLabel: string;
  t: (key: string) => string;
  canceled?: boolean;
  issued?: boolean;
}) {
  const { items, stockByProduct, paymentLabel, t, canceled, issued } = props;
  if (issued) {
    return (
      <div className="mt-2 space-y-2 text-sm text-gray-900">
        <p>
          {t('preorder.paymentStatus')}: {paymentLabel}
        </p>
        {(items || []).map((item) => (
          <div key={item.id} className="rounded border border-gray-200 p-2">
            {item.product_name_snapshot} × {Number(item.qty) || 0}
            {item.is_gift ? ` ${t('common.gift')}` : ''}
          </div>
        ))}
      </div>
    );
  }
  const lines = items || [];
  const anyShortage = lines.some((item) => {
    if (item.is_gift) return false;
    return (
      preorderIssueBlockReason(Number(item.qty), Number(item.qty_reserved || 0), stockByProduct.get(item.product_id)) ===
      'shortage'
    );
  });

  return (
    <div className="mt-2 space-y-2 text-sm text-gray-900">
      <p>
        {t('preorder.paymentStatus')}: {paymentLabel}
      </p>
      {lines.map((item) => {
        const qty = Number(item.qty) || 0;
        const reserved = Number(item.qty_reserved || 0);
        const missing = preorderExtraNeed(qty, reserved);
        const stock = stockByProduct.get(item.product_id);
        const reason = preorderIssueBlockReason(qty, reserved, stock);
        const can = canIssuePreorderLine(qty, reserved, stock);
        return (
          <div key={item.id} className="rounded border border-gray-200 p-2">
            <div>
              {item.product_name_snapshot} × {qty}
              {item.is_gift ? ` ${t('common.gift')}` : ` = ${money(item.line_sum ?? 0)} ₸`}
            </div>
            <div className="text-xs text-gray-700">
              {t('preorder.qtyOrdered')}: {qty}
              {' · '}
              {t('preorder.qtyReserved')}: {reserved}
              {' · '}
              {t('preorder.qtyMissing')}: {missing}
            </div>
            {canceled ? null : reason === 'shortage' ? (
              <p className="mt-1 text-xs text-red-700">{t('preorder.shortageHint')}</p>
            ) : can === true && missing > 0 ? (
              <p className="mt-1 text-xs text-amber-800">{t('preorder.unreservedOkHint')}</p>
            ) : null}
          </div>
        );
      })}
      {!canceled && anyShortage ? <p className="text-sm text-red-700">{t('preorder.cannotIssueShortage')}</p> : null}
    </div>
  );
}
