-- 5.21E-B6.1: WAC ledger consume/restore + stock flows.
-- Does not REPLACE confirm_order / fulfill / cancel / transfer / restock / goods session bodies.
-- inventory helpers gain preparing-safe hooks (no-op unless status = active).
-- Do not activate WAC. Do not apply Production until session bodies call wac_enter_stock_op.
-- Do not apply until explicitly allowed.

BEGIN;

CREATE OR REPLACE FUNCTION public.wac_system_is_active()
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.wac_system_state s WHERE s.id = true AND s.status = 'active'
  );
$$;

CREATE OR REPLACE FUNCTION public.wac_enter_stock_op(p_op text, p_ids uuid[])
RETURNS void
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF COALESCE(p_op, '') = '' THEN
    RAISE EXCEPTION 'WAC stock mutation requires classified op';
  END IF;
  PERFORM set_config('wac.op', p_op, true);
  PERFORM public.wac_lock_for_stock(p_ids);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_current_unit(p_product_id uuid)
RETURNS numeric
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_qty numeric;
  v_val numeric;
BEGIN
  v_qty := public.wac_physical_qty(p_product_id);
  SELECT l.inventory_value INTO v_val
  FROM public.product_cost_ledger l
  WHERE l.product_id = p_product_id;
  IF v_qty IS NULL OR v_qty <= 0 OR v_val IS NULL THEN
    RETURN NULL;
  END IF;
  RETURN round(v_val / v_qty, 6);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_ledger_consume(
  p_product_id uuid,
  p_qty numeric,
  p_event_type text,
  p_operation_id uuid,
  p_actor uuid,
  p_order_id uuid DEFAULT NULL,
  p_lot_id uuid DEFAULT NULL,
  p_issue_id uuid DEFAULT NULL,
  p_transfer_id uuid DEFAULT NULL,
  p_note text DEFAULT NULL
)
RETURNS numeric
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_qty numeric;
  v_phys numeric;
  v_val numeric;
  v_delta numeric;
  v_unit numeric;
BEGIN
  v_qty := round(COALESCE(p_qty, 0), 3);
  IF v_qty <= 0 THEN
    RETURN 0;
  END IF;
  IF p_operation_id IS NULL THEN
    RAISE EXCEPTION 'operation_id required';
  END IF;
  PERFORM public.wac_lock_product(p_product_id);
  IF EXISTS (
    SELECT 1 FROM public.product_cost_events e
    WHERE e.operation_id = p_operation_id
      AND e.event_type = p_event_type
      AND e.product_id = p_product_id
  ) THEN
    RETURN 0;
  END IF;
  INSERT INTO public.product_cost_ledger (product_id, inventory_value)
  VALUES (p_product_id, 0)
  ON CONFLICT (product_id) DO NOTHING;
  SELECT inventory_value INTO v_val
  FROM public.product_cost_ledger
  WHERE product_id = p_product_id
  FOR UPDATE;
  v_phys := public.wac_physical_qty(p_product_id);
  IF v_phys <= 0 THEN
    v_delta := 0;
    v_unit := NULL;
  ELSIF v_qty >= v_phys THEN
    v_delta := v_val;
    v_unit := CASE WHEN v_phys > 0 THEN round(v_val / v_phys, 6) ELSE NULL END;
  ELSE
    v_unit := round(v_val / v_phys, 6);
    v_delta := round(v_unit * v_qty, 2);
  END IF;
  UPDATE public.product_cost_ledger
  SET inventory_value = inventory_value - v_delta, updated_at = now()
  WHERE product_id = p_product_id;
  IF (SELECT inventory_value FROM public.product_cost_ledger WHERE product_id = p_product_id) < 0 THEN
    RAISE EXCEPTION 'WAC inventory_value would be negative';
  END IF;
  INSERT INTO public.product_cost_events (
    product_id, event_type, qty, unit_cost, value_delta,
    operation_id, lot_id, order_id, transfer_id, issue_id, actor_id, note
  ) VALUES (
    p_product_id, p_event_type, v_qty, v_unit, -v_delta,
    p_operation_id, p_lot_id, p_order_id, p_transfer_id, p_issue_id, p_actor, p_note
  );
  RETURN v_unit;
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_ledger_restore(
  p_product_id uuid,
  p_qty numeric,
  p_unit numeric,
  p_event_type text,
  p_operation_id uuid,
  p_actor uuid,
  p_order_id uuid DEFAULT NULL,
  p_issue_id uuid DEFAULT NULL,
  p_note text DEFAULT NULL
)
RETURNS numeric
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_qty numeric;
  v_delta numeric;
