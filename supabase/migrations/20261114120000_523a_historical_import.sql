-- 5.23A historical import. Additive. Does not rewrite confirm_order.
-- Admin-only SECURITY DEFINER. Blocked while WAC is active.
-- Do not apply to Production without a separate decision.

BEGIN;

CREATE TABLE IF NOT EXISTS public.historical_import_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  source text NOT NULL,
  note text,
  actor_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.historical_import_keys (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind text NOT NULL,
  external_id text NOT NULL,
  payload_hash text NOT NULL,
  result_id uuid,
  result jsonb,
  actor_id uuid REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT historical_import_keys_kind_chk CHECK (kind = ANY (ARRAY[
    'opening'::text, 'purchase'::text, 'sale'::text, 'cancel'::text,
    'transfer'::text, 'expense'::text, 'payout'::text, 'advance'::text,
    'payment'::text, 'debt_paid'::text
  ])),
  CONSTRAINT historical_import_keys_ext_uidx UNIQUE (kind, external_id)
);

CREATE TABLE IF NOT EXISTS public.order_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE RESTRICT,
  paid_at timestamptz NOT NULL,
  amount numeric(12,2) NOT NULL CHECK (amount > 0),
  method text,
  operation_id uuid NOT NULL UNIQUE,
  import_external_id text,
  actor_id uuid REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  comment text
);

CREATE INDEX IF NOT EXISTS order_payments_order_idx ON public.order_payments (order_id, paid_at);

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS historical_import boolean NOT NULL DEFAULT false;
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS import_external_id text;
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS import_batch_id uuid REFERENCES public.historical_import_batches(id);

CREATE UNIQUE INDEX IF NOT EXISTS orders_import_external_uidx
  ON public.orders (import_external_id)
  WHERE historical_import AND import_external_id IS NOT NULL;

ALTER TABLE public.order_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.historical_import_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.historical_import_keys ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS historical_import_batches_admin ON public.historical_import_batches;
CREATE POLICY historical_import_batches_admin ON public.historical_import_batches
  FOR SELECT TO authenticated
  USING (public.get_user_role() = 'admin');

DROP POLICY IF EXISTS historical_import_keys_admin ON public.historical_import_keys;
CREATE POLICY historical_import_keys_admin ON public.historical_import_keys
  FOR SELECT TO authenticated
  USING (public.get_user_role() = 'admin');

DROP POLICY IF EXISTS order_payments_admin_select ON public.order_payments;
CREATE POLICY order_payments_admin_select ON public.order_payments
  FOR SELECT TO authenticated
  USING (public.get_user_role() = 'admin');

REVOKE ALL ON public.order_payments FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.order_payments TO authenticated;
REVOKE ALL ON public.historical_import_batches FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.historical_import_batches TO authenticated;
REVOKE ALL ON public.historical_import_keys FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.historical_import_keys TO authenticated;

CREATE OR REPLACE FUNCTION public.historical_import_require_admin()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
BEGIN
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  v_uid := public.seller_commission_require_active_admin();
  IF public.wac_system_is_active() THEN
    RAISE EXCEPTION 'Historical import is blocked while WAC is active';
  END IF;
  RETURN v_uid;
END;
$$;

