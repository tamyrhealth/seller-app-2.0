-- FINAL-07.2.1: batch opening stock, draft delete, preview ack conflicts, post-ACTIVE freeze.

BEGIN;

CREATE OR REPLACE FUNCTION public.admin_opening_stock_upsert_batch(p_rows jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_item jsonb;
  v_one jsonb;
  v_results jsonb := '[]'::jsonb;
  v_ok int := 0;
  v_fail int := 0;
  v_city uuid;
  v_pid uuid;
  v_qty numeric;
  v_cost numeric;
BEGIN
  PERFORM public.require_setup_admin();
  IF public.operations_mode_current() IS DISTINCT FROM 'setup' THEN
    RAISE EXCEPTION 'Opening stock only in SETUP';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Expected array of stock rows';
  END IF;
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_rows)
  LOOP
    v_city := NULLIF(v_item->>'city_id', '')::uuid;
    v_pid := NULLIF(v_item->>'product_id', '')::uuid;
    BEGIN
      IF v_city IS NULL OR v_pid IS NULL THEN
        RAISE EXCEPTION 'city_id and product_id required';
      END IF;
      v_qty := round(COALESCE((v_item->>'qty')::numeric, 0), 3);
      v_cost := CASE
        WHEN NULLIF(v_item->>'unit_cost', '') IS NULL THEN NULL
        ELSE round((v_item->>'unit_cost')::numeric, 6)
      END;
      v_one := public.admin_opening_stock_upsert(v_city, v_pid, v_qty, v_cost);
      v_results := v_results || jsonb_build_array(v_one || jsonb_build_object('ok', true, 'error', NULL));
      v_ok := v_ok + 1;
    EXCEPTION WHEN OTHERS THEN
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'ok', false,
        'city_id', v_city,
        'product_id', v_pid,
        'error', SQLERRM
      ));
      v_fail := v_fail + 1;
    END;
  END LOOP;
  RETURN jsonb_build_object(
    'ok', v_fail = 0,
    'saved', v_ok,
    'failed', v_fail,
    'results', v_results
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_opening_draft_delete(p_kind text, p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_n int := 0;
  v_city uuid;
  v_pid uuid;
BEGIN
  v_uid := public.require_setup_admin();
  IF public.operations_mode_current() IS DISTINCT FROM 'setup' THEN
    RAISE EXCEPTION 'Opening drafts can be deleted only in SETUP';
  END IF;
  IF p_id IS NULL THEN
    RAISE EXCEPTION 'id required';
  END IF;
  IF p_kind = 'debt' THEN
    DELETE FROM public.opening_debt_drafts WHERE id = p_id AND applied_order_id IS NULL;
    GET DIAGNOSTICS v_n = ROW_COUNT;
  ELSIF p_kind = 'preorder' THEN
    DELETE FROM public.opening_preorder_drafts WHERE id = p_id AND applied_order_id IS NULL;
    GET DIAGNOSTICS v_n = ROW_COUNT;
  ELSIF p_kind = 'seller' THEN
    DELETE FROM public.opening_seller_drafts WHERE id = p_id AND applied_operation_id IS NULL;
    GET DIAGNOSTICS v_n = ROW_COUNT;
  ELSIF p_kind = 'transfer' THEN
    DELETE FROM public.opening_transfer_drafts WHERE id = p_id AND applied_transfer_id IS NULL;
    GET DIAGNOSTICS v_n = ROW_COUNT;
  ELSIF p_kind = 'stock' THEN
    SELECT city_id, product_id INTO v_city, v_pid
    FROM public.opening_stock_drafts WHERE id = p_id;
    IF v_city IS NULL THEN
      RAISE EXCEPTION 'Opening stock draft not found';
    END IF;
    PERFORM public.admin_opening_stock_upsert(v_city, v_pid, 0, NULL);
    DELETE FROM public.opening_stock_drafts WHERE id = p_id;
    GET DIAGNOSTICS v_n = ROW_COUNT;
  ELSE
    RAISE EXCEPTION 'Unknown opening draft kind';
  END IF;
  IF v_n = 0 THEN
    RAISE EXCEPTION 'Opening draft not found or already applied';
  END IF;
  RETURN jsonb_build_object('ok', true, 'kind', p_kind, 'id', p_id, 'actor', v_uid);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_setup_preview()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_errors jsonb := '[]'::jsonb;
  v_cut timestamptz;
  v_mode text;
  v_ack jsonb;
  v_debt_n int;
  v_pre_n int;
  v_tr_n int;
BEGIN
  PERFORM public.require_setup_admin();
  SELECT cutover_at, operations_mode, setup_ack
    INTO v_cut, v_mode, v_ack
  FROM public.accounting_settings WHERE id = true;
  IF v_mode IS DISTINCT FROM 'setup' THEN
    v_errors := v_errors || jsonb_build_array('not_in_setup');
  END IF;
  IF v_cut IS NULL THEN
    v_errors := v_errors || jsonb_build_array('cutover_missing');
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.opening_stock_drafts s
    WHERE s.qty > 0 AND s.unit_cost IS NULL
  ) THEN
    v_errors := v_errors || jsonb_build_array('stock_missing_cost');
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.opening_preorder_drafts p
    CROSS JOIN LATERAL jsonb_array_elements(COALESCE(p.items, '[]'::jsonb)) it
    WHERE p.applied_order_id IS NULL
      AND COALESCE((it->>'qty')::numeric, 0) >
        COALESCE((
          SELECT public.inventory_available_of(inv.qty_on_hand, inv.qty_reserved)
          FROM public.inventory inv
          WHERE inv.city_id = p.city_id
            AND inv.product_id = NULLIF(it->>'product_id', '')::uuid
        ), 0)
  ) THEN
    v_errors := v_errors || jsonb_build_array('preorder_uncovered_stock');
  END IF;

  SELECT count(*)::int INTO v_debt_n FROM public.opening_debt_drafts WHERE applied_order_id IS NULL;
  SELECT count(*)::int INTO v_pre_n FROM public.opening_preorder_drafts WHERE applied_order_id IS NULL;
  SELECT count(*)::int INTO v_tr_n FROM public.opening_transfer_drafts WHERE applied_transfer_id IS NULL;

  IF COALESCE((v_ack->>'no_debts')::boolean, false) AND v_debt_n > 0 THEN
    v_errors := v_errors || jsonb_build_array('ack_debts_conflict');
  END IF;
  IF COALESCE((v_ack->>'no_preorders')::boolean, false) AND v_pre_n > 0 THEN
    v_errors := v_errors || jsonb_build_array('ack_preorders_conflict');
  END IF;
  IF COALESCE((v_ack->>'no_transfers')::boolean, false) AND v_tr_n > 0 THEN
    v_errors := v_errors || jsonb_build_array('ack_transfers_conflict');
  END IF;
  IF v_debt_n = 0 AND NOT COALESCE((v_ack->>'no_debts')::boolean, false) THEN
    v_errors := v_errors || jsonb_build_array('empty_debts_unacked');
  END IF;
  IF v_pre_n = 0 AND NOT COALESCE((v_ack->>'no_preorders')::boolean, false) THEN
    v_errors := v_errors || jsonb_build_array('empty_preorders_unacked');
  END IF;
  IF v_tr_n = 0 AND NOT COALESCE((v_ack->>'no_transfers')::boolean, false) THEN
    v_errors := v_errors || jsonb_build_array('empty_transfers_unacked');
  END IF;

  RETURN jsonb_build_object(
    'errors', v_errors,
    'can_activate', jsonb_array_length(v_errors) = 0,
    'products', (SELECT count(*) FROM public.products WHERE COALESCE(is_active, true)),
    'cities', (SELECT count(*) FROM public.cities WHERE COALESCE(is_active, true)),
    'sellers', (SELECT count(*) FROM public.profiles WHERE role = 'seller' AND COALESCE(is_active, true)),
    'physical_qty', (SELECT COALESCE(sum(qty_on_hand), 0) FROM public.inventory),
    'stock_value', (SELECT COALESCE(sum(inventory_value), 0) FROM public.product_cost_ledger),
    'reserved_qty', (SELECT COALESCE(sum(qty_reserved), 0) FROM public.inventory),
    'customer_debt', (SELECT COALESCE(sum(remainder), 0) FROM public.opening_debt_drafts WHERE applied_order_id IS NULL),
    'seller_payable', (SELECT COALESCE(sum(payable_to_seller - seller_owes_business), 0) FROM public.opening_seller_drafts WHERE applied_operation_id IS NULL),
    'preorders', v_pre_n,
    'preorder_sum', (SELECT COALESCE(sum(remainder), 0) FROM public.opening_preorder_drafts WHERE applied_order_id IS NULL),
    'transfers', v_tr_n,
    'in_transit_qty', (
      SELECT COALESCE(sum(COALESCE((it->>'qty')::numeric, 0)), 0)
      FROM public.opening_transfer_drafts t
      CROSS JOIN LATERAL jsonb_array_elements(COALESCE(t.items, '[]'::jsonb)) it
      WHERE t.applied_transfer_id IS NULL
    ),
    'cutover_at', v_cut,
    'cutover_passed_setup_incomplete', (v_cut IS NOT NULL AND now() >= v_cut AND v_mode = 'setup'),
    'empty_ack', COALESCE(v_ack, '{}'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_opening_stock_upsert_batch(jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_opening_draft_delete(text, uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_opening_stock_upsert_batch(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_opening_draft_delete(text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_setup_preview() TO authenticated;

COMMIT;
