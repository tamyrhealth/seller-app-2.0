-- 5.23D missed/backdated live orders (sold_at vs created_at).
-- Does not rewrite confirm_order / confirm_order__session_body.
-- Does not recalculate existing WAC snapshots, COGS, or commissions.
-- Does not activate WAC. Do not apply to Production without a separate decision.

BEGIN;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS sold_at timestamptz,
  ADD COLUMN IF NOT EXISTS backdate_status text;

ALTER TABLE public.orders
  DROP CONSTRAINT IF EXISTS orders_backdate_status_chk;
ALTER TABLE public.orders
  ADD CONSTRAINT orders_backdate_status_chk
  CHECK (
    backdate_status IS NULL
    OR backdate_status = ANY (ARRAY[
      'live'::text,
      'missed_posted'::text,
      'missed_posted_current_wac'::text
    ])
  );

CREATE INDEX IF NOT EXISTS orders_sold_at_idx ON public.orders (sold_at);

ALTER TABLE public.inventory_movements
  ADD COLUMN IF NOT EXISTS occurred_at timestamptz;

UPDATE public.inventory_movements
SET occurred_at = created_at
WHERE occurred_at IS NULL AND created_at IS NOT NULL;

ALTER TABLE public.inventory_movements
  ALTER COLUMN occurred_at SET DEFAULT now();

CREATE INDEX IF NOT EXISTS inventory_movements_occurred_at_idx
  ON public.inventory_movements (city_id, product_id, occurred_at);

CREATE TABLE IF NOT EXISTS public.missed_order_policy (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  manager_max_days integer NOT NULL DEFAULT 14 CHECK (manager_max_days > 0 AND manager_max_days <= 366),
  closed_before timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.missed_order_policy (id, manager_max_days, closed_before)
VALUES (true, 14, NULL)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.missed_order_policy ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.missed_order_policy FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS missed_order_policy_select_staff ON public.missed_order_policy;
CREATE POLICY missed_order_policy_select_staff ON public.missed_order_policy
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid() AND p.role = 'admin' AND COALESCE(p.is_active, true)
    )
  );

CREATE TABLE IF NOT EXISTS public.missed_order_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  status text NOT NULL CHECK (status = ANY (ARRAY['pending_review'::text, 'posted'::text, 'rejected'::text])),
  reason text NOT NULL,
  sold_at timestamptz NOT NULL,
  payload jsonb NOT NULL,
  idempotency_key text,
  idempotency_fingerprint text,
  order_id uuid REFERENCES public.orders(id) ON DELETE SET NULL,
  reviewed_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reviewed_at timestamptz,
  review_note text
);

CREATE UNIQUE INDEX IF NOT EXISTS missed_order_requests_actor_key_uidx
  ON public.missed_order_requests (created_by, idempotency_key)
  WHERE idempotency_key IS NOT NULL;

CREATE INDEX IF NOT EXISTS missed_order_requests_status_idx
  ON public.missed_order_requests (status, created_at DESC);

ALTER TABLE public.missed_order_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.missed_order_requests FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS missed_order_requests_admin_all ON public.missed_order_requests;
CREATE POLICY missed_order_requests_admin_all ON public.missed_order_requests
  FOR ALL TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid() AND p.role = 'admin' AND COALESCE(p.is_active, true)
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid() AND p.role = 'admin' AND COALESCE(p.is_active, true)
    )
  );

DROP POLICY IF EXISTS missed_order_requests_manager_select ON public.missed_order_requests;

GRANT SELECT ON TABLE public.missed_order_policy TO authenticated;
GRANT SELECT ON TABLE public.missed_order_requests TO authenticated;

CREATE OR REPLACE FUNCTION public.missed_order_require_active_admin()
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_role text;
  v_active boolean;
BEGIN
  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  SELECT p.role, COALESCE(p.is_active, true)
    INTO v_role, v_active
  FROM public.profiles p
  WHERE p.id = v_uid;
  IF v_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'Invalid role';
  END IF;
  IF NOT v_active THEN
    RAISE EXCEPTION 'Account inactive';
  END IF;
  RETURN v_uid;
