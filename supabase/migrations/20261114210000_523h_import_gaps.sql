-- 5.23H: historical import gaps after F.1/F.2.
-- Prepaid periods on historical expenses; transfer shortage; cost-preview loss.
-- Does not activate WAC. Do not apply on Production.

BEGIN;

CREATE OR REPLACE FUNCTION public.admin_historical_cost_preview(p_ops jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_op jsonb;
  v_kind text;
  v_pid uuid;
  v_qty numeric(12,3);
  v_unit numeric(14,6);
  v_amt numeric(14,2);
  v_state jsonb := '{}'::jsonb;
  v_row jsonb;
  v_have numeric;
  v_val numeric;
  v_out jsonb := '[]'::jsonb;
  v_err text;
  v_status text;
  v_snap numeric;
  v_sales jsonb := '{}'::jsonb;
  v_ok boolean := true;
  v_ending jsonb := '[]'::jsonb;
  v_key text;
BEGIN
  v_uid := public.historical_import_require_admin();
  IF p_ops IS NULL OR jsonb_typeof(p_ops) <> 'array' THEN
    RAISE EXCEPTION 'Cost preview requires an operations array';
  END IF;

  FOR v_op IN
    SELECT value FROM jsonb_array_elements(p_ops) ORDER BY (value->>'at')
  LOOP
    v_kind := v_op->>'kind';
    v_pid := COALESCE((v_op->>'product_id')::uuid, (v_op->>'inbound_product_id')::uuid);
    v_qty := round(COALESCE((v_op->>'qty')::numeric, 0), 3);
    v_unit := (v_op->>'unit_cost')::numeric;
    v_amt := round(COALESCE((v_op->>'amount')::numeric, 0), 2);
    v_err := NULL;
    v_status := 'ok';
    v_snap := NULL;
    v_row := COALESCE(v_state -> v_pid::text, jsonb_build_object('qty', 0, 'value', 0));
    v_have := COALESCE((v_row->>'qty')::numeric, 0);
    v_val := COALESCE((v_row->>'value')::numeric, 0);

    IF v_kind = 'opening' THEN
      IF v_pid IS NULL OR v_qty < 0 OR v_unit IS NULL OR v_unit < 0 THEN
        v_status := 'needs_clarification';
        v_err := 'Opening requires product, qty>=0 and unit_cost';
        v_ok := false;
      ELSIF v_have <> 0 OR v_val <> 0 THEN
        v_status := 'error';
        v_err := 'Opening already applied for product';
        v_ok := false;
      ELSE
        v_have := v_qty;
        v_val := round(v_qty * v_unit, 6);
      END IF;
    ELSIF v_kind = 'purchase' THEN
      IF v_pid IS NULL OR v_qty <= 0 OR v_unit IS NULL OR v_unit < 0 THEN
        v_status := 'needs_clarification';
        v_err := 'Purchase requires qty and unit_cost';
        v_ok := false;
      ELSE
        v_have := v_have + v_qty;
        v_val := v_val + round(v_qty * v_unit, 6);
      END IF;
    ELSIF v_kind = 'inbound' THEN
      IF v_pid IS NULL OR v_amt <= 0 THEN
        v_status := 'needs_clarification';
        v_err := 'Inbound cost requires product and amount';
        v_ok := false;
      ELSIF v_have <= 0 THEN
        v_status := 'needs_clarification';
        v_err := 'Inbound cost with zero qty cannot be allocated';
        v_ok := false;
      ELSE
        v_val := v_val + v_amt;
      END IF;
    ELSIF v_kind IN ('sale', 'return_out', 'loss', 'shortage') THEN
      IF v_pid IS NULL OR v_qty <= 0 THEN
        v_status := 'error';
        v_err := 'Sale/loss requires product and qty';
        v_ok := false;
      ELSIF v_have + 0.0005 < v_qty THEN
        v_status := 'error';
        v_err := 'Insufficient qty for historical cost';
        v_ok := false;
      ELSIF v_have <= 0 THEN
        v_status := 'needs_clarification';
        v_err := 'No stock to compute WAC';
        v_ok := false;
      ELSE
        v_snap := round(v_val / v_have, 6);
        v_have := v_have - v_qty;
        v_val := round(v_val - v_snap * v_qty, 6);
        IF v_have = 0 THEN
          v_val := 0;
        END IF;
        IF v_kind = 'sale' AND COALESCE(v_op->>'external_id', '') <> '' THEN
          v_sales := v_sales || jsonb_build_object(v_op->>'external_id', v_snap);
        END IF;
      END IF;
    ELSIF v_kind IN ('cancel', 'return') THEN
      v_snap := COALESCE((v_op->>'cost_price_snapshot')::numeric, (v_sales ->> (v_op->>'sale_external_id'))::numeric);
      IF v_pid IS NULL OR v_qty <= 0 OR v_snap IS NULL THEN
        v_status := 'needs_clarification';
        v_err := 'Cancel/return requires snapshot from the original sale';
        v_ok := false;
      ELSE
        v_have := v_have + v_qty;
        v_val := v_val + round(v_snap * v_qty, 6);
      END IF;
    ELSIF v_kind = 'transfer' THEN
      NULL;
    ELSE
      v_status := 'error';
      v_err := 'Unknown cost op kind';
      v_ok := false;
    END IF;

    IF v_pid IS NOT NULL AND v_kind <> 'transfer' AND v_status = 'ok' THEN
      v_state := v_state || jsonb_build_object(
        v_pid::text, jsonb_build_object('qty', v_have, 'value', v_val)
      );
    END IF;

    v_out := v_out || jsonb_build_array(v_op || jsonb_build_object(
      'status', v_status,
      'error', v_err,
      'cost_price_snapshot', v_snap,
      'qty_after', v_have,
      'value_after', v_val,
      'unit_after', CASE WHEN v_have > 0 THEN round(v_val / v_have, 6) ELSE NULL END
    ));
  END LOOP;

  FOR v_key IN SELECT jsonb_object_keys(v_state)
  LOOP
    v_row := v_state -> v_key;
    v_have := (v_row->>'qty')::numeric;
    v_val := (v_row->>'value')::numeric;
    v_ending := v_ending || jsonb_build_array(jsonb_build_object(
      'product_id', v_key,
      'qty', v_have,
      'value', v_val,
      'unit_cost', CASE WHEN v_have > 0 THEN round(v_val / v_have, 6) ELSE NULL END
    ));
  END LOOP;

  RETURN jsonb_build_object(
    'ok', v_ok,
    'actor_id', v_uid,
    'events', v_out,
    'ending', v_ending
  );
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
  v_lost numeric(12,3);
  v_recv numeric(12,3);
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
    v_lost := round(COALESCE((v_item->>'qty_lost')::numeric, 0), 3);
    IF v_lost < 0 OR v_lost > v_qty THEN
      RAISE EXCEPTION 'Invalid transfer shortage';
    END IF;
    v_recv := v_qty - v_lost;
    INSERT INTO public.stock_transfer_items (transfer_id, product_id, qty_sent, qty_received, qty_lost, qty_returned)
    VALUES (v_id, v_pid, v_qty, v_recv, v_lost, 0);
    PERFORM public.inventory_deduct_available(p_from_city_id, v_pid, v_qty);
    IF v_recv > 0 THEN
      PERFORM public.inventory_add_physical(p_to_city_id, v_pid, v_recv);
    END IF;
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, transfer_id, created_by, created_at)
    VALUES (p_from_city_id, v_pid, 'transfer_out', -v_qty, v_id, v_uid, p_moved_at);
    IF v_recv > 0 THEN
      INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, transfer_id, created_by, created_at)
      VALUES (p_to_city_id, v_pid, 'transfer_in', v_recv, v_id, v_uid, p_moved_at);
    END IF;
  END LOOP;
  RETURN public.historical_import_remember('transfer', btrim(p_external_id), v_hash, v_id, jsonb_build_object('transfer_id', v_id), v_uid);