BEGIN
  v_qty := round(COALESCE(p_qty, 0), 3);
  IF v_qty <= 0 THEN
    RETURN 0;
  END IF;
  IF p_unit IS NULL OR p_unit < 0 THEN
    RAISE EXCEPTION 'restore requires snapshot unit';
  END IF;
  PERFORM public.wac_lock_product(p_product_id);
  IF EXISTS (
    SELECT 1 FROM public.product_cost_events e
    WHERE e.operation_id = p_operation_id
      AND e.event_type = p_event_type
      AND e.product_id = p_product_id
  ) THEN
    RETURN 0;
  END IF;
  v_delta := round(p_unit * v_qty, 2);
  INSERT INTO public.product_cost_ledger (product_id, inventory_value)
  VALUES (p_product_id, 0)
  ON CONFLICT (product_id) DO NOTHING;
  UPDATE public.product_cost_ledger
  SET inventory_value = inventory_value + v_delta, updated_at = now()
  WHERE product_id = p_product_id;
  INSERT INTO public.product_cost_events (
    product_id, event_type, qty, unit_cost, value_delta,
    operation_id, order_id, issue_id, actor_id, note
  ) VALUES (
    p_product_id, p_event_type, v_qty, p_unit, v_delta,
    p_operation_id, p_order_id, p_issue_id, p_actor, p_note
  );
  RETURN p_unit;
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_maybe_after_qty(p_product_id uuid, p_qty numeric)
RETURNS numeric
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_op text;
  v_oid uuid;
  v_actor uuid;
  v_snap numeric;
BEGIN
  IF NOT public.wac_system_is_active() THEN
    RETURN NULL;
  END IF;
  v_op := public.wac_classified_op();
  v_oid := NULLIF(current_setting('wac.operation_id', true), '')::uuid;
  v_actor := NULLIF(current_setting('wac.actor_id', true), '')::uuid;
  v_snap := NULLIF(current_setting('wac.snapshot_unit', true), '')::numeric;
  IF v_op IS NULL THEN
    RETURN NULL;
  END IF;
  IF v_op IN ('sale', 'goods_out', 'shortage') THEN
    RETURN public.wac_ledger_consume(
      p_product_id, p_qty, v_op, v_oid, v_actor,
      NULLIF(current_setting('wac.order_id', true), '')::uuid,
      NULL, NULLIF(current_setting('wac.issue_id', true), '')::uuid,
      NULLIF(current_setting('wac.transfer_id', true), '')::uuid,
      v_op
    );
  END IF;
  IF v_op IN ('sale_cancel', 'goods_in') THEN
    RETURN public.wac_ledger_restore(
      p_product_id, p_qty, v_snap, v_op, v_oid, v_actor,
      NULLIF(current_setting('wac.order_id', true), '')::uuid,
      NULLIF(current_setting('wac.issue_id', true), '')::uuid,
      v_op
    );
  END IF;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.inventory_available_of(p_on_hand numeric, p_reserved numeric)
RETURNS numeric
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT GREATEST(COALESCE(p_on_hand, 0), 0) - GREATEST(COALESCE(p_reserved, 0), 0);
$$;

