-- 5.21E-C1: goods-issue cost gate + cutover preflight.
-- Does not activate WAC. Does not run opening. Does not rewrite wrappers.

BEGIN;

CREATE OR REPLACE FUNCTION public.wac_product_unit_for_issue(p_product_id uuid)
RETURNS numeric
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_found uuid;
  v_catalog numeric;
  v_unit numeric;
BEGIN
  SELECT pr.id, pr.cost_price INTO v_found, v_catalog
  FROM public.products pr
  WHERE pr.id = p_product_id
  FOR UPDATE;
  IF v_found IS NULL THEN
    RAISE EXCEPTION 'Product not found %', p_product_id;
  END IF;
  IF public.wac_system_is_active() THEN
    v_unit := public.wac_current_unit(p_product_id);
    IF v_unit IS NULL THEN
      SELECT COALESCE(
        e.unit_cost,
        CASE WHEN e.qty IS NOT NULL AND e.qty <> 0 THEN round(abs(e.value_delta) / abs(e.qty), 6) ELSE NULL END
      )
        INTO v_unit
      FROM public.product_cost_events e
      WHERE e.product_id = p_product_id
      ORDER BY e.created_at DESC, e.id DESC
      LIMIT 1;
    END IF;
    IF v_unit IS NULL THEN
      RAISE EXCEPTION 'WAC unit cost is required';
    END IF;
    RETURN v_unit;
  END IF;
  IF v_catalog IS NULL THEN
    RAISE EXCEPTION 'Product cost is required';
  END IF;
  RETURN v_catalog;
END;
$$;

REVOKE ALL ON FUNCTION public.wac_product_unit_for_issue(uuid) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.admin_seller_goods_issue_post(p_operation_id uuid, p_seller_id uuid, p_city_id uuid, p_items jsonb, p_comment text, p_issue_kind text, p_accrued_at timestamp with time zone DEFAULT NULL::timestamp with time zone) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    SET row_security TO 'off'
    AS $$
DECLARE
  v_uid uuid;
  v_comment text;
  v_kind text;
  v_role text;
  v_existing public.seller_goods_issues%ROWTYPE;
  v_issue_id uuid;
  v_ledger public.seller_ledger%ROWTYPE;
  v_balance numeric(12,2);
  v_credit numeric(12,2) := 0;
  v_at timestamptz;
  v_pid uuid;
  v_qty numeric(12,3);
  v_unit numeric(12,2);
  v_line numeric(12,2);
  v_cost numeric(12,2);
  v_upd integer;
  v_n integer;
  v_dup integer;
  v_wac boolean;
  v_ids uuid[];
