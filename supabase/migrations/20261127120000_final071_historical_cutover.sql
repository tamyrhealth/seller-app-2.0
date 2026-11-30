-- FINAL-07.1: accounting cutover + historical confirm without stock/WAC/current ledger.
-- Does not REPLACE confirm_order / confirm_order__session_body.
-- Isolate apply: supabase/run_final071_historical_cutover.sql

BEGIN;

CREATE TABLE IF NOT EXISTS public.accounting_settings (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  cutover_at timestamptz,
  locked boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid
);

INSERT INTO public.accounting_settings (id)
VALUES (true)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS is_historical boolean NOT NULL DEFAULT false;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS historical_cost_incomplete boolean NOT NULL DEFAULT false;

CREATE INDEX IF NOT EXISTS orders_is_historical_idx
  ON public.orders (is_historical)
  WHERE is_historical;

ALTER TABLE public.accounting_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS accounting_settings_select_auth ON public.accounting_settings;
CREATE POLICY accounting_settings_select_auth
  ON public.accounting_settings
  FOR SELECT
  TO authenticated
  USING (true);

REVOKE ALL ON TABLE public.accounting_settings FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.accounting_settings TO authenticated;
GRANT ALL ON TABLE public.accounting_settings TO service_role;

CREATE OR REPLACE FUNCTION public.get_accounting_cutover()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_row public.accounting_settings%ROWTYPE;
  v_role text;
  v_locked boolean;
