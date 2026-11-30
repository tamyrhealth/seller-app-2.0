-- 5.21E-B6.3: WAC cancel, goods issue/return, transfers, shortage.
-- Does not REPLACE Phase 2 wrappers. Does not activate WAC. Does not run opening.
-- preparing keeps 5.20.2B qty/snapshot behavior. Do not apply Production until allowed.

BEGIN;

CREATE OR REPLACE FUNCTION public.apply_order_cancel_report(p_order_id uuid, p_reason text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
  v_can_cancel_orders boolean := false;
  v_order record;
  v_item record;
  v_pid uuid;
  v_need numeric;
  v_should_return boolean;
  v_items jsonb := '[]'::jsonb;
  v_wac boolean;
  v_ids uuid[];
  v_snap numeric;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  SELECT
    id, city_id, status, seller_id, order_number, created_at,
    COALESCE(is_preorder, false) AS is_preorder,
    COALESCE(is_debt, false) AS is_debt,
    preorder_status,
    fulfilled_at
  INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF v_order.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  SELECT role, COALESCE(can_cancel_orders, false)
    INTO v_role, v_can_cancel_orders
  FROM public.profiles
  WHERE id = v_uid;

  IF v_role = 'admin' THEN
    NULL;
  ELSIF v_role = 'manager' THEN
    IF v_can_cancel_orders IS NOT TRUE THEN
      RAISE EXCEPTION 'Cancel permission denied';
    END IF;
  ELSIF v_role = 'seller' AND v_order.seller_id = v_uid THEN
    NULL;
  ELSE
    RAISE EXCEPTION 'Not allowed to cancel this order';
  END IF;

  IF v_order.status IN ('canceled', 'cancelled') THEN
    PERFORM public.log_order_action(
      'order_cancel',
      p_order_id,
      jsonb_build_object(
        'order_number', v_order.order_number,
        'already_canceled', true,
        'returned_stock', false,
        'actor_role', v_role
      )
    );
    RETURN jsonb_build_object(
      'ok', true,
      'already_canceled', true,
      'returned_stock', false,
      'order_number', v_order.order_number
    );
  END IF;

  IF v_order.is_preorder AND v_order.preorder_status = 'cancelled' THEN
    UPDATE public.orders
    SET status = 'canceled', cancelled_at = COALESCE(cancelled_at, now()), updated_at = now()
    WHERE id = p_order_id AND status IS DISTINCT FROM 'canceled';
    PERFORM public.log_order_action(
      'order_cancel',
      p_order_id,
      jsonb_build_object(
        'order_number', v_order.order_number,
        'already_canceled', true,
        'returned_stock', false,
        'actor_role', v_role,
        'was_preorder', true
      )
    );
    RETURN jsonb_build_object(
      'ok', true,
      'already_canceled', true,
      'returned_stock', false,
      'order_number', v_order.order_number
    );
  END IF;

  IF v_role = 'seller' AND v_order.created_at < now() - interval '10 minutes' THEN
    RAISE EXCEPTION 'Cannot cancel order after 10 minutes';
  END IF;

  v_should_return :=
    (NOT v_order.is_preorder)
    OR (v_order.preorder_status = 'fulfilled');

  SELECT COALESCE(array_agg(d.pid ORDER BY d.pid), ARRAY[]::uuid[])
    INTO v_ids
  FROM (
    SELECT DISTINCT product_id AS pid FROM public.order_items WHERE order_id = p_order_id
  ) d;

  v_wac := public.wac_system_is_active();
  IF v_wac THEN
    IF v_should_return THEN
      PERFORM public.wac_enter_stock_op('sale_cancel', v_ids);
    ELSE
      PERFORM public.wac_enter_stock_op('preorder_reserve', v_ids);
    END IF;
  END IF;

  FOR v_pid IN
    SELECT DISTINCT product_id FROM public.order_items WHERE order_id = p_order_id ORDER BY 1
  LOOP
    PERFORM public.inventory_lock_sku(v_order.city_id, v_pid);
  END LOOP;

  IF v_order.is_preorder AND v_order.preorder_status IS DISTINCT FROM 'fulfilled' THEN
    FOR v_item IN
      SELECT product_id, COALESCE(qty_reserved, 0) AS qty_reserved
      FROM public.order_items
      WHERE order_id = p_order_id
      ORDER BY product_id, id
    LOOP
      PERFORM public.inventory_release_reserve(v_order.city_id, v_item.product_id, v_item.qty_reserved);
    END LOOP;
    UPDATE public.order_items SET qty_reserved = 0 WHERE order_id = p_order_id;
  END IF;

  SELECT COALESCE(
    jsonb_agg(jsonb_build_object(
      'product_id', product_id,
      'qty', qty,
      'name', product_name_snapshot
    )),
    '[]'::jsonb
  )
  INTO v_items
  FROM public.order_items
  WHERE order_id = p_order_id;

  IF v_should_return THEN
    FOR v_pid, v_need, v_snap IN
      SELECT product_id,
             SUM(qty),
             CASE WHEN SUM(qty) > 0
               THEN round(SUM(qty * COALESCE(cost_price_snapshot, 0)) / SUM(qty), 6)
               ELSE 0 END
      FROM public.order_items
      WHERE order_id = p_order_id
      GROUP BY 1
      ORDER BY 1
    LOOP
      PERFORM 1 FROM public.inventory
      WHERE city_id = v_order.city_id AND product_id = v_pid
      FOR UPDATE;
      PERFORM public.inventory_add_physical(v_order.city_id, v_pid, v_need);
      IF v_wac THEN
        PERFORM public.wac_ledger_restore(
          v_pid, v_need, v_snap, 'cancel_restore', p_order_id, v_uid, p_order_id, NULL, 'cancel'
        );
      END IF;
    END LOOP;

    FOR v_item IN
      SELECT product_id, qty FROM public.order_items WHERE order_id = p_order_id
    LOOP
      INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, order_id, created_by)
      VALUES (v_order.city_id, v_item.product_id, 'cancel_sale', v_item.qty, p_order_id, auth.uid());
    END LOOP;
  END IF;

  UPDATE public.orders
  SET
    status = 'canceled',
    cancelled_at = now(),
    cancelled_reason = NULLIF(btrim(COALESCE(p_reason, '')), ''),
    updated_at = now(),
    preorder_status = CASE WHEN v_order.is_preorder THEN 'cancelled' ELSE preorder_status END,
    fulfilled_at = CASE WHEN v_order.is_preorder THEN NULL ELSE fulfilled_at END,
    debt_paid_at = CASE WHEN v_order.is_debt THEN NULL ELSE debt_paid_at END
  WHERE id = p_order_id;

  PERFORM public.log_order_action(
    'order_cancel',
    p_order_id,
    jsonb_build_object(
      'order_number', v_order.order_number,
      'reason', NULLIF(btrim(COALESCE(p_reason, '')), ''),
      'returned_stock', v_should_return,
      'was_preorder', v_order.is_preorder,
      'was_fulfilled', v_order.preorder_status = 'fulfilled',
      'actor_role', v_role,
      'items', v_items
    )
  );

  RETURN jsonb_build_object(
    'ok', true,
    'already_canceled', false,
    'returned_stock', v_should_return,
    'order_number', v_order.order_number
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.apply_inventory_restock__session_body(p_operation_id uuid, p_city_id uuid, p_product_id uuid, p_qty numeric) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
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
  PERFORM public.inventory_lock_sku(p_city_id, p_product_id);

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

  IF public.wac_system_is_active() THEN
    PERFORM public.wac_enter_stock_op('restock_legacy', ARRAY[p_product_id]);
  END IF;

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
    SELECT pr.cost_price INTO v_cost
    FROM public.products pr
    WHERE pr.id = v_pid
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Product not found %', v_pid;
    END IF;
    IF v_cost IS NULL THEN
      RAISE EXCEPTION 'Product cost is required';
    END IF;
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

CREATE OR REPLACE FUNCTION public.admin_seller_goods_return__session_body(p_operation_id uuid, p_issue_id uuid, p_received boolean, p_comment text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    SET row_security TO 'off'
    AS $$
DECLARE
  v_uid uuid;
  v_comment text;
  v_orig public.seller_goods_issues%ROWTYPE;
  v_existing public.seller_goods_issues%ROWTYPE;
  v_return_id uuid;
  v_ledger public.seller_ledger%ROWTYPE;
  v_pid uuid;
  v_qty numeric(12,3);
  v_unit numeric(12,2);
  v_line numeric(12,2);
  v_cost numeric(12,2);
  v_wac boolean;
  v_ids uuid[];
BEGIN
  v_uid := public.seller_commission_require_active_admin();
  IF p_operation_id IS NULL OR p_issue_id IS NULL THEN
    RAISE EXCEPTION 'Invalid seller goods return payload';
  END IF;
  IF p_received IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'Physical receipt must be confirmed';
  END IF;
  v_comment := NULLIF(btrim(COALESCE(p_comment, '')), '');

  PERFORM pg_advisory_xact_lock(51730611, hashtext(p_operation_id::text));

  SELECT * INTO v_orig FROM public.seller_goods_issues WHERE id = p_issue_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Goods issue not found';
  END IF;
  PERFORM pg_advisory_xact_lock(51730312, hashtext(v_orig.seller_id::text));

  SELECT * INTO v_orig
  FROM public.seller_goods_issues
  WHERE id = p_issue_id
  FOR UPDATE;

  SELECT * INTO v_existing
  FROM public.seller_goods_issues
  WHERE operation_id = p_operation_id;
  IF FOUND THEN
    IF v_existing.reversal_of IS DISTINCT FROM p_issue_id
       OR v_existing.actor_id IS DISTINCT FROM v_uid
       OR v_existing.comment IS DISTINCT FROM v_comment THEN
      RAISE EXCEPTION 'Idempotency key reused with a different payload';
    END IF;
    RETURN public.seller_goods_issue_to_json(v_existing.id);
  END IF;

  IF v_orig.reversal_of IS NOT NULL THEN
    RAISE EXCEPTION 'Cannot return a goods return document';
  END IF;
  IF v_orig.reversed_at IS NOT NULL THEN
    RAISE EXCEPTION 'Goods issue already returned';
  END IF;
  IF v_orig.ledger_id IS NULL THEN
    RAISE EXCEPTION 'Goods issue ledger is missing';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.seller_goods_issue_items WHERE issue_id = p_issue_id) THEN
    RAISE EXCEPTION 'Goods issue has no items to return';
  END IF;

  SELECT COALESCE(array_agg(d.pid ORDER BY d.pid), ARRAY[]::uuid[])
    INTO v_ids
  FROM (
    SELECT DISTINCT i.product_id AS pid
    FROM public.seller_goods_issue_items i
    WHERE i.issue_id = p_issue_id
  ) d;

  v_wac := public.wac_system_is_active();
  IF v_wac THEN
    PERFORM public.wac_enter_stock_op('goods_return', v_ids);
  END IF;

  FOR v_pid IN
    SELECT i.product_id FROM public.seller_goods_issue_items i
    WHERE i.issue_id = p_issue_id
    ORDER BY i.product_id
  LOOP
    PERFORM public.inventory_lock_sku(v_orig.city_id, v_pid);
  END LOOP;

  BEGIN
    INSERT INTO public.seller_goods_issues (
      operation_id, seller_id, city_id, credit_amount, actor_id, comment,
      issue_kind, reversal_of
    ) VALUES (
      p_operation_id, v_orig.seller_id, v_orig.city_id, v_orig.credit_amount, v_uid, v_comment,
      v_orig.issue_kind, p_issue_id
    )
    RETURNING id INTO v_return_id;
  EXCEPTION
    WHEN unique_violation THEN
      SELECT * INTO v_existing
      FROM public.seller_goods_issues
      WHERE operation_id = p_operation_id;
      IF FOUND THEN
        IF v_existing.reversal_of IS DISTINCT FROM p_issue_id
           OR v_existing.actor_id IS DISTINCT FROM v_uid
           OR v_existing.comment IS DISTINCT FROM v_comment THEN
          RAISE EXCEPTION 'Idempotency key reused with a different payload';
        END IF;
        RETURN public.seller_goods_issue_to_json(v_existing.id, true);
      END IF;
      IF EXISTS (
        SELECT 1 FROM public.seller_goods_issues WHERE reversal_of = p_issue_id
      ) THEN
        RAISE EXCEPTION 'Goods issue already returned';
      END IF;
      RAISE;
  END;

  FOR v_pid, v_qty, v_unit, v_line, v_cost IN
    SELECT i.product_id, i.qty, i.unit_credit_amount, i.line_credit_amount, i.cost_price_snapshot
    FROM public.seller_goods_issue_items i
    WHERE i.issue_id = p_issue_id
    ORDER BY i.product_id
  LOOP
    INSERT INTO public.seller_goods_issue_items (
      issue_id, product_id, qty, unit_credit_amount, line_credit_amount, cost_price_snapshot
    ) VALUES (
      v_return_id, v_pid, v_qty, v_unit, v_line, v_cost
    );
    PERFORM public.inventory_add_physical(v_orig.city_id, v_pid, v_qty);
    IF v_wac THEN
      IF v_cost IS NULL THEN
        RAISE EXCEPTION 'restore requires snapshot unit';
      END IF;
      PERFORM public.wac_ledger_restore(
        v_pid, v_qty, v_cost, 'goods_in', p_operation_id, v_uid, NULL, v_return_id, 'goods_in'
      );
    END IF;
    INSERT INTO public.inventory_movements (
      city_id, product_id, type, qty_delta, created_by, note
    ) VALUES (
      v_orig.city_id, v_pid, 'seller_goods_in', v_qty, v_uid,
      (SELECT issue_number FROM public.seller_goods_issues WHERE id = v_return_id)
    );
  END LOOP;

  v_ledger := public.seller_ledger_post_internal(
    p_operation_id,
    v_orig.seller_id,
    'goods_reversal',
    v_orig.credit_amount,
    NULL, NULL, NULL, NULL, NULL, NULL,
    false, v_orig.ledger_id, v_return_id, clock_timestamp(), v_uid, v_comment
  );

  UPDATE public.seller_goods_issues
  SET ledger_id = v_ledger.id
  WHERE id = v_return_id
    AND ledger_id IS NULL;

  UPDATE public.seller_goods_issues
  SET reversed_at = clock_timestamp()
  WHERE id = p_issue_id
    AND reversed_at IS NULL;

  RETURN public.seller_goods_issue_to_json(v_return_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.create_stock_transfer__session_body(p_operation_id uuid, p_from_city_id uuid, p_to_city_id uuid, p_items jsonb, p_comment text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_existing jsonb;
  v_fp text;
  v_id uuid;
  v_number text;
  v_pid uuid;
  v_need numeric;
  v_payload jsonb;
  v_ids uuid[];
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  PERFORM public.stock_transfer_require(false);
  IF p_operation_id IS NULL OR p_from_city_id IS NULL OR p_to_city_id IS NULL THEN
    RAISE EXCEPTION 'Invalid transfer payload';
  END IF;
  IF p_from_city_id = p_to_city_id THEN
    RAISE EXCEPTION 'Source and destination cities must differ';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.cities c WHERE c.id = p_from_city_id) THEN
    RAISE EXCEPTION 'Source city not found';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.cities c
    WHERE c.id = p_from_city_id AND COALESCE(c.is_active, true) IS TRUE
  ) THEN
    RAISE EXCEPTION 'Source city is inactive or not found';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.cities c WHERE c.id = p_to_city_id) THEN
    RAISE EXCEPTION 'Destination city not found';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.cities c
    WHERE c.id = p_to_city_id AND COALESCE(c.is_active, true) IS TRUE
  ) THEN
    RAISE EXCEPTION 'Destination city is inactive or not found';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'No items in transfer';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'product_id', s.product_id,
           'qty', s.qty
         ) ORDER BY s.product_id), '[]'::jsonb)
    INTO v_payload
  FROM (
    SELECT (e->>'product_id')::uuid AS product_id,
           round(SUM((e->>'qty')::numeric), 3) AS qty
    FROM jsonb_array_elements(p_items) e
    GROUP BY 1
  ) s;

  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_payload) e WHERE (e->>'qty')::numeric IS NULL OR (e->>'qty')::numeric <= 0) THEN
    RAISE EXCEPTION 'Invalid qty';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_payload) e
    WHERE NOT EXISTS (SELECT 1 FROM public.products p WHERE p.id = (e->>'product_id')::uuid)
  ) THEN
    RAISE EXCEPTION 'Unknown product';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_payload) e
    JOIN public.products p ON p.id = (e->>'product_id')::uuid
    WHERE p.is_active IS NOT TRUE
  ) THEN
    RAISE EXCEPTION 'Inactive product';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_payload) e
    JOIN public.products p ON p.id = (e->>'product_id')::uuid
    WHERE COALESCE(p.unit, '') IS DISTINCT FROM 'kg'
      AND (e->>'qty')::numeric <> trunc((e->>'qty')::numeric)
  ) THEN
    RAISE EXCEPTION 'Invalid qty';
  END IF;

  v_fp := public.stock_transfer_fingerprint(
    'create',
    jsonb_build_object(
      'from_city_id', p_from_city_id,
      'to_city_id', p_to_city_id,
      'comment', COALESCE(btrim(COALESCE(p_comment, '')), ''),
      'items', v_payload
    )
  );

  PERFORM pg_advisory_xact_lock(hashtext('client_op:' || v_uid::text), hashtext(p_operation_id::text));

  SELECT result INTO v_existing
  FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  IF v_existing IS NOT NULL THEN
    IF v_existing->>'fingerprint' IS DISTINCT FROM v_fp THEN
      RAISE EXCEPTION 'Idempotency key reused with a different payload';
    END IF;
    RETURN v_existing;
  END IF;

  SELECT COALESCE(array_agg((e->>'product_id')::uuid ORDER BY (e->>'product_id')::uuid), ARRAY[]::uuid[])
    INTO v_ids
  FROM jsonb_array_elements(v_payload) e;
  IF public.wac_system_is_active() THEN
    PERFORM public.wac_enter_stock_op('transfer_send', v_ids);
  END IF;

  FOR v_pid IN SELECT (e->>'product_id')::uuid FROM jsonb_array_elements(v_payload) e ORDER BY 1
  LOOP
    PERFORM public.inventory_lock_sku(p_from_city_id, v_pid);
  END LOOP;

  FOR v_pid, v_need IN
    SELECT (e->>'product_id')::uuid, (e->>'qty')::numeric
    FROM jsonb_array_elements(v_payload) e
    ORDER BY 1
  LOOP
    PERFORM public.inventory_deduct_available(p_from_city_id, v_pid, v_need);
  END LOOP;

  INSERT INTO public.stock_transfers (from_city_id, to_city_id, status, comment, created_by)
  VALUES (p_from_city_id, p_to_city_id, 'in_transit', NULLIF(btrim(COALESCE(p_comment, '')), ''), v_uid)
  RETURNING id, transfer_number INTO v_id, v_number;

  INSERT INTO public.stock_transfer_items (transfer_id, product_id, qty_sent)
  SELECT v_id, (e->>'product_id')::uuid, (e->>'qty')::numeric
  FROM jsonb_array_elements(v_payload) e;

  INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note, transfer_id)
  SELECT p_from_city_id, (e->>'product_id')::uuid, 'transfer_out', -(e->>'qty')::numeric, v_uid, v_number, v_id
  FROM jsonb_array_elements(v_payload) e;

  INSERT INTO public.stock_transfer_events (transfer_id, action, actor_id, details)
  VALUES (v_id, 'created', v_uid, jsonb_build_object('transfer_number', v_number, 'items', v_payload));

  v_existing := jsonb_build_object(
    'id', v_id,
    'transfer_number', v_number,
    'status', 'in_transit',
    'fingerprint', v_fp
  );

  INSERT INTO public.client_operations (actor_id, operation_id, operation_type, entity_type, entity_id, result)
  VALUES (v_uid, p_operation_id, 'stock_transfer_create', 'stock_transfer', v_id::text, v_existing)
  ON CONFLICT (actor_id, operation_id) DO NOTHING;

  SELECT result INTO v_existing FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  RETURN v_existing;
