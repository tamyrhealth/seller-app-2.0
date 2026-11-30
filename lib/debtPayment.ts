import type { SupabaseClient } from '@supabase/supabase-js';

export const RECORD_DEBT_PAYMENT_RPC = 'record_debt_payment' as const;

export type OrderPaymentLedgerRow = {
  id: string;
  order_id: string;
  paid_at: string;
  amount: number;
  method: string | null;
  kind?: string | null;
  reverses_id?: string | null;
};

export type DebtPaymentRpcResult = {
  ok?: boolean;
  duplicate?: boolean;
  payment_id?: string;
  order_id?: string;
  paid_total?: number;
  remaining?: number;
  debt_status?: string;
};

function money(n: number): number {
  return Number.isFinite(n) ? Number(n.toFixed(2)) : 0;
}

export function signedLedgerAmount(row: Pick<OrderPaymentLedgerRow, 'amount' | 'kind'>): number {
  const amount = money(Number(row.amount || 0));
  return row.kind === 'refund' || row.kind === 'reversal' ? money(-amount) : amount;
}

export function debtPaidTotal(rows: OrderPaymentLedgerRow[]): number {
  return money(rows.reduce((sum, row) => sum + signedLedgerAmount(row), 0));
}

export function debtRemaining(totalSum: number, rows: OrderPaymentLedgerRow[]): number {
  return money(Math.max(0, money(Number(totalSum || 0)) - debtPaidTotal(rows)));
}

export async function recordDebtPayment(
  db: SupabaseClient,
  input: {
    operationId: string;
    orderId: string;
    amount: number;
    paymentMethod: string;
    customerPhone?: string | null;
  }
): Promise<{ data: DebtPaymentRpcResult | null; error: { message: string } | null }> {
  const { data, error } = await db.rpc(RECORD_DEBT_PAYMENT_RPC, {
    p_operation_id: input.operationId,
    p_order_id: input.orderId,
    p_amount: input.amount,
    p_payment_method: input.paymentMethod,
    p_customer_phone: input.customerPhone ?? null,
  });
  if (error) return { data: null, error };
  const parsed = (typeof data === 'string' ? JSON.parse(data) : data) as DebtPaymentRpcResult | null;
  return { data: parsed, error: null };
}
