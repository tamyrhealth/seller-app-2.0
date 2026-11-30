-- SETUP qty (no cost ledger) → WAC opening apply → activation.
\set ON_ERROR_STOP on

DO $$
BEGIN
  IF current_database() IS DISTINCT FROM 'seller_app_final075_wac_iso' THEN
    RAISE EXCEPTION 'Refuse: got %', current_database();
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public._final075_wac_iso (
  name text PRIMARY KEY,
  status text NOT NULL,
  detail text
);
DELETE FROM public._final075_wac_iso;

DO $$
DECLARE
  v_admin uuid := '07500000-0000-4000-8000-00000000ad01';
  v_sid uuid := '07500000-0000-4000-8000-00000000aa01';
  v_city uuid := '07500000-0000-4000-8000-00000000c0a1';
  v_pid uuid := '07500000-0000-4000-8000-00000000a001';
  v_preview jsonb;
  v_fp text;
  v_act jsonb;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.session_id', v_sid::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_admin::text, 'role', 'authenticated', 'session_id', v_sid::text
  )::text, true);
  PERFORM public.claim_active_auth_session();

  INSERT INTO public.finance_expense_categories (code, sort_order) VALUES
    ('logistics', 10), ('cargo_customs', 20), ('ads', 30), ('rent', 40), ('tax', 50),
    ('salary', 60), ('comms', 65), ('services', 66), ('seller_payout', 70), ('bonus', 80), ('other', 90)
  ON CONFLICT (code) DO NOTHING;

  INSERT INTO public.cities (id, name, is_active) VALUES
    ('07500000-0000-4000-8000-00000000c0a1'::uuid, 'ISO-A', true),
    ('07500000-0000-4000-8000-00000000c0b1'::uuid, 'SKLAD', true)
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.products (id, name, category, unit, price_retail, cost_price, is_active, sort_order)
  VALUES (
    '07500000-0000-4000-8000-00000000a001'::uuid,
    'ISO-Herb', 'test', 'pcs', 200, 100, true, 1
  )
  ON CONFLICT (id) DO NOTHING;

  ALTER TABLE public.profiles DISABLE TRIGGER profiles_prevent_privilege_escalation;
  INSERT INTO public.profiles (id, display_name, role, city_id, is_active, can_cancel_orders, can_create_transfers, can_manage_transfers)
  VALUES
    (v_admin, 'ISO Admin', 'admin', NULL, true, true, true, true),
    ('07500000-0000-4000-8000-00000000ae01'::uuid, 'ISO Seller', 'seller', v_city, true, false, false, false)
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role, city_id = EXCLUDED.city_id, is_active = true;
  ALTER TABLE public.profiles ENABLE TRIGGER profiles_prevent_privilege_escalation;

  PERFORM public.admin_begin_setup();
  PERFORM public.set_accounting_cutover(timestamptz '2026-11-01 00:00:00+05');
  PERFORM public.admin_opening_stock_upsert(v_city, v_pid, 10, 100);
  PERFORM public.admin_opening_seller_upsert(jsonb_build_object(
    'seller_id', '07500000-0000-4000-8000-00000000ae01',
    'payable_to_seller', 2000,
    'seller_owes_business', 500,
    'comment', 'opening_balance'
  ));
  PERFORM public.admin_opening_transfer_upsert(jsonb_build_object(
    'from_city_id', v_city,
    'to_city_id', '07500000-0000-4000-8000-00000000c0b1',
    'already_off_source', true,
    'comment', 'iso-in-transit',
    'items', jsonb_build_array(jsonb_build_object('product_id', v_pid, 'qty', 2))
  ));
  PERFORM public.admin_setup_ack(jsonb_build_object(
    'no_debts', true, 'no_preorders', true, 'no_transfers', false
  ));
  v_act := public.admin_activate_operations();
  INSERT INTO public._final075_wac_iso VALUES (
    'setup_activate',
    CASE WHEN v_act->>'status' IN ('active', 'already_active') THEN 'PASS' ELSE 'FAIL' END,
    left(v_act::text, 300)
  );

  INSERT INTO public._final075_wac_iso VALUES (
    'setup_ledger_empty',
    CASE WHEN NOT EXISTS (SELECT 1 FROM public.product_cost_ledger WHERE product_id = v_pid)
         AND (SELECT qty_on_hand FROM public.inventory WHERE city_id = v_city AND product_id = v_pid) = 10
      THEN 'PASS' ELSE 'FAIL' END,
    (SELECT COALESCE(inventory_value::text, 'null') FROM public.product_cost_ledger WHERE product_id = v_pid)
  );
  INSERT INTO public._final075_wac_iso VALUES (
    'setup_in_transit',
    CASE WHEN (SELECT public.wac_qty_in_transit(v_pid)) = 2 THEN 'PASS' ELSE 'FAIL' END,
    (SELECT public.wac_qty_in_transit(v_pid)::text)
  );

  v_preview := public.admin_wac_opening_preview('[]'::jsonb);
  INSERT INTO public._final075_wac_iso VALUES (
    'preview_after_setup',
    CASE WHEN (v_preview->>'can_apply')::boolean THEN 'PASS' ELSE 'FAIL' END,
    concat_ws('|',
      'can_apply=', v_preview->>'can_apply',
      'errors=', left(COALESCE(v_preview->>'blocking_errors', v_preview->>'errors', ''), 200))
  );
  v_fp := v_preview->>'stock_fingerprint';
  v_act := public.admin_wac_opening_apply(v_fp, '[]'::jsonb);
  INSERT INTO public._final075_wac_iso VALUES (
    'wac_opening_apply',
    CASE WHEN (v_act->>'applied')::int = 1 AND (v_act->>'status') = 'preparing' THEN 'PASS' ELSE 'FAIL' END,
    left(v_act::text, 240)
  );
  INSERT INTO public._final075_wac_iso VALUES (
    'opening_applied_at',
    CASE WHEN (SELECT opening_applied_at IS NOT NULL FROM public.wac_system_state WHERE id = true)
      THEN 'PASS' ELSE 'FAIL' END,
    ''
  );
  INSERT INTO public._final075_wac_iso VALUES (
    'single_wac_opening_event',
    CASE WHEN (
      SELECT count(*) FROM public.product_cost_events
      WHERE operation_id = '521eb300-0000-4000-8000-00000000b3b3'::uuid
        AND event_type = 'opening'
    ) = 1 THEN 'PASS' ELSE 'FAIL' END,
    (SELECT count(*)::text FROM public.product_cost_events WHERE event_type = 'opening')
  );
END $$;