BEGIN
  v_uid := public.seller_commission_require_active_admin();
  IF p_operation_id IS NULL OR p_seller_id IS NULL OR p_city_id IS NULL THEN
    RAISE EXCEPTION 'Invalid seller goods payload';
  END IF;
  v_kind := btrim(COALESCE(p_issue_kind, ''));
  IF v_kind IS DISTINCT FROM 'settlement' AND v_kind IS DISTINCT FROM 'advance' THEN
    RAISE EXCEPTION 'Invalid seller goods payload';
  END IF;
  v_comment := NULLIF(btrim(COALESCE(p_comment, '')), '');
  SELECT p.role INTO v_role FROM public.profiles p WHERE p.id = p_seller_id;
  IF v_role IS DISTINCT FROM 'seller' THEN
    RAISE EXCEPTION 'Seller not found';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.cities c WHERE c.id = p_city_id) THEN
    RAISE EXCEPTION 'Warehouse not found';
  END IF;
  IF p_accrued_at IS NOT NULL AND p_accrued_at > clock_timestamp() THEN
    RAISE EXCEPTION 'Operation date cannot be in the future';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) < 1 THEN
    RAISE EXCEPTION 'Goods issue requires at least one item';
  END IF;

  SELECT count(*), count(DISTINCT (e->>'product_id'))
    INTO v_n, v_dup
  FROM jsonb_array_elements(p_items) e;
  IF v_n IS DISTINCT FROM v_dup THEN
    RAISE EXCEPTION 'Duplicate product in goods issue';
  END IF;

  PERFORM pg_advisory_xact_lock(51730611, hashtext(p_operation_id::text));
  PERFORM pg_advisory_xact_lock(51730312, hashtext(p_seller_id::text));

  SELECT * INTO v_existing
  FROM public.seller_goods_issues
  WHERE operation_id = p_operation_id;
  IF FOUND THEN
    IF v_existing.reversal_of IS NOT NULL THEN
      RAISE EXCEPTION 'Idempotency key reused with a different payload';
    END IF;
    v_credit := v_existing.credit_amount;
    IF NOT public.seller_goods_issue_payload_matches(
         v_existing.id, p_seller_id, p_city_id, v_kind, v_comment, v_uid, v_credit, p_items
       ) THEN
      RAISE EXCEPTION 'Idempotency key reused with a different payload';
    END IF;
    IF p_accrued_at IS NOT NULL THEN
      SELECT l.accrued_at INTO v_at FROM public.seller_ledger l WHERE l.id = v_existing.ledger_id;
      IF v_at IS DISTINCT FROM p_accrued_at THEN
        RAISE EXCEPTION 'Idempotency key reused with a different payload';
      END IF;
    END IF;
    RETURN public.seller_goods_issue_to_json(v_existing.id);
  END IF;

  SELECT COALESCE(array_agg(d.pid ORDER BY d.pid), ARRAY[]::uuid[])
    INTO v_ids
  FROM (
    SELECT DISTINCT (e->>'product_id')::uuid AS pid FROM jsonb_array_elements(p_items) e
  ) d;

  v_wac := public.wac_system_is_active();
  IF v_wac THEN
    PERFORM public.wac_enter_stock_op('goods_issue', v_ids);
  END IF;

  FOR v_pid IN
    SELECT (e->>'product_id')::uuid
    FROM jsonb_array_elements(p_items) e
    ORDER BY 1
  LOOP
    PERFORM public.inventory_lock_sku(p_city_id, v_pid);
  END LOOP;

  v_at := COALESCE(p_accrued_at, clock_timestamp());
  IF v_at > clock_timestamp() THEN
    RAISE EXCEPTION 'Operation date cannot be in the future';
  END IF;

  FOR v_pid, v_qty, v_unit IN
    SELECT (e->>'product_id')::uuid,
           round((e->>'qty')::numeric, 3),
           round((e->>'unit_credit_amount')::numeric, 2)
    FROM jsonb_array_elements(p_items) e
    ORDER BY 1
  LOOP
    IF v_pid IS NULL THEN
      RAISE EXCEPTION 'Invalid goods issue item';
    END IF;
    IF v_qty IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Invalid qty for product %', v_pid;
    END IF;
    IF v_unit IS NULL OR v_unit < 0 THEN
      RAISE EXCEPTION 'Invalid unit credit for product %', v_pid;
    END IF;
    v_line := round(v_qty * v_unit, 2);
    v_credit := v_credit + v_line;
    v_cost := public.wac_product_unit_for_issue(v_pid);
    PERFORM 1 FROM public.inventory
    WHERE city_id = p_city_id AND product_id = v_pid
    FOR UPDATE;
  END LOOP;

  IF v_credit <= 0 THEN
    RAISE EXCEPTION 'Credit amount must be greater than 0';
  END IF;

  v_balance := public.seller_ledger_balance(p_seller_id);
  IF v_kind = 'settlement' AND v_balance < v_credit THEN
    RAISE EXCEPTION 'Goods issue exceeds available balance';
  END IF;

  BEGIN
    INSERT INTO public.seller_goods_issues (
      operation_id, seller_id, city_id, credit_amount, actor_id, comment, issue_kind
    ) VALUES (
      p_operation_id, p_seller_id, p_city_id, v_credit, v_uid, v_comment, v_kind
    )
    RETURNING id INTO v_issue_id;
  EXCEPTION
    WHEN unique_violation THEN
      SELECT * INTO v_existing
      FROM public.seller_goods_issues
      WHERE operation_id = p_operation_id;
      IF FOUND THEN
        IF v_existing.reversal_of IS NOT NULL THEN
          RAISE EXCEPTION 'Idempotency key reused with a different payload';
        END IF;
        IF NOT public.seller_goods_issue_payload_matches(
             v_existing.id, p_seller_id, p_city_id, v_kind, v_comment, v_uid, v_existing.credit_amount, p_items
           ) THEN
          RAISE EXCEPTION 'Idempotency key reused with a different payload';
        END IF;
        RETURN public.seller_goods_issue_to_json(v_existing.id, true);
      END IF;
      RAISE;
  END;

  FOR v_pid, v_qty, v_unit IN
    SELECT (e->>'product_id')::uuid,
           round((e->>'qty')::numeric, 3),
           round((e->>'unit_credit_amount')::numeric, 2)
    FROM jsonb_array_elements(p_items) e
    ORDER BY 1
  LOOP
    SELECT pr.cost_price INTO v_cost FROM public.products pr WHERE pr.id = v_pid;
    IF v_wac THEN
      v_cost := public.wac_ledger_consume(
        v_pid, v_qty, 'goods_out', p_operation_id, v_uid, NULL, NULL, v_issue_id, NULL, 'goods_out'
      );
    END IF;
    v_line := round(v_qty * v_unit, 2);
    INSERT INTO public.seller_goods_issue_items (
      issue_id, product_id, qty, unit_credit_amount, line_credit_amount, cost_price_snapshot
    ) VALUES (
      v_issue_id, v_pid, v_qty, v_unit, v_line, v_cost
    );
    PERFORM public.inventory_deduct_available(p_city_id, v_pid, v_qty);
    INSERT INTO public.inventory_movements (
      city_id, product_id, type, qty_delta, created_by, note
    ) VALUES (
      p_city_id, v_pid, 'seller_goods_out', -v_qty, v_uid,
      (SELECT issue_number FROM public.seller_goods_issues WHERE id = v_issue_id)
    );
  END LOOP;

  v_ledger := public.seller_ledger_post_internal(
    p_operation_id,
    p_seller_id,
    'goods_issue',
    -v_credit,
    NULL, NULL, NULL, NULL, NULL, NULL,
    false, NULL, v_issue_id, v_at, v_uid, v_comment
  );

  UPDATE public.seller_goods_issues
  SET ledger_id = v_ledger.id
  WHERE id = v_issue_id
    AND ledger_id IS NULL;

  RETURN public.seller_goods_issue_to_json(v_issue_id);
