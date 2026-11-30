-- 5.21E-B8: landed-cost true-up after receive + structured pnl_class.
-- Does not activate WAC. Does not run opening. Does not GRANT table SELECT.

BEGIN;

ALTER TABLE public.product_cost_events
  ADD COLUMN IF NOT EXISTS pnl_class text,
  ADD COLUMN IF NOT EXISTS sold_value_delta numeric(14,2) NOT NULL DEFAULT 0;

ALTER TABLE public.product_cost_events
  DROP CONSTRAINT IF EXISTS product_cost_events_pnl_class_chk;
ALTER TABLE public.product_cost_events
  ADD CONSTRAINT product_cost_events_pnl_class_chk CHECK (
    pnl_class IS NULL OR pnl_class = ANY (ARRAY[
      'inventory'::text,
      'pnl_loss'::text,
      'pnl_skip'::text,
      'catch_up_cogs'::text
    ])
  );

CREATE TABLE IF NOT EXISTS public.purchase_lot_true_ups (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lot_id uuid NOT NULL REFERENCES public.purchase_lots(id) ON DELETE RESTRICT,
  operation_id uuid NOT NULL,
  actor_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text NOT NULL,
  charges_before jsonb NOT NULL DEFAULT '[]'::jsonb,
  charges_after jsonb NOT NULL DEFAULT '[]'::jsonb,
  charges_total_before numeric(12,2) NOT NULL,
  charges_total_after numeric(12,2) NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT purchase_lot_true_ups_operation_id_key UNIQUE (operation_id),
  CONSTRAINT purchase_lot_true_ups_reason_chk CHECK (btrim(reason) <> '')
);

CREATE TABLE IF NOT EXISTS public.purchase_lot_true_up_items (
  true_up_id uuid NOT NULL REFERENCES public.purchase_lot_true_ups(id) ON DELETE RESTRICT,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  landed_before numeric(12,2) NOT NULL,
  landed_after numeric(12,2) NOT NULL,
  value_delta numeric(12,2) NOT NULL,
  remaining_qty numeric(12,3) NOT NULL,
  departed_qty numeric(12,3) NOT NULL,
  inventory_delta numeric(12,2) NOT NULL,
  sold_delta numeric(12,2) NOT NULL,
  PRIMARY KEY (true_up_id, product_id)
);

CREATE INDEX IF NOT EXISTS purchase_lot_true_ups_lot_idx
  ON public.purchase_lot_true_ups (lot_id, created_at DESC);

ALTER TABLE public.purchase_lot_true_ups ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_lot_true_up_items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.purchase_lot_true_ups FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.purchase_lot_true_up_items FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wac_true_up_split(
  p_lot_qty numeric,
  p_phys numeric,
  p_net_out numeric,
  p_delta numeric
)
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_lot numeric(12,3);
  v_phys numeric(12,3);
  v_out numeric(12,3);
  v_remain numeric(12,3);
  v_departed numeric(12,3);
  v_inv numeric(12,2);
  v_sold numeric(12,2);
