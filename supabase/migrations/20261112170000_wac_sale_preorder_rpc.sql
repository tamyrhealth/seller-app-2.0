-- 5.21E-B6.2: wire WAC consume into confirm_order / fulfill_preorder session bodies.
-- Does not REPLACE Phase 2 wrappers confirm_order(jsonb) / fulfill_preorder(uuid).
-- Does not touch cancel, goods issue/return, transfers, shortage (B6.3).
-- preparing: same qty/snapshot path as 5.20.2B. active: product locks + wac_enter_stock_op + consume-before-qty.
-- Do not activate WAC. Do not run opening. Do not apply Production until explicitly allowed.

BEGIN;

CREATE OR REPLACE FUNCTION public.confirm_order__session_body(payload jsonb) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_actor_id uuid;
  v_seller_id uuid;
  v_city_id uuid;
  v_role text;
  v_order_id uuid;
  v_items jsonb;
  v_item jsonb;
  v_total numeric := 0;
  v_product_name text;
  v_price numeric;
  v_cost numeric;
  v_qty numeric;
  v_line_sum numeric;
  v_is_debt boolean;
  v_is_preorder boolean;
  v_is_gift boolean;
  v_key text;
  v_fp text;
  v_fp_obj jsonb;
  v_existing_fp text;
  v_pid uuid;
  v_need numeric;
  v_upd int;
  v_payment_type text;
  v_comment text;
  v_pickup text;
  v_debt_phone text;
  v_debt_name text;
  v_debt_due text;
  v_debt_note text;
  v_cust_name text;
  v_cust_phone text;
  v_cust_canon text;
  v_constraint text;
  v_active boolean;
  v_wac boolean;
  v_ids uuid[];
  v_units jsonb := '{}'::jsonb;
  v_preset_id uuid;