CREATE OR REPLACE FUNCTION public.inventory_lock_sku(p_city_id uuid, p_product_id uuid)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  IF p_city_id IS NULL OR p_product_id IS NULL THEN
    RAISE EXCEPTION 'Invalid inventory sku';
  END IF;
  IF public.wac_system_is_active() THEN
    PERFORM public.wac_lock_product(p_product_id);
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('inv:' || p_city_id::text), hashtext(p_product_id::text));
  INSERT INTO public.inventory (city_id, product_id, qty_on_hand, qty_reserved, updated_at)
  VALUES (p_city_id, p_product_id, 0, 0, now())
  ON CONFLICT (city_id, product_id) DO NOTHING;
  PERFORM 1 FROM public.inventory
  WHERE city_id = p_city_id AND product_id = p_product_id
  FOR UPDATE;
END;
$$;

CREATE OR REPLACE FUNCTION public.inventory_deduct_available(
  p_city_id uuid,
  p_product_id uuid,
  p_need numeric
)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_upd integer;
  v_need numeric;
BEGIN
  v_need := round(COALESCE(p_need, 0), 3);
  IF v_need <= 0 THEN
    RAISE EXCEPTION 'Invalid qty';
  END IF;
  PERFORM public.inventory_lock_sku(p_city_id, p_product_id);
  UPDATE public.inventory
  SET qty_on_hand = qty_on_hand - v_need,
      updated_at = now()
  WHERE city_id = p_city_id
    AND product_id = p_product_id
    AND public.inventory_available_of(qty_on_hand, qty_reserved) >= v_need;
  GET DIAGNOSTICS v_upd = ROW_COUNT;
  IF v_upd = 0 THEN
    RAISE EXCEPTION 'Insufficient stock';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.inventory_add_physical(
  p_city_id uuid,
  p_product_id uuid,
  p_qty numeric
)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_qty numeric;
BEGIN
  v_qty := round(COALESCE(p_qty, 0), 3);
  IF v_qty <= 0 THEN
    RAISE EXCEPTION 'Invalid qty';
  END IF;
  PERFORM public.inventory_lock_sku(p_city_id, p_product_id);
  UPDATE public.inventory
  SET qty_on_hand = qty_on_hand + v_qty,
      updated_at = now()
  WHERE city_id = p_city_id AND product_id = p_product_id;
  IF NOT FOUND THEN
    INSERT INTO public.inventory (city_id, product_id, qty_on_hand, qty_reserved)
    VALUES (p_city_id, p_product_id, v_qty, 0);
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.inventory_fulfill_sku(
  p_city_id uuid,
  p_product_id uuid,
  p_need numeric,
  p_reserved numeric
)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_need numeric;
  v_reserved numeric;
  v_upd integer;
