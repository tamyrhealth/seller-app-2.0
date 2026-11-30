import type { OrderPaymentLedgerRow } from '@/lib/debtPayment';
import { orderCashNet, receiptRemaining } from '@/lib/paymentRefund';

export type CancelPreview = {
  refund_amount?: number;
  bonus_reverse?: number;
  return_stock?: boolean;
  release_reserve?: boolean;
  close_debt?: boolean;
  already_canceled?: boolean;
};

export function paymentRefundStatus(
  payments: OrderPaymentLedgerRow[],
  t: (key: string) => string
): string {
  const receipts = payments.filter((p) => !p.kind || p.kind === 'receipt');
  if (receipts.length === 0) return t('cancel.paymentNone');
  const remain = receipts.reduce((s, r) => s + receiptRemaining(r, payments), 0);
  const net = orderCashNet(payments);
  if (remain <= 0.009 && net <= 0.009) return t('cancel.paymentRefunded');
  if (remain > 0.009 && remain + 0.009 < receipts.reduce((s, r) => s + Number(r.amount || 0), 0)) {
    return t('cancel.paymentPartial');
  }
  if (remain > 0.009) return t('cancel.paymentUnrefunded');
  return t('cancel.paymentRefunded');
}

export function cancelConfirmMessage(preview: CancelPreview, t: (key: string) => string): string {
  const money = (n: number) => new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 0 }).format(n);
  const lines = [
    t('cancel.confirmTitle'),
    t('cancel.confirmBody'),
    `${t('cancel.refundAmount')}: ${money(Number(preview.refund_amount || 0))} ₸`,
  ];
  if (preview.return_stock) lines.push(t('cancel.stockReturn'));
  else if (preview.release_reserve) lines.push(t('cancel.stockKeepPreorder'));
  if (preview.release_reserve) lines.push(t('cancel.releaseReserve'));
  const bonus = Number(preview.bonus_reverse || 0);
  lines.push(bonus > 0.009 ? `${t('cancel.bonusReverse')}: ${money(bonus)} ₸` : t('cancel.noBonus'));
  if (preview.close_debt) lines.push(t('cancel.closeDebt'));
  return lines.join('\n');
}