END;
$$;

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

  SELECT o.id, o.seller_id, o.status, o.created_at, o.sold_at,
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
      COALESCE(v_order.sold_at, v_order.created_at, now()),
      auth.uid()
    );
  EXCEPTION
    WHEN OTHERS THEN
      RAISE WARNING 'seller_commission accrue skipped for order_item %: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.inventory_missed_sale_guard(
  p_city_id uuid,
  p_items jsonb,
  p_sold_at timestamptz
)
RETURNS void
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_pid uuid;
  v_need numeric;
  v_on_hand numeric;
  v_reserved numeric;
  v_later numeric;
  v_hist numeric;
  v_run numeric;
  v_m record;
BEGIN
  IF p_city_id IS NULL OR p_sold_at IS NULL THEN
    RAISE EXCEPTION 'Missed-sale stock check requires city and sold_at';
  END IF;

  FOR v_pid, v_need IN
    SELECT (e->>'product_id')::uuid, round(SUM((e->>'qty')::numeric), 3)
    FROM jsonb_array_elements(p_items) e
    GROUP BY 1
    ORDER BY 1
  LOOP
    IF v_pid IS NULL OR v_need IS NULL OR v_need <= 0 THEN
      RAISE EXCEPTION 'Invalid qty in missed order items';
    END IF;

    SELECT COALESCE(i.qty_on_hand, 0), COALESCE(i.qty_reserved, 0)
      INTO v_on_hand, v_reserved
    FROM public.inventory i
    WHERE i.city_id = p_city_id AND i.product_id = v_pid;
    IF NOT FOUND THEN
      v_on_hand := 0;
      v_reserved := 0;
    END IF;

    SELECT COALESCE(SUM(m.qty_delta), 0)
      INTO v_later
    FROM public.inventory_movements m
    WHERE m.city_id = p_city_id
      AND m.product_id = v_pid
      AND COALESCE(m.occurred_at, m.created_at) > p_sold_at;

    v_hist := round(v_on_hand - v_later, 3);
    IF v_hist + 0.0005 < v_need THEN
      RAISE EXCEPTION 'Insufficient stock at sold_at';
    END IF;
    IF v_on_hand + 0.0005 < v_need THEN
      RAISE EXCEPTION 'Insufficient current stock';
    END IF;
    IF (v_on_hand - v_reserved) + 0.0005 < v_need THEN
      RAISE EXCEPTION 'Insufficient available stock';
    END IF;

    v_run := round(v_hist - v_need, 3);
    FOR v_m IN
      SELECT m.qty_delta
      FROM public.inventory_movements m
      WHERE m.city_id = p_city_id
        AND m.product_id = v_pid
        AND COALESCE(m.occurred_at, m.created_at) > p_sold_at
      ORDER BY COALESCE(m.occurred_at, m.created_at), m.created_at, m.id
    LOOP
      v_run := round(v_run + v_m.qty_delta, 3);
      IF v_run < -0.0005 THEN
        RAISE EXCEPTION 'Missed sale would make later stock negative';
      END IF;
    END LOOP;
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION public.missed_order_review_reason(
  p_product_ids uuid[],
  p_sold_at timestamptz
)
RETURNS text
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_closed timestamptz;
  v_opening timestamptz;
  v_wac boolean;
