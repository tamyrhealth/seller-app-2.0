import type { PaymentType } from '@/lib/types';

export type OpIssue = { code: string; message: string };

export type DebtCandidate = {
  order_id: string;
  order_number: string;
  remaining: number;
  total_sum: number;
  seller_name: string | null;
  customer_name: string | null;
};

export type RepayPreview = {
  order_id: string | null;
  order_number: string | null;
  seller_id: string | null;
  seller_name: string | null;
  customer_name: string | null;
  customer_phone: string | null;
  remaining_now: number;
  pay_amount: number;
  remaining_after: number;
  payment_type: PaymentType | null;
  full_close: boolean;
  candidates: DebtCandidate[];
};

export type FulfillPreview = {
  order_id: string | null;
  order_number: string | null;
  seller_name: string | null;
  customer_name: string | null;
  city_name: string | null;
  city_id: string | null;
  payment_label: string;
  is_paid_preorder: boolean;
  items: { name: string; qty: number; reserved: number; on_hand: number; available: number }[];
  stock_ok: boolean;
};

export type RemitPreview = {
  seller_id: string | null;
  seller_name: string | null;
  amount: number;
  payment_label: string | null;
  balance_now: number | null;
  balance_after: number | null;
};

export type AssistantOpKind = 'repay_debt' | 'fulfill_preorder' | 'seller_remittance';

export type AssistantOpPreview = {
  kind: AssistantOpKind;
  can_confirm: boolean;
  idempotency_key: string;
  errors: OpIssue[];
  warnings: OpIssue[];
  repay?: RepayPreview;
  fulfill?: FulfillPreview;
  remit?: RemitPreview;
};