CREATE OR REPLACE FUNCTION public.historical_import_remember(
  p_kind text,
  p_external_id text,
  p_hash text,
  p_result_id uuid,
  p_result jsonb,
  p_actor uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_existing public.historical_import_keys%ROWTYPE;
BEGIN
  SELECT * INTO v_existing
  FROM public.historical_import_keys
  WHERE kind = p_kind AND external_id = p_external_id;
  IF FOUND THEN
    IF v_existing.payload_hash IS DISTINCT FROM p_hash THEN
      RAISE EXCEPTION 'Historical import key reused with a different payload';
    END IF;
    RETURN jsonb_build_object('ok', true, 'duplicate', true, 'id', v_existing.result_id, 'result', v_existing.result);
  END IF;
  INSERT INTO public.historical_import_keys (kind, external_id, payload_hash, result_id, result, actor_id)
  VALUES (p_kind, p_external_id, p_hash, p_result_id, p_result, p_actor);
  RETURN jsonb_build_object('ok', true, 'duplicate', false, 'id', p_result_id, 'result', p_result);
END;
$$;

-- Reverse as of cancelled_at when present (historical cancel). Live cancel sets cancelled_at=now() in the same UPDATE.
CREATE OR REPLACE FUNCTION public.seller_commission_reverse_order_internal(
  p_order_id uuid,
  p_actor_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_acc public.seller_ledger%ROWTYPE;
  v_at timestamptz;
BEGIN
  IF p_order_id IS NULL THEN
    RAISE EXCEPTION 'Order is required';
  END IF;
  PERFORM pg_advisory_xact_lock(51730401, hashtext(p_order_id::text));
  SELECT COALESCE(cancelled_at, now()) INTO v_at FROM public.orders WHERE id = p_order_id;

  FOR v_acc IN
    SELECT l.*
    FROM public.seller_ledger l
    WHERE l.order_id = p_order_id
      AND l.entry_type = 'accrual'
    ORDER BY l.created_at, l.id
  LOOP
    IF EXISTS (
      SELECT 1
      FROM public.seller_ledger r
      WHERE r.entry_type = 'reversal'
        AND r.reversal_of = v_acc.id
    ) THEN
      CONTINUE;
    END IF;
    PERFORM public.seller_ledger_post_internal(
      public.seller_commission_operation_id('reversal', v_acc.id),
      v_acc.seller_id,
      'reversal',
      v_acc.amount * -1,
      v_acc.order_id,
      v_acc.order_item_id,
      v_acc.product_id,
      v_acc.qty,
      v_acc.unit_rate_snapshot,
      v_acc.plan_id,
      v_acc.missing_rate,
      v_acc.id,
      NULL,
      v_at,
      p_actor_id,
      'order_cancel'
    );
  END LOOP;
END;
$$;

-- Accrue as of sale time (created_at). Live confirm_order sets created_at=now(), so behavior stays.
CREATE OR REPLACE FUNCTION public.seller_commission_order_items_ai()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_order record;
BEGIN
  IF COALESCE(NEW.is_gift, false) THEN
    RETURN NEW;
  END IF;
  IF NEW.qty IS NULL OR NEW.qty <= 0 THEN
    RETURN NEW;
  END IF;

  SELECT o.id, o.seller_id, o.status, o.created_at,
         COALESCE(o.is_preorder, false) AS is_preorder,
         o.preorder_status
    INTO v_order
  FROM public.orders o
  WHERE o.id = NEW.order_id;
  IF v_order.id IS NULL THEN
    RETURN NEW;
  END IF;
  IF v_order.status IN ('canceled', 'cancelled') THEN
    RETURN NEW;
  END IF;
  IF v_order.is_preorder AND v_order.preorder_status IS DISTINCT FROM 'fulfilled' THEN
    RETURN NEW;
  END IF;

  BEGIN
    PERFORM public.seller_commission_accrue_item_internal(
      NEW.order_id,
      NEW.id,
      v_order.seller_id,
      NEW.product_id,
      NEW.qty,
      COALESCE(v_order.created_at, now()),
      auth.uid()
    );
  EXCEPTION
    WHEN OTHERS THEN
      RAISE WARNING 'seller_commission accrue skipped for order_item %: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_import_historical_opening_stock(
  p_external_id text,
  p_city_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_as_of timestamptz,
  p_unit_cost numeric DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_qty numeric(12,3);
  v_hash text;
BEGIN
  v_uid := public.historical_import_require_admin();
  v_qty := round(COALESCE(p_qty, 0), 3);
  IF p_external_id IS NULL OR btrim(p_external_id) = '' OR p_city_id IS NULL OR p_product_id IS NULL OR p_as_of IS NULL THEN
    RAISE EXCEPTION 'Invalid opening-stock payload';
  END IF;
  IF v_qty < 0 THEN
    RAISE EXCEPTION 'Opening qty cannot be negative';
  END IF;
  v_hash := md5(p_city_id::text || ':' || p_product_id::text || ':' || v_qty::text || ':' || p_as_of::text || ':' || COALESCE(p_unit_cost::text, ''));
  IF EXISTS (SELECT 1 FROM public.historical_import_keys WHERE kind='opening' AND external_id = btrim(p_external_id)) THEN
    RETURN public.historical_import_remember('opening', btrim(p_external_id), v_hash, p_product_id, NULL, v_uid);
  END IF;
  IF v_qty > 0 THEN
    PERFORM public.inventory_add_physical(p_city_id, p_product_id, v_qty);
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, created_at)
    VALUES (p_city_id, p_product_id, 'restock', v_qty, v_uid, p_as_of);
  END IF;
  RETURN public.historical_import_remember(
    'opening', btrim(p_external_id), v_hash, p_product_id,
    jsonb_build_object('qty', v_qty, 'unit_cost', p_unit_cost), v_uid
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_import_historical_purchase(
  p_external_id text,
  p_city_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_received_at timestamptz,
  p_unit_cost numeric
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_qty numeric(12,3);
  v_hash text;
BEGIN
  v_uid := public.historical_import_require_admin();
  v_qty := round(COALESCE(p_qty, 0), 3);
  IF p_external_id IS NULL OR p_city_id IS NULL OR p_product_id IS NULL OR p_received_at IS NULL OR v_qty <= 0 THEN
    RAISE EXCEPTION 'Invalid purchase payload';
  END IF;
  IF p_unit_cost IS NULL OR p_unit_cost < 0 THEN
    RAISE EXCEPTION 'Purchase unit cost is required';
  END IF;
  v_hash := md5(p_city_id::text || ':' || p_product_id::text || ':' || v_qty::text || ':' || p_received_at::text || ':' || p_unit_cost::text);
  IF EXISTS (SELECT 1 FROM public.historical_import_keys WHERE kind='purchase' AND external_id = btrim(p_external_id)) THEN
    RETURN public.historical_import_remember('purchase', btrim(p_external_id), v_hash, p_product_id, NULL, v_uid);
  END IF;
  PERFORM public.inventory_add_physical(p_city_id, p_product_id, v_qty);
  INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, created_at)
  VALUES (p_city_id, p_product_id, 'purchase', v_qty, v_uid, p_received_at);
  RETURN public.historical_import_remember(
    'purchase', btrim(p_external_id), v_hash, p_product_id,
    jsonb_build_object('qty', v_qty, 'unit_cost', p_unit_cost), v_uid
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_import_historical_sale(payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_ext text;
  v_sold_at timestamptz;
  v_seller uuid;
  v_city uuid;
  v_pay text;
  v_debt boolean;
  v_hash text;
  v_order uuid;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric(12,3);
  v_price numeric(12,2);
  v_cost numeric(14,6);
  v_gift boolean;
  v_name text;
  v_line numeric(12,2);
  v_total numeric(12,2) := 0;
  v_payrow jsonb;
  v_paid numeric(12,2) := 0;
  v_existing uuid;
BEGIN
  v_uid := public.historical_import_require_admin();
  v_ext := NULLIF(btrim(COALESCE(payload->>'external_id', '')), '');
  v_sold_at := (payload->>'sold_at')::timestamptz;
  v_seller := (payload->>'seller_id')::uuid;
  v_city := (payload->>'city_id')::uuid;
  v_pay := NULLIF(payload->>'payment_type', '');
  v_debt := COALESCE((payload->>'is_debt')::boolean, v_pay = 'debt');
  IF v_ext IS NULL OR v_sold_at IS NULL OR v_seller IS NULL OR v_city IS NULL THEN
    RAISE EXCEPTION 'Invalid historical sale payload';
  END IF;
  IF payload->'items' IS NULL OR jsonb_typeof(payload->'items') <> 'array' OR jsonb_array_length(payload->'items') < 1 THEN
    RAISE EXCEPTION 'Historical sale requires items';
  END IF;
  v_hash := md5(payload::text);
  SELECT o.id INTO v_existing FROM public.orders o WHERE o.historical_import AND o.import_external_id = v_ext;
  IF v_existing IS NOT NULL THEN
    RETURN public.historical_import_remember('sale', v_ext, v_hash, v_existing, jsonb_build_object('order_id', v_existing), v_uid);
  END IF;

  FOR v_item IN SELECT * FROM jsonb_array_elements(payload->'items')
  LOOP
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := round((v_item->>'qty')::numeric, 3);
    IF v_pid IS NULL OR v_qty IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Invalid historical sale line';
    END IF;
    PERFORM public.inventory_lock_sku(v_city, v_pid);
    PERFORM public.inventory_deduct_available(v_city, v_pid, v_qty);
  END LOOP;

  INSERT INTO public.orders (
    seller_id, city_id, status, payment_type, comment, total_sum,
    is_preorder, preorder_status,
    is_debt, debt_status, debt_due_at, debt_customer_name, debt_customer_phone, debt_note,
    customer_name, customer_phone,
    created_at, historical_import, import_external_id
  ) VALUES (
    v_seller, v_city, 'confirmed', v_pay, COALESCE(payload->>'comment', '[historical-import]'),
    0, false, 'pending',
    COALESCE(v_debt, false),
    CASE WHEN COALESCE(v_debt, false) THEN 'active' ELSE 'none' END,
    CASE WHEN COALESCE(v_debt, false) THEN (payload->>'debt_due_at')::date ELSE NULL END,
    CASE WHEN COALESCE(v_debt, false) THEN payload->>'debt_customer_name' ELSE NULL END,
    CASE WHEN COALESCE(v_debt, false) THEN payload->>'debt_customer_phone' ELSE NULL END,
    CASE WHEN COALESCE(v_debt, false) THEN payload->>'debt_note' ELSE NULL END,
    payload->>'customer_name',
    payload->>'customer_phone',
    v_sold_at, true, v_ext
  )
  RETURNING id INTO v_order;

  FOR v_item IN SELECT * FROM jsonb_array_elements(payload->'items')
  LOOP
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := round((v_item->>'qty')::numeric, 3);
    v_gift := COALESCE((v_item->>'is_gift')::boolean, false);
    v_price := CASE WHEN v_gift THEN 0 ELSE round((v_item->>'price')::numeric, 2) END;
    v_cost := (v_item->>'cost_price_snapshot')::numeric;
    IF NOT v_gift AND (v_cost IS NULL OR v_cost < 0) THEN
      RAISE EXCEPTION 'cost_price_snapshot is required for historical sale lines';
    END IF;
    SELECT name INTO v_name FROM public.products WHERE id = v_pid;
    v_line := round(v_price * v_qty, 2);
    v_total := v_total + v_line;
    INSERT INTO public.order_items (
      order_id, product_id, product_name_snapshot, price, qty, line_sum, is_gift, cost_price_snapshot
    ) VALUES (
      v_order, v_pid, COALESCE(v_name, v_pid::text), v_price, v_qty, v_line, v_gift, v_cost
    );
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, order_id, created_by, created_at)
    VALUES (v_city, v_pid, 'sale', -v_qty, v_order, v_uid, v_sold_at);
  END LOOP;

  UPDATE public.orders SET total_sum = v_total WHERE id = v_order;

  IF payload ? 'payments' AND jsonb_typeof(payload->'payments') = 'array' THEN
    FOR v_payrow IN SELECT * FROM jsonb_array_elements(payload->'payments')
    LOOP
      INSERT INTO public.order_payments (order_id, paid_at, amount, method, operation_id, import_external_id, actor_id, comment)
      VALUES (
        v_order,
        (v_payrow->>'paid_at')::timestamptz,
        round((v_payrow->>'amount')::numeric, 2),
        v_payrow->>'method',
        COALESCE((v_payrow->>'operation_id')::uuid, gen_random_uuid()),
        v_payrow->>'external_id',
        v_uid,
        'historical payment'
      );
      v_paid := v_paid + round((v_payrow->>'amount')::numeric, 2);
    END LOOP;
  END IF;

  IF COALESCE(v_debt, false) AND v_paid >= v_total AND v_total > 0 THEN
    UPDATE public.orders
    SET debt_status = 'paid',
        debt_paid_at = (
          SELECT max(paid_at) FROM public.order_payments WHERE order_id = v_order
        ),
        debt_payment_method = COALESCE((payload->'payments'->0->>'method'), 'cash')
    WHERE id = v_order;
  END IF;

  RETURN public.historical_import_remember('sale', v_ext, v_hash, v_order, jsonb_build_object('order_id', v_order, 'total', v_total), v_uid);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_import_historical_cancel(
  p_external_id text,
  p_cancelled_at timestamptz,
  p_reason text DEFAULT 'historical cancel'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_order uuid;
  v_city uuid;
  v_hash text;
  v_item record;
BEGIN
  v_uid := public.historical_import_require_admin();
  v_hash := md5(COALESCE(p_cancelled_at::text, '') || ':' || COALESCE(p_reason, ''));
  SELECT id, city_id INTO v_order, v_city
  FROM public.orders WHERE historical_import AND import_external_id = btrim(p_external_id);
  IF v_order IS NULL THEN
    RAISE EXCEPTION 'Historical order % not found', p_external_id;
  END IF;
  IF EXISTS (SELECT 1 FROM public.historical_import_keys WHERE kind='cancel' AND external_id = btrim(p_external_id)) THEN
    RETURN public.historical_import_remember('cancel', btrim(p_external_id), v_hash, v_order, NULL, v_uid);
  END IF;
  IF EXISTS (SELECT 1 FROM public.orders WHERE id = v_order AND status IN ('canceled', 'cancelled')) THEN
    RETURN public.historical_import_remember('cancel', btrim(p_external_id), v_hash, v_order, jsonb_build_object('already_canceled', true), v_uid);
  END IF;
  FOR v_item IN
    SELECT product_id, qty FROM public.order_items WHERE order_id = v_order
  LOOP
    PERFORM public.inventory_add_physical(v_city, v_item.product_id, v_item.qty);
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, order_id, created_by, created_at)
    VALUES (v_city, v_item.product_id, 'cancel_sale', v_item.qty, v_order, v_uid, p_cancelled_at);
  END LOOP;
  UPDATE public.orders
  SET status = 'canceled',
      cancelled_at = p_cancelled_at,
      cancelled_reason = NULLIF(btrim(COALESCE(p_reason, '')), ''),
      updated_at = now()
  WHERE id = v_order;
  RETURN public.historical_import_remember('cancel', btrim(p_external_id), v_hash, v_order, jsonb_build_object('order_id', v_order), v_uid);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_import_historical_transfer(
  p_external_id text,
  p_from_city_id uuid,
  p_to_city_id uuid,
  p_moved_at timestamptz,
  p_items jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_hash text;
  v_id uuid;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric(12,3);
BEGIN
  v_uid := public.historical_import_require_admin();
  IF p_external_id IS NULL OR p_from_city_id IS NULL OR p_to_city_id IS NULL OR p_moved_at IS NULL THEN
    RAISE EXCEPTION 'Invalid historical transfer';
  END IF;
  v_hash := md5(p_from_city_id::text || p_to_city_id::text || p_moved_at::text || p_items::text);
  IF EXISTS (SELECT 1 FROM public.historical_import_keys WHERE kind='transfer' AND external_id = btrim(p_external_id)) THEN
    RETURN public.historical_import_remember('transfer', btrim(p_external_id), v_hash, NULL, NULL, v_uid);
  END IF;
  INSERT INTO public.stock_transfers (from_city_id, to_city_id, status, comment, created_by, created_at, received_by, received_at)
  VALUES (p_from_city_id, p_to_city_id, 'received', '[historical-import] ' || btrim(p_external_id), v_uid, p_moved_at, v_uid, p_moved_at)
  RETURNING id INTO v_id;
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := round((v_item->>'qty')::numeric, 3);
    INSERT INTO public.stock_transfer_items (transfer_id, product_id, qty_sent, qty_received, qty_lost, qty_returned)
    VALUES (v_id, v_pid, v_qty, v_qty, 0, 0);
    PERFORM public.inventory_deduct_available(p_from_city_id, v_pid, v_qty);
    PERFORM public.inventory_add_physical(p_to_city_id, v_pid, v_qty);
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, transfer_id, created_by, created_at)
    VALUES (p_from_city_id, v_pid, 'transfer_out', -v_qty, v_id, v_uid, p_moved_at);
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, transfer_id, created_by, created_at)
    VALUES (p_to_city_id, v_pid, 'transfer_in', v_qty, v_id, v_uid, p_moved_at);
  END LOOP;
  RETURN public.historical_import_remember('transfer', btrim(p_external_id), v_hash, v_id, jsonb_build_object('transfer_id', v_id), v_uid);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_import_historical_expense(
  p_external_id text,
  p_operation_id uuid,
  p_expense_date date,
  p_category text,
  p_amount numeric,
  p_city_id uuid DEFAULT NULL,
  p_comment text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_hash text;
  v_row jsonb;
BEGIN
  v_uid := public.historical_import_require_admin();
  IF p_category = 'seller_payout' THEN
    RAISE EXCEPTION 'Seller payouts must use admin_import_historical_payout, not expenses';
  END IF;
  v_hash := md5(p_operation_id::text || p_expense_date::text || p_category || p_amount::text);
  IF EXISTS (SELECT 1 FROM public.historical_import_keys WHERE kind='expense' AND external_id = btrim(p_external_id)) THEN
    RETURN public.historical_import_remember('expense', btrim(p_external_id), v_hash, p_operation_id, NULL, v_uid);
  END IF;
  v_row := public.admin_finance_expense_create(p_operation_id, p_expense_date, p_category, p_amount, p_city_id, COALESCE(p_comment, '[historical-import]'));
  RETURN public.historical_import_remember('expense', btrim(p_external_id), v_hash, p_operation_id, v_row, v_uid);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_import_historical_payout(
  p_external_id text,
  p_operation_id uuid,
  p_seller_id uuid,
  p_amount numeric,
  p_paid_at timestamptz,
  p_comment text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_hash text;
  v_row jsonb;
BEGIN
  v_uid := public.historical_import_require_admin();
  v_hash := md5(p_operation_id::text || p_seller_id::text || p_amount::text || p_paid_at::text);
  IF EXISTS (SELECT 1 FROM public.historical_import_keys WHERE kind='payout' AND external_id = btrim(p_external_id)) THEN
    RETURN public.historical_import_remember('payout', btrim(p_external_id), v_hash, p_operation_id, NULL, v_uid);
  END IF;
  v_row := public.admin_seller_cash_payout(p_operation_id, p_seller_id, p_amount, COALESCE(p_comment, '[historical-import]'), p_paid_at);
  RETURN public.historical_import_remember('payout', btrim(p_external_id), v_hash, p_operation_id, v_row, v_uid);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_import_historical_payment(
  p_external_id text,
  p_sale_external_id text,
  p_paid_at timestamptz,
  p_amount numeric,
  p_method text,
  p_operation_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_hash text;
  v_order uuid;
  v_total numeric(12,2);
  v_paid numeric(12,2);
  v_id uuid;
BEGIN
  v_uid := public.historical_import_require_admin();
  v_hash := md5(p_sale_external_id || p_paid_at::text || p_amount::text || COALESCE(p_method, ''));
  IF EXISTS (SELECT 1 FROM public.historical_import_keys WHERE kind='payment' AND external_id = btrim(p_external_id)) THEN
    RETURN public.historical_import_remember('payment', btrim(p_external_id), v_hash, p_operation_id, NULL, v_uid);
  END IF;
  SELECT id, total_sum INTO v_order, v_total FROM public.orders WHERE historical_import AND import_external_id = btrim(p_sale_external_id);
  IF v_order IS NULL THEN
    RAISE EXCEPTION 'Historical sale % not found', p_sale_external_id;
  END IF;
  INSERT INTO public.order_payments (order_id, paid_at, amount, method, operation_id, import_external_id, actor_id)
  VALUES (v_order, p_paid_at, round(p_amount, 2), p_method, p_operation_id, btrim(p_external_id), v_uid)
  RETURNING id INTO v_id;
  SELECT COALESCE(sum(amount), 0) INTO v_paid FROM public.order_payments WHERE order_id = v_order;
  IF (SELECT is_debt FROM public.orders WHERE id = v_order) AND v_paid >= v_total THEN
    UPDATE public.orders SET debt_status = 'paid', debt_paid_at = p_paid_at, debt_payment_method = p_method WHERE id = v_order;
  END IF;
  RETURN public.historical_import_remember('payment', btrim(p_external_id), v_hash, v_id, jsonb_build_object('paid', v_paid, 'total', v_total), v_uid);
END;
$$;

REVOKE ALL ON FUNCTION public.historical_import_require_admin() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.historical_import_remember(text, text, text, uuid, jsonb, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_import_historical_opening_stock(text, uuid, uuid, numeric, timestamptz, numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_import_historical_purchase(text, uuid, uuid, numeric, timestamptz, numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_import_historical_sale(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_import_historical_cancel(text, timestamptz, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_import_historical_transfer(text, uuid, uuid, timestamptz, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_import_historical_expense(text, uuid, date, text, numeric, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_import_historical_payout(text, uuid, uuid, numeric, timestamptz, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_import_historical_payment(text, text, timestamptz, numeric, text, uuid) TO authenticated;

COMMIT;
