-- 5.21E-B6.5: WAC mutation grant (not client GUC) + adjust zero-value confirm.
-- Does not activate WAC. Does not run opening. Do not apply Production until allowed.

BEGIN;

CREATE TABLE IF NOT EXISTS public.wac_mutation_grant (
  backend_pid integer NOT NULL,
  txid bigint NOT NULL,
  stmt_ts timestamptz NOT NULL,
  op text NOT NULL,
  product_ids uuid[] NOT NULL DEFAULT '{}',
  PRIMARY KEY (backend_pid, txid)
);

REVOKE ALL ON TABLE public.wac_mutation_grant FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wac_classified_op()
RETURNS text
LANGUAGE plpgsql
VOLATILE
SET search_path = public
AS $$
DECLARE
  v_op text;
BEGIN
  SELECT g.op
    INTO v_op
  FROM public.wac_mutation_grant g
  WHERE g.backend_pid = pg_backend_pid()
    AND g.txid = txid_current()
    AND g.stmt_ts = statement_timestamp();
  RETURN NULLIF(btrim(COALESCE(v_op, '')), '');
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_grant_allows_product(p_product_id uuid)
RETURNS boolean
LANGUAGE plpgsql
VOLATILE
SET search_path = public
AS $$
DECLARE
  v_ids uuid[];
BEGIN
  IF p_product_id IS NULL THEN
    RETURN false;
  END IF;
  SELECT g.product_ids
    INTO v_ids
  FROM public.wac_mutation_grant g
  WHERE g.backend_pid = pg_backend_pid()
    AND g.txid = txid_current()
    AND g.stmt_ts = statement_timestamp();
  IF v_ids IS NULL THEN
    RETURN false;
  END IF;
  RETURN p_product_id = ANY (v_ids);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_enter_stock_op(p_op text, p_ids uuid[])
RETURNS void
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_ids uuid[];
BEGIN
  IF COALESCE(p_op, '') = '' THEN
    RAISE EXCEPTION 'WAC stock mutation requires classified op';
  END IF;
  SELECT COALESCE(array_agg(DISTINCT x ORDER BY x), ARRAY[]::uuid[])
    INTO v_ids
  FROM unnest(COALESCE(p_ids, ARRAY[]::uuid[])) AS x
  WHERE x IS NOT NULL;
  INSERT INTO public.wac_mutation_grant (backend_pid, txid, stmt_ts, op, product_ids)
  VALUES (pg_backend_pid(), txid_current(), statement_timestamp(), p_op, v_ids)
  ON CONFLICT (backend_pid, txid) DO UPDATE
    SET stmt_ts = EXCLUDED.stmt_ts,
        op = EXCLUDED.op,
        product_ids = EXCLUDED.product_ids;
  PERFORM set_config('wac.op', '', true);
  PERFORM public.wac_lock_for_stock(v_ids);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_leave_stock_op()