BEGIN
  v_actor_id := auth.uid();
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  v_seller_id := v_actor_id;
  SELECT role, city_id INTO v_role, v_city_id FROM profiles WHERE id = v_actor_id;
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Profile not found';
  END IF;
  IF v_role IN ('admin', 'manager') THEN
    v_city_id := (payload->>'city_id')::uuid;
    v_seller_id := (payload->>'seller_id')::uuid;
    IF v_city_id IS NULL OR v_seller_id IS NULL THEN
      RAISE EXCEPTION 'Admin or manager must provide city_id and seller_id';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.profiles s
      WHERE s.id = v_seller_id
        AND s.role = 'seller'
        AND COALESCE(s.is_active, true)
        AND s.city_id IS NOT NULL
        AND s.city_id = v_city_id
    ) THEN
      RAISE EXCEPTION 'Seller not found';
    END IF;
  ELSIF v_role = 'seller' THEN
    IF v_city_id IS NULL THEN
      RAISE EXCEPTION 'Seller has no city assigned';
    END IF;
  ELSE
    RAISE EXCEPTION 'Invalid role';
  END IF;

  v_items := payload->'items';
  IF v_items IS NULL OR jsonb_array_length(v_items) = 0 THEN
    RAISE EXCEPTION 'No items in order';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(v_items) e
    WHERE (e->>'qty')::numeric IS NULL OR (e->>'qty')::numeric <= 0
  ) THEN
    RAISE EXCEPTION 'Invalid qty in order items';
  END IF;

  v_is_preorder := COALESCE((payload->>'is_preorder' = 'true' OR (payload->'is_preorder')::text = 'true'), false);
  v_is_debt := COALESCE((payload->>'is_debt' = 'true' OR (payload->'is_debt')::text = 'true'), false);
  v_debt_phone := NULLIF(trim(COALESCE(payload->>'debt_customer_phone', '')), '');
  v_debt_name := NULLIF(trim(COALESCE(payload->>'debt_customer_name', '')), '');
  v_debt_due := NULLIF(trim(COALESCE(payload->>'debt_due_at', '')), '');
  v_debt_note := NULLIF(trim(COALESCE(payload->>'debt_note', '')), '');
  IF v_is_debt AND v_debt_phone IS NULL THEN
    RAISE EXCEPTION 'Phone required for debt orders';
  END IF;

  v_cust_name := NULLIF(trim(COALESCE(payload->>'customer_name', '')), '');
  v_cust_phone := NULLIF(trim(COALESCE(payload->>'customer_phone', '')), '');
  IF v_is_debt THEN
    v_cust_name := v_debt_name;
    v_cust_phone := v_debt_phone;
  END IF;
  v_cust_canon := public.kz_normalize_customer_phone(v_cust_phone);

  v_payment_type := CASE
    WHEN v_is_debt THEN 'debt'
    ELSE NULLIF(payload->>'payment_type', '')
  END;
  v_comment := NULLIF(payload->>'comment', '');
  v_pickup := CASE
    WHEN v_is_preorder THEN COALESCE(
      NULLIF(trim(COALESCE(payload->>'pickup_date', '')), ''),
      current_date::text
    )
    ELSE NULL
  END;

  v_key := NULLIF(trim(COALESCE(payload->>'idempotency_key', '')), '');

  v_fp_obj := jsonb_build_object(
    'actor_id', v_actor_id::text,
    'seller_id', v_seller_id::text,
    'city_id', v_city_id::text,
    'is_preorder', v_is_preorder,
    'is_debt', v_is_debt,
    'payment_type', COALESCE(v_payment_type, ''),
    'comment', COALESCE(v_comment, ''),
    'pickup_date', COALESCE(v_pickup, ''),
    'debt_customer_phone', COALESCE(v_debt_phone, ''),
    'debt_customer_name', COALESCE(v_debt_name, ''),
    'debt_due_at', COALESCE(v_debt_due, ''),
    'debt_note', COALESCE(v_debt_note, ''),
    'items', (
      SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
          'product_id', e->>'product_id',
          'qty', round((e->>'qty')::numeric, 3),
          'price', COALESCE(e->>'price', ''),
          'is_gift', COALESCE(e->>'is_gift' = 'true' OR (e->'is_gift')::text = 'true', false)
        ) ORDER BY e->>'product_id', COALESCE(e->>'is_gift', ''), round((e->>'qty')::numeric, 3), COALESCE(e->>'price', '')
      ), '[]'::jsonb)
      FROM jsonb_array_elements(v_items) e
    )
  );
  IF NOT v_is_debt AND (v_cust_name IS NOT NULL OR v_cust_phone IS NOT NULL) THEN
    v_fp_obj := v_fp_obj || jsonb_build_object(
      'customer_name', COALESCE(v_cust_name, ''),
      'customer_phone', COALESCE(v_cust_phone, '')
    );
  END IF;
  v_fp := md5(v_fp_obj::text);

  IF v_key IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(
      hashtext('confirm_order:' || v_actor_id::text),
      hashtext(v_key)
    );

    SELECT id, idempotency_fingerprint
      INTO v_order_id, v_existing_fp
    FROM orders
    WHERE idempotency_key = v_key
      AND idempotency_actor_id = v_actor_id;

    IF v_order_id IS NOT NULL THEN
      IF v_existing_fp IS DISTINCT FROM v_fp THEN
        RAISE EXCEPTION 'Idempotency key reused with a different order payload';
      END IF;
      RETURN v_order_id;
    END IF;
  END IF;

  FOR v_pid IN
    SELECT DISTINCT (e->>'product_id')::uuid
    FROM jsonb_array_elements(v_items) e
    ORDER BY 1
  LOOP
    SELECT p.is_active INTO v_active
    FROM public.products p
    WHERE p.id = v_pid
    FOR UPDATE;
    IF NOT FOUND OR COALESCE(v_active, true) = false THEN
      RAISE EXCEPTION 'Product is not available';
    END IF;
  END LOOP;

  SELECT COALESCE(array_agg(d.pid ORDER BY d.pid), ARRAY[]::uuid[])
    INTO v_ids
  FROM (
    SELECT DISTINCT (e->>'product_id')::uuid AS pid
    FROM jsonb_array_elements(v_items) e
  ) d;

  v_wac := public.wac_system_is_active();
  IF v_wac THEN
    IF v_is_preorder THEN
      PERFORM public.wac_enter_stock_op('preorder_reserve', v_ids);
    ELSE
      PERFORM public.wac_enter_stock_op('sale', v_ids);
    END IF;
  END IF;

  FOR v_pid IN
    SELECT DISTINCT (e->>'product_id')::uuid
    FROM jsonb_array_elements(v_items) e
    ORDER BY 1
  LOOP
    PERFORM public.inventory_lock_sku(v_city_id, v_pid);
  END LOOP;

  IF NOT v_is_preorder THEN
    IF v_wac THEN
      v_preset_id := gen_random_uuid();
      PERFORM set_config('wac.operation_id', v_preset_id::text, true);
      PERFORM set_config('wac.actor_id', v_actor_id::text, true);
      PERFORM set_config('wac.order_id', v_preset_id::text, true);
    END IF;
    FOR v_pid, v_need IN
      SELECT (e->>'product_id')::uuid, SUM((e->>'qty')::numeric)
      FROM jsonb_array_elements(v_items) e
      GROUP BY 1
      ORDER BY 1
    LOOP
      IF v_wac THEN
        v_cost := public.wac_ledger_consume(
          v_pid, v_need, 'sale', v_preset_id, v_actor_id, v_preset_id, NULL, NULL, NULL, 'sale'
        );
        v_units := v_units || jsonb_build_object(v_pid::text, to_jsonb(v_cost));
      END IF;
      PERFORM public.inventory_deduct_available(v_city_id, v_pid, v_need);
    END LOOP;
  END IF;

  INSERT INTO orders (
    id, seller_id, city_id, status, payment_type, comment, total_sum,
    is_preorder, preorder_status, pickup_date,
    is_debt, debt_status, debt_due_at, debt_customer_name, debt_customer_phone, debt_note,
    customer_name, customer_phone, customer_phone_canon,
    idempotency_key, idempotency_fingerprint, idempotency_actor_id
  )
  VALUES (
    COALESCE(v_preset_id, gen_random_uuid()),
    v_seller_id,
    v_city_id,
    'confirmed',
    v_payment_type,
    v_comment,
    0,
    v_is_preorder,
    CASE WHEN v_is_preorder THEN 'pending' ELSE 'pending' END,
    CASE WHEN v_is_preorder THEN v_pickup::date ELSE NULL END,
    v_is_debt,
    CASE WHEN v_is_debt THEN 'active' ELSE 'none' END,
    CASE WHEN v_is_debt THEN v_debt_due::date ELSE NULL END,
    CASE WHEN v_is_debt THEN v_debt_name ELSE NULL END,
    CASE WHEN v_is_debt THEN v_debt_phone ELSE NULL END,
    CASE WHEN v_is_debt THEN v_debt_note ELSE NULL END,
    v_cust_name,
    v_cust_phone,
    v_cust_canon,
    v_key,
    v_fp,
    CASE WHEN v_key IS NOT NULL THEN v_actor_id ELSE NULL END
  )
  RETURNING id INTO v_order_id;

  FOR v_item IN SELECT * FROM jsonb_array_elements(v_items)
  LOOP
    SELECT name, price_retail, cost_price INTO v_product_name, v_price, v_cost
    FROM products WHERE id = (v_item->>'product_id')::uuid;

    v_qty := (v_item->>'qty')::numeric;
    IF v_qty IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Invalid qty for product %', v_item->>'product_id';
    END IF;
    v_is_gift := (v_item->>'is_gift' = 'true' OR (v_item->'is_gift')::text = 'true');

    IF v_is_gift THEN
      v_price := 0;
      v_line_sum := 0;
    ELSE
      IF (v_item->>'price') IS NOT NULL AND (v_item->>'price') != '' THEN
        v_price := (v_item->>'price')::numeric;
      END IF;
      v_line_sum := v_price * v_qty;
      v_total := v_total + v_line_sum;
    END IF;

    IF v_wac AND NOT v_is_preorder THEN
      v_cost := (v_units->>(v_item->>'product_id'))::numeric;
    END IF;

    INSERT INTO order_items (order_id, product_id, product_name_snapshot, price, qty, line_sum, is_gift, cost_price_snapshot)
    VALUES (
      v_order_id,
      (v_item->>'product_id')::uuid,
      v_product_name,
      v_price,
      v_qty,
      v_line_sum,
      COALESCE(v_is_gift, false),
      v_cost
    );

    IF NOT v_is_preorder THEN
      INSERT INTO inventory_movements (city_id, product_id, type, qty_delta, order_id, created_by)
      VALUES (v_city_id, (v_item->>'product_id')::uuid, 'sale', -v_qty, v_order_id, v_actor_id);
    END IF;
  END LOOP;

  IF v_is_preorder THEN
    UPDATE public.order_items oi
    SET qty_reserved = public.inventory_reserve_up_to(v_city_id, oi.product_id, oi.qty)
    WHERE oi.order_id = v_order_id;
  END IF;

  UPDATE orders SET total_sum = v_total WHERE id = v_order_id;

  RETURN v_order_id;
