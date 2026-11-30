-- 5.21E-B6.4: WAC e2e audit fix — purchase lot receive must classify wac.op when active.
-- Does not activate WAC. Does not run opening. Does not rewrite sale/cancel wrappers.
-- Do not apply Production until explicitly allowed.

BEGIN;

DO $snap$
BEGIN
  IF to_regclass('public.order_items') IS NOT NULL THEN
    EXECUTE 'ALTER TABLE public.order_items ALTER COLUMN cost_price_snapshot TYPE numeric(14,6)';
  END IF;
  IF to_regclass('public.seller_goods_issue_items') IS NOT NULL THEN
    EXECUTE 'ALTER TABLE public.seller_goods_issue_items ALTER COLUMN cost_price_snapshot TYPE numeric(14,6)';
  END IF;
END
$snap$;

CREATE OR REPLACE FUNCTION public.wac_receive_lot_apply(p_lot_id uuid, p_actor uuid)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_lot public.purchase_lots%ROWTYPE;
  v_sklad uuid;
  v_item record;
  v_before numeric;
  v_value numeric;
  v_qty_phys numeric;
  v_applied int := 0;
  v_ids uuid[] := ARRAY[]::uuid[];
BEGIN
  IF p_lot_id IS NULL THEN RAISE EXCEPTION 'lot_id required'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('wac:lot:' || p_lot_id::text));
  SELECT * INTO v_lot FROM public.purchase_lots WHERE id = p_lot_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'lot not found'; END IF;
  IF v_lot.status = 'received' THEN
    RETURN jsonb_build_object(
      'id', v_lot.id,
      'status', 'received',
      'applied', 0,
      'skipped_idempotent', 1
    );
  END IF;
  IF v_lot.status IS DISTINCT FROM 'draft' THEN
    RAISE EXCEPTION 'only draft lots can be received';
  END IF;

  v_sklad := public.wac_sklad_city_id();
  PERFORM public.wac_lot_reallocate(p_lot_id);

  IF NOT EXISTS (SELECT 1 FROM public.purchase_lot_items WHERE lot_id = p_lot_id) THEN
    RAISE EXCEPTION 'Received lot requires items';
  END IF;

  SELECT COALESCE(array_agg(product_id ORDER BY product_id), ARRAY[]::uuid[])
    INTO v_ids
  FROM public.purchase_lot_items WHERE lot_id = p_lot_id;
  PERFORM public.wac_enter_stock_op('purchase', v_ids);
  FOR v_item IN
    SELECT product_id FROM public.purchase_lot_items WHERE lot_id = p_lot_id ORDER BY product_id
  LOOP
    PERFORM public.inventory_lock_sku(v_sklad, v_item.product_id);
  END LOOP;

  FOR v_item IN
    SELECT * FROM public.purchase_lot_items WHERE lot_id = p_lot_id ORDER BY product_id
  LOOP
    v_before := COALESCE((
      SELECT qty_on_hand FROM public.inventory
      WHERE city_id = v_sklad AND product_id = v_item.product_id
    ), 0);
    UPDATE public.inventory
    SET qty_on_hand = qty_on_hand + v_item.qty, updated_at = now()
    WHERE city_id = v_sklad AND product_id = v_item.product_id;
    IF NOT FOUND THEN
      INSERT INTO public.inventory (city_id, product_id, qty_on_hand)
      VALUES (v_sklad, v_item.product_id, v_item.qty);
    END IF;
    IF to_regclass('public.inventory_movements') IS NOT NULL THEN
      INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note)
      VALUES (
        v_sklad, v_item.product_id, 'purchase', v_item.qty, p_actor,
        'purchase lot ' || p_lot_id::text
      );
    END IF;
    INSERT INTO public.product_cost_ledger (product_id, inventory_value, updated_at)
    VALUES (v_item.product_id, v_item.landed_total, now())
    ON CONFLICT (product_id) DO UPDATE
      SET inventory_value = public.product_cost_ledger.inventory_value + EXCLUDED.inventory_value,
          updated_at = now();
    INSERT INTO public.product_cost_events (
      product_id, event_type, qty, unit_cost, value_delta,
      operation_id, lot_id, actor_id, note
    ) VALUES (
      v_item.product_id, 'purchase', v_item.qty, v_item.landed_unit, v_item.landed_total,
      v_lot.operation_id, p_lot_id, p_actor, 'purchase lot receive'
    )
    ON CONFLICT (operation_id, event_type, product_id) DO NOTHING;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'purchase event already exists';
    END IF;
    v_applied := v_applied + 1;
    v_qty_phys := public.wac_physical_qty(v_item.product_id);
    v_value := (SELECT inventory_value FROM public.product_cost_ledger WHERE product_id = v_item.product_id);
    IF v_qty_phys < v_item.qty THEN
      RAISE EXCEPTION 'WAC receive must increase Sklad qty';
    END IF;
    IF v_before + v_item.qty IS DISTINCT FROM COALESCE((
      SELECT qty_on_hand FROM public.inventory
      WHERE city_id = v_sklad AND product_id = v_item.product_id
    ), 0) THEN
      RAISE EXCEPTION 'WAC receive must increase Sklad qty';
    END IF;
    PERFORM v_value;
  END LOOP;

  UPDATE public.purchase_lots
  SET status = 'received',
      inbound_city_id = v_sklad,
      received_at = now(),
      updated_at = now()
  WHERE id = p_lot_id AND status = 'draft';

  RETURN jsonb_build_object(
    'id', p_lot_id,
    'status', 'received',
    'applied', v_applied,
    'skipped_idempotent', 0,
    'inbound_city_id', v_sklad
  );
END;
$$;

REVOKE ALL ON FUNCTION public.wac_receive_lot_apply(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;

DO $wrap$
BEGIN
  IF pg_get_functiondef(to_regprocedure('public.wac_receive_lot_apply(uuid, uuid)'))
     NOT LIKE '%wac_enter_stock_op%' THEN
    RAISE EXCEPTION 'B6.4 abort: receive must enter classified purchase op';
  END IF;
  IF to_regprocedure('public.confirm_order(jsonb)') IS NOT NULL
     AND pg_get_functiondef(to_regprocedure('public.confirm_order(jsonb)'))
         NOT LIKE '%assert_active_auth_session%' THEN
    RAISE EXCEPTION 'B6.4 abort: confirm_order wrapper missing session assert';
  END IF;
  IF pg_get_functiondef(to_regprocedure('public.confirm_order(jsonb)'))
     LIKE '%wac_ledger_consume%' THEN
    RAISE EXCEPTION 'B6.4 abort: WAC must stay out of confirm wrapper';
  END IF;
END
$wrap$;

COMMIT;