RETURNS void
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  DELETE FROM public.wac_mutation_grant
  WHERE backend_pid = pg_backend_pid()
    AND txid = txid_current();
  PERFORM set_config('wac.op', '', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_guard_inventory_qty()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_op text;
  v_pid uuid;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.wac_system_state s WHERE s.id = true AND s.status = 'active'
  ) THEN
    RETURN COALESCE(NEW, OLD);
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.qty_on_hand IS NOT DISTINCT FROM OLD.qty_on_hand THEN
    RETURN NEW;
  END IF;
  v_op := public.wac_classified_op();
  IF v_op IS NULL THEN
    RAISE EXCEPTION 'WAC stock mutation requires classified op';
  END IF;
  v_pid := COALESCE(NEW.product_id, OLD.product_id);
  IF NOT public.wac_grant_allows_product(v_pid) THEN
    RAISE EXCEPTION 'WAC stock mutation product is not in classified op';
  END IF;
  IF TG_OP = 'UPDATE'
     AND NEW.qty_on_hand > OLD.qty_on_hand
     AND v_op = 'restock_legacy' THEN
    RAISE EXCEPTION 'WAC active: use purchase lot receive, not restock';
  END IF;
  RETURN COALESCE(NEW, OLD);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_guard_transfer_qty()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_pid uuid;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.wac_system_state s WHERE s.id = true AND s.status = 'active'
  ) THEN
    RETURN COALESCE(NEW, OLD);
  END IF;
  IF TG_OP = 'UPDATE'
     AND NEW.qty_sent IS NOT DISTINCT FROM OLD.qty_sent
     AND NEW.qty_received IS NOT DISTINCT FROM OLD.qty_received
     AND NEW.qty_lost IS NOT DISTINCT FROM OLD.qty_lost
     AND NEW.qty_returned IS NOT DISTINCT FROM OLD.qty_returned THEN
    RETURN NEW;
  END IF;
  IF public.wac_classified_op() IS NULL THEN
    RAISE EXCEPTION 'WAC stock mutation requires classified op';
  END IF;
  v_pid := COALESCE(NEW.product_id, OLD.product_id);
  IF NOT public.wac_grant_allows_product(v_pid) THEN
    RAISE EXCEPTION 'WAC stock mutation product is not in classified op';
  END IF;
  RETURN COALESCE(NEW, OLD);
END;
$$;

DROP FUNCTION IF EXISTS public.admin_wac_inventory_adjust(uuid, uuid, uuid, numeric, text, numeric);

