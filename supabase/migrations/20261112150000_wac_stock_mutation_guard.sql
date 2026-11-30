-- 5.21E-B5: catalog + WAC-active circuit breaker for stock qty.
-- Does not rewrite confirm_order, fulfill, cancel, transfer, restock, shortage, goods issue.
-- Does not activate WAC, does not run opening, does not change qty while preparing.
-- Do not apply until explicitly allowed.

BEGIN;

CREATE OR REPLACE FUNCTION public.wac_lock_for_stock(p_ids uuid[])
RETURNS void
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  -- Protocol: product_id ASC via wac_lock_product, then callers may take inventory_lock_sku.
  PERFORM public.wac_lock_products(p_ids);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_classified_op()
RETURNS text
LANGUAGE sql
STABLE
AS $$
  SELECT NULLIF(btrim(COALESCE(current_setting('wac.op', true), '')), '');
$$;

CREATE OR REPLACE FUNCTION public.wac_guard_inventory_qty()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.wac_system_state s WHERE s.id = true AND s.status = 'active'
  ) THEN
    RETURN COALESCE(NEW, OLD);
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.qty_on_hand IS NOT DISTINCT FROM OLD.qty_on_hand THEN
    RETURN NEW;
  END IF;
  IF public.wac_classified_op() IS NULL THEN
    RAISE EXCEPTION 'WAC stock mutation requires classified op';
  END IF;
  IF TG_OP = 'UPDATE'
     AND NEW.qty_on_hand > OLD.qty_on_hand
     AND public.wac_classified_op() = 'restock_legacy' THEN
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
  RETURN COALESCE(NEW, OLD);
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.inventory') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS wac_guard_inventory_qty ON public.inventory;
    CREATE TRIGGER wac_guard_inventory_qty
      BEFORE INSERT OR UPDATE OF qty_on_hand ON public.inventory
      FOR EACH ROW EXECUTE FUNCTION public.wac_guard_inventory_qty();
  END IF;
  IF to_regclass('public.stock_transfer_items') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS wac_guard_transfer_qty ON public.stock_transfer_items;
    CREATE TRIGGER wac_guard_transfer_qty
      BEFORE INSERT OR UPDATE ON public.stock_transfer_items
      FOR EACH ROW EXECUTE FUNCTION public.wac_guard_transfer_qty();
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.admin_wac_stock_mutation_catalog()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
BEGIN
  PERFORM public.wac_require_active_admin();
  RETURN jsonb_build_object(
    'lock_protocol', jsonb_build_array(
      'wac_lock_product sorted by product_id',
      'inventory_lock_sku(city, product)',
      'FOR UPDATE inventory row'
    ),
    'preparing_keeps_production_behavior', true,
    'restock_type_trigger_is_not_enough', true,
    'bypasses', jsonb_build_array(
      'inventory_add_physical',
      'inventory_set_physical',
      'apply_inventory_adjust',
      'admin_seller_goods_return',
      'service_role table write'
    ),
    'paths', jsonb_build_array(
      'purchase:wac_receive_lot_apply,admin_purchase_lot_receive',
      'restock_legacy:apply_inventory_restock,apply_inventory_restock__session_body,inventory_add_physical',
      'adjust:apply_inventory_adjust,apply_inventory_adjust__session_body,inventory_set_physical',
      'sale:confirm_order,confirm_order__session_body,inventory_deduct_available',
      'preorder_reserve:inventory_reserve_up_to,inventory_allocate_pending_preorders',
      'preorder_fulfill:fulfill_preorder,fulfill_preorder__session_body,inventory_fulfill_sku',
      'sale_cancel:apply_order_cancel,apply_order_cancel_report,cancel_order,inventory_release_reserve',
      'goods_issue:admin_seller_goods_issue,admin_seller_goods_issue_post,admin_seller_goods_advance',
      'goods_return:admin_seller_goods_return,admin_seller_goods_return__session_body',
      'transfer_send:create_stock_transfer,create_stock_transfer__session_body',
      'transfer_receive:receive_stock_transfer,receive_stock_transfer__session_body',
      'transfer_shortage:write_off_stock_transfer_shortage',
      'transfer_cancel:cancel_stock_transfer,cancel_stock_transfer__session_body',
      'opening:admin_wac_opening_apply',
      'direct_sql:service_role,table owner,postgres'
    )
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_wac_inventory_adjust(
  p_operation_id uuid,
  p_city_id uuid,
  p_product_id uuid,
  p_new_qty numeric,
  p_reason text,
  p_value_delta numeric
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
  PERFORM public.wac_lock_for_stock(ARRAY[p_product_id]);
  PERFORM set_config('wac.op', 'adjust', true);

  SELECT qty_on_hand INTO v_old
  FROM public.inventory
  WHERE city_id = p_city_id AND product_id = p_product_id
  FOR UPDATE;
  IF v_old IS NULL THEN
    RAISE EXCEPTION 'Inventory row not found';
  END IF;
  v_delta := v_new - v_old;
  UPDATE public.inventory
  SET qty_on_hand = v_new, updated_at = now()
  WHERE city_id = p_city_id AND product_id = p_product_id;

  INSERT INTO public.product_cost_ledger (product_id, inventory_value, updated_at)
  VALUES (p_product_id, 0, now())
  ON CONFLICT (product_id) DO NOTHING;
  UPDATE public.product_cost_ledger
  SET inventory_value = inventory_value + p_value_delta, updated_at = now()
  WHERE product_id = p_product_id;
  IF (SELECT inventory_value FROM public.product_cost_ledger WHERE product_id = p_product_id) < 0 THEN
    RAISE EXCEPTION 'adjust would make inventory_value negative';
  END IF;
  INSERT INTO public.product_cost_events (
    product_id, event_type, qty, value_delta, operation_id, actor_id, note
  ) VALUES (
    p_product_id, 'adjust', v_delta, p_value_delta, p_operation_id, v_admin, p_reason
  );
  RETURN jsonb_build_object(
    'qty_on_hand', v_new,
    'qty_delta', v_delta,
    'value_delta', p_value_delta,
    'reason', p_reason
  );
END;
$$;

REVOKE ALL ON FUNCTION public.wac_lock_for_stock(uuid[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_classified_op() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_guard_inventory_qty() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_guard_transfer_qty() FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_wac_stock_mutation_catalog() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_wac_inventory_adjust(uuid, uuid, uuid, numeric, text, numeric) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_stock_mutation_catalog() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_wac_inventory_adjust(uuid, uuid, uuid, numeric, text, numeric) TO authenticated;

COMMIT;
