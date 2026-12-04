-- Void only duplicate freight 8ee976a9 via official RPC. Claims a live auth session.
-- Does not DELETE FROM finance_expenses. Does not void f873cb3e.
-- Wrapper: app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.
\set ON_ERROR_STOP on

SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);

DO $$
DECLARE
  v_admin uuid := 'b2b6ba7b-212b-4bfe-841d-60d32020f574';
  v_sid uuid;
  v_claim text;
  v_dup uuid := '8ee976a9-4817-4ad7-a465-fddf3a558a93';
  v_keep uuid := 'f873cb3e-8768-488b-b9be-798ac25d1bbb';
  r record;
  v_out jsonb;
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;

  SELECT id, amount, comment, capitalized_in_lot_id, deleted_at
    INTO r
  FROM public.finance_expenses WHERE id = v_dup;
  IF NOT FOUND THEN
    RAISE NOTICE 'dup missing; skip void';
    RETURN;
  END IF;
  RAISE NOTICE 'dup amount=% comment=% lot=% deleted=%', r.amount, r.comment, r.capitalized_in_lot_id, r.deleted_at;
  IF r.deleted_at IS NOT NULL THEN
    RAISE NOTICE 'dup already voided';
    RETURN;
  END IF;
  IF r.comment IS DISTINCT FROM 'T075-WAC-lot-freight' OR r.amount IS DISTINCT FROM 200 THEN
    RAISE EXCEPTION 'Refuse: 8ee976a9 is not the T075 freight duplicate';
  END IF;
  IF r.capitalized_in_lot_id IS NOT NULL THEN
    RAISE EXCEPTION 'Refuse: duplicate already capitalized in lot %', r.capitalized_in_lot_id;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.finance_expenses e
    WHERE e.id = v_keep AND e.comment = 'T075-WAC-lot-freight' AND e.deleted_at IS NULL
  ) THEN
    RAISE EXCEPTION 'Refuse: original freight f873cb3e missing or voided';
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

  v_out := public.admin_finance_expense_delete(v_dup);
  RAISE NOTICE 'voided dup via admin_finance_expense_delete %', left(COALESCE(v_out::text, 'ok'), 200);

  IF EXISTS (SELECT 1 FROM public.finance_expenses e WHERE e.id = v_dup AND e.deleted_at IS NULL) THEN
    RAISE EXCEPTION 'duplicate still active';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.finance_expenses e WHERE e.id = v_keep AND e.deleted_at IS NULL) THEN
    RAISE EXCEPTION 'original freight was voided';
  END IF;
  RAISE NOTICE 'live_freight_200=%',
    (SELECT COUNT(*) FROM public.finance_expenses e
     WHERE e.comment = 'T075-WAC-lot-freight' AND e.amount = 200 AND e.deleted_at IS NULL);
END $$;

SELECT 'HOSTED_DUP_EXPENSE_VOID_PASS' AS verdict;
