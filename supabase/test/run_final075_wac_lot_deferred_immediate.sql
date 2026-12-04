-- Prove deferred INVOKER trigger fires as authenticated after RPC return.
-- Claims a real auth.sessions row. Does not insert fake sessions.
-- Wrapper: app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.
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
  v_msg text;
  v_ctx text;
  r record;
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

  FOR r IN
    SELECT n.nspname, c.relname, t.tgname, p.proname, p.prosecdef,
           t.tgdeferrable, t.tginitdeferred,
           (SELECT unnest(p.proconfig) LIMIT 1) AS cfg0
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_proc p ON p.oid = t.tgfoid
    WHERE NOT t.tgisinternal AND t.tgdeferrable
    ORDER BY 1, 2, 3
  LOOP
    RAISE NOTICE 'deferred tg %.% % fn=% secdef=% initdeferred=% cfg=%',
      r.nspname, r.relname, r.tgname, r.proname, r.prosecdef, r.tginitdeferred, r.cfg0;
  END LOOP;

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
  RAISE NOTICE 'claimed sid=% check=%', v_sid, public.check_active_auth_session();

  EXECUTE 'SET LOCAL ROLE authenticated';
  RAISE NOTICE 'role current=% session=%', current_user, session_user;

  v_json := public.admin_purchase_lot_save(jsonb_build_object(
    'operation_id', gen_random_uuid(),
    'lot_number', 'T075-DEFERRED-IMMEDIATE',
    'lot_date', CURRENT_DATE,
    'received_date', CURRENT_DATE,
    'supplier', 'T075 deferred probe',
    'inbound_city_id', v_city,
    'items', jsonb_build_array(jsonb_build_object(
      'product_id', v_ginger, 'qty', 10, 'factory_original', 5000, 'factory_currency', 'KZT'
    )),
    'charges', jsonb_build_array(jsonb_build_object(
      'kind', 'cargo', 'original_amount', 200, 'currency_code', 'KZT'
    ))
  ));
  v_lot := (v_json->>'id')::uuid;
  RAISE NOTICE 'RPC_SAVE_RETURNED lot=% current=%', v_lot, current_user;

  BEGIN
    EXECUTE 'SET CONSTRAINTS ALL IMMEDIATE';
    RAISE NOTICE 'IMMEDIATE_OK current=% (deferred did not fail)', current_user;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_ctx = PG_EXCEPTION_CONTEXT;
    RAISE NOTICE 'IMMEDIATE_FAIL sqlstate=% current=% session=% msg=% ctx=%',
      v_state, current_user, session_user, v_msg, left(COALESCE(v_ctx, ''), 1500);
  END;
END $$;

ROLLBACK;
SELECT 'DEFERRED_IMMEDIATE_ROLLED_BACK' AS verdict;