EXCEPTION
  WHEN unique_violation THEN
    GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
    IF v_constraint IS NOT NULL
       AND v_constraint IS DISTINCT FROM 'orders_idempotency_actor_key_uidx' THEN
      RAISE;
    END IF;
    IF v_key IS NULL THEN
      RAISE;
    END IF;
    SELECT id, idempotency_fingerprint
      INTO v_order_id, v_existing_fp
    FROM orders
    WHERE idempotency_key = v_key
      AND idempotency_actor_id = v_actor_id;
    IF v_order_id IS NULL THEN
      RAISE;
    END IF;
    IF v_existing_fp IS DISTINCT FROM v_fp THEN
      RAISE EXCEPTION 'Idempotency key reused with a different order payload';
    END IF;
    RETURN v_order_id;
END;
$$;


CREATE OR REPLACE FUNCTION public.fulfill_preorder__session_body(p_order_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
  v_order record;
  v_item record;
  v_pid uuid;
  v_need numeric;
  v_upd int;
  v_wac boolean;
  v_ids uuid[];
  v_unit numeric;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  IF v_role NOT IN ('admin', 'seller') THEN
    RAISE EXCEPTION 'Not allowed';
  END IF;

  SELECT id, city_id, seller_id, is_preorder, preorder_status, status, order_number
  INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF v_order.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  IF v_order.status IN ('canceled', 'cancelled') THEN
    RAISE EXCEPTION 'Order is canceled';
  END IF;
  IF NOT COALESCE(v_order.is_preorder, false) THEN
    RAISE EXCEPTION 'Order is not a preorder';
  END IF;
  IF v_order.preorder_status = 'fulfilled' THEN
    RETURN;
  END IF;
  IF v_order.preorder_status IS DISTINCT FROM 'pending' THEN
    RAISE EXCEPTION 'Preorder is not pending';
  END IF;
  IF v_role = 'seller' AND v_order.seller_id IS DISTINCT FROM v_uid THEN
    RAISE EXCEPTION 'Seller can only fulfill own preorders';
  END IF;

  SELECT COALESCE(array_agg(d.pid ORDER BY d.pid), ARRAY[]::uuid[])
    INTO v_ids
  FROM (
    SELECT DISTINCT product_id AS pid
    FROM public.order_items
    WHERE order_id = p_order_id
  ) d;

  v_wac := public.wac_system_is_active();
  IF v_wac THEN
    PERFORM public.wac_enter_stock_op('preorder_fulfill', v_ids);
    PERFORM set_config('wac.operation_id', p_order_id::text, true);
    PERFORM set_config('wac.actor_id', v_uid::text, true);
    PERFORM set_config('wac.order_id', p_order_id::text, true);
  END IF;

  FOR v_pid IN
    SELECT DISTINCT product_id
    FROM public.order_items
    WHERE order_id = p_order_id
    ORDER BY 1
  LOOP
    PERFORM public.inventory_lock_sku(v_order.city_id, v_pid);
  END LOOP;

  FOR v_item IN
    SELECT product_id,
           SUM(qty) AS qty,
           SUM(COALESCE(qty_reserved, 0)) AS qty_reserved
    FROM public.order_items
    WHERE order_id = p_order_id
    GROUP BY 1
    ORDER BY 1
  LOOP
    IF v_wac THEN
      v_unit := public.wac_ledger_consume(
        v_item.product_id, v_item.qty, 'sale', p_order_id, v_uid, p_order_id, NULL, NULL, NULL, 'preorder_fulfill'
      );
      UPDATE public.order_items
      SET cost_price_snapshot = v_unit
      WHERE order_id = p_order_id
        AND product_id = v_item.product_id;
    END IF;
    PERFORM public.inventory_fulfill_sku(
      v_order.city_id,
      v_item.product_id,
      v_item.qty,
      v_item.qty_reserved
    );
  END LOOP;

  UPDATE public.order_items
  SET qty_reserved = 0
  WHERE order_id = p_order_id;

  FOR v_item IN
    SELECT product_id, qty FROM public.order_items WHERE order_id = p_order_id
  LOOP
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, order_id, created_by)
    VALUES (v_order.city_id, v_item.product_id, 'sale', -v_item.qty, p_order_id, v_uid);
  END LOOP;

  UPDATE public.orders
  SET preorder_status = 'fulfilled',
      fulfilled_at = now(),
      status = 'confirmed',
      updated_at = now()
  WHERE id = p_order_id;

  PERFORM public.log_order_action(
    'preorder_fulfill',
    p_order_id,
    jsonb_build_object(
      'order_number', v_order.order_number,
      'total_sum', (SELECT o.total_sum FROM public.orders o WHERE o.id = p_order_id),
      'items', public.order_history_item_snapshot(p_order_id)
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_order__session_body(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fulfill_preorder__session_body(uuid) FROM PUBLIC, anon, authenticated;

DO $wrap$
BEGIN
  IF to_regprocedure('public.confirm_order(jsonb)') IS NULL THEN
    RAISE EXCEPTION 'B6.2 abort: confirm_order wrapper missing';
  END IF;
  IF pg_get_functiondef(to_regprocedure('public.confirm_order(jsonb)'))
     NOT LIKE '%assert_active_auth_session%' THEN
    RAISE EXCEPTION 'B6.2 abort: confirm_order wrapper missing session assert';
  END IF;
  IF pg_get_functiondef(to_regprocedure('public.confirm_order(jsonb)'))
     LIKE '%wac_ledger_consume%' THEN
    RAISE EXCEPTION 'B6.2 abort: WAC must stay in session body, not wrapper';
  END IF;
  IF to_regprocedure('public.fulfill_preorder(uuid)') IS NULL THEN
    RAISE EXCEPTION 'B6.2 abort: fulfill_preorder wrapper missing';
  END IF;
  IF pg_get_functiondef(to_regprocedure('public.fulfill_preorder(uuid)'))
     NOT LIKE '%assert_active_auth_session%' THEN
    RAISE EXCEPTION 'B6.2 abort: fulfill_preorder wrapper missing session assert';
  END IF;
  IF pg_get_functiondef(to_regprocedure('public.fulfill_preorder(uuid)'))
     LIKE '%wac_ledger_consume%' THEN
    RAISE EXCEPTION 'B6.2 abort: WAC must stay in fulfill session body, not wrapper';
  END IF;
  IF to_regprocedure('public.confirm_order__session_body(jsonb)') IS NULL
     OR pg_get_functiondef(to_regprocedure('public.confirm_order__session_body(jsonb)'))
        NOT LIKE '%wac_enter_stock_op%' THEN
    RAISE EXCEPTION 'B6.2 abort: confirm session body missing WAC enter';
  END IF;
  IF pg_get_functiondef(to_regprocedure('public.fulfill_preorder__session_body(uuid)'))
     NOT LIKE '%wac_ledger_consume%' THEN
    RAISE EXCEPTION 'B6.2 abort: fulfill session body missing consume';
  END IF;
END
$wrap$;

COMMIT;