END;
$$;

CREATE OR REPLACE FUNCTION public.receive_stock_transfer__session_body(p_operation_id uuid, p_transfer_id uuid, p_items jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_existing jsonb;
  v_fp text;
  v_tr record;
  v_payload jsonb;
  v_pid uuid;
  v_add numeric;
  v_remain numeric;
  v_already numeric;
  v_inc numeric;
  v_applied boolean := false;
  v_status text;
  v_result jsonb;
  v_ids uuid[];
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  PERFORM public.stock_transfer_require(true);
  IF p_operation_id IS NULL OR p_transfer_id IS NULL THEN
    RAISE EXCEPTION 'Invalid receive payload';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'product_id', s.product_id,
           'qty', s.qty
         ) ORDER BY s.product_id), '[]'::jsonb)
    INTO v_payload
  FROM (
    SELECT (e->>'product_id')::uuid AS product_id,
           round(SUM(COALESCE(
             NULLIF(e->>'qty', '')::numeric,
             NULLIF(e->>'qty_received', '')::numeric,
             0
           )), 3) AS qty
    FROM jsonb_array_elements(COALESCE(p_items, '[]'::jsonb)) e
    GROUP BY 1
  ) s
  WHERE s.qty > 0;

  IF v_payload IS NULL OR v_payload = '[]'::jsonb THEN
    RAISE EXCEPTION 'No items in receive';
  END IF;

  v_fp := public.stock_transfer_fingerprint(
    'receive',
    jsonb_build_object('transfer_id', p_transfer_id, 'items', v_payload)
  );

  PERFORM pg_advisory_xact_lock(hashtext('client_op:' || v_uid::text), hashtext(p_operation_id::text));

  SELECT result INTO v_existing
  FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  IF v_existing IS NOT NULL THEN
    IF v_existing->>'fingerprint' IS DISTINCT FROM v_fp THEN
      RAISE EXCEPTION 'Idempotency key reused with a different payload';
    END IF;
    RETURN v_existing;
  END IF;

  SELECT * INTO v_tr FROM public.stock_transfers WHERE id = p_transfer_id FOR UPDATE;
  IF v_tr.id IS NULL THEN RAISE EXCEPTION 'Transfer not found'; END IF;
  PERFORM 1 FROM public.stock_transfer_items WHERE transfer_id = p_transfer_id ORDER BY product_id FOR UPDATE;
  IF v_tr.status = 'cancelled' THEN RAISE EXCEPTION 'Transfer is cancelled'; END IF;

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_payload) e
    WHERE NOT EXISTS (
      SELECT 1 FROM public.stock_transfer_items i
      WHERE i.transfer_id = p_transfer_id AND i.product_id = (e->>'product_id')::uuid
    )
  ) THEN
    RAISE EXCEPTION 'Unknown product in receive payload';
  END IF;

  SELECT COALESCE(SUM(public.stock_transfer_remaining(qty_sent, qty_received, qty_lost, qty_returned)), 0)
    INTO v_remain
  FROM public.stock_transfer_items
  WHERE transfer_id = p_transfer_id;

  IF v_remain <= 0 THEN
    v_result := jsonb_build_object(
      'id', v_tr.id,
      'transfer_number', v_tr.transfer_number,
      'status', v_tr.status,
      'fingerprint', v_fp
    );
    INSERT INTO public.client_operations (actor_id, operation_id, operation_type, entity_type, entity_id, result)
    VALUES (v_uid, p_operation_id, 'stock_transfer_receive', 'stock_transfer', v_tr.id::text, v_result)
    ON CONFLICT (actor_id, operation_id) DO NOTHING;
    SELECT result INTO v_existing FROM public.client_operations
    WHERE actor_id = v_uid AND operation_id = p_operation_id;
    RETURN v_existing;
  END IF;

  SELECT COALESCE(array_agg((e->>'product_id')::uuid ORDER BY (e->>'product_id')::uuid), ARRAY[]::uuid[])
    INTO v_ids
  FROM jsonb_array_elements(v_payload) e;
  IF public.wac_system_is_active() THEN
    PERFORM public.wac_enter_stock_op('transfer_receive', v_ids);
  END IF;

  FOR v_pid IN
    SELECT (e->>'product_id')::uuid FROM jsonb_array_elements(v_payload) e ORDER BY 1
  LOOP
    PERFORM public.inventory_lock_sku(v_tr.to_city_id, v_pid);
  END LOOP;

  FOR v_pid, v_add IN
    SELECT (e->>'product_id')::uuid, (e->>'qty')::numeric
    FROM jsonb_array_elements(v_payload) e
    ORDER BY 1
  LOOP
    SELECT public.stock_transfer_remaining(qty_sent, qty_received, qty_lost, qty_returned),
           COALESCE(qty_received, 0)
      INTO v_remain, v_already
    FROM public.stock_transfer_items
    WHERE transfer_id = p_transfer_id AND product_id = v_pid;
    IF v_add IS NULL OR v_add < 0 THEN RAISE EXCEPTION 'Invalid qty'; END IF;
    IF v_add > v_remain THEN
      v_inc := round(v_add - v_already, 3);
    ELSE
      v_inc := v_add;
    END IF;
    IF v_inc < 0 THEN RAISE EXCEPTION 'Invalid qty'; END IF;
    IF v_inc > v_remain THEN RAISE EXCEPTION 'Received qty exceeds remaining in transit'; END IF;
    IF v_inc = 0 THEN CONTINUE; END IF;

    UPDATE public.stock_transfer_items
    SET qty_received = COALESCE(qty_received, 0) + v_inc
    WHERE transfer_id = p_transfer_id AND product_id = v_pid;

    PERFORM public.inventory_add_physical(v_tr.to_city_id, v_pid, v_inc);
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note, transfer_id)
    VALUES (v_tr.to_city_id, v_pid, 'transfer_in', v_inc, v_uid, v_tr.transfer_number, v_tr.id);
    v_applied := true;
  END LOOP;

  IF NOT v_applied THEN
    v_result := jsonb_build_object(
      'id', v_tr.id,
      'transfer_number', v_tr.transfer_number,
      'status', v_tr.status,
      'fingerprint', v_fp
    );
    INSERT INTO public.client_operations (actor_id, operation_id, operation_type, entity_type, entity_id, result)
    VALUES (v_uid, p_operation_id, 'stock_transfer_receive', 'stock_transfer', v_tr.id::text, v_result)
    ON CONFLICT (actor_id, operation_id) DO NOTHING;
    SELECT result INTO v_existing FROM public.client_operations
    WHERE actor_id = v_uid AND operation_id = p_operation_id;
    RETURN v_existing;
  END IF;

  v_status := public.stock_transfer_close_status(p_transfer_id);
  UPDATE public.stock_transfers
  SET status = v_status,
      received_by = v_uid,
      received_at = now(),
      updated_at = now()
  WHERE id = p_transfer_id;

  INSERT INTO public.stock_transfer_events (transfer_id, action, actor_id, details)
  VALUES (p_transfer_id, 'received_partial', v_uid, jsonb_build_object('items', v_payload, 'status', v_status));

  v_result := jsonb_build_object(
    'id', p_transfer_id,
    'transfer_number', v_tr.transfer_number,
    'status', v_status,
    'fingerprint', v_fp
  );
  INSERT INTO public.client_operations (actor_id, operation_id, operation_type, entity_type, entity_id, result)
  VALUES (v_uid, p_operation_id, 'stock_transfer_receive', 'stock_transfer', p_transfer_id::text, v_result)
  ON CONFLICT (actor_id, operation_id) DO NOTHING;
  SELECT result INTO v_existing FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  RETURN v_existing;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_stock_transfer__session_body(p_operation_id uuid, p_transfer_id uuid, p_reason text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_existing jsonb;
  v_fp text;
  v_tr record;
  v_pid uuid;
  v_remain numeric;
  v_reason text;
  v_status text;
  v_result jsonb;
  v_returned jsonb := '[]'::jsonb;
  v_ids uuid[];
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  PERFORM public.stock_transfer_require(true);
  IF p_operation_id IS NULL OR p_transfer_id IS NULL THEN
    RAISE EXCEPTION 'Invalid cancel payload';
  END IF;
  v_reason := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_fp := public.stock_transfer_fingerprint(
    'cancel',
    jsonb_build_object('transfer_id', p_transfer_id, 'reason', COALESCE(v_reason, ''))
  );

  PERFORM pg_advisory_xact_lock(hashtext('client_op:' || v_uid::text), hashtext(p_operation_id::text));

  SELECT result INTO v_existing
  FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  IF v_existing IS NOT NULL THEN
    IF v_existing->>'fingerprint' IS DISTINCT FROM v_fp THEN
      RAISE EXCEPTION 'Idempotency key reused with a different payload';
    END IF;
    RETURN v_existing;
  END IF;

  SELECT * INTO v_tr FROM public.stock_transfers WHERE id = p_transfer_id FOR UPDATE;
  IF v_tr.id IS NULL THEN RAISE EXCEPTION 'Transfer not found'; END IF;
  PERFORM 1 FROM public.stock_transfer_items WHERE transfer_id = p_transfer_id ORDER BY product_id FOR UPDATE;

  SELECT COALESCE(SUM(public.stock_transfer_remaining(qty_sent, qty_received, qty_lost, qty_returned)), 0)
    INTO v_remain
  FROM public.stock_transfer_items
  WHERE transfer_id = p_transfer_id;

  IF v_tr.status = 'cancelled' OR v_remain <= 0 THEN
    IF v_remain <= 0 AND v_tr.status IS DISTINCT FROM 'cancelled' THEN
      RAISE EXCEPTION 'Received transfer cannot be cancelled';
    END IF;
    v_result := jsonb_build_object(
      'id', v_tr.id,
      'transfer_number', v_tr.transfer_number,
      'status', v_tr.status,
      'fingerprint', v_fp
    );
    INSERT INTO public.client_operations (actor_id, operation_id, operation_type, entity_type, entity_id, result)
    VALUES (v_uid, p_operation_id, 'stock_transfer_cancel', 'stock_transfer', v_tr.id::text, v_result)
    ON CONFLICT (actor_id, operation_id) DO NOTHING;
    SELECT result INTO v_existing FROM public.client_operations
    WHERE actor_id = v_uid AND operation_id = p_operation_id;
    RETURN v_existing;
  END IF;

  SELECT COALESCE(array_agg(product_id ORDER BY product_id), ARRAY[]::uuid[])
    INTO v_ids
  FROM public.stock_transfer_items
  WHERE transfer_id = p_transfer_id
    AND public.stock_transfer_remaining(qty_sent, qty_received, qty_lost, qty_returned) > 0;
  IF public.wac_system_is_active() THEN
    PERFORM public.wac_enter_stock_op('transfer_cancel', v_ids);
  END IF;

  FOR v_pid IN
    SELECT product_id FROM public.stock_transfer_items
    WHERE transfer_id = p_transfer_id
      AND public.stock_transfer_remaining(qty_sent, qty_received, qty_lost, qty_returned) > 0
    ORDER BY product_id
  LOOP
    PERFORM public.inventory_lock_sku(v_tr.from_city_id, v_pid);
  END LOOP;

  FOR v_pid, v_remain IN
    SELECT product_id, public.stock_transfer_remaining(qty_sent, qty_received, qty_lost, qty_returned)
    FROM public.stock_transfer_items
    WHERE transfer_id = p_transfer_id
    ORDER BY product_id
  LOOP
    IF v_remain <= 0 THEN CONTINUE; END IF;
    PERFORM public.inventory_add_physical(v_tr.from_city_id, v_pid, v_remain);
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note, transfer_id)
    VALUES (v_tr.from_city_id, v_pid, 'transfer_cancel', v_remain, v_uid, v_tr.transfer_number, v_tr.id);
    UPDATE public.stock_transfer_items
    SET qty_returned = qty_returned + v_remain
    WHERE transfer_id = p_transfer_id AND product_id = v_pid;
    v_returned := v_returned || jsonb_build_array(jsonb_build_object('product_id', v_pid, 'qty', v_remain));
  END LOOP;

  v_status := public.stock_transfer_close_status(p_transfer_id);
  UPDATE public.stock_transfers
  SET status = v_status,
      cancelled_by = v_uid,
      cancelled_at = now(),
      cancelled_reason = v_reason,
      updated_at = now()
  WHERE id = p_transfer_id;

  INSERT INTO public.stock_transfer_events (transfer_id, action, actor_id, details)
  VALUES (
    p_transfer_id,
    'cancelled',
    v_uid,
    jsonb_build_object('reason', v_reason, 'returned', v_returned, 'status', v_status)
  );

  v_result := jsonb_build_object(
    'id', p_transfer_id,
    'transfer_number', v_tr.transfer_number,
    'status', v_status,
    'fingerprint', v_fp
  );
  INSERT INTO public.client_operations (actor_id, operation_id, operation_type, entity_type, entity_id, result)
  VALUES (v_uid, p_operation_id, 'stock_transfer_cancel', 'stock_transfer', p_transfer_id::text, v_result)
  ON CONFLICT (actor_id, operation_id) DO NOTHING;
  SELECT result INTO v_existing FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  RETURN v_existing;
