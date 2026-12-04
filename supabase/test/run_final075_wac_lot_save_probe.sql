-- SAVE/RECEIVE probe as authenticated. Always ROLLBACK.
-- Claims a live auth.sessions row. Does not insert fake sessions.
-- Wrapper must set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.
\set ON_ERROR_STOP on

BEGIN;

DO $$
DECLARE
  v_admin uuid := 'b2b6ba7b-212b-4bfe-841d-60d32020f574';
  v_sid uuid;
  v_claim text;
  v_city uuid := 'fd3d30c1-7fae-419a-abe1-37ecf1131a53';
  v_ginger uuid := '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2';
  v_json jsonb;
  v_lot uuid;
  v_state text;
  v_ctx text;
  v_msg text;
  v_direct_state text;
  v_direct_msg text;
BEGIN
  IF current_setting('app.final075_wac_activate_target', true) IS DISTINCT FROM 'vgfsbmmcsphmuweklvby' THEN
    RAISE EXCEPTION 'Refuse: GUC is not vgfsbmmcsphmuweklvby';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;

  SELECT s.id INTO v_sid
  FROM auth.sessions s
  WHERE s.user_id = v_admin
    AND (s.not_after IS NULL OR s.not_after > clock_timestamp())
  ORDER BY s.updated_at DESC NULLS LAST
  LIMIT 1;
  IF v_sid IS NULL THEN
    RAISE EXCEPTION 'Active session required: no live auth.sessions for admin';
  END IF;

  PERFORM set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.session_id', v_sid::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_admin::text, 'role', 'authenticated', 'session_id', v_sid::text
  )::text, true);

  v_claim := public.claim_active_auth_session();
  IF v_claim IS DISTINCT FROM 'allowed' THEN
    RAISE EXCEPTION 'claim_active_auth_session=% (session guard not bypassed)', v_claim;
  END IF;
  RAISE NOTICE 'probe_claimed sid=% check=%', v_sid, public.check_active_auth_session();

  EXECUTE 'SET LOCAL ROLE authenticated';
  RAISE NOTICE 'after_set_role current=% session=%', current_user, session_user;

  BEGIN
    INSERT INTO public.purchase_lots (
      lot_number, lot_date, inbound_city_id, allocation_method, charges_complete, operation_id, created_by, status
    ) VALUES (
      'T075-DIRECT-SHOULD-FAIL', CURRENT_DATE, v_city, 'value', true, gen_random_uuid(), v_admin, 'draft'
    );
    RAISE NOTICE 'DIRECT_INSERT_UNEXPECTED_SUCCESS current=%', current_user;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_direct_state = RETURNED_SQLSTATE, v_direct_msg = MESSAGE_TEXT, v_ctx = PG_EXCEPTION_CONTEXT;
    RAISE NOTICE 'DIRECT_INSERT sqlstate=% current=% session=% msg=% ctx=%',
      v_direct_state, current_user, session_user, v_direct_msg, left(COALESCE(v_ctx, ''), 700);
  END;

  BEGIN
    v_json := public.admin_purchase_lot_save(jsonb_build_object(
      'operation_id', gen_random_uuid(),
      'lot_number', 'T075-PROBE-SAVE',
      'lot_date', CURRENT_DATE,
      'received_date', CURRENT_DATE,
      'supplier', 'T075 probe',
      'inbound_city_id', v_city,
      'items', jsonb_build_array(jsonb_build_object(
        'product_id', v_ginger, 'qty', 10, 'factory_original', 5000, 'factory_currency', 'KZT'
      )),
      'charges', jsonb_build_array(jsonb_build_object(
        'kind', 'cargo', 'original_amount', 200, 'currency_code', 'KZT'
      ))
    ));
    v_lot := (v_json->>'id')::uuid;
    RAISE NOTICE 'RPC_SAVE_OK current=% session=% lot=% json=%',
      current_user, session_user, v_lot, left(v_json::text, 300);
    BEGIN
      EXECUTE 'SET CONSTRAINTS ALL IMMEDIATE';
      RAISE NOTICE 'IMMEDIATE_OK';
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_ctx = PG_EXCEPTION_CONTEXT;
      RAISE NOTICE 'IMMEDIATE_FAIL sqlstate=% msg=% ctx=%', v_state, v_msg, left(COALESCE(v_ctx, ''), 900);
    END;
    BEGIN
      v_json := public.admin_purchase_lot_receive(v_lot);
      RAISE NOTICE 'RPC_RECEIVE_OK %', left(v_json::text, 300);
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_ctx = PG_EXCEPTION_CONTEXT;
      RAISE NOTICE 'RPC_RECEIVE_FAIL sqlstate=% msg=% ctx=%', v_state, v_msg, left(COALESCE(v_ctx, ''), 900);
    END;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_ctx = PG_EXCEPTION_CONTEXT;
    RAISE NOTICE 'RPC_SAVE_FAIL sqlstate=% current=% session=% msg=% ctx=%',
      v_state, current_user, session_user, v_msg, left(COALESCE(v_ctx, ''), 1200);
  END;
END $$;

ROLLBACK;
SELECT 'WAC_LOT_SAVE_PROBE_ROLLED_BACK' AS verdict;
