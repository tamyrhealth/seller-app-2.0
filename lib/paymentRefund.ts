import type { SupabaseClient } from '@supabase/supabase-js';
import { signedLedgerAmount, type OrderPaymentLedgerRow } from '@/lib/debtPayment';

export const ADMIN_ORDER_PAYMENT_CORRECT_RPC = 'admin_order_payment_correct' as const;

export type PaymentCorrectionRpcResult = {
  ok?: boolean;
  duplicate?: boolean;
  id?: string;
  net?: number;
  remaining?: number;
};

function money(n: number): number {
  return Number.isFinite(n) ? Number(n.toFixed(2)) : 0;
}

export function receiptRemaining(
  receipt: Pick<OrderPaymentLedgerRow, 'id' | 'amount' | 'kind'>,
  rows: OrderPaymentLedgerRow[]
): number {
  if (receipt.kind && receipt.kind !== 'receipt') return 0;
  const used = rows
    .filter((row) => row.reverses_id === receipt.id && (row.kind === 'refund' || row.kind === 'reversal'))
    .reduce((sum, row) => sum + money(Number(row.amount || 0)), 0);
  return money(Math.max(0, money(Number(receipt.amount || 0)) - used));
}

export function orderCashNet(rows: OrderPaymentLedgerRow[]): number {
  return money(rows.reduce((sum, row) => sum + signedLedgerAmount(row), 0));
}

export async function adminOrderPaymentCorrect(
  db: SupabaseClient,
  input: {
    operationId: string;
    sourceId: string;
    kind: 'refund' | 'reversal';
    amount: number;
    at?: string;
    comment?: string | null;
  }
): Promise<{ data: PaymentCorrectionRpcResult | null; error: { message: string } | null }> {
  const { data, error } = await db.rpc(ADMIN_ORDER_PAYMENT_CORRECT_RPC, {
    p_operation_id: input.operationId,
    p_source_id: input.sourceId,
    p_kind: input.kind,
    p_amount: input.amount,
    p_at: input.at || new Date().toISOString(),
    p_comment: input.comment ?? null,
  });
  return { data: (data as PaymentCorrectionRpcResult) ?? null, error };
}