END;
$$;

CREATE OR REPLACE FUNCTION public.write_off_stock_transfer_shortage__session_body(
  p_operation_id uuid,
  p_transfer_id uuid,
  p_items jsonb,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_existing jsonb;
  v_fp text;
  v_tr record;
  v_payload jsonb;
  v_snapshot jsonb;
  v_pid uuid;
  v_add numeric;
  v_remain numeric;
  v_reason text;
  v_status text;
  v_result jsonb;
  v_ids uuid[];
  v_wac boolean;
  v_on numeric;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  PERFORM public.stock_transfer_require(true);
  IF p_operation_id IS NULL OR p_transfer_id IS NULL THEN
    RAISE EXCEPTION 'Invalid write-off payload';
  END IF;
  v_reason := NULLIF(btrim(COALESCE(p_reason, '')), '');
  IF v_reason IS NULL THEN RAISE EXCEPTION 'Shortage reason is required'; END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'product_id', s.product_id,
           'qty', s.qty
         ) ORDER BY s.product_id), '[]'::jsonb)
    INTO v_payload
  FROM (
    SELECT (e->>'product_id')::uuid AS product_id,
           round(SUM(COALESCE(
             NULLIF(e->>'qty', '')::numeric,
             NULLIF(e->>'qty_lost', '')::numeric,
             0
           )), 3) AS qty
    FROM jsonb_array_elements(COALESCE(p_items, '[]'::jsonb)) e
    GROUP BY 1
  ) s
  WHERE s.qty > 0;

  IF v_payload IS NULL OR v_payload = '[]'::jsonb THEN
    RAISE EXCEPTION 'No items in write-off';
  END IF;

  v_fp := public.stock_transfer_fingerprint(
    'shortage',
    jsonb_build_object('transfer_id', p_transfer_id, 'reason', v_reason, 'items', v_payload)
  );

  PERFORM pg_advisory_xact_lock(hashtext('client_op:' || v_uid::text), hashtext(p_operation_id::text));

  SELECT result INTO v_existing
  FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  IF v_existing IS NOT NULL THEN
    IF v_existing->>'fingerprint' IS DISTINCT FROM v_fp THEN
      RAISE EXCEPTION 'Idempotency key reused with a different payload';
    END IF;
    RETURN v_existing;
  END IF;

  SELECT * INTO v_tr FROM public.stock_transfers WHERE id = p_transfer_id FOR UPDATE;
  IF v_tr.id IS NULL THEN RAISE EXCEPTION 'Transfer not found'; END IF;
  PERFORM 1 FROM public.stock_transfer_items WHERE transfer_id = p_transfer_id ORDER BY product_id FOR UPDATE;
  IF v_tr.status = 'cancelled' THEN RAISE EXCEPTION 'Transfer is cancelled'; END IF;

  SELECT COALESCE(SUM(public.stock_transfer_remaining(qty_sent, qty_received, qty_lost, qty_returned)), 0)
    INTO v_remain
  FROM public.stock_transfer_items
  WHERE transfer_id = p_transfer_id;
  IF v_remain <= 0 THEN
    RAISE EXCEPTION 'No remaining quantity to write off';
  END IF;

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_payload) e
    WHERE NOT EXISTS (
      SELECT 1 FROM public.stock_transfer_items i
      WHERE i.transfer_id = p_transfer_id AND i.product_id = (e->>'product_id')::uuid
    )
  ) THEN
    RAISE EXCEPTION 'Unknown product in write-off payload';
  END IF;

  SELECT COALESCE(array_agg((e->>'product_id')::uuid ORDER BY (e->>'product_id')::uuid), ARRAY[]::uuid[])
    INTO v_ids
  FROM jsonb_array_elements(v_payload) e;
  v_wac := public.wac_system_is_active();
  IF v_wac THEN
    PERFORM public.wac_enter_stock_op('transfer_shortage', v_ids);
  END IF;

  FOR v_pid, v_add IN
    SELECT (e->>'product_id')::uuid, (e->>'qty')::numeric
    FROM jsonb_array_elements(v_payload) e
    ORDER BY 1
  LOOP
    SELECT public.stock_transfer_remaining(qty_sent, qty_received, qty_lost, qty_returned)
      INTO v_remain
    FROM public.stock_transfer_items
    WHERE transfer_id = p_transfer_id AND product_id = v_pid;
    IF v_add IS NULL OR v_add <= 0 THEN RAISE EXCEPTION 'Invalid qty'; END IF;
    IF v_add > v_remain THEN RAISE EXCEPTION 'Write-off qty exceeds remaining in transit'; END IF;
    SELECT COALESCE(SUM(qty_on_hand), 0) INTO v_on FROM public.inventory WHERE product_id = v_pid;
    IF v_wac THEN
      PERFORM public.wac_ledger_consume(
        v_pid, v_add, 'shortage', p_operation_id, v_uid, NULL, NULL, NULL, p_transfer_id, 'shortage'
      );
    END IF;
    UPDATE public.stock_transfer_items
    SET qty_lost = qty_lost + v_add
    WHERE transfer_id = p_transfer_id AND product_id = v_pid;
    IF (SELECT COALESCE(SUM(qty_on_hand), 0) FROM public.inventory WHERE product_id = v_pid) IS DISTINCT FROM v_on THEN
      RAISE EXCEPTION 'shortage must not deduct on_hand twice';
    END IF;
  END LOOP;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'product_id', (e->>'product_id')::uuid,
           'qty', (e->>'qty')::numeric,
           'unit_cost', to_jsonb(
             CASE WHEN v_wac THEN public.wac_current_unit((e->>'product_id')::uuid) ELSE p.cost_price END
           )
         ) ORDER BY (e->>'product_id')), '[]'::jsonb)
    INTO v_snapshot
  FROM jsonb_array_elements(v_payload) e
  LEFT JOIN public.products p ON p.id = (e->>'product_id')::uuid;

  v_status := public.stock_transfer_close_status(p_transfer_id);
  UPDATE public.stock_transfers
  SET status = v_status, updated_at = now()
  WHERE id = p_transfer_id;

  INSERT INTO public.stock_transfer_events (transfer_id, action, actor_id, details)
  VALUES (
    p_transfer_id,
    'shortage',
    v_uid,
    jsonb_build_object('items', v_snapshot, 'reason', v_reason, 'status', v_status)
  );

  v_result := jsonb_build_object(
    'id', p_transfer_id,
    'transfer_number', v_tr.transfer_number,
    'status', v_status,
    'fingerprint', v_fp
  );
  INSERT INTO public.client_operations (actor_id, operation_id, operation_type, entity_type, entity_id, result)
  VALUES (v_uid, p_operation_id, 'stock_transfer_shortage', 'stock_transfer', p_transfer_id::text, v_result)
  ON CONFLICT (actor_id, operation_id) DO NOTHING;
  SELECT result INTO v_existing FROM public.client_operations
  WHERE actor_id = v_uid AND operation_id = p_operation_id;
  RETURN v_existing;