BEGIN
  v_lot := round(COALESCE(p_lot_qty, 0), 3);
  v_phys := round(GREATEST(COALESCE(p_phys, 0), 0), 3);
  v_out := round(GREATEST(COALESCE(p_net_out, 0), 0), 3);
  IF v_lot <= 0 THEN
    RETURN jsonb_build_object(
      'remaining_qty', 0, 'departed_qty', 0,
      'inventory_delta', 0, 'sold_delta', round(COALESCE(p_delta, 0), 2)
    );
  END IF;
  v_remain := round(GREATEST(v_lot - LEAST(v_lot, v_out), 0), 3);
  IF v_remain > v_phys THEN
    v_remain := v_phys;
  END IF;
  v_departed := round(v_lot - v_remain, 3);
  v_inv := round(COALESCE(p_delta, 0) * v_remain / v_lot, 2);
  v_sold := round(COALESCE(p_delta, 0) - v_inv, 2);
  RETURN jsonb_build_object(
    'remaining_qty', v_remain,
    'departed_qty', v_departed,
    'inventory_delta', v_inv,
    'sold_delta', v_sold
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_resolve_pnl_class(p_explicit text, p_note text, p_value_delta numeric)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_ex text;
BEGIN
  v_ex := lower(btrim(COALESCE(p_explicit, '')));
  IF v_ex IN ('inventory', 'pnl_loss', 'pnl_skip', 'catch_up_cogs') THEN
    RETURN v_ex;
  END IF;
  IF COALESCE(p_note, '') ~* '^[[:space:]]*pnl:skip([[:space:]]|$)' THEN
    RETURN 'pnl_skip';
  END IF;
  IF COALESCE(p_value_delta, 0) < 0 THEN
    RETURN 'pnl_loss';
  END IF;
  RETURN 'inventory';
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_purchase_lot_true_up(
  p_lot_id uuid,
  p_operation_id uuid,
  p_charges jsonb,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_admin uuid;
  v_status text;
  v_lot public.purchase_lots%ROWTYPE;
  v_existing uuid;
  v_before jsonb := '[]'::jsonb;
  v_after jsonb := '[]'::jsonb;
  v_total_before numeric(12,2);
  v_total_after numeric(12,2);
  v_charge jsonb;
  v_kind text;
  v_cur text;
  v_orig numeric;
  v_rate numeric;
  v_item record;
  v_delta numeric(12,2);
  v_phys numeric;
  v_net numeric;
  v_split jsonb;
  v_inv numeric(12,2);
  v_sold numeric(12,2);
  v_new_val numeric;
  v_true_up uuid;
  v_ids uuid[];
  v_lines jsonb := '[]'::jsonb;
BEGIN
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  v_admin := public.wac_require_active_admin();
  IF p_lot_id IS NULL OR p_operation_id IS NULL THEN
    RAISE EXCEPTION 'lot_id and operation_id required';
  END IF;
  IF btrim(COALESCE(p_reason, '')) = '' THEN
    RAISE EXCEPTION 'true-up reason required';
  END IF;
  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  IF v_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'WAC true-up blocked until activation';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('wac:lot:' || p_lot_id::text));
  PERFORM pg_advisory_xact_lock(hashtext('wac:trueup:' || p_operation_id::text));

  SELECT id INTO v_existing FROM public.purchase_lot_true_ups WHERE operation_id = p_operation_id;
  IF v_existing IS NOT NULL THEN
    RETURN jsonb_build_object('skipped_idempotent', true, 'id', v_existing, 'operation_id', p_operation_id);
  END IF;

  SELECT * INTO v_lot FROM public.purchase_lots WHERE id = p_lot_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'lot not found'; END IF;
  IF v_lot.status IS DISTINCT FROM 'received' THEN
    RAISE EXCEPTION 'only received lots can be true-up';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'kind', c.kind, 'amount', c.amount, 'original_amount', c.original_amount,
    'currency_code', c.currency_code, 'fx_rate', c.fx_rate, 'comment', c.comment
    ) ORDER BY c.created_at, c.id), '[]'::jsonb)
    INTO v_before
  FROM public.purchase_lot_charges c
  WHERE c.lot_id = p_lot_id;
  SELECT COALESCE(SUM(amount), 0) INTO v_total_before FROM public.purchase_lot_charges WHERE lot_id = p_lot_id;

  SELECT COALESCE(array_agg(product_id ORDER BY product_id), ARRAY[]::uuid[])
    INTO v_ids
  FROM public.purchase_lot_items WHERE lot_id = p_lot_id;
  PERFORM public.wac_lock_products(v_ids);

  DELETE FROM public.purchase_lot_charges WHERE lot_id = p_lot_id;
  FOR v_charge IN SELECT value FROM jsonb_array_elements(COALESCE(p_charges, '[]'::jsonb))
  LOOP
    v_kind := v_charge->>'kind';
    v_cur := COALESCE(NULLIF(upper(v_charge->>'currency_code'), ''), 'KZT');
    v_orig := COALESCE((v_charge->>'original_amount')::numeric, (v_charge->>'amount')::numeric);
    v_rate := NULLIF(v_charge->>'fx_rate', '')::numeric;
    IF v_orig IS NULL OR v_orig <= 0 THEN
      CONTINUE;
    END IF;
    INSERT INTO public.purchase_lot_charges (
      lot_id, kind, amount, original_amount, currency_code, fx_rate, comment
    ) VALUES (
      p_lot_id, v_kind, public.wac_kzt_amount(v_orig, v_cur, v_rate), v_orig, v_cur, v_rate,
      NULLIF(v_charge->>'comment', '')
    );
  END LOOP;
  PERFORM public.wac_lot_reallocate(p_lot_id);

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'kind', c.kind, 'amount', c.amount, 'original_amount', c.original_amount,
    'currency_code', c.currency_code, 'fx_rate', c.fx_rate
    ) ORDER BY c.created_at, c.id), '[]'::jsonb)
    INTO v_after
  FROM public.purchase_lot_charges c
  WHERE c.lot_id = p_lot_id;
  SELECT COALESCE(SUM(amount), 0) INTO v_total_after FROM public.purchase_lot_charges WHERE lot_id = p_lot_id;

  INSERT INTO public.purchase_lot_true_ups (
    lot_id, operation_id, actor_id, reason,
    charges_before, charges_after, charges_total_before, charges_total_after
  ) VALUES (
    p_lot_id, p_operation_id, v_admin, btrim(p_reason),
    v_before, v_after, v_total_before, v_total_after
  )
  RETURNING id INTO v_true_up;

  FOR v_item IN
    SELECT
      i.product_id,
      i.qty,
      i.landed_total AS landed_after,
      COALESCE((
        SELECT e.value_delta
        FROM public.product_cost_events e
        WHERE e.lot_id = p_lot_id AND e.product_id = i.product_id AND e.event_type = 'purchase'
      ), 0)
      + COALESCE((
        SELECT SUM(ti.inventory_delta + ti.sold_delta)
        FROM public.purchase_lot_true_up_items ti
        JOIN public.purchase_lot_true_ups tu ON tu.id = ti.true_up_id
        WHERE tu.lot_id = p_lot_id AND tu.id IS DISTINCT FROM v_true_up AND ti.product_id = i.product_id
      ), 0) AS landed_before
    FROM public.purchase_lot_items i
    WHERE i.lot_id = p_lot_id
    ORDER BY i.product_id
  LOOP
    v_delta := round(v_item.landed_after - v_item.landed_before, 2);
    v_phys := public.wac_physical_qty(v_item.product_id);
    SELECT COALESCE(SUM(
      CASE
        WHEN e.event_type IN ('sale', 'goods_out', 'shortage') THEN e.qty
        WHEN e.event_type IN ('cancel_restore', 'goods_in') THEN -e.qty
        ELSE 0
      END
    ), 0)
      INTO v_net
    FROM public.product_cost_events e
    WHERE e.product_id = v_item.product_id
      AND e.created_at > COALESCE(v_lot.received_at, v_lot.created_at);
    v_split := public.wac_true_up_split(v_item.qty, v_phys, v_net, v_delta);
    v_inv := (v_split->>'inventory_delta')::numeric;
    v_sold := (v_split->>'sold_delta')::numeric;

    INSERT INTO public.purchase_lot_true_up_items (
      true_up_id, product_id, landed_before, landed_after, value_delta,
      remaining_qty, departed_qty, inventory_delta, sold_delta
    ) VALUES (
      v_true_up, v_item.product_id, v_item.landed_before, v_item.landed_after, v_delta,
      (v_split->>'remaining_qty')::numeric, (v_split->>'departed_qty')::numeric, v_inv, v_sold
    );

    IF v_inv IS DISTINCT FROM 0 OR v_sold IS DISTINCT FROM 0 THEN
      INSERT INTO public.product_cost_ledger (product_id, inventory_value, updated_at)
      VALUES (v_item.product_id, 0, now())
      ON CONFLICT (product_id) DO NOTHING;
      SELECT inventory_value + v_inv INTO v_new_val
      FROM public.product_cost_ledger WHERE product_id = v_item.product_id FOR UPDATE;
      IF v_new_val IS NULL OR v_new_val < 0 THEN
        RAISE EXCEPTION 'true-up would make inventory_value negative';
      END IF;
      UPDATE public.product_cost_ledger
      SET inventory_value = v_new_val, updated_at = now()
      WHERE product_id = v_item.product_id;
      INSERT INTO public.product_cost_events (
        product_id, event_type, qty, unit_cost, value_delta, sold_value_delta,
        operation_id, lot_id, actor_id, note, pnl_class
      ) VALUES (
        v_item.product_id, 'true_up',
        (v_split->>'remaining_qty')::numeric,
        CASE WHEN v_item.qty > 0 THEN round(v_item.landed_after / v_item.qty, 6) ELSE NULL END,
        v_inv, v_sold, p_operation_id, p_lot_id, v_admin, p_reason,
        CASE WHEN v_sold IS DISTINCT FROM 0 THEN 'catch_up_cogs' ELSE 'inventory' END
      );
    END IF;

    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_item.product_id,
      'landed_before', v_item.landed_before,
      'landed_after', v_item.landed_after,
      'value_delta', v_delta,
      'inventory_delta', v_inv,
      'sold_delta', v_sold,
      'remaining_qty', (v_split->>'remaining_qty')::numeric,
      'departed_qty', (v_split->>'departed_qty')::numeric
    ));
  END LOOP;

  UPDATE public.purchase_lots SET updated_at = now() WHERE id = p_lot_id;

  RETURN jsonb_build_object(
    'id', v_true_up,
    'lot_id', p_lot_id,
    'operation_id', p_operation_id,
    'charges_total_before', v_total_before,
    'charges_total_after', v_total_after,
    'items', v_lines
  );
