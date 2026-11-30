-- 5.22C: locations / WAC compatibility.
-- preparing: legacy restock+adjust stay.
-- active: legacy restock/adjust raise; qty+value via admin_wac_inventory_adjust.
-- Does not activate WAC. Does not rewrite Phase 2 wrappers or P0 triggers.

BEGIN;

CREATE OR REPLACE FUNCTION public.wac_forbid_legacy_locations_op(p_kind text)
RETURNS void
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT public.wac_system_is_active() THEN
    RETURN;
  END IF;
  IF p_kind = 'restock' THEN
    RAISE EXCEPTION 'WAC active: use purchase lot receive, not restock';
  END IF;
  IF p_kind = 'adjust' THEN
    RAISE EXCEPTION 'WAC active: use admin_wac_inventory_adjust';
  END IF;
  RAISE EXCEPTION 'WAC active: legacy locations op blocked';
END;
$$;

REVOKE ALL ON FUNCTION public.wac_forbid_legacy_locations_op(text) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.apply_inventory_restock__session_body(
  p_operation_id uuid, p_city_id uuid, p_product_id uuid, p_qty numeric
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
  v_existing jsonb;
  v_new_qty numeric;
  v_qty numeric;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF p_operation_id IS NULL OR p_city_id IS NULL OR p_product_id IS NULL THEN
    RAISE EXCEPTION 'Invalid restock payload';
  END IF;

  v_qty := round(COALESCE(p_qty, 0), 3);
  IF v_qty <= 0 THEN
    RAISE EXCEPTION 'Invalid qty';
  END IF;

  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  IF v_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'Only admin can restock';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.cities WHERE id = p_city_id AND COALESCE(is_active, true)
  ) THEN
    RAISE EXCEPTION 'City is not active';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.products WHERE id = p_product_id) THEN
    RAISE EXCEPTION 'Product not found';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('client_op:' || v_uid::text), hashtext(p_operation_id::text));

  SELECT result INTO v_existing
  FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  IF v_existing IS NOT NULL THEN
    IF (v_existing->>'city_id') IS DISTINCT FROM p_city_id::text
       OR (v_existing->>'product_id') IS DISTINCT FROM p_product_id::text
       OR (v_existing->>'qty_added')::numeric IS DISTINCT FROM v_qty THEN
      RAISE EXCEPTION 'Idempotency key reused with a different payload';
    END IF;
    RETURN v_existing;
  END IF;

  PERFORM public.wac_forbid_legacy_locations_op('restock');
  PERFORM public.inventory_lock_sku(p_city_id, p_product_id);

  PERFORM public.inventory_add_physical(p_city_id, p_product_id, v_qty);
  SELECT qty_on_hand INTO v_new_qty
  FROM public.inventory
  WHERE city_id = p_city_id AND product_id = p_product_id;

  IF v_new_qty < 0 THEN
    RAISE EXCEPTION 'Insufficient stock';
  END IF;

  INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note)
  VALUES (p_city_id, p_product_id, 'restock', v_qty, v_uid, p_operation_id::text);

  INSERT INTO public.client_operations (actor_id, operation_id, operation_type, entity_type, entity_id, result)
  VALUES (
    v_uid,
    p_operation_id,
    'inventory_restock',
    'inventory',
    p_city_id::text || ':' || p_product_id::text,
    jsonb_build_object(
      'qty_on_hand', v_new_qty,
      'qty_added', v_qty,
      'city_id', p_city_id,
      'product_id', p_product_id
    )
  )
  ON CONFLICT (actor_id, operation_id) DO NOTHING;

  SELECT result INTO v_existing
  FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  RETURN COALESCE(v_existing, jsonb_build_object('qty_on_hand', v_new_qty, 'qty_added', v_qty));
END;
$$;

CREATE OR REPLACE FUNCTION public.apply_inventory_adjust__session_body(
  p_operation_id uuid, p_city_id uuid, p_product_id uuid, p_new_qty numeric
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
  v_existing jsonb;
  v_old numeric;
  v_new numeric;
  v_delta numeric;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF p_operation_id IS NULL OR p_city_id IS NULL OR p_product_id IS NULL THEN
    RAISE EXCEPTION 'Invalid adjust payload';
  END IF;

  v_new := round(COALESCE(p_new_qty, -1), 3);
  IF v_new < 0 THEN
    RAISE EXCEPTION 'Invalid qty';
  END IF;

  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  IF v_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'Only admin can adjust inventory';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.cities WHERE id = p_city_id AND COALESCE(is_active, true)
  ) THEN
    RAISE EXCEPTION 'City is not active';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('client_op:' || v_uid::text), hashtext(p_operation_id::text));

  SELECT result INTO v_existing
  FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  IF v_existing IS NOT NULL THEN
    IF (v_existing->>'city_id') IS DISTINCT FROM p_city_id::text
       OR (v_existing->>'product_id') IS DISTINCT FROM p_product_id::text
       OR (v_existing->>'qty_on_hand')::numeric IS DISTINCT FROM v_new THEN
      RAISE EXCEPTION 'Idempotency key reused with a different payload';
    END IF;
    RETURN v_existing;
  END IF;

  PERFORM public.wac_forbid_legacy_locations_op('adjust');
  PERFORM public.inventory_lock_sku(p_city_id, p_product_id);

  SELECT qty_on_hand INTO v_old
  FROM public.inventory
  WHERE city_id = p_city_id AND product_id = p_product_id
  FOR UPDATE;

  IF v_old IS NULL THEN
    RAISE EXCEPTION 'Inventory row not found';
  END IF;

  v_delta := v_new - v_old;

  PERFORM public.inventory_set_physical(p_city_id, p_product_id, v_new);

  IF v_delta <> 0 THEN
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note)
    VALUES (p_city_id, p_product_id, 'adjust', v_delta, v_uid, p_operation_id::text);
  END IF;

  INSERT INTO public.client_operations (actor_id, operation_id, operation_type, entity_type, entity_id, result)
  VALUES (
    v_uid,
    p_operation_id,
    'inventory_adjust',
    'inventory',
    p_city_id::text || ':' || p_product_id::text,
    jsonb_build_object(
      'qty_on_hand', v_new,
      'qty_delta', v_delta,
      'city_id', p_city_id,
      'product_id', p_product_id
    )
  )
  ON CONFLICT (actor_id, operation_id) DO NOTHING;

  SELECT result INTO v_existing
  FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  RETURN COALESCE(v_existing, jsonb_build_object('qty_on_hand', v_new, 'qty_delta', v_delta));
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
  v_reserved numeric;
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

  SELECT qty_on_hand, COALESCE(qty_reserved, 0) INTO v_old, v_reserved
  FROM public.inventory
  WHERE city_id = p_city_id AND product_id = p_product_id
  FOR UPDATE;
  IF v_old IS NULL THEN
    RAISE EXCEPTION 'Inventory row not found';
  END IF;
  IF v_new < v_reserved THEN
    RAISE EXCEPTION 'Cannot set qty below reserved';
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

  PERFORM public.inventory_set_physical(p_city_id, p_product_id, v_new);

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
  IF v_delta <> 0 THEN
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note)
    VALUES (p_city_id, p_product_id, 'adjust', v_delta, v_admin, p_reason);
  END IF;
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

REVOKE ALL ON FUNCTION public.admin_wac_inventory_adjust(uuid, uuid, uuid, numeric, text, numeric, boolean, text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_inventory_adjust(uuid, uuid, uuid, numeric, text, numeric, boolean, text) TO authenticated;

COMMIT;
