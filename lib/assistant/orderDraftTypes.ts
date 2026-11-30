import type { PaymentType } from '@/lib/types';

export type DraftStatus = 'preview' | 'blocked' | 'confirming' | 'confirmed' | 'cancelled';

export type DraftIssue = { code: string; message: string };

export type DraftCandidate = { id: string; name: string; price?: number };

export type DraftItemResolved = {
  raw_name: string;
  product_id: string | null;
  product_name: string | null;
  unit: string | null;
  qty: number;
  price: number;
  is_gift: boolean;
  stock: number | null;
  line_sum: number;
  unresolved: boolean;
  qty_missing?: boolean;
  qty_invalid?: boolean;
  qty_assumed?: boolean;
  candidates?: DraftCandidate[];
};

export type DraftResolved = {
  seller_id: string | null;
  seller_name: string | null;
  seller_candidates?: { id: string; name: string; city: string }[];
  city_id: string | null;
  city_name: string | null;
  city_candidates?: string[];
  payment_type: PaymentType | null;
  payment_raw: string;
  paid_status?: 'paid' | 'unpaid' | 'debt' | null;
  is_debt: boolean;
  is_preorder: boolean;
  pickup_date: string | null;
  invoice_date: string | null;
  invoice_time: string | null;
  is_historical?: boolean;
  opening_link_id?: string | null;
  comment: string | null;
  customer_name?: string | null;
  customer_phone?: string | null;
  debt_customer_name: string | null;
  debt_due_at: string | null;
  debt_note: string | null;
  items: DraftItemResolved[];
  total_sum: number;
};

export type DraftPreviewItem = {
  name: string;
  qty: number;
  price: number;
  is_gift: boolean;
  line_sum: number;
  unresolved: boolean;
  qty_missing?: boolean;
  qty_invalid?: boolean;
  qty_assumed?: boolean;
  candidates?: DraftCandidate[];
};

export type DraftPreview = {
  seller_name: string | null;
  city_name: string | null;
  items: DraftPreviewItem[];
  total_sum: number;
  total_ready: boolean;
  payment_label: string;
  paid_status?: 'paid' | 'unpaid' | 'debt' | null;
  is_debt: boolean;
  is_preorder: boolean;
  invoice_date: string | null;
  invoice_time: string | null;
  is_historical?: boolean;
  pickup_date: string | null;
  customer_name?: string | null;
  customer_phone?: string | null;
};

export type ResolveResult = {
  resolved: DraftResolved;
  preview: DraftPreview;
  errors: DraftIssue[];
  warnings: DraftIssue[];
  can_confirm: boolean;
};

export type AssistantDraftRow = {
  id: string;
  chat_id: string;
  owner_id: string;
  created_by: string;
  user_message_id: string | null;
  assistant_message_id: string | null;
  status: DraftStatus;
  can_confirm: boolean;
  warnings: DraftIssue[];
  errors: DraftIssue[];
  preview: DraftPreview;
  resolved?: DraftResolved;
  customer_phone?: string | null;
  idempotency_key?: string | null;
  order_id: string | null;
  order_number: string | null;
  confirmed_by: string | null;
  confirmed_at: string | null;
};