BEGIN
  SELECT closed_before INTO v_closed FROM public.missed_order_policy WHERE id = true;
  IF v_closed IS NOT NULL AND p_sold_at < v_closed THEN
    RETURN 'closed_period';
  END IF;

  v_wac := public.wac_system_is_active();
  IF NOT v_wac THEN
    RETURN NULL;
  END IF;

  SELECT s.opening_applied_at
    INTO v_opening
  FROM public.wac_system_state s
  WHERE s.id = true;
  IF v_opening IS NOT NULL AND p_sold_at < v_opening THEN
    RETURN 'sold_before_wac_opening';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.product_cost_events e
    WHERE e.product_id = ANY (p_product_ids)
      AND e.created_at > p_sold_at
      AND e.event_type = ANY (ARRAY['purchase'::text, 'true_up'::text, 'adjust'::text, 'goods_in'::text])
  ) THEN
    RETURN 'later_wac_events';
  END IF;

  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.confirm_missed_order_post__session_body(
  payload jsonb,
  p_backdate_status text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_actor_id uuid;
  v_seller_id uuid;
  v_city_id uuid;
  v_role text;
  v_order_id uuid;
  v_items jsonb;
  v_item jsonb;
  v_total numeric := 0;
  v_product_name text;
  v_price numeric;
  v_cost numeric;
  v_qty numeric;
  v_line_sum numeric;
  v_is_debt boolean;
  v_is_gift boolean;
  v_key text;
  v_fp text;
  v_fp_obj jsonb;
  v_existing_fp text;
  v_pid uuid;
  v_need numeric;
  v_payment_type text;
  v_comment text;
  v_debt_phone text;
  v_debt_name text;
  v_debt_due text;
  v_debt_note text;
  v_cust_name text;
  v_cust_phone text;
  v_cust_canon text;
  v_constraint text;
  v_active boolean;
  v_wac boolean;
  v_ids uuid[];
  v_units jsonb := '{}'::jsonb;
  v_preset_id uuid;
  v_sold_at timestamptz;
BEGIN
  v_actor_id := public.missed_order_require_active_admin();
  SELECT role INTO v_role FROM public.profiles WHERE id = v_actor_id;

  v_city_id := (payload->>'city_id')::uuid;
  v_seller_id := (payload->>'seller_id')::uuid;
  v_sold_at := (payload->>'sold_at')::timestamptz;
  IF v_city_id IS NULL OR v_seller_id IS NULL OR v_sold_at IS NULL THEN
    RAISE EXCEPTION 'Admin must provide city_id, seller_id and sold_at';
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
  v_is_debt := COALESCE((payload->>'is_debt' = 'true' OR (payload->'is_debt')::text = 'true'), false);
  v_debt_phone := NULLIF(trim(COALESCE(payload->>'debt_customer_phone', '')), '');
  v_debt_name := NULLIF(trim(COALESCE(payload->>'debt_customer_name', '')), '');
  v_debt_due := NULLIF(trim(COALESCE(payload->>'debt_due_at', '')), '');
  v_debt_note := NULLIF(trim(COALESCE(payload->>'debt_note', '')), '');
  IF v_is_debt AND v_debt_phone IS NULL THEN
    RAISE EXCEPTION 'Phone required for debt orders';
  END IF;
  v_cust_name := NULLIF(trim(COALESCE(payload->>'customer_name', '')), '');
  v_cust_phone := NULLIF(trim(COALESCE(payload->>'customer_phone', '')), '');
  IF v_is_debt THEN
    v_cust_name := v_debt_name;
    v_cust_phone := v_debt_phone;
  END IF;
  v_cust_canon := public.kz_normalize_customer_phone(v_cust_phone);
  v_payment_type := CASE WHEN v_is_debt THEN 'debt' ELSE NULLIF(payload->>'payment_type', '') END;
  v_comment := NULLIF(payload->>'comment', '');
  v_key := NULLIF(trim(COALESCE(payload->>'idempotency_key', '')), '');

  v_fp_obj := jsonb_build_object(
    'actor_id', v_actor_id::text,
    'seller_id', v_seller_id::text,
    'city_id', v_city_id::text,
    'sold_at', v_sold_at,
    'is_preorder', false,
    'is_debt', v_is_debt,
    'payment_type', COALESCE(v_payment_type, ''),
    'comment', COALESCE(v_comment, ''),
    'debt_customer_phone', COALESCE(v_debt_phone, ''),
    'debt_customer_name', COALESCE(v_debt_name, ''),
    'debt_due_at', COALESCE(v_debt_due, ''),
    'debt_note', COALESCE(v_debt_note, ''),
    'items', (
      SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
          'product_id', e->>'product_id',
          'qty', round((e->>'qty')::numeric, 3),
          'price', COALESCE(e->>'price', ''),
          'is_gift', COALESCE(e->>'is_gift' = 'true' OR (e->'is_gift')::text = 'true', false)
        ) ORDER BY e->>'product_id', COALESCE(e->>'is_gift', ''), round((e->>'qty')::numeric, 3), COALESCE(e->>'price', '')
      ), '[]'::jsonb)
      FROM jsonb_array_elements(v_items) e
    )
  );
  IF NOT v_is_debt AND (v_cust_name IS NOT NULL OR v_cust_phone IS NOT NULL) THEN
    v_fp_obj := v_fp_obj || jsonb_build_object(
      'customer_name', COALESCE(v_cust_name, ''),
      'customer_phone', COALESCE(v_cust_phone, '')
    );
  END IF;
  v_fp := md5(v_fp_obj::text);

  IF v_key IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('confirm_missed_order:' || v_actor_id::text), hashtext(v_key));
    SELECT id, idempotency_fingerprint
      INTO v_order_id, v_existing_fp
    FROM public.orders
    WHERE idempotency_key = v_key
      AND idempotency_actor_id = v_actor_id;
    IF v_order_id IS NOT NULL THEN
      IF v_existing_fp IS DISTINCT FROM v_fp THEN
        RAISE EXCEPTION 'Idempotency key reused with a different order payload';
      END IF;
      RETURN v_order_id;
    END IF;
  END IF;

  FOR v_pid IN
    SELECT DISTINCT (e->>'product_id')::uuid FROM jsonb_array_elements(v_items) e ORDER BY 1
  LOOP
    SELECT p.is_active INTO v_active FROM public.products p WHERE p.id = v_pid FOR UPDATE;
    IF NOT FOUND OR COALESCE(v_active, true) = false THEN
      RAISE EXCEPTION 'Product is not available';
    END IF;
  END LOOP;

  SELECT COALESCE(array_agg(d.pid ORDER BY d.pid), ARRAY[]::uuid[])
    INTO v_ids
  FROM (
    SELECT DISTINCT (e->>'product_id')::uuid AS pid FROM jsonb_array_elements(v_items) e
  ) d;

  v_wac := public.wac_system_is_active();
  IF v_wac THEN
    PERFORM public.wac_enter_stock_op('sale', v_ids);
  END IF;

  FOR v_pid IN SELECT DISTINCT (e->>'product_id')::uuid FROM jsonb_array_elements(v_items) e ORDER BY 1
  LOOP
    PERFORM public.inventory_lock_sku(v_city_id, v_pid);
  END LOOP;

  PERFORM public.inventory_missed_sale_guard(v_city_id, v_items, v_sold_at);

  IF v_wac THEN
    v_preset_id := gen_random_uuid();
    PERFORM set_config('wac.operation_id', v_preset_id::text, true);
    PERFORM set_config('wac.actor_id', v_actor_id::text, true);
    PERFORM set_config('wac.order_id', v_preset_id::text, true);
  END IF;

  FOR v_pid, v_need IN
    SELECT (e->>'product_id')::uuid, SUM((e->>'qty')::numeric)
    FROM jsonb_array_elements(v_items) e
    GROUP BY 1
    ORDER BY 1
  LOOP
    IF v_wac THEN
      v_cost := public.wac_ledger_consume(
        v_pid, v_need, 'sale', v_preset_id, v_actor_id, v_preset_id, NULL, NULL, NULL, 'missed_sale'
      );
      v_units := v_units || jsonb_build_object(v_pid::text, to_jsonb(v_cost));
    END IF;
    PERFORM public.inventory_deduct_available(v_city_id, v_pid, v_need);
  END LOOP;

  INSERT INTO public.orders (
    id, seller_id, city_id, status, payment_type, comment, total_sum,
    is_preorder, preorder_status, pickup_date,
    is_debt, debt_status, debt_due_at, debt_customer_name, debt_customer_phone, debt_note,
    customer_name, customer_phone, customer_phone_canon,
    idempotency_key, idempotency_fingerprint, idempotency_actor_id,
    sold_at, backdate_status
  )
  VALUES (
    COALESCE(v_preset_id, gen_random_uuid()),
    v_seller_id,
    v_city_id,
    'confirmed',
    v_payment_type,
    v_comment,
    0,
    false,
    'pending',
    NULL,
    v_is_debt,
    CASE WHEN v_is_debt THEN 'active' ELSE 'none' END,
    CASE WHEN v_is_debt THEN v_debt_due::date ELSE NULL END,
    CASE WHEN v_is_debt THEN v_debt_name ELSE NULL END,
    CASE WHEN v_is_debt THEN v_debt_phone ELSE NULL END,
    CASE WHEN v_is_debt THEN v_debt_note ELSE NULL END,
    v_cust_name,
    v_cust_phone,
    v_cust_canon,
    v_key,
    v_fp,
    CASE WHEN v_key IS NOT NULL THEN v_actor_id ELSE NULL END,
    v_sold_at,
    COALESCE(p_backdate_status, 'missed_posted')
  )
  RETURNING id INTO v_order_id;

  FOR v_item IN SELECT * FROM jsonb_array_elements(v_items)
  LOOP
    SELECT name, price_retail, cost_price INTO v_product_name, v_price, v_cost
    FROM public.products WHERE id = (v_item->>'product_id')::uuid;
    v_qty := (v_item->>'qty')::numeric;
    v_is_gift := (v_item->>'is_gift' = 'true' OR (v_item->'is_gift')::text = 'true');
    IF v_is_gift THEN
      v_price := 0;
      v_line_sum := 0;
    ELSE
      IF (v_item->>'price') IS NOT NULL AND (v_item->>'price') != '' THEN
        v_price := (v_item->>'price')::numeric;
      END IF;
      v_line_sum := v_price * v_qty;
      v_total := v_total + v_line_sum;
    END IF;
    IF v_wac THEN
      v_cost := (v_units->>(v_item->>'product_id'))::numeric;
    END IF;
    INSERT INTO public.order_items (order_id, product_id, product_name_snapshot, price, qty, line_sum, is_gift, cost_price_snapshot)
    VALUES (
      v_order_id,
      (v_item->>'product_id')::uuid,
      v_product_name,
      v_price,
      v_qty,
      v_line_sum,
      COALESCE(v_is_gift, false),
      v_cost
    );
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, order_id, created_by, occurred_at)
    VALUES (v_city_id, (v_item->>'product_id')::uuid, 'sale', -v_qty, v_order_id, v_actor_id, v_sold_at);
  END LOOP;

  UPDATE public.orders SET total_sum = v_total WHERE id = v_order_id;
  PERFORM public.log_order_action(
    'missed_order_posted',
    v_order_id,
    jsonb_build_object(
      'sold_at', v_sold_at,
      'created_at', now(),
      'backdate_status', COALESCE(p_backdate_status, 'missed_posted')
    )
  );
  RETURN v_order_id;