CREATE OR REPLACE FUNCTION public.admin_wac_inventory_adjust(
  p_operation_id uuid,
  p_city_id uuid,
  p_product_id uuid,
  p_new_qty numeric,
  p_reason text,
  p_value_delta numeric,
  p_confirm_zero_value boolean DEFAULT false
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
  SELECT inventory_value + p_value_delta
    INTO v_new_val
  FROM public.product_cost_ledger
  WHERE product_id = p_product_id;
  IF v_new_val IS NULL OR v_new_val < 0 THEN
    PERFORM public.wac_leave_stock_op();
    RAISE EXCEPTION 'adjust would make inventory_value negative';
  END IF;
  UPDATE public.product_cost_ledger
  SET inventory_value = v_new_val, updated_at = now()
  WHERE product_id = p_product_id;
  INSERT INTO public.product_cost_events (
    product_id, event_type, qty, value_delta, operation_id, actor_id, note
  ) VALUES (
    p_product_id, 'adjust', v_delta, p_value_delta, p_operation_id, v_admin, p_reason
  );
  v_out := jsonb_build_object(
    'qty_on_hand', v_new,
    'qty_delta', v_delta,
    'value_delta', p_value_delta,
    'reason', p_reason,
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

CREATE OR REPLACE FUNCTION public.confirm_order(payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_id uuid;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_id := public.confirm_order__session_body(payload);
  PERFORM public.wac_leave_stock_op();
  RETURN v_id;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.fulfill_preorder(p_order_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  PERFORM public.assert_active_auth_session();
  PERFORM public.fulfill_preorder__session_body(p_order_id);
  PERFORM public.wac_leave_stock_op();
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_order_report(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_out := public.apply_order_cancel_report(p_order_id, NULL);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_stock_transfer(p_operation_id uuid, p_from_city_id uuid, p_to_city_id uuid, p_items jsonb, p_comment text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_out := public.create_stock_transfer__session_body(p_operation_id, p_from_city_id, p_to_city_id, p_items, p_comment);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.receive_stock_transfer(p_operation_id uuid, p_transfer_id uuid, p_items jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_out := public.receive_stock_transfer__session_body(p_operation_id, p_transfer_id, p_items);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_stock_transfer(p_operation_id uuid, p_transfer_id uuid, p_reason text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_out := public.cancel_stock_transfer__session_body(p_operation_id, p_transfer_id, p_reason);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.write_off_stock_transfer_shortage(p_operation_id uuid, p_transfer_id uuid, p_items jsonb, p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_out := public.write_off_stock_transfer_shortage__session_body(p_operation_id, p_transfer_id, p_items, p_reason);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_seller_goods_issue(
  p_operation_id uuid, p_seller_id uuid, p_city_id uuid, p_items jsonb, p_comment text DEFAULT NULL, p_accrued_at timestamptz DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
SET row_security TO 'off'
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_out := public.admin_seller_goods_issue_post(p_operation_id, p_seller_id, p_city_id, p_items, p_comment, 'settlement', p_accrued_at);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_seller_goods_return(p_operation_id uuid, p_issue_id uuid, p_received boolean, p_comment text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
SET row_security TO 'off'
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_out := public.admin_seller_goods_return__session_body(p_operation_id, p_issue_id, p_received, p_comment);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.apply_inventory_restock(p_operation_id uuid, p_city_id uuid, p_product_id uuid, p_qty numeric)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_out := public.apply_inventory_restock__session_body(p_operation_id, p_city_id, p_product_id, p_qty);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_seller_goods_advance(
  p_operation_id uuid, p_seller_id uuid, p_city_id uuid, p_items jsonb, p_comment text DEFAULT NULL, p_accrued_at timestamptz DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
SET row_security TO 'off'
AS $$
DECLARE
  v_out jsonb;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_out := public.admin_seller_goods_issue_post(p_operation_id, p_seller_id, p_city_id, p_items, p_comment, 'advance', p_accrued_at);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_purchase_lot_receive(p_lot_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_admin uuid;
  v_status text;
  v_out jsonb;
BEGIN
  v_admin := public.wac_require_active_admin();
  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  IF v_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'WAC receive blocked until activation';
  END IF;
  v_out := public.wac_receive_lot_apply(p_lot_id, v_admin);
  PERFORM public.wac_leave_stock_op();
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    PERFORM public.wac_leave_stock_op();
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.wac_classified_op() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_grant_allows_product(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_enter_stock_op(text, uuid[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_leave_stock_op() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_guard_inventory_qty() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_guard_transfer_qty() FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_wac_inventory_adjust(uuid, uuid, uuid, numeric, text, numeric, boolean) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_inventory_adjust(uuid, uuid, uuid, numeric, text, numeric, boolean) TO authenticated;

REVOKE ALL ON FUNCTION public.confirm_order(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_order(jsonb) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fulfill_preorder(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fulfill_preorder(uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.cancel_order_report(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_order_report(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_stock_transfer(uuid, uuid, uuid, jsonb, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.receive_stock_transfer(uuid, uuid, jsonb) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_stock_transfer(uuid, uuid, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.write_off_stock_transfer_shortage(uuid, uuid, jsonb, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_seller_goods_issue(uuid, uuid, uuid, jsonb, text, timestamptz) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_seller_goods_return(uuid, uuid, boolean, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_purchase_lot_receive(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_inventory_restock(uuid, uuid, uuid, numeric) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_seller_goods_advance(uuid, uuid, uuid, jsonb, text, timestamptz) TO authenticated, service_role;

DO $wrap$
BEGIN
  IF pg_get_functiondef(to_regprocedure('public.confirm_order(jsonb)'))
     NOT LIKE '%assert_active_auth_session%' THEN
    RAISE EXCEPTION 'B6.5 abort: confirm wrapper missing session assert';
  END IF;
  IF pg_get_functiondef(to_regprocedure('public.confirm_order(jsonb)'))
     NOT LIKE '%wac_leave_stock_op%' THEN
    RAISE EXCEPTION 'B6.5 abort: confirm wrapper must leave grant';
  END IF;
  IF pg_get_functiondef(to_regprocedure('public.confirm_order(jsonb)'))
     LIKE '%wac_ledger_consume%' THEN
    RAISE EXCEPTION 'B6.5 abort: consume must stay in session body';
  END IF;
  IF pg_get_functiondef(to_regprocedure('public.wac_classified_op()'))
     LIKE '%current_setting%' THEN
    RAISE EXCEPTION 'B6.5 abort: classified op must not trust GUC';
  END IF;
END
$wrap$;

COMMIT;
