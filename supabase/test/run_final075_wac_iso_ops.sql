-- After wac_activation.sql on seller_app_final075_wac_iso only.
\set ON_ERROR_STOP on

DO $$
BEGIN
  IF current_database() IS DISTINCT FROM 'seller_app_final075_wac_iso' THEN
    RAISE EXCEPTION 'Refuse: got %', current_database();
  END IF;
  IF (SELECT status FROM public.wac_system_state WHERE id = true) IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'WAC not active';
  END IF;
END $$;

DO $$
DECLARE
  v_admin uuid := '07500000-0000-4000-8000-00000000ad01';
  v_sid uuid := '07500000-0000-4000-8000-00000000aa01';
  v_seller uuid := '07500000-0000-4000-8000-00000000ae01';
  v_city uuid := '07500000-0000-4000-8000-00000000c0a1';
  v_sklad uuid := '07500000-0000-4000-8000-00000000c0b1';
  v_pid uuid := '07500000-0000-4000-8000-00000000a001';
  v_old_unit numeric;
  v_new_unit numeric;
  v_lot jsonb;
  v_lot_id uuid;
  v_order uuid;
  v_order2 uuid;
  v_snap numeric;
  v_qty numeric;
  v_legacy text;
  v_exp jsonb;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.session_id', v_sid::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_admin::text, 'role', 'authenticated', 'session_id', v_sid::text
  )::text, true);
  PERFORM public.claim_active_auth_session();

  INSERT INTO public._final075_wac_iso VALUES (
    'wac_status_active',
    CASE WHEN (SELECT status FROM public.wac_system_state WHERE id = true) = 'active' THEN 'PASS' ELSE 'FAIL' END,
    ''
  );

  BEGIN
    PERFORM public.apply_inventory_restock(gen_random_uuid(), v_city, v_pid, 1);
    v_legacy := 'STILL_ALLOWED';
  EXCEPTION WHEN others THEN
    v_legacy := SQLERRM;
  END;
  INSERT INTO public._final075_wac_iso VALUES (
    'legacy_restock_blocked',
    CASE WHEN v_legacy IS DISTINCT FROM 'STILL_ALLOWED' THEN 'PASS' ELSE 'FAIL' END,
    left(v_legacy, 180)
  );

  INSERT INTO public._final075_wac_iso VALUES (
    'pnl_opening_setup_not_unclassified',
    CASE WHEN COALESCE((public.admin_finance_seller_pnl(date '2026-11-01', date '2026-11-30')->'adjustments'->>'opening_setup_count')::int, 0) = 1
         AND COALESCE((public.admin_finance_seller_pnl(date '2026-11-01', date '2026-11-30')->'adjustments'->>'count')::int, 0) = 0
      THEN 'PASS' ELSE 'FAIL' END,
    left((public.admin_finance_seller_pnl(date '2026-11-01', date '2026-11-30')->'adjustments')::text, 200)
  );

  v_lot := public.admin_seller_tariff_plan_upsert(NULL, 'A', 'ISO Plan A', true);
  PERFORM public.admin_seller_tariff_rate_set((v_lot->>'id')::uuid, v_pid, 40, timestamptz '2026-01-01 00:00:00+05');
  PERFORM public.admin_seller_tariff_assign(v_seller, (v_lot->>'id')::uuid, timestamptz '2026-01-01 00:00:00+05');

  v_old_unit := public.wac_current_unit(v_pid);
  v_exp := public.admin_finance_expense_create(
    '07500000-0000-4000-8000-00000000e001'::uuid,
    date '2026-11-02', 'logistics', 200, NULL, 'iso-lot-freight',
    date '2026-11-02', NULL, NULL, false, NULL
  );
  v_lot := public.admin_purchase_lot_save(jsonb_build_object(
    'operation_id', '07500000-0000-4000-8000-00000000b001',
    'lot_number', 'ISO-WAC-1',
    'lot_date', '2026-11-02',
    'received_date', '2026-11-02',
    'supplier', 'ISO factory',
    'inbound_city_id', v_sklad,
      'items', jsonb_build_array(jsonb_build_object(
      'product_id', v_pid, 'qty', 10, 'factory_original', 500, 'factory_currency', 'KZT'
    )),
    'charges', jsonb_build_array(
      jsonb_build_object('kind', 'cargo', 'original_amount', 200, 'currency_code', 'KZT', 'expense_id', (v_exp->>'id')::uuid)
    )
  ));
  v_lot_id := (v_lot->>'id')::uuid;
  PERFORM public.admin_purchase_lot_receive(v_lot_id);
  PERFORM public.admin_purchase_lot_receive(v_lot_id);
  v_new_unit := public.wac_current_unit(v_pid);
  INSERT INTO public._final075_wac_iso VALUES (
    'lot_receive_idempotent',
    CASE WHEN (SELECT count(*) FROM public.product_cost_events WHERE lot_id = v_lot_id AND event_type = 'purchase') = 1
      THEN 'PASS' ELSE 'FAIL' END,
    ''
  );
  INSERT INTO public._final075_wac_iso VALUES (
    'wac_unit_changed',
    CASE WHEN v_new_unit IS DISTINCT FROM v_old_unit THEN 'PASS' ELSE 'FAIL' END,
    concat('old=', v_old_unit::text, ' new=', v_new_unit::text)
  );

  v_order := public.confirm_order(jsonb_build_object(
    'seller_id', v_seller,
    'city_id', v_city,
    'payment_type', 'cash',
    'comment', 'iso-sale-key',
    'items', jsonb_build_array(jsonb_build_object('product_id', v_pid, 'qty', 1, 'price', 200)),
    'idempotency_key', '07500000-0000-4000-8000-00000000d001'
  ));
  SELECT cost_price_snapshot INTO v_snap FROM public.order_items WHERE order_id = v_order AND product_id = v_pid;
  INSERT INTO public._final075_wac_iso VALUES (
    'sale_cogs_is_wac',
    CASE WHEN v_snap = v_new_unit THEN 'PASS' ELSE 'FAIL' END,
    concat('snap=', coalesce(v_snap::text, 'null'), ' wac=', v_new_unit::text)
  );

  v_order2 := public.confirm_order(jsonb_build_object(
    'seller_id', v_seller,
    'city_id', v_city,
    'payment_type', 'cash',
    'comment', 'iso-sale-key',
    'items', jsonb_build_array(jsonb_build_object('product_id', v_pid, 'qty', 1, 'price', 200)),
    'idempotency_key', '07500000-0000-4000-8000-00000000d001'
  ));
  INSERT INTO public._final075_wac_iso VALUES (
    'idempotent_confirm_same_key',
    CASE WHEN v_order2 = v_order
      AND (SELECT count(*) FROM public.orders WHERE comment = 'iso-sale-key') = 1
      THEN 'PASS' ELSE 'FAIL' END,
    concat('o1=', v_order::text, ' o2=', v_order2::text)
  );
  INSERT INTO public._final075_wac_iso VALUES (
    'commission_snapshot_once',
    CASE WHEN (SELECT historical_commission_snapshot FROM public.order_items WHERE order_id = v_order AND product_id = v_pid) = 40
         AND (SELECT count(*) FROM public.seller_ledger WHERE order_id = v_order AND entry_type = 'accrual') = 1
      THEN 'PASS' ELSE 'FAIL' END,
    (SELECT concat_ws('|', historical_commission_snapshot::text) FROM public.order_items WHERE order_id = v_order AND product_id = v_pid)
  );

  IF to_regprocedure('public.admin_cancel_order(uuid, text)') IS NOT NULL THEN
    PERFORM public.admin_cancel_order(v_order, 'iso-cancel');
  ELSE
    PERFORM public.cancel_order(v_order);
  END IF;
  INSERT INTO public._final075_wac_iso VALUES (
    'cancel_restores_qty',
    CASE WHEN (SELECT qty_on_hand FROM public.inventory WHERE city_id = v_city AND product_id = v_pid) = 10
      THEN 'PASS' ELSE 'FAIL' END,
    (SELECT qty_on_hand::text FROM public.inventory WHERE city_id = v_city AND product_id = v_pid)
  );
  INSERT INTO public._final075_wac_iso VALUES (
    'cancel_order_status',
    CASE WHEN (SELECT status FROM public.orders WHERE id = v_order) ILIKE '%cancel%' THEN 'PASS' ELSE 'FAIL' END,
    (SELECT status FROM public.orders WHERE id = v_order)
  );
  INSERT INTO public._final075_wac_iso VALUES (
    'commission_reversal_once',
    CASE WHEN (SELECT count(*) FROM public.seller_ledger WHERE order_id = v_order AND entry_type = 'reversal') = 1
      THEN 'PASS' ELSE 'FAIL' END,
    ''
  );
END $$;

SELECT name, status, detail FROM public._final075_wac_iso ORDER BY name;
SELECT
  CASE WHEN EXISTS (SELECT 1 FROM public._final075_wac_iso WHERE status = 'FAIL')
    THEN 'WAC_ISO_FAIL' ELSE 'WAC_ISO_LOCAL_PASS' END AS verdict;