END;
$$;

DROP FUNCTION IF EXISTS public.admin_wac_inventory_adjust(uuid, uuid, uuid, numeric, text, numeric, boolean);

CREATE OR REPLACE FUNCTION public.admin_wac_inventory_adjust(
  p_operation_id uuid,
  p_city_id uuid,
  p_product_id uuid,
  p_new_qty numeric,
  p_reason text,
  p_value_delta numeric,
  p_confirm_zero_value boolean DEFAULT false,
  p_pnl_class text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_admin uuid;
  v_status text;
  v_old numeric;
  v_new numeric;
  v_delta numeric;
  v_out jsonb;
  v_new_val numeric;
  v_class text;
BEGIN
  v_admin := public.wac_require_active_admin();
  IF p_operation_id IS NULL OR p_city_id IS NULL OR p_product_id IS NULL THEN
    RAISE EXCEPTION 'Invalid adjust payload';
  END IF;
  IF btrim(COALESCE(p_reason, '')) = '' THEN
    RAISE EXCEPTION 'adjust reason required';
  END IF;
  IF p_value_delta IS NULL THEN
    RAISE EXCEPTION 'adjust value_delta required';
  END IF;
  v_new := round(COALESCE(p_new_qty, -1), 3);
  IF v_new < 0 THEN
    RAISE EXCEPTION 'Invalid qty';
  END IF;
  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  IF v_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'WAC adjust blocked until activation';
  END IF;
  v_class := public.wac_resolve_pnl_class(p_pnl_class, p_reason, p_value_delta);

  PERFORM pg_advisory_xact_lock(hashtext('wac:adjust:' || p_operation_id::text));
  IF EXISTS (
    SELECT 1 FROM public.product_cost_events e
    WHERE e.operation_id = p_operation_id
      AND e.event_type = 'adjust'
      AND e.product_id = p_product_id
  ) THEN
    RETURN jsonb_build_object('skipped_idempotent', true, 'operation_id', p_operation_id);
  END IF;

  SELECT qty_on_hand INTO v_old
  FROM public.inventory
  WHERE city_id = p_city_id AND product_id = p_product_id
  FOR UPDATE;
  IF v_old IS NULL THEN
    RAISE EXCEPTION 'Inventory row not found';
  END IF;
  v_delta := v_new - v_old;
  IF v_delta > 0 AND p_value_delta = 0 AND p_confirm_zero_value IS NOT TRUE THEN
    RAISE EXCEPTION 'WAC adjust +qty with value_delta=0 requires p_confirm_zero_value';
  END IF;
  IF v_delta < 0 AND p_value_delta = 0 AND p_confirm_zero_value IS NOT TRUE THEN
    RAISE EXCEPTION 'WAC adjust -qty with value_delta=0 requires p_confirm_zero_value';
  END IF;
  IF v_delta < 0 AND p_value_delta > 0 THEN
    RAISE EXCEPTION 'WAC adjust qty decrease cannot increase inventory_value';
  END IF;

  PERFORM public.wac_enter_stock_op('adjust', ARRAY[p_product_id]);

  UPDATE public.inventory
  SET qty_on_hand = v_new, updated_at = now()
  WHERE city_id = p_city_id AND product_id = p_product_id;

  INSERT INTO public.product_cost_ledger (product_id, inventory_value, updated_at)
  VALUES (p_product_id, 0, now())
  ON CONFLICT (product_id) DO NOTHING;
  SELECT inventory_value + p_value_delta INTO v_new_val
  FROM public.product_cost_ledger WHERE product_id = p_product_id;
  IF v_new_val IS NULL OR v_new_val < 0 THEN
    PERFORM public.wac_leave_stock_op();
    RAISE EXCEPTION 'adjust would make inventory_value negative';
  END IF;
  UPDATE public.product_cost_ledger
  SET inventory_value = v_new_val, updated_at = now()
  WHERE product_id = p_product_id;
  INSERT INTO public.product_cost_events (
    product_id, event_type, qty, value_delta, operation_id, actor_id, note, pnl_class
  ) VALUES (
    p_product_id, 'adjust', v_delta, p_value_delta, p_operation_id, v_admin, p_reason, v_class
  );
  v_out := jsonb_build_object(
    'qty_on_hand', v_new,
    'qty_delta', v_delta,
    'value_delta', p_value_delta,
    'reason', p_reason,
    'pnl_class', v_class,
    'zero_value_confirmed', COALESCE(p_confirm_zero_value, false)
  );
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_wac_finance_period(p_from date, p_to date)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_status text;
  v_out jsonb;
BEGIN
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  PERFORM public.wac_require_active_admin();
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Invalid finance period';
  END IF;
  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  v_status := COALESCE(v_status, 'preparing');

  SELECT jsonb_build_object(
    'status', v_status,
    'shortage_loss', COALESCE(SUM(CASE WHEN e.event_type = 'shortage' THEN GREATEST(-e.value_delta, 0) ELSE 0 END), 0),
    'shortage_qty', COALESCE(SUM(CASE WHEN e.event_type = 'shortage' THEN ABS(e.qty) ELSE 0 END), 0),
    'purchase_value', COALESCE(SUM(CASE WHEN e.event_type = 'purchase' THEN e.value_delta ELSE 0 END), 0),
    'sale_event_value', COALESCE(SUM(CASE WHEN e.event_type = 'sale' THEN e.value_delta ELSE 0 END), 0),
    'cancel_restore_value', COALESCE(SUM(CASE WHEN e.event_type = 'cancel_restore' THEN e.value_delta ELSE 0 END), 0),
    'goods_out_value', COALESCE(SUM(CASE WHEN e.event_type = 'goods_out' THEN e.value_delta ELSE 0 END), 0),
    'goods_in_value', COALESCE(SUM(CASE WHEN e.event_type = 'goods_in' THEN e.value_delta ELSE 0 END), 0),
    'adjust_increase', COALESCE(SUM(
      CASE WHEN e.event_type = 'adjust' AND e.value_delta > 0 THEN e.value_delta ELSE 0 END
    ), 0),
    'adjust_decrease', COALESCE(SUM(
      CASE WHEN e.event_type = 'adjust' AND e.value_delta < 0 THEN -e.value_delta ELSE 0 END
    ), 0),
    'adjust_pnl_loss', COALESCE(SUM(
      CASE
        WHEN e.event_type = 'adjust'
         AND e.value_delta < 0
         AND public.wac_resolve_pnl_class(e.pnl_class, e.note, e.value_delta) = 'pnl_loss'
        THEN -e.value_delta
        ELSE 0
      END
    ), 0),
    'true_up_inventory', COALESCE(SUM(CASE WHEN e.event_type = 'true_up' THEN e.value_delta ELSE 0 END), 0),
    'true_up_sold_cogs', COALESCE(SUM(CASE WHEN e.event_type = 'true_up' THEN COALESCE(e.sold_value_delta, 0) ELSE 0 END), 0),
    'opening_value', COALESCE(SUM(CASE WHEN e.event_type = 'opening' THEN e.value_delta ELSE 0 END), 0)
  )
    INTO v_out
  FROM public.product_cost_events e
  WHERE (e.created_at AT TIME ZONE 'Asia/Almaty')::date BETWEEN p_from AND p_to;

  RETURN v_out;
END;
$$;

REVOKE ALL ON FUNCTION public.wac_true_up_split(numeric, numeric, numeric, numeric) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_resolve_pnl_class(text, text, numeric) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_purchase_lot_true_up(uuid, uuid, jsonb, text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_purchase_lot_true_up(uuid, uuid, jsonb, text) TO authenticated;
REVOKE ALL ON FUNCTION public.admin_wac_inventory_adjust(uuid, uuid, uuid, numeric, text, numeric, boolean, text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_inventory_adjust(uuid, uuid, uuid, numeric, text, numeric, boolean, text) TO authenticated;
REVOKE ALL ON FUNCTION public.admin_wac_finance_period(date, date) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_finance_period(date, date) TO authenticated;

DO $wrap$
BEGIN
  IF pg_get_functiondef(to_regprocedure('public.admin_purchase_lot_true_up(uuid, uuid, jsonb, text)'))
     LIKE '%UPDATE public.order_items%' THEN
    RAISE EXCEPTION 'B8 abort: must not rewrite snapshots';
  END IF;
  IF has_table_privilege('authenticated', 'public.product_cost_events', 'SELECT') THEN
    RAISE EXCEPTION 'B8 abort: must not grant events SELECT';
  END IF;
  IF has_table_privilege('authenticated', 'public.purchase_lot_true_ups', 'SELECT') THEN
    RAISE EXCEPTION 'B8 abort: must not grant true_ups SELECT';
  END IF;
END
$wrap$;

COMMIT;