EXCEPTION
  WHEN unique_violation THEN
    GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
    IF v_constraint IS NOT NULL
       AND v_constraint IS DISTINCT FROM 'orders_idempotency_actor_key_uidx' THEN
      RAISE;
    END IF;
    IF v_key IS NULL THEN
      RAISE;
    END IF;
    SELECT id, idempotency_fingerprint
      INTO v_order_id, v_existing_fp
    FROM public.orders
    WHERE idempotency_key = v_key
      AND idempotency_actor_id = v_actor_id;
    IF v_order_id IS NULL THEN
      RAISE;
    END IF;
    IF v_existing_fp IS DISTINCT FROM v_fp THEN
      RAISE EXCEPTION 'Idempotency key reused with a different order payload';
    END IF;
    RETURN v_order_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.confirm_missed_order__session_body(payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_actor_id uuid;
  v_role text;
  v_sold_at timestamptz;
  v_items jsonb;
  v_ids uuid[];
  v_reason text;
  v_key text;
  v_fp text;
  v_req uuid;
  v_order uuid;
  v_status text;
  v_is_preorder boolean;
BEGIN
  v_actor_id := public.missed_order_require_active_admin();
  SELECT role INTO v_role FROM public.profiles WHERE id = v_actor_id;

  v_sold_at := (payload->>'sold_at')::timestamptz;
  IF v_sold_at IS NULL THEN
    RAISE EXCEPTION 'sold_at required';
  END IF;
  IF v_sold_at > now() + interval '2 minutes' THEN
    RAISE EXCEPTION 'sold_at cannot be in the future';
  END IF;
  IF v_sold_at > now() - interval '2 minutes' THEN
    RAISE EXCEPTION 'Use confirm_order for current-time sales';
  END IF;

  v_is_preorder := COALESCE((payload->>'is_preorder' = 'true' OR (payload->'is_preorder')::text = 'true'), false);
  IF v_is_preorder THEN
    RAISE EXCEPTION 'Missed preorders are not allowed';
  END IF;

  v_items := payload->'items';
  IF v_items IS NULL OR jsonb_array_length(v_items) = 0 THEN
    RAISE EXCEPTION 'No items in order';
  END IF;

  SELECT COALESCE(array_agg(d.pid ORDER BY d.pid), ARRAY[]::uuid[])
    INTO v_ids
  FROM (
    SELECT DISTINCT (e->>'product_id')::uuid AS pid FROM jsonb_array_elements(v_items) e
  ) d;

  IF public.wac_system_is_active() THEN
    PERFORM public.wac_enter_stock_op('sale', v_ids);
  END IF;
  PERFORM public.inventory_missed_sale_guard((payload->>'city_id')::uuid, v_items, v_sold_at);
  v_reason := public.missed_order_review_reason(v_ids, v_sold_at);

  v_key := NULLIF(trim(COALESCE(payload->>'idempotency_key', '')), '');
  v_fp := md5(COALESCE(payload::text, '') || ':' || v_sold_at::text);

  IF v_key IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('confirm_missed_order:' || v_actor_id::text), hashtext(v_key));
    SELECT id INTO v_order
    FROM public.orders
    WHERE idempotency_key = v_key AND idempotency_actor_id = v_actor_id;
    IF v_order IS NOT NULL THEN
      RETURN jsonb_build_object('status', 'posted', 'order_id', v_order, 'duplicate', true);
    END IF;
    SELECT id, status INTO v_req, v_status
    FROM public.missed_order_requests
    WHERE created_by = v_actor_id AND idempotency_key = v_key;
    IF v_req IS NOT NULL THEN
      IF v_status = 'posted' THEN
        SELECT order_id INTO v_order FROM public.missed_order_requests WHERE id = v_req;
        RETURN jsonb_build_object('status', 'posted', 'order_id', v_order, 'request_id', v_req, 'duplicate', true);
      END IF;
      IF v_status = 'pending_review' THEN
        RETURN jsonb_build_object('status', 'pending_review', 'request_id', v_req, 'reason', v_reason, 'duplicate', true);
      END IF;
      RAISE EXCEPTION 'Idempotency key reused after rejection';
    END IF;
  END IF;

  IF v_reason IS NOT NULL THEN
    INSERT INTO public.missed_order_requests (
      created_by, status, reason, sold_at, payload, idempotency_key, idempotency_fingerprint
    ) VALUES (
      v_actor_id, 'pending_review', v_reason, v_sold_at, payload, v_key, v_fp
    )
    RETURNING id INTO v_req;
    INSERT INTO public.action_logs (user_id, action, entity_type, entity_id, details)
    VALUES (
      v_actor_id,
      'missed_order_pending_review',
      'missed_order_request',
      v_req::text,
      jsonb_build_object('reason', v_reason, 'sold_at', v_sold_at)
    );
    RETURN jsonb_build_object(
      'status', 'pending_review',
      'request_id', v_req,
      'reason', v_reason
    );
  END IF;

  v_order := public.confirm_missed_order_post__session_body(payload, 'missed_posted');
  RETURN jsonb_build_object('status', 'posted', 'order_id', v_order);
