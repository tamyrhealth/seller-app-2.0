-- 5.21E-B3: WAC opening preview/apply (preparing only).
-- Does not rewrite confirm_order, fulfill, cancel, transfer, restock, shortage, goods issue.
-- Does not UPDATE inventory or products.cost_price. Does not rewrite historical order snapshots.
-- Does not insert purchase_lots or finance journals. Does not activate WAC.
-- Do not apply until explicitly allowed.

BEGIN;

ALTER TABLE public.wac_system_state
  ADD COLUMN IF NOT EXISTS opening_operation_id uuid,
  ADD COLUMN IF NOT EXISTS opening_applied_at timestamptz,
  ADD COLUMN IF NOT EXISTS opening_fingerprint text;

CREATE OR REPLACE FUNCTION public.wac_qty_on_hand(p_product_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT round(GREATEST(COALESCE((
    SELECT SUM(i.qty_on_hand) FROM public.inventory i WHERE i.product_id = p_product_id
  ), 0), 0), 3);
$$;

CREATE OR REPLACE FUNCTION public.wac_qty_reserved(p_product_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT round(GREATEST(COALESCE((
    SELECT SUM(i.qty_reserved) FROM public.inventory i WHERE i.product_id = p_product_id
  ), 0), 0), 3);
$$;

CREATE OR REPLACE FUNCTION public.wac_qty_in_transit(p_product_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT round(GREATEST(COALESCE((
    SELECT SUM(public.stock_transfer_remaining(ti.qty_sent, ti.qty_received, ti.qty_lost, ti.qty_returned))
    FROM public.stock_transfer_items ti
    JOIN public.stock_transfers t ON t.id = ti.transfer_id
    WHERE ti.product_id = p_product_id
      AND t.status IS DISTINCT FROM 'cancelled'
  ), 0), 0), 3);
$$;

CREATE OR REPLACE FUNCTION public.wac_stock_fingerprint()
RETURNS text
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT md5(
    COALESCE((
      SELECT string_agg(
        i.city_id::text || ':' || i.product_id::text || ':' || round(i.qty_on_hand, 3)::text,
        '|' ORDER BY i.city_id, i.product_id
      )
      FROM public.inventory i
    ), '')
    || '#t#' ||
    COALESCE((
      SELECT string_agg(
        ti.transfer_id::text || ':' || ti.product_id::text || ':' ||
        public.stock_transfer_remaining(ti.qty_sent, ti.qty_received, ti.qty_lost, ti.qty_returned)::text || ':' ||
        COALESCE(t.status, ''),
        '|' ORDER BY ti.transfer_id, ti.product_id
      )
      FROM public.stock_transfer_items ti
      JOIN public.stock_transfers t ON t.id = ti.transfer_id
    ), '')
  );
$$;

CREATE OR REPLACE FUNCTION public.wac_parse_opening_overrides(p_overrides jsonb)
RETURNS TABLE(product_id uuid, unit_cost numeric)
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_item jsonb;
  v_ids uuid[] := ARRAY[]::uuid[];
  v_pid uuid;
  v_unit numeric;
BEGIN
  IF p_overrides IS NULL OR jsonb_typeof(p_overrides) = 'null' THEN
    RETURN;
  END IF;
  IF jsonb_typeof(p_overrides) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'opening overrides must be a JSON array';
  END IF;
  FOR v_item IN
    SELECT value FROM jsonb_array_elements(p_overrides)
  LOOP
    v_pid := (v_item->>'product_id')::uuid;
    v_unit := round((v_item->>'unit_cost')::numeric, 6);
    IF v_pid IS NULL THEN RAISE EXCEPTION 'override product_id required'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.products p WHERE p.id = v_pid) THEN
      RAISE EXCEPTION 'override product not found';
    END IF;
    IF v_unit IS NULL OR v_unit <= 0 THEN
      RAISE EXCEPTION 'override unit_cost must be > 0';
    END IF;
    IF v_pid = ANY (v_ids) THEN RAISE EXCEPTION 'duplicate override product_id'; END IF;
    v_ids := v_ids || v_pid;
    product_id := v_pid;
    unit_cost := v_unit;
    RETURN NEXT;
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_opening_preview_build(p_overrides jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_status text;
  v_fp text;
  v_can boolean := true;
  v_items jsonb := '[]'::jsonb;
  v_errors jsonb := '[]'::jsonb;
  r record;
  v_on numeric;
  v_tr numeric;
  v_rs numeric;
  v_qty numeric;
  v_source text;
  v_unit numeric;
  v_value numeric;
  v_warn jsonb;
  v_opened boolean;
  v_ledger numeric;
  v_op uuid := '521eb300-0000-4000-8000-00000000b3b3'::uuid;
BEGIN
  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  v_status := COALESCE(v_status, 'preparing');
  v_fp := public.wac_stock_fingerprint();

  FOR r IN
    SELECT p.id, p.name, p.cost_price, o.unit_cost AS manual_unit
    FROM public.products p
    LEFT JOIN public.wac_parse_opening_overrides(p_overrides) o ON o.product_id = p.id
    WHERE EXISTS (SELECT 1 FROM public.inventory i WHERE i.product_id = p.id)
       OR EXISTS (SELECT 1 FROM public.stock_transfer_items ti WHERE ti.product_id = p.id)
       OR o.unit_cost IS NOT NULL
    ORDER BY p.id
  LOOP
    v_on := public.wac_qty_on_hand(r.id);
    v_tr := public.wac_qty_in_transit(r.id);
    v_rs := public.wac_qty_reserved(r.id);
    v_qty := public.wac_physical_qty(r.id);
    v_warn := '[]'::jsonb;
    IF r.manual_unit IS NOT NULL THEN
      v_source := 'manual';
      v_unit := r.manual_unit;
    ELSIF r.cost_price IS NOT NULL AND r.cost_price > 0 THEN
      v_source := 'cost_price';
      v_unit := round(r.cost_price, 6);
    ELSE
      v_source := 'missing';
      v_unit := NULL;
    END IF;
    v_value := CASE
      WHEN v_qty > 0 AND v_unit IS NOT NULL AND v_unit > 0 THEN round(v_qty * v_unit, 2)
      ELSE 0
    END;
    IF v_rs > 0 THEN v_warn := v_warn || jsonb_build_array('reserved_inside_on_hand'); END IF;
    IF v_tr > 0 THEN v_warn := v_warn || jsonb_build_array('in_transit'); END IF;
    IF v_qty = 0 THEN v_warn := v_warn || jsonb_build_array('zero_qty'); END IF;
    IF v_source = 'manual' THEN v_warn := v_warn || jsonb_build_array('manual_estimate'); END IF;
    IF v_qty > 0 AND v_source = 'missing' THEN
      v_warn := v_warn || jsonb_build_array('missing_cost');
      v_can := false;
      v_errors := v_errors || jsonb_build_array(jsonb_build_object(
        'product_id', r.id,
        'code', 'missing_cost'
      ));
    END IF;
    v_opened := EXISTS (
      SELECT 1 FROM public.product_cost_events e
      WHERE e.product_id = r.id
        AND e.event_type = 'opening'
        AND e.operation_id = v_op
    );
    IF v_opened THEN v_warn := v_warn || jsonb_build_array('already_opened'); END IF;
    SELECT l.inventory_value INTO v_ledger FROM public.product_cost_ledger l WHERE l.product_id = r.id;
    IF v_ledger IS NOT NULL AND v_qty > 0 AND NOT v_opened AND v_ledger IS DISTINCT FROM v_value THEN
      v_warn := v_warn || jsonb_build_array('ledger_differs');
      v_can := false;
      v_errors := v_errors || jsonb_build_array(jsonb_build_object(
        'product_id', r.id,
        'code', 'ledger_differs'
      ));
    END IF;

    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'product_id', r.id,
      'name', r.name,
      'qty_on_hand', v_on,
      'qty_in_transit', v_tr,
      'qty_reserved', v_rs,
      'qty_wac', v_qty,
      'source', v_source,
      'unit_cost', v_unit,
      'inventory_value', v_value,
      'opened', v_opened,
      'warnings', v_warn
    ));
  END LOOP;

  IF v_status IS DISTINCT FROM 'preparing' THEN
    v_can := false;
    v_errors := v_errors || jsonb_build_array(jsonb_build_object('code', 'not_preparing'));
  END IF;

  RETURN jsonb_build_object(
    'status', v_status,
    'active', false,
    'can_apply', v_can,
    'stock_fingerprint', v_fp,
    'opening_operation_id', v_op,
    'cost_price_is_not_wac', true,
    'blocking_errors', v_errors,
    'items', v_items
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_wac_opening_preview(p_overrides jsonb DEFAULT '[]'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
BEGIN
  PERFORM public.wac_require_active_admin();
  RETURN public.wac_opening_preview_build(p_overrides);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_wac_opening_apply(p_fingerprint text, p_overrides jsonb DEFAULT '[]'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_admin uuid;
  v_preview jsonb;
  v_fp text;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
  v_unit numeric;
  v_value numeric;
  v_op uuid := '521eb300-0000-4000-8000-00000000b3b3'::uuid;
  v_applied int := 0;
  v_skipped int := 0;
  v_ids uuid[] := ARRAY[]::uuid[];
  v_on_before numeric;
  v_on_after numeric;
BEGIN
  v_admin := public.wac_require_active_admin();
  IF COALESCE(p_fingerprint, '') = '' THEN
    RAISE EXCEPTION 'preview fingerprint required';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('wac:opening'));

  v_preview := public.wac_opening_preview_build(p_overrides);
  FOR v_item IN SELECT value FROM jsonb_array_elements(COALESCE(v_preview->'items', '[]'::jsonb))
  LOOP
    v_ids := v_ids || (v_item->>'product_id')::uuid;
  END LOOP;
  PERFORM public.wac_lock_products(v_ids);

  v_preview := public.wac_opening_preview_build(p_overrides);
  v_fp := v_preview->>'stock_fingerprint';
  IF v_fp IS DISTINCT FROM p_fingerprint THEN
    RAISE EXCEPTION 'WAC stock changed since preview';
  END IF;
  IF (v_preview->>'status') IS DISTINCT FROM 'preparing' THEN
    RAISE EXCEPTION 'WAC system cannot be activated in this stage';
  END IF;
  IF (v_preview->>'can_apply')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'WAC opening requires unit cost for positive qty';
  END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(COALESCE(v_preview->'items', '[]'::jsonb))
  LOOP
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := (v_item->>'qty_wac')::numeric;
    v_on_before := public.wac_qty_on_hand(v_pid);
    IF v_qty IS NULL OR v_qty <= 0 THEN
      CONTINUE;
    END IF;
    v_unit := (v_item->>'unit_cost')::numeric;
    v_value := (v_item->>'inventory_value')::numeric;
    IF EXISTS (
      SELECT 1 FROM public.product_cost_events e
      WHERE e.operation_id = v_op AND e.event_type = 'opening' AND e.product_id = v_pid
    ) THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;
    IF EXISTS (SELECT 1 FROM public.product_cost_ledger l WHERE l.product_id = v_pid) THEN
      RAISE EXCEPTION 'WAC ledger already has value for product';
    END IF;

    INSERT INTO public.product_cost_ledger (product_id, inventory_value, updated_at)
    VALUES (v_pid, v_value, now());
    INSERT INTO public.product_cost_events (
      product_id, event_type, qty, unit_cost, value_delta,
      operation_id, actor_id, note
    ) VALUES (
      v_pid, 'opening', v_qty, v_unit, v_value,
      v_op, v_admin,
      CASE WHEN v_item->>'source' = 'manual' THEN 'opening manual estimate' ELSE 'opening catalog cost_price' END
    );
    v_on_after := public.wac_qty_on_hand(v_pid);
    IF v_on_after IS DISTINCT FROM v_on_before THEN
      RAISE EXCEPTION 'WAC opening must not change inventory qty';
    END IF;
    v_applied := v_applied + 1;
  END LOOP;

  UPDATE public.wac_system_state
  SET
    opening_operation_id = COALESCE(opening_operation_id, v_op),
    opening_applied_at = COALESCE(opening_applied_at, now()),
    opening_fingerprint = v_fp,
    updated_at = now(),
    updated_by = v_admin
  WHERE id = true
    AND status = 'preparing';

  RETURN jsonb_build_object(
    'status', 'preparing',
    'active', false,
    'applied', v_applied,
    'skipped_idempotent', v_skipped,
    'stock_fingerprint', v_fp,
    'opening_operation_id', v_op,
    'cost_price_is_not_wac', true
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_wac_system_status()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_status text;
  v_opened boolean;
BEGIN
  PERFORM public.wac_require_active_admin();
  SELECT s.status, s.opening_applied_at IS NOT NULL
    INTO v_status, v_opened
  FROM public.wac_system_state s
  WHERE s.id = true;
  RETURN jsonb_build_object(
    'status', COALESCE(v_status, 'preparing'),
    'active', false,
    'opening_applied', COALESCE(v_opened, false),
    'cost_price_is_not_wac', true
  );
END;
$$;

REVOKE ALL ON FUNCTION public.wac_qty_on_hand(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_qty_reserved(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_qty_in_transit(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_stock_fingerprint() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_parse_opening_overrides(jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_opening_preview_build(jsonb) FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_wac_opening_preview(jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_wac_opening_apply(text, jsonb) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_opening_preview(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_wac_opening_apply(text, jsonb) TO authenticated;
REVOKE ALL ON FUNCTION public.admin_wac_system_status() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_system_status() TO authenticated;

COMMIT;
