-- FINAL-03: cancel atomically registers remaining cash refund.
-- Does not rewrite confirm_order / fulfill_preorder.
-- Does not backfill historical canceled receipts (N000529 and peers).
-- Low-level admin_order_payment_correct stays for finance corrections.

BEGIN;

CREATE OR REPLACE FUNCTION public.order_cancel_receipt_remaining(p_receipt_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT GREATEST(
    0,
    round(
      COALESCE((SELECT amount FROM public.order_payments WHERE id = p_receipt_id AND kind = 'receipt'), 0)
      - COALESCE((
          SELECT SUM(amount) FROM public.order_payments
          WHERE reverses_id = p_receipt_id AND kind IN ('refund', 'reversal')
        ), 0)
    , 2)
  );
$$;

CREATE OR REPLACE FUNCTION public.order_cancel_insert_remaining_refunds(
  p_order_id uuid,
  p_actor uuid,
  p_comment text
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_src public.order_payments%ROWTYPE;
  v_remain numeric(12,2);
  v_op uuid;
  v_sum numeric(12,2) := 0;
BEGIN
  FOR v_src IN
    SELECT *
    FROM public.order_payments
    WHERE order_id = p_order_id AND kind = 'receipt'
    ORDER BY paid_at, id
    FOR UPDATE
  LOOP
    v_remain := public.order_cancel_receipt_remaining(v_src.id);
    IF v_remain <= 0 THEN
      CONTINUE;
    END IF;
    v_op := md5('cancel-refund:' || p_order_id::text || ':' || v_src.id::text)::uuid;
    IF EXISTS (SELECT 1 FROM public.order_payments WHERE operation_id = v_op) THEN
      CONTINUE;
    END IF;
    INSERT INTO public.order_payments (
      order_id, paid_at, amount, method, operation_id, import_external_id, actor_id, comment, kind, reverses_id
    ) VALUES (
      p_order_id, now(), v_remain, v_src.method, v_op, NULL, p_actor,
      COALESCE(NULLIF(btrim(p_comment), ''), 'cancel refund'),
      'refund', v_src.id
    );
    v_sum := v_sum + v_remain;
  END LOOP;
  RETURN v_sum;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_order_preview(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
  v_order record;
  v_refund numeric(12,2);
  v_bonus numeric(12,2);
  v_should_return boolean;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  SELECT id, status, seller_id, order_number, is_preorder, preorder_status, is_debt, debt_status, total_sum
    INTO v_order
  FROM public.orders
  WHERE id = p_order_id;
  IF v_order.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  IF v_role = 'admin' THEN
    NULL;
  ELSIF v_role = 'manager' AND EXISTS (
    SELECT 1 FROM public.profiles WHERE id = v_uid AND can_cancel_orders
  ) THEN
    NULL;
  ELSIF v_role = 'seller' AND v_order.seller_id = v_uid THEN
    NULL;
  ELSE
    RAISE EXCEPTION 'Not allowed to cancel this order';
  END IF;
  SELECT COALESCE(SUM(public.order_cancel_receipt_remaining(id)), 0)
    INTO v_refund
  FROM public.order_payments
  WHERE order_id = p_order_id AND kind = 'receipt';
  SELECT COALESCE(SUM(amount), 0)
    INTO v_bonus
  FROM public.seller_ledger
  WHERE order_id = p_order_id;
  v_should_return := (NOT COALESCE(v_order.is_preorder, false))
    OR (v_order.preorder_status = 'fulfilled');
  RETURN jsonb_build_object(
    'ok', true,
    'order_number', v_order.order_number,
    'already_canceled', v_order.status IN ('canceled', 'cancelled'),
    'refund_amount', v_refund,
    'bonus_reverse', v_bonus,
    'return_stock', v_should_return,
    'release_reserve', COALESCE(v_order.is_preorder, false) AND v_order.preorder_status IS DISTINCT FROM 'fulfilled',
    'close_debt', COALESCE(v_order.is_debt, false),
    'status', v_order.status
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_complete_canceled_order_refund(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_order record;
  v_sum numeric(12,2);
BEGIN
  v_uid := public.seller_commission_require_active_admin();
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  SELECT id, status, order_number
    INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;
  IF v_order.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  IF v_order.status NOT IN ('canceled', 'cancelled') THEN
    RAISE EXCEPTION 'Order is not canceled';
  END IF;
  v_sum := public.order_cancel_insert_remaining_refunds(p_order_id, v_uid, 'complete canceled refund');
  RETURN jsonb_build_object(
    'ok', true,
    'order_number', v_order.order_number,
    'refunded', v_sum,
    'stock_changed', false,
    'commission_changed', false
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.apply_order_cancel_report(p_order_id uuid, p_reason text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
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
  v_refund numeric(12,2) := 0;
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
        'refunded', 0,
        'actor_role', v_role
      )
    );
    RETURN jsonb_build_object(
      'ok', true,
      'already_canceled', true,
      'returned_stock', false,
      'refunded', 0,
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
        'refunded', 0,
        'actor_role', v_role,
        'was_preorder', true
      )
    );
    RETURN jsonb_build_object(
      'ok', true,
      'already_canceled', true,
      'returned_stock', false,
      'refunded', 0,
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

  v_refund := public.order_cancel_insert_remaining_refunds(p_order_id, v_uid, 'cancel refund');

  UPDATE public.orders
  SET
    status = 'canceled',
    cancelled_at = now(),
    cancelled_reason = NULLIF(btrim(COALESCE(p_reason, '')), ''),
    updated_at = now(),
    preorder_status = CASE WHEN v_order.is_preorder THEN 'cancelled' ELSE preorder_status END,
    fulfilled_at = CASE WHEN v_order.is_preorder THEN NULL ELSE fulfilled_at END,
    debt_status = CASE WHEN v_order.is_debt THEN 'written_off' ELSE debt_status END,
    debt_paid_at = CASE WHEN v_order.is_debt THEN NULL ELSE debt_paid_at END
  WHERE id = p_order_id;

  IF current_setting('app.allow_cancel_test_rollback', true) = '1'
     AND p_reason IS NOT DISTINCT FROM '__TEST_ROLLBACK__' THEN
    RAISE EXCEPTION 'cancel test rollback';
  END IF;

  PERFORM public.log_order_action(
    'order_cancel',
    p_order_id,
    jsonb_build_object(
      'order_number', v_order.order_number,
      'reason', NULLIF(btrim(COALESCE(p_reason, '')), ''),
      'returned_stock', v_should_return,
      'refunded', v_refund,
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
    'refunded', v_refund,
    'order_number', v_order.order_number
  );
END;
$$;

REVOKE ALL ON FUNCTION public.order_cancel_insert_remaining_refunds(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.order_cancel_receipt_remaining(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_order_preview(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_complete_canceled_order_refund(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_order_cancel_report(uuid, text) TO authenticated;

COMMIT;
