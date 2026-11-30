/**
 * Денежные поступления vs признанная выручка.
 * Источник кассы: order_payments. Confirm без строки журнала не выдумывается в Cash In.
 * Правила признания выручки не меняет: по-прежнему lib/accounting.ts.
 */

import {
  getAccountingDate,
  isConfirmedInRange,
  isRevenueOrder,
  type OrderForAccounting,
} from '@/lib/accounting';

function money(n: number | null | undefined): number {
  return typeof n === 'number' && Number.isFinite(n) ? Number(n.toFixed(2)) : 0;
}

function isCanceled(order: OrderForAccounting): boolean {
  return order.status === 'canceled' || order.status === 'cancelled';
}

function isDebtOrder(order: OrderForAccounting): boolean {
  return order.is_debt === true || order.payment_type === 'debt';
}

export type OrderPaymentRow = {
  id?: string;
  order_id: string;
  paid_at: string;
  amount: number;
  method?: string | null;
  kind?: 'receipt' | 'refund' | 'reversal' | string | null;
};

export function signedPaymentAmount(row: OrderPaymentRow): number {
  const amount = money(row.amount);
  return row.kind === 'refund' || row.kind === 'reversal' ? money(-amount) : amount;
}

function paymentTime(row: OrderPaymentRow): Date | null {
  const d = new Date(row.paid_at);
  return Number.isNaN(d.getTime()) ? null : d;
}

/** Дата погашения долга. Требует и статус paid, и timestamp — иначе поступление неполное. */
export function getVerifiedDebtCollectionAt(order: OrderForAccounting): Date | null {
  if (isCanceled(order)) return null;
  if (!isDebtOrder(order)) return null;
  if (order.debt_status !== 'paid') return null;
  if (order.debt_paid_at == null || String(order.debt_paid_at).trim() === '') return null;
  const d = new Date(order.debt_paid_at);
  return Number.isNaN(d.getTime()) ? null : d;
}

export function isVerifiedDebtCollectionInRange(
  order: OrderForAccounting,
  range: { from: Date; toNext: Date }
): boolean {
  const at = getVerifiedDebtCollectionAt(order);
  return at != null && at >= range.from && at < range.toNext;
}

export function sumVerifiedDebtCollectionsInRange(
  orders: OrderForAccounting[],
  range: { from: Date; toNext: Date }
): { amount: number; count: number } {
  let amount = 0;
  let count = 0;
  const seen = new Set<string>();
  for (const order of orders) {
    if (!isVerifiedDebtCollectionInRange(order, range)) continue;
    const id = order.id;
    if (id) {
      if (seen.has(id)) continue;
      seen.add(id);
    }
    amount = money(amount + money(order.total_sum));
    count += 1;
  }
  return { amount, count };
}

export type CashInReason =
  | 'no_payment_ledger'
  | 'cash_confirm_is_not_a_receipt'
  | 'preorder_pay_date_unknown'
  | 'no_partial_payments'
  | 'unposted_live_confirms';

export type CashInPaymentView = {
  orderId: string;
  orderNumber: string | null;
  paidAt: string;
  amount: number;
  method: string | null;
  remainingDebt: number | null;
};

export type CashInReport = {
  quality: 'ledger' | 'mixed' | 'incomplete';
  inflowsIncomplete: boolean;
  reasons: CashInReason[];
  cashIn: number;
  cashInCount: number;
  verifiedDebtCollections: number;
  verifiedDebtCollectionCount: number;
  unpostedCashConfirms: number;
  unpostedCashConfirmCount: number;
  receivables: number;
  payments: CashInPaymentView[];
};

function orderId(order: OrderForAccounting): string | null {
  const id = order.id;
  return id ? String(id) : null;
}

function isUnpostedCashConfirm(order: OrderForAccounting, paidOrderIds: Set<string>): boolean {
  if (isCanceled(order)) return false;
  if (isDebtOrder(order)) return false;
  if (order.status !== 'confirmed') return false;
  if (order.is_preorder && order.preorder_status !== 'fulfilled') return false;
  const id = orderId(order);
  if (id && paidOrderIds.has(id)) return false;
  return money(order.total_sum) > 0;
}