BEGIN
  v_need := round(COALESCE(p_need, 0), 3);
  v_reserved := round(GREATEST(COALESCE(p_reserved, 0), 0), 3);
  IF v_need <= 0 THEN
    RAISE EXCEPTION 'Invalid qty';
  END IF;
  IF v_reserved > v_need THEN
    RAISE EXCEPTION 'Reserved qty exceeds fulfill qty';
  END IF;
  PERFORM public.inventory_lock_sku(p_city_id, p_product_id);
  UPDATE public.inventory
  SET qty_on_hand = qty_on_hand - v_need,
      qty_reserved = qty_reserved - v_reserved,
      updated_at = now()
  WHERE city_id = p_city_id
    AND product_id = p_product_id
    AND qty_on_hand >= v_need
    AND qty_reserved >= v_reserved
    AND (qty_reserved - v_reserved) <= GREATEST(qty_on_hand - v_need, 0);
  GET DIAGNOSTICS v_upd = ROW_COUNT;
  IF v_upd = 0 THEN
    RAISE EXCEPTION 'Insufficient stock';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_flow_sale(
  p_city_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_operation_id uuid,
  p_actor uuid,
  p_force boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_unit numeric;
  v_live boolean;
BEGIN
  v_live := p_force OR public.wac_system_is_active();
  PERFORM public.wac_enter_stock_op('sale', ARRAY[p_product_id]);
  PERFORM set_config('wac.operation_id', p_operation_id::text, true);
  PERFORM set_config('wac.actor_id', COALESCE(p_actor::text, ''), true);
  PERFORM set_config('wac.order_id', p_operation_id::text, true);
  IF v_live AND EXISTS (
    SELECT 1 FROM public.product_cost_events e
    WHERE e.operation_id = p_operation_id AND e.event_type = 'sale' AND e.product_id = p_product_id
  ) THEN
    RETURN jsonb_build_object('cost_price_snapshot', public.wac_current_unit(p_product_id), 'posted', true, 'idempotent', true);
  END IF;
  v_unit := public.wac_current_unit(p_product_id);
  IF v_live THEN
    v_unit := public.wac_ledger_consume(
      p_product_id, p_qty, 'sale', p_operation_id, p_actor, p_operation_id, NULL, NULL, NULL, 'sale'
    );
  END IF;
  PERFORM public.inventory_deduct_available(p_city_id, p_product_id, p_qty);
  RETURN jsonb_build_object('cost_price_snapshot', v_unit, 'posted', v_live);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_flow_fulfill(
  p_city_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_reserved numeric,
  p_operation_id uuid,
  p_actor uuid,
  p_force boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_unit numeric;
  v_live boolean;
BEGIN
  v_live := p_force OR public.wac_system_is_active();
  PERFORM public.wac_enter_stock_op('sale', ARRAY[p_product_id]);
  PERFORM set_config('wac.operation_id', p_operation_id::text, true);
  v_unit := public.wac_current_unit(p_product_id);
  IF v_live THEN
    v_unit := public.wac_ledger_consume(
      p_product_id, p_qty, 'sale', p_operation_id, p_actor, p_operation_id, NULL, NULL, NULL, 'fulfill'
    );
  END IF;
  PERFORM public.inventory_fulfill_sku(p_city_id, p_product_id, p_qty, p_reserved);
  RETURN jsonb_build_object('cost_price_snapshot', v_unit, 'posted', v_live);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_flow_cancel_sale(
  p_city_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_snapshot_unit numeric,
  p_operation_id uuid,
  p_actor uuid,
  p_force boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_live boolean;
BEGIN
  v_live := p_force OR public.wac_system_is_active();
  PERFORM public.wac_enter_stock_op('sale_cancel', ARRAY[p_product_id]);
  PERFORM set_config('wac.snapshot_unit', COALESCE(p_snapshot_unit::text, ''), true);
  PERFORM set_config('wac.operation_id', p_operation_id::text, true);
  IF v_live AND EXISTS (
    SELECT 1 FROM public.product_cost_events e
    WHERE e.operation_id = p_operation_id AND e.event_type = 'cancel_restore' AND e.product_id = p_product_id
  ) THEN
    RETURN jsonb_build_object('restored', true, 'idempotent', true);
  END IF;
  PERFORM public.inventory_add_physical(p_city_id, p_product_id, p_qty);
  IF v_live THEN
    PERFORM public.wac_ledger_restore(
      p_product_id, p_qty, p_snapshot_unit, 'cancel_restore', p_operation_id, p_actor, p_operation_id, NULL, 'cancel'
    );
  END IF;
  RETURN jsonb_build_object('restored', v_live);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_flow_goods_out(
  p_city_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_operation_id uuid,
  p_actor uuid,
  p_force boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_unit numeric;
  v_live boolean;
BEGIN
  v_live := p_force OR public.wac_system_is_active();
  PERFORM public.wac_enter_stock_op('goods_out', ARRAY[p_product_id]);
  v_unit := public.wac_current_unit(p_product_id);
  IF v_live THEN
    v_unit := public.wac_ledger_consume(
      p_product_id, p_qty, 'goods_out', p_operation_id, p_actor, NULL, NULL, NULL, NULL, 'goods_out'
    );
  END IF;
  PERFORM public.inventory_deduct_available(p_city_id, p_product_id, p_qty);
  RETURN jsonb_build_object('cost_price_snapshot', v_unit, 'posted', v_live);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_flow_goods_in(
  p_city_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_snapshot_unit numeric,
  p_operation_id uuid,
  p_actor uuid,
  p_force boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_live boolean;
BEGIN
  v_live := p_force OR public.wac_system_is_active();
  PERFORM public.wac_enter_stock_op('goods_in', ARRAY[p_product_id]);
  PERFORM public.inventory_add_physical(p_city_id, p_product_id, p_qty);
  IF v_live THEN
    PERFORM public.wac_ledger_restore(
      p_product_id, p_qty, p_snapshot_unit, 'goods_in', p_operation_id, p_actor, NULL, NULL, 'goods_in'
    );
  END IF;
  RETURN jsonb_build_object('restored', v_live, 'unit', p_snapshot_unit);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_flow_transfer_move(
  p_from_city uuid,
  p_to_city uuid,
  p_product_id uuid,
  p_qty numeric,
  p_op text
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_val_before numeric;
  v_val_after numeric;
BEGIN
  PERFORM public.wac_enter_stock_op(p_op, ARRAY[p_product_id]);
  SELECT inventory_value INTO v_val_before FROM public.product_cost_ledger WHERE product_id = p_product_id;
  IF p_op = 'transfer_send' THEN
    PERFORM public.inventory_deduct_available(p_from_city, p_product_id, p_qty);
  ELSIF p_op = 'transfer_receive' THEN
    PERFORM public.inventory_add_physical(p_to_city, p_product_id, p_qty);
  ELSIF p_op = 'transfer_cancel' THEN
    PERFORM public.inventory_add_physical(p_from_city, p_product_id, p_qty);
  ELSE
    RAISE EXCEPTION 'unknown transfer op';
  END IF;
  SELECT inventory_value INTO v_val_after FROM public.product_cost_ledger WHERE product_id = p_product_id;
  IF v_val_before IS DISTINCT FROM v_val_after THEN
    RAISE EXCEPTION 'transfer must not change company inventory_value';
  END IF;
  RETURN jsonb_build_object('inventory_value', v_val_after, 'op', p_op);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_flow_shortage(
  p_product_id uuid,
  p_qty_lost numeric,
  p_operation_id uuid,
  p_actor uuid,
  p_force boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_live boolean;
  v_on numeric;
  v_unit numeric;
BEGIN
  v_live := p_force OR public.wac_system_is_active();
  PERFORM public.wac_enter_stock_op('shortage', ARRAY[p_product_id]);
  SELECT SUM(qty_on_hand) INTO v_on FROM public.inventory WHERE product_id = p_product_id;
  IF v_live THEN
    v_unit := public.wac_ledger_consume(
      p_product_id, p_qty_lost, 'shortage', p_operation_id, p_actor, NULL, NULL, NULL, p_operation_id, 'shortage'
    );
  END IF;
  IF (SELECT SUM(qty_on_hand) FROM public.inventory WHERE product_id = p_product_id) IS DISTINCT FROM v_on THEN
    RAISE EXCEPTION 'shortage must not deduct on_hand twice';
  END IF;
  RETURN jsonb_build_object('posted', v_live, 'unit', v_unit, 'qty_on_hand', v_on);
END;
$$;

REVOKE ALL ON FUNCTION public.wac_system_is_active() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_enter_stock_op(text, uuid[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_current_unit(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_ledger_consume(uuid, numeric, text, uuid, uuid, uuid, uuid, uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_ledger_restore(uuid, numeric, numeric, text, uuid, uuid, uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_maybe_after_qty(uuid, numeric) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_flow_sale(uuid, uuid, numeric, uuid, uuid, boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_flow_fulfill(uuid, uuid, numeric, numeric, uuid, uuid, boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_flow_cancel_sale(uuid, uuid, numeric, numeric, uuid, uuid, boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_flow_goods_out(uuid, uuid, numeric, uuid, uuid, boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_flow_goods_in(uuid, uuid, numeric, numeric, uuid, uuid, boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_flow_transfer_move(uuid, uuid, uuid, numeric, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_flow_shortage(uuid, numeric, uuid, uuid, boolean) FROM PUBLIC, anon, authenticated, service_role;

COMMIT;