END;
$$;



CREATE OR REPLACE FUNCTION public.admin_wac_cutover_preflight()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_status text;
  v_opening boolean;
BEGIN
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  PERFORM public.wac_require_active_admin();
  SELECT s.status, s.opening_applied_at IS NOT NULL
    INTO v_status, v_opening
  FROM public.wac_system_state s
  WHERE s.id = true;
  RETURN jsonb_build_object(
    'status', COALESCE(v_status, 'preparing'),
    'opening_applied', COALESCE(v_opening, false),
    'activation_blocked', true,
    'cost_price_is_not_wac', true,
    'goods_issue_gate', 'wac_product_unit_for_issue',
    'ledger_products', (SELECT COUNT(*) FROM public.product_cost_ledger),
    'catalog_cost_null', (
      SELECT COUNT(*) FROM public.products p WHERE p.is_active IS DISTINCT FROM false AND p.cost_price IS NULL
    ),
    'catalog_cost_null_with_stock', (
      SELECT COUNT(*) FROM public.products p
      WHERE p.is_active IS DISTINCT FROM false
        AND p.cost_price IS NULL
        AND public.wac_qty_on_hand(p.id) + public.wac_qty_in_transit(p.id) > 0
    )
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
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  PERFORM public.wac_require_active_admin();
  SELECT s.status, s.opening_applied_at IS NOT NULL
    INTO v_status, v_opened
  FROM public.wac_system_state s
  WHERE s.id = true;
  v_status := COALESCE(v_status, 'preparing');
  RETURN jsonb_build_object(
    'status', v_status,
    'active', v_status = 'active',
    'opening_applied', COALESCE(v_opened, false),
    'cost_price_is_not_wac', true
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_wac_cutover_preflight() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_cutover_preflight() TO authenticated;
REVOKE ALL ON FUNCTION public.admin_wac_system_status() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_system_status() TO authenticated;

REVOKE ALL ON FUNCTION public.admin_seller_goods_issue_post(uuid, uuid, uuid, jsonb, text, text, timestamptz) FROM PUBLIC, anon, authenticated;

COMMIT;