END;
$$;

DROP FUNCTION IF EXISTS public.admin_import_historical_expense(text, uuid, date, text, numeric, uuid, text);

CREATE OR REPLACE FUNCTION public.admin_import_historical_expense(
  p_external_id text,
  p_operation_id uuid,
  p_expense_date date,
  p_category text,
  p_amount numeric,
  p_city_id uuid DEFAULT NULL,
  p_comment text DEFAULT NULL,
  p_paid_at date DEFAULT NULL,
  p_period_start date DEFAULT NULL,
  p_period_end date DEFAULT NULL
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
  v_hash := md5(p_operation_id::text || p_expense_date::text || p_category || p_amount::text || coalesce(p_period_start::text,'') || coalesce(p_period_end::text,''));
  IF EXISTS (SELECT 1 FROM public.historical_import_keys WHERE kind='expense' AND external_id = btrim(p_external_id)) THEN
    RETURN public.historical_import_remember('expense', btrim(p_external_id), v_hash, p_operation_id, NULL, v_uid);
  END IF;
  v_row := public.admin_finance_expense_create(
    p_operation_id, p_expense_date, p_category, p_amount, p_city_id,
    COALESCE(p_comment, '[historical-import]'),
    p_paid_at, p_period_start, p_period_end, false, NULL
  );
  RETURN public.historical_import_remember('expense', btrim(p_external_id), v_hash, p_operation_id, v_row, v_uid);
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_historical_cost_preview(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_import_historical_transfer(text, uuid, uuid, timestamptz, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_import_historical_expense(text, uuid, date, text, numeric, uuid, text, date, date, date) TO authenticated;

COMMIT;