BEGIN
  SELECT * INTO v_row FROM public.accounting_settings WHERE id = true;
  IF v_row.id IS NULL THEN
    RETURN jsonb_build_object('cutover_at', NULL, 'locked', false, 'can_edit', false);
  END IF;
  SELECT role INTO v_role FROM public.profiles WHERE id = auth.uid();
  v_locked := COALESCE(v_row.locked, false)
    OR (v_row.cutover_at IS NOT NULL AND now() >= v_row.cutover_at);
  RETURN jsonb_build_object(
    'cutover_at', v_row.cutover_at,
    'locked', v_locked,
    'can_edit', (v_role = 'admin' AND NOT v_locked)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.set_accounting_cutover(p_cutover_at timestamptz)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
  v_row public.accounting_settings%ROWTYPE;
  v_locked boolean;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  IF v_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'Only admin can set accounting cutover';
  END IF;
  PERFORM set_config('app.allow_cutover_change', '1', true);
  SELECT * INTO v_row FROM public.accounting_settings WHERE id = true FOR UPDATE;
  v_locked := COALESCE(v_row.locked, false)
    OR (v_row.cutover_at IS NOT NULL AND now() >= v_row.cutover_at);
  IF v_locked THEN
    RAISE EXCEPTION 'Accounting cutover is locked';
  END IF;
  UPDATE public.accounting_settings
     SET cutover_at = p_cutover_at,
         updated_at = now(),
         updated_by = v_uid
   WHERE id = true;
  RETURN public.get_accounting_cutover();
END;
$$;

CREATE OR REPLACE FUNCTION public.accounting_settings_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_setting('app.allow_cutover_change', true) IS DISTINCT FROM '1' THEN
    RAISE EXCEPTION 'Accounting cutover cannot be changed directly';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS accounting_settings_guard_trg ON public.accounting_settings;
CREATE TRIGGER accounting_settings_guard_trg
  BEFORE UPDATE ON public.accounting_settings
  FOR EACH ROW
  EXECUTE FUNCTION public.accounting_settings_guard();

CREATE OR REPLACE FUNCTION public.orders_protect_historical_origin()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.is_historical IS DISTINCT FROM NEW.is_historical THEN
    RAISE EXCEPTION 'Cannot change is_historical on an existing order';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS orders_protect_historical_origin_trg ON public.orders;
CREATE TRIGGER orders_protect_historical_origin_trg
  BEFORE UPDATE ON public.orders
  FOR EACH ROW
  EXECUTE FUNCTION public.orders_protect_historical_origin();

CREATE OR REPLACE FUNCTION public.confirm_historical_order(payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_actor_id uuid;
  v_role text;
  v_seller_id uuid;
  v_city_id uuid;
  v_items jsonb;
  v_item jsonb;
  v_order_id uuid;
  v_key text;
  v_sale_at timestamptz;
  v_cutover timestamptz;
  v_payment_type text;
  v_comment text;
  v_cust_name text;
  v_cust_phone text;
  v_cust_canon text;
  v_total numeric := 0;
  v_product_name text;
  v_price numeric;
  v_qty numeric;
  v_line_sum numeric;
  v_is_gift boolean;
  v_pid uuid;
BEGIN
  v_actor_id := auth.uid();
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  PERFORM public.assert_active_auth_session();

  SELECT role INTO v_role FROM public.profiles WHERE id = v_actor_id;
  IF v_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'Historical orders are admin-only';
  END IF;

  SELECT cutover_at INTO v_cutover FROM public.accounting_settings WHERE id = true;
  IF v_cutover IS NULL THEN
    RAISE EXCEPTION 'Accounting cutover is not set';
  END IF;

  v_sale_at := NULLIF(payload->>'sold_at', '')::timestamptz;
  IF v_sale_at IS NULL THEN
    RAISE EXCEPTION 'Historical sale date is required';
  END IF;
  IF v_sale_at >= v_cutover THEN
    RAISE EXCEPTION 'Sale date is on or after accounting cutover';
  END IF;

  IF COALESCE(payload->>'is_preorder', 'false') IN ('true', 't') THEN
    RAISE EXCEPTION 'Historical preorder is not supported';
  END IF;
  IF COALESCE(payload->>'is_debt', 'false') IN ('true', 't') OR COALESCE(payload->>'payment_type', '') = 'debt' THEN
    RAISE EXCEPTION 'Historical debt is not supported';
  END IF;

  v_city_id := NULLIF(payload->>'city_id', '')::uuid;
  v_seller_id := NULLIF(payload->>'seller_id', '')::uuid;
  IF v_city_id IS NULL OR v_seller_id IS NULL THEN
    RAISE EXCEPTION 'Admin must provide city_id and seller_id';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles s
    WHERE s.id = v_seller_id
      AND s.role = 'seller'
      AND COALESCE(s.is_active, true)
      AND s.city_id IS NOT NULL
      AND s.city_id = v_city_id
  ) THEN
    RAISE EXCEPTION 'Seller not found';
  END IF;

  v_items := payload->'items';
  IF v_items IS NULL OR jsonb_typeof(v_items) <> 'array' OR jsonb_array_length(v_items) < 1 THEN
    RAISE EXCEPTION 'No items in order';
  END IF;

  v_payment_type := COALESCE(NULLIF(payload->>'payment_type', ''), 'kaspi');
  IF v_payment_type NOT IN ('cash', 'kaspi', 'card', 'transfer') THEN
    RAISE EXCEPTION 'Invalid payment type';
  END IF;

  v_key := NULLIF(btrim(COALESCE(payload->>'idempotency_key', '')), '');
  IF v_key IS NOT NULL THEN
    SELECT id INTO v_order_id
    FROM public.orders
    WHERE idempotency_key = v_key
      AND idempotency_actor_id = v_actor_id
    LIMIT 1;
    IF v_order_id IS NOT NULL THEN
      RETURN v_order_id;
    END IF;
  END IF;

  v_comment := NULLIF(payload->>'comment', '');
  v_cust_name := NULLIF(payload->>'customer_name', '');
  v_cust_phone := NULLIF(payload->>'customer_phone', '');
  v_cust_canon := public.kz_normalize_customer_phone(COALESCE(v_cust_phone, ''));

  INSERT INTO public.orders (
    seller_id, city_id, status, payment_type, comment, total_sum,
    is_preorder, preorder_status,
    is_debt, debt_status,
    customer_name, customer_phone, customer_phone_canon,
    sold_at, is_historical, historical_cost_incomplete,
    idempotency_key, idempotency_actor_id
  ) VALUES (
    v_seller_id, v_city_id, 'confirmed', v_payment_type, v_comment, 0,
    false, 'pending',
    false, 'none',
    v_cust_name, v_cust_phone, v_cust_canon,
    v_sale_at, true, true,
    v_key, CASE WHEN v_key IS NOT NULL THEN v_actor_id ELSE NULL END
  )
  RETURNING id INTO v_order_id;

  FOR v_item IN SELECT * FROM jsonb_array_elements(v_items)
  LOOP
    v_pid := NULLIF(v_item->>'product_id', '')::uuid;
    v_qty := round((v_item->>'qty')::numeric, 3);
    v_is_gift := COALESCE((v_item->>'is_gift')::boolean, false);
    IF v_pid IS NULL OR v_qty IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Invalid historical sale line';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.products p WHERE p.id = v_pid AND COALESCE(p.is_active, true)) THEN
      RAISE EXCEPTION 'Product not found';
    END IF;
    SELECT name INTO v_product_name FROM public.products WHERE id = v_pid;
    IF v_is_gift THEN
      v_price := 0;
      v_line_sum := 0;
    ELSE
      v_price := round(COALESCE((v_item->>'price')::numeric, 0), 2);
      IF v_price < 0 THEN
        RAISE EXCEPTION 'Invalid historical price';
      END IF;
      v_line_sum := round(v_price * v_qty, 2);
      v_total := v_total + v_line_sum;
    END IF;
    INSERT INTO public.order_items (
      order_id, product_id, product_name_snapshot, price, qty, line_sum, is_gift, cost_price_snapshot
    ) VALUES (
      v_order_id, v_pid, COALESCE(v_product_name, v_pid::text), v_price, v_qty, v_line_sum, v_is_gift, NULL
    );
  END LOOP;

  UPDATE public.orders SET total_sum = v_total WHERE id = v_order_id;

  IF to_regprocedure('public.log_order_action(text, uuid, jsonb)') IS NOT NULL THEN
    PERFORM public.log_order_action(
      'historical_order_confirm',
      v_order_id,
      jsonb_build_object(
        'sold_at', v_sale_at,
        'is_historical', true,
        'stock_moved', false,
        'ledger_accrued', false,
        'actor_id', v_actor_id
      )
    );
  END IF;

  RETURN v_order_id;
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_historical_order(jsonb) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.confirm_historical_order(jsonb) TO authenticated;
REVOKE ALL ON FUNCTION public.get_accounting_cutover() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_accounting_cutover() TO authenticated;
REVOKE ALL ON FUNCTION public.set_accounting_cutover(timestamptz) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.set_accounting_cutover(timestamptz) TO authenticated;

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

  SELECT o.id, o.seller_id, o.status,
         COALESCE(o.is_preorder, false) AS is_preorder,
         o.preorder_status,
         COALESCE(o.is_historical, false) AS is_historical
    INTO v_order
  FROM public.orders o
  WHERE o.id = NEW.order_id;
  IF v_order.id IS NULL THEN
    RETURN NEW;
  END IF;
  IF v_order.is_historical THEN
    RETURN NEW;
  END IF;
  IF v_order.status IN ('canceled', 'cancelled') THEN
    RETURN NEW;
  END IF;

  BEGIN
    PERFORM public.seller_commission_accrue_item_internal(
      NEW.order_id,
      NEW.id,
      v_order.seller_id,
      NEW.product_id,
      NEW.qty,
      now(),
      auth.uid()
    );
  EXCEPTION
    WHEN OTHERS THEN
      RAISE WARNING 'seller_commission accrue skipped for order_item %: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.seller_commission_accrue_order_internal(
  p_order_id uuid,
  p_actor_id uuid,
  p_at timestamptz
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_order record;
  v_item record;
  v_at timestamptz;
BEGIN
  IF p_order_id IS NULL THEN
    RAISE EXCEPTION 'Order is required';
  END IF;
  PERFORM pg_advisory_xact_lock(51730401, hashtext(p_order_id::text));

  SELECT o.id, o.seller_id, o.status,
         COALESCE(o.is_preorder, false) AS is_preorder,
         o.preorder_status,
         COALESCE(o.is_historical, false) AS is_historical
    INTO v_order
  FROM public.orders o
  WHERE o.id = p_order_id;
  IF v_order.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  IF v_order.is_historical THEN
    RETURN;
  END IF;
  IF v_order.status IN ('canceled', 'cancelled') THEN
    RETURN;
  END IF;

  v_at := COALESCE(p_at, now());
  FOR v_item IN
    SELECT oi.id, oi.product_id, oi.qty, COALESCE(oi.is_gift, false) AS is_gift
    FROM public.order_items oi
    WHERE oi.order_id = p_order_id
    ORDER BY oi.id
  LOOP
    IF v_item.is_gift THEN
      CONTINUE;
    END IF;
    PERFORM public.seller_commission_accrue_item_internal(
      p_order_id,
      v_item.id,
      v_order.seller_id,
      v_item.product_id,
      v_item.qty,
      v_at,
      p_actor_id
    );
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION public.apply_order_cancel_report(p_order_id uuid, p_reason text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
  v_can_cancel_orders boolean := false;
  v_order record;
  v_item record;
  v_pid uuid;
  v_need numeric;
  v_should_return boolean;
  v_items jsonb := '[]'::jsonb;
  v_wac boolean;
  v_ids uuid[];
  v_snap numeric;
  v_refund numeric(12,2) := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  SELECT
    id, city_id, status, seller_id, order_number, created_at,
    COALESCE(is_preorder, false) AS is_preorder,
    COALESCE(is_debt, false) AS is_debt,
    COALESCE(is_historical, false) AS is_historical,
    preorder_status,
    fulfilled_at
  INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF v_order.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  SELECT role, COALESCE(can_cancel_orders, false)
    INTO v_role, v_can_cancel_orders
  FROM public.profiles
  WHERE id = v_uid;

  IF v_role = 'admin' THEN
    NULL;
  ELSIF v_role = 'manager' THEN
    IF v_can_cancel_orders IS NOT TRUE THEN
      RAISE EXCEPTION 'Cancel permission denied';
    END IF;
  ELSIF v_role = 'seller' AND v_order.seller_id = v_uid THEN
    NULL;
  ELSE
    RAISE EXCEPTION 'Not allowed to cancel this order';
  END IF;

  IF v_order.status IN ('canceled', 'cancelled') THEN
    PERFORM public.log_order_action(
      'order_cancel',
      p_order_id,
      jsonb_build_object(
        'order_number', v_order.order_number,
        'already_canceled', true,
        'returned_stock', false,
        'refunded', 0,
        'actor_role', v_role
      )
    );
    RETURN jsonb_build_object(
      'ok', true,
      'already_canceled', true,
      'returned_stock', false,
      'refunded', 0,
      'order_number', v_order.order_number
    );
  END IF;

  IF v_order.is_preorder AND v_order.preorder_status = 'cancelled' THEN
    UPDATE public.orders
    SET status = 'canceled', cancelled_at = COALESCE(cancelled_at, now()), updated_at = now()
    WHERE id = p_order_id AND status IS DISTINCT FROM 'canceled';
    PERFORM public.log_order_action(
      'order_cancel',
      p_order_id,
      jsonb_build_object(
        'order_number', v_order.order_number,
        'already_canceled', true,
        'returned_stock', false,
        'refunded', 0,
        'actor_role', v_role,
        'was_preorder', true
      )
    );
    RETURN jsonb_build_object(
      'ok', true,
      'already_canceled', true,
      'returned_stock', false,
      'refunded', 0,
      'order_number', v_order.order_number
    );
  END IF;

  IF v_role = 'seller' AND v_order.created_at < now() - interval '10 minutes' THEN
    RAISE EXCEPTION 'Cannot cancel order after 10 minutes';
  END IF;

  v_should_return :=
    (NOT COALESCE(v_order.is_historical, false))
    AND (
      (NOT v_order.is_preorder)
      OR (v_order.preorder_status = 'fulfilled')
    );

  SELECT COALESCE(array_agg(d.pid ORDER BY d.pid), ARRAY[]::uuid[])
    INTO v_ids
  FROM (
    SELECT DISTINCT product_id AS pid FROM public.order_items WHERE order_id = p_order_id
  ) d;

  v_wac := public.wac_system_is_active();
  IF v_wac THEN
    IF v_should_return THEN
      PERFORM public.wac_enter_stock_op('sale_cancel', v_ids);
    ELSE
      PERFORM public.wac_enter_stock_op('preorder_reserve', v_ids);
    END IF;
  END IF;

  FOR v_pid IN
    SELECT DISTINCT product_id FROM public.order_items WHERE order_id = p_order_id ORDER BY 1
  LOOP
    PERFORM public.inventory_lock_sku(v_order.city_id, v_pid);
  END LOOP;

  IF v_order.is_preorder AND v_order.preorder_status IS DISTINCT FROM 'fulfilled' THEN
    FOR v_item IN
      SELECT product_id, COALESCE(qty_reserved, 0) AS qty_reserved
      FROM public.order_items
      WHERE order_id = p_order_id
      ORDER BY product_id, id
    LOOP
      PERFORM public.inventory_release_reserve(v_order.city_id, v_item.product_id, v_item.qty_reserved);
    END LOOP;
    UPDATE public.order_items SET qty_reserved = 0 WHERE order_id = p_order_id;
  END IF;

  SELECT COALESCE(
    jsonb_agg(jsonb_build_object(
      'product_id', product_id,
      'qty', qty,
      'name', product_name_snapshot
    )),
    '[]'::jsonb
  )
  INTO v_items
  FROM public.order_items
  WHERE order_id = p_order_id;

  IF v_should_return THEN
    FOR v_pid, v_need, v_snap IN
      SELECT product_id,
             SUM(qty),
             CASE WHEN SUM(qty) > 0
               THEN round(SUM(qty * COALESCE(cost_price_snapshot, 0)) / SUM(qty), 6)
               ELSE 0 END
      FROM public.order_items
      WHERE order_id = p_order_id
      GROUP BY 1
      ORDER BY 1
    LOOP
      PERFORM 1 FROM public.inventory
      WHERE city_id = v_order.city_id AND product_id = v_pid
      FOR UPDATE;
      PERFORM public.inventory_add_physical(v_order.city_id, v_pid, v_need);
      IF v_wac THEN
        PERFORM public.wac_ledger_restore(
          v_pid, v_need, v_snap, 'cancel_restore', p_order_id, v_uid, p_order_id, NULL, 'cancel'
        );
      END IF;
    END LOOP;

    FOR v_item IN
      SELECT product_id, qty FROM public.order_items WHERE order_id = p_order_id
    LOOP
      INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, order_id, created_by)
      VALUES (v_order.city_id, v_item.product_id, 'cancel_sale', v_item.qty, p_order_id, auth.uid());
    END LOOP;
  END IF;

  v_refund := CASE
    WHEN COALESCE(v_order.is_historical, false) THEN 0
    ELSE public.order_cancel_insert_remaining_refunds(p_order_id, v_uid, 'cancel refund')
  END;

  UPDATE public.orders
  SET
    status = 'canceled',
    cancelled_at = now(),
    cancelled_reason = NULLIF(btrim(COALESCE(p_reason, '')), ''),
    updated_at = now(),
    preorder_status = CASE WHEN v_order.is_preorder THEN 'cancelled' ELSE preorder_status END,
    fulfilled_at = CASE WHEN v_order.is_preorder THEN NULL ELSE fulfilled_at END,
    debt_status = CASE WHEN v_order.is_debt THEN 'written_off' ELSE debt_status END,
    debt_paid_at = CASE WHEN v_order.is_debt THEN NULL ELSE debt_paid_at END
  WHERE id = p_order_id;

  IF current_setting('app.allow_cancel_test_rollback', true) = '1'
     AND p_reason IS NOT DISTINCT FROM '__TEST_ROLLBACK__' THEN
    RAISE EXCEPTION 'cancel test rollback';
  END IF;

  PERFORM public.log_order_action(
    'order_cancel',
    p_order_id,
    jsonb_build_object(
      'order_number', v_order.order_number,
      'reason', NULLIF(btrim(COALESCE(p_reason, '')), ''),
      'returned_stock', v_should_return,
      'refunded', v_refund,
      'was_preorder', v_order.is_preorder,
      'was_historical', COALESCE(v_order.is_historical, false),
      'was_fulfilled', v_order.preorder_status = 'fulfilled',
      'actor_role', v_role,
      'items', v_items
    )
  );

  RETURN jsonb_build_object(
    'ok', true,
    'already_canceled', false,
    'returned_stock', v_should_return,
    'refunded', v_refund,
    'order_number', v_order.order_number
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.find_similar_orders(p jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_actor_id uuid;
  v_role text;
  v_actor_city uuid;
  v_active boolean;
  v_seller_id uuid;
  v_city_id uuid;
  v_items jsonb;
  v_bag jsonb;
  v_phone_canon text;
  v_has_identity boolean;
  v_exclude_key text;
  v_matches jsonb;
  v_sale_date date;
BEGIN
  v_actor_id := auth.uid();
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  SELECT role, city_id, COALESCE(is_active, true)
    INTO v_role, v_actor_city, v_active
  FROM public.profiles
  WHERE id = v_actor_id;
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Profile not found';
  END IF;
  IF v_active IS NOT TRUE THEN
    RAISE EXCEPTION 'Account is inactive';
  END IF;

  BEGIN
    v_seller_id := NULLIF(p->>'seller_id', '')::uuid;
    v_city_id := NULLIF(p->>'city_id', '')::uuid;
    v_sale_date := NULLIF(p->>'sale_date', '')::date;
  EXCEPTION WHEN invalid_text_representation THEN
    RAISE EXCEPTION 'Invalid similar-order payload';
  END;

  v_items := p->'items';
  IF v_seller_id IS NULL OR v_city_id IS NULL OR v_items IS NULL OR jsonb_typeof(v_items) <> 'array' THEN
    RAISE EXCEPTION 'Invalid similar-order payload';
  END IF;
  IF jsonb_array_length(v_items) = 0 OR jsonb_array_length(v_items) > 100 THEN
    RAISE EXCEPTION 'Invalid similar-order payload';
  END IF;

  IF v_role = 'seller' THEN
    IF v_actor_city IS NULL THEN
      RAISE EXCEPTION 'Seller has no city assigned';
    END IF;
    IF v_seller_id <> v_actor_id OR v_city_id <> v_actor_city THEN
      RAISE EXCEPTION 'Similar-order lookup permission denied';
    END IF;
  ELSIF v_role IN ('admin', 'manager') THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.profiles s
      WHERE s.id = v_seller_id
        AND s.role = 'seller'
        AND COALESCE(s.is_active, true)
        AND s.city_id IS NOT NULL
        AND s.city_id = v_city_id
    ) THEN
      RAISE EXCEPTION 'Seller not found';
    END IF;
  ELSE
    RAISE EXCEPTION 'Invalid role';
  END IF;

  BEGIN
    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'product_id', x.product_id,
          'qty', x.qty,
          'is_gift', x.is_gift
        )
        ORDER BY x.product_id, x.is_gift
      ),
      '[]'::jsonb
    )
    INTO v_bag
    FROM (
      SELECT (e->>'product_id')::uuid AS product_id,
             round(sum((e->>'qty')::numeric), 3) AS qty,
             COALESCE((e->>'is_gift')::boolean, false) AS is_gift
      FROM jsonb_array_elements(v_items) e
      WHERE NULLIF(e->>'product_id', '') IS NOT NULL
        AND COALESCE((e->>'qty')::numeric, 0) > 0
      GROUP BY 1, 3
    ) x;
  EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN
    RAISE EXCEPTION 'Invalid similar-order payload';
  END;

  IF v_bag IS NULL OR v_bag = '[]'::jsonb THEN
    RAISE EXCEPTION 'Invalid similar-order payload';
  END IF;

  v_phone_canon := public.kz_normalize_customer_phone(COALESCE(p->>'customer_phone', ''));
  v_has_identity := v_phone_canon IS NOT NULL;
  v_exclude_key := NULLIF(btrim(COALESCE(p->>'exclude_idempotency_key', '')), '');

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'order_id', m.id,
        'order_number', m.order_number,
        'created_at', m.created_at,
        'status', m.status
      )
      ORDER BY m.created_at DESC
    ),
    '[]'::jsonb
  )
  INTO v_matches
  FROM (
    SELECT o.id, o.order_number, o.created_at, o.status
    FROM public.orders o
    WHERE o.seller_id = v_seller_id
      AND o.city_id = v_city_id
      AND lower(COALESCE(o.status, '')) NOT IN ('canceled', 'cancelled')
      AND (v_exclude_key IS NULL OR o.idempotency_key IS DISTINCT FROM v_exclude_key)
      AND (
        CASE
          WHEN v_sale_date IS NOT NULL THEN
            (COALESCE(o.sold_at, o.created_at) AT TIME ZONE 'Asia/Almaty')::date = v_sale_date
          ELSE
            o.created_at >= (now() - interval '15 minutes')
        END
      )
      AND (
        (
          v_has_identity
          AND COALESCE(
            NULLIF(btrim(o.customer_phone_canon), ''),
            public.kz_normalize_customer_phone(o.customer_phone),
            public.kz_normalize_customer_phone(o.debt_customer_phone)
          ) IS NOT DISTINCT FROM v_phone_canon
        )
        OR (
          NOT v_has_identity
          AND COALESCE(
            NULLIF(btrim(o.customer_phone_canon), ''),
            public.kz_normalize_customer_phone(o.customer_phone),
            public.kz_normalize_customer_phone(o.debt_customer_phone)
          ) IS NULL
        )
      )
      AND (
        SELECT COALESCE(
          jsonb_agg(
            jsonb_build_object(
              'product_id', t.product_id,
              'qty', t.qty,
              'is_gift', t.is_gift
            )
            ORDER BY t.product_id, t.is_gift
          ),
          '[]'::jsonb
        )
        FROM (
          SELECT oi.product_id,
                 round(sum(oi.qty), 3) AS qty,
                 COALESCE(oi.is_gift, false) AS is_gift
          FROM public.order_items oi
          WHERE oi.order_id = o.id
          GROUP BY oi.product_id, COALESCE(oi.is_gift, false)
        ) t
      ) = v_bag
    ORDER BY o.created_at DESC
    LIMIT 20
  ) m;

  RETURN jsonb_build_object(
    'checked_at', now(),
    'window_seconds', CASE WHEN v_sale_date IS NOT NULL THEN 86400 ELSE 900 END,
    'identity_kind', CASE WHEN v_has_identity THEN 'phone' ELSE 'anonymous' END,
    'matches', COALESCE(v_matches, '[]'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.find_similar_orders(jsonb) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.find_similar_orders(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_order_cancel_report(uuid, text) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