export function buildCashInReport(
  orders: OrderForAccounting[],
  range: { from: Date; toNext: Date },
  payments: OrderPaymentRow[] = []
): CashInReport {
  const paidOrderIds = new Set(payments.map((p) => p.order_id));
  const totalsByOrder = new Map<string, number>();
  for (const order of orders) {
    const id = orderId(order);
    if (!id) continue;
    totalsByOrder.set(id, money(order.total_sum));
  }
  const paidByOrder = new Map<string, number>();
  const paymentViews: CashInPaymentView[] = [];
  const orderById = new Map<string, OrderForAccounting>();
  for (const order of orders) {
    const id = orderId(order);
    if (id) orderById.set(id, order);
  }
  let cashIn = 0;
  let cashInCount = 0;
  for (const row of payments) {
    const at = paymentTime(row);
    if (at == null || at < range.from || at >= range.toNext) continue;
    const amount = signedPaymentAmount(row);
    cashIn = money(cashIn + amount);
    cashInCount += 1;
    paidByOrder.set(row.order_id, money((paidByOrder.get(row.order_id) || 0) + amount));
    const total = totalsByOrder.get(row.order_id);
    const order = orderById.get(row.order_id);
    const netPaid = paidByOrder.get(row.order_id) || 0;
    let remaining: number | null = null;
    if (order && isCanceled(order)) remaining = 0;
    else if (order && isDebtOrder(order) && order.debt_status !== 'paid' && total != null) {
      remaining = money(Math.max(0, total - netPaid));
    } else if (order && isDebtOrder(order) && order.debt_status === 'paid') remaining = 0;
    paymentViews.push({
      orderId: row.order_id,
      orderNumber: order?.order_number || null,
      paidAt: row.paid_at,
      amount,
      method: row.method ?? null,
      remainingDebt: remaining,
    });
  }

  let unposted = 0;
  let unpostedCount = 0;
  let receivables = 0;
  for (const order of orders) {
    if (isCanceled(order)) continue;
    if (isUnpostedCashConfirm(order, paidOrderIds) && isConfirmedInRange(order, range)) {
      unposted = money(unposted + money(order.total_sum));
      unpostedCount += 1;
    }
    if (isDebtOrder(order) && order.debt_status !== 'paid' && order.status === 'confirmed') {
      const id = orderId(order);
      const paid = id
        ? money(payments.filter((p) => p.order_id === id).reduce((s, p) => s + signedPaymentAmount(p), 0))
        : 0;
      receivables = money(receivables + Math.max(0, money(order.total_sum) - paid));
    }
  }

  const legacyDebt = sumVerifiedDebtCollectionsInRange(
    orders.filter((o) => {
      const id = orderId(o);
      return !id || !paidOrderIds.has(id);
    }),
    range
  );

  const reasons: CashInReason[] = [];
  if (payments.length === 0) {
    reasons.push('no_payment_ledger', 'cash_confirm_is_not_a_receipt', 'preorder_pay_date_unknown', 'no_partial_payments');
  }
  if (unpostedCount > 0) reasons.push('unposted_live_confirms', 'cash_confirm_is_not_a_receipt');

  const quality: CashInReport['quality'] =
    payments.length === 0 ? 'incomplete' : unpostedCount > 0 || legacyDebt.count > 0 ? 'mixed' : 'ledger';

  return {
    quality,
    inflowsIncomplete: quality !== 'ledger',
    reasons,
    cashIn,
    cashInCount,
    verifiedDebtCollections: legacyDebt.amount,
    verifiedDebtCollectionCount: legacyDebt.count,
    unpostedCashConfirms: unposted,
    unpostedCashConfirmCount: unpostedCount,
    receivables,
    payments: paymentViews,
  };
}

/**
 * Фиксирует расхождение двух функций учёта без смены правил.
 * Finance/stats используют isConfirmedInRange, не isRevenueOrder.
 */
export function recognitionRuleGap(order: OrderForAccounting, range: { from: Date; toNext: Date }): {
  confirmedInRange: boolean;
  revenueOrder: boolean;
  recognizedAt: Date | null;
} {
  return {
    confirmedInRange: isConfirmedInRange(order, range),
    revenueOrder: isRevenueOrder(order),
    recognizedAt: getAccountingDate(order),
  };
}