END;
$$;

CREATE OR REPLACE FUNCTION public.confirm_missed_order(payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_out := public.confirm_missed_order__session_body(payload);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_missed_order_post(
  p_request_id uuid,
  p_ack_current_wac boolean DEFAULT false,
  p_ack_closed_period boolean DEFAULT false,
  p_note text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_role text;
  v_req public.missed_order_requests%ROWTYPE;
  v_ids uuid[];
  v_reason text;
  v_status text := 'missed_posted';
  v_order uuid;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_uid := public.missed_order_require_active_admin();
  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  SELECT * INTO v_req FROM public.missed_order_requests WHERE id = p_request_id FOR UPDATE;
  IF v_req.id IS NULL THEN
    RAISE EXCEPTION 'Missed order request not found';
  END IF;
  IF v_req.status = 'posted' THEN
    RETURN jsonb_build_object('status', 'posted', 'order_id', v_req.order_id, 'request_id', v_req.id, 'duplicate', true);
  END IF;
  IF v_req.status IS DISTINCT FROM 'pending_review' THEN
    RAISE EXCEPTION 'Request is not pending';
  END IF;

  SELECT COALESCE(array_agg(d.pid ORDER BY d.pid), ARRAY[]::uuid[])
    INTO v_ids
  FROM (
    SELECT DISTINCT (e->>'product_id')::uuid AS pid
    FROM jsonb_array_elements(v_req.payload->'items') e
  ) d;
  PERFORM public.inventory_missed_sale_guard((v_req.payload->>'city_id')::uuid, v_req.payload->'items', v_req.sold_at);
  v_reason := public.missed_order_review_reason(v_ids, v_req.sold_at);
  IF v_reason = 'later_wac_events' AND NOT COALESCE(p_ack_current_wac, false) THEN
    RAISE EXCEPTION 'later_wac_events requires p_ack_current_wac';
  END IF;
  IF v_reason IN ('closed_period', 'sold_before_wac_opening') AND NOT COALESCE(p_ack_closed_period, false) THEN
    RAISE EXCEPTION '% requires p_ack_closed_period', v_reason;
  END IF;
  IF v_reason = 'later_wac_events' AND COALESCE(p_ack_current_wac, false) THEN
    v_status := 'missed_posted_current_wac';
  END IF;

  v_order := public.confirm_missed_order_post__session_body(v_req.payload, v_status);
  UPDATE public.missed_order_requests
  SET status = 'posted',
      order_id = v_order,
      reviewed_by = v_uid,
      reviewed_at = now(),
      review_note = NULLIF(p_note, '')
  WHERE id = v_req.id;
  PERFORM public.wac_leave_stock_op();
  RETURN jsonb_build_object(
    'status', 'posted',
    'order_id', v_order,
    'request_id', v_req.id,
    'backdate_status', v_status,
    'reason', v_reason
  );
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_missed_order_reject(
  p_request_id uuid,
  p_note text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_role text;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_uid := public.missed_order_require_active_admin();
  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  UPDATE public.missed_order_requests
  SET status = 'rejected',
      reviewed_by = v_uid,
      reviewed_at = now(),
      review_note = NULLIF(p_note, '')
  WHERE id = p_request_id
    AND status = 'pending_review';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pending request not found';
  END IF;
  RETURN jsonb_build_object('status', 'rejected', 'request_id', p_request_id);
END;
$$;

REVOKE ALL ON FUNCTION public.missed_order_require_active_admin() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.inventory_missed_sale_guard(uuid, jsonb, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.missed_order_review_reason(uuid[], timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.confirm_missed_order_post__session_body(jsonb, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.confirm_missed_order__session_body(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.confirm_missed_order(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_missed_order(jsonb) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_missed_order_post(uuid, boolean, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_missed_order_post(uuid, boolean, boolean, text) TO authenticated;
REVOKE ALL ON FUNCTION public.admin_missed_order_reject(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_missed_order_reject(uuid, text) TO authenticated;

COMMIT;
