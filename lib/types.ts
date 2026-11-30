export type Role = 'admin' | 'seller' | 'manager';

export type City = {
  id: string;
  name: string;
  address?: string | null;
  is_active?: boolean;
};

export type Profile = {
  id: string;
  display_name: string | null;
  role: Role;
  city_id: string | null;
  is_active?: boolean;
  can_cancel_orders?: boolean;
  can_create_transfers?: boolean;
  can_manage_transfers?: boolean;
};

export type PaymentType = 'cash' | 'kaspi' | 'card' | 'transfer' | 'debt';

export const PRODUCT_CATALOG_SELECT =
  'id, name, category, unit, price_retail, is_active, created_at, sort_order';

/** Nested order_items for seller/manager/admin UI. Must not include cost_price_snapshot. */
export const ORDER_ITEMS_PUBLIC_SELECT =
  'id, product_id, product_name_snapshot, qty, qty_reserved, price, line_sum, is_gift';

export type Product = {
  id: string;
  name: string;
  category?: string | null;
  unit: string;
  price_retail: number;
  cost_price?: number | null;
  is_active: boolean;
  created_at?: string | null;
  sort_order?: number | null;
};

export type PreorderStatus = 'pending' | 'fulfilled' | 'cancelled';

export type OrderItem = {
  id: string;
  order_id: string;
  product_id: string;
  product_name_snapshot: string;
  price: number;
  qty: number;
  qty_reserved?: number | null;
  line_sum: number;
  is_gift?: boolean;
};

export type Order = {
  id: string;
  order_number?: string | null;
  created_at: string;
  sold_at?: string | null;
  is_historical?: boolean | null;
  updated_at?: string;
  cancelled_at?: string | null;
  seller_id: string;
  city_id: string;
  status: 'confirmed' | 'canceled';
  payment_type: PaymentType | null;
  comment: string | null;
  total_sum: number;
  is_preorder?: boolean;
  preorder_status?: PreorderStatus;
  pickup_date?: string | null;
  fulfilled_at?: string | null;
  is_debt?: boolean;
  debt_status?: 'active' | 'paid' | 'written_off' | null;
  debt_due_at?: string | null;
  debt_paid_at?: string | null;
  debt_payment_method?: string | null;
  debt_customer_name?: string | null;
  debt_customer_phone?: string | null;
  debt_note?: string | null;
  customer_name?: string | null;
  customer_phone?: string | null;
  customer_phone_canon?: string | null;
  order_items?: OrderItem[];
};