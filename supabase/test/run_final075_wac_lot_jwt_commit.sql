-- Autocommit JWT-shaped RPC (PostgREST: SET ROLE authenticated, one statement, COMMIT).
-- Requires live auth.sessions row and claimed session. Does not fake sessions.
-- Wrapper: app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.
\set ON_ERROR_STOP on

SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);

DO $$
DECLARE
  v_admin uuid := 'b2b6ba7b-212b-4bfe-841d-60d32020f574';
  v_sid uuid;
  v_claim text;
BEGIN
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
  PERFORM set_config('request.jwt.claim.sub', v_admin::text, false);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', false);
  PERFORM set_config('request.jwt.claim.session_id', v_sid::text, false);
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', v_admin::text, 'role', 'authenticated', 'session_id', v_sid::text
  )::text, false);
  v_claim := public.claim_active_auth_session();
  IF v_claim IS DISTINCT FROM 'allowed' THEN
    RAISE EXCEPTION 'claim_active_auth_session=%', v_claim;
  END IF;
  RAISE NOTICE 'jwt_commit_claim sid=% check=%', v_sid, public.check_active_auth_session();
END $$;

SET ROLE authenticated;

DO $$
DECLARE
  v_json jsonb;
  v_lot uuid;
  v_recv jsonb;
  v_city uuid := 'fd3d30c1-7fae-419a-abe1-37ecf1131a53';
  v_ginger uuid := '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2';
BEGIN
  RAISE NOTICE 'jwt_commit_role current=% session=%', current_user, session_user;

  BEGIN
    INSERT INTO public.purchase_lots (
      lot_number, inbound_city_id, allocation_method, charges_complete, operation_id, created_by, status
    ) VALUES (
      'T075-DIRECT-COMMIT-FAIL', v_city, 'value', true, gen_random_uuid(),
      'b2b6ba7b-212b-4bfe-841d-60d32020f574', 'draft'
    );
    RAISE EXCEPTION 'direct insert must fail';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'NEG_DIRECT_INSERT sqlstate=42501 %', SQLERRM;
  END;

  v_json := public.admin_purchase_lot_save(jsonb_build_object(
    'operation_id', gen_random_uuid(),
    'lot_number', 'T075-JWT-COMMIT-' || substr(gen_random_uuid()::text, 1, 8),
    'lot_date', CURRENT_DATE,
    'received_date', CURRENT_DATE,
    'supplier', 'T075 jwt commit',
    'inbound_city_id', v_city,
    'items', jsonb_build_array(jsonb_build_object(
      'product_id', v_ginger, 'qty', 2, 'factory_original', 1000, 'factory_currency', 'KZT'
    )),
    'charges', jsonb_build_array(jsonb_build_object(
      'kind', 'cargo', 'original_amount', 40, 'currency_code', 'KZT'
    ))
  ));
  v_lot := (v_json->>'id')::uuid;
  RAISE NOTICE 'JWT_COMMIT_SAVE_OK lot=% status=%', v_lot, v_json->>'status';
  v_recv := public.admin_purchase_lot_receive(v_lot);
  RAISE NOTICE 'JWT_COMMIT_RECEIVE_OK %', left(v_recv::text, 240);
END $$;

RESET ROLE;

SELECT CASE
  WHEN has_function_privilege('authenticated', 'public.wac_lot_balance_protect()', 'EXECUTE')
  THEN 'NEG_TRIGGER_EXEC_LEAK'
  ELSE 'NEG_TRIGGER_EXEC_PASS'
END AS trigger_exec;

SELECT 'JWT_COMMIT_SAVE_RECEIVE_PASS' AS verdict;