END;
$$;

REVOKE ALL ON FUNCTION public.apply_order_cancel_report(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_seller_goods_issue_post(uuid, uuid, uuid, jsonb, text, text, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.admin_seller_goods_return__session_body(uuid, uuid, boolean, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_stock_transfer__session_body(uuid, uuid, uuid, jsonb, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.receive_stock_transfer__session_body(uuid, uuid, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.cancel_stock_transfer__session_body(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.write_off_stock_transfer_shortage__session_body(uuid, uuid, jsonb, text) FROM PUBLIC, anon, authenticated;

DO $wrap$
DECLARE
  v_fn text;
  v_def text;
BEGIN
  FOREACH v_fn IN ARRAY ARRAY[
    'public.cancel_order(uuid)',
    'public.admin_cancel_order(uuid, text)',
    'public.cancel_order_report(uuid)',
    'public.admin_cancel_order_report(uuid, text)',
    'public.create_stock_transfer(uuid, uuid, uuid, jsonb, text)',
    'public.receive_stock_transfer(uuid, uuid, jsonb)',
    'public.cancel_stock_transfer(uuid, uuid, text)',
    'public.write_off_stock_transfer_shortage(uuid, uuid, jsonb, text)',
    'public.admin_seller_goods_issue(uuid, uuid, uuid, jsonb, text, timestamp with time zone)',
    'public.admin_seller_goods_return(uuid, uuid, boolean, text)'
  ]
  LOOP
    IF to_regprocedure(v_fn) IS NULL THEN
      CONTINUE;
    END IF;
    v_def := pg_get_functiondef(to_regprocedure(v_fn));
    IF v_def NOT LIKE '%assert_active_auth_session%' THEN
      RAISE EXCEPTION 'B6.3 abort: wrapper % missing session assert', v_fn;
    END IF;
    IF v_def LIKE '%wac_ledger_consume%' OR v_def LIKE '%wac_ledger_restore%' THEN
      RAISE EXCEPTION 'B6.3 abort: WAC must stay out of wrapper %', v_fn;
    END IF;
  END LOOP;
  IF pg_get_functiondef(to_regprocedure('public.apply_order_cancel_report(uuid, text)'))
     NOT LIKE '%wac_enter_stock_op%' THEN
    RAISE EXCEPTION 'B6.3 abort: cancel report missing WAC enter';
  END IF;
  IF pg_get_functiondef(to_regprocedure('public.write_off_stock_transfer_shortage__session_body(uuid, uuid, jsonb, text)'))
     NOT LIKE '%shortage must not deduct on_hand twice%' THEN
    RAISE EXCEPTION 'B6.3 abort: shortage body missing on_hand guard';
  END IF;
END
$wrap$;

COMMIT;


