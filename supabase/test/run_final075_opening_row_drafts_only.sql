-- TEST-only: drafts-only SETUP opening classifier. No DML, no WAC activate, not Production.

BEGIN;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.seller_ledger_is_setup_opening_row(p_comment text, p_operation_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT p_operation_id IS NOT NULL
     AND EXISTS (
       SELECT 1
       FROM public.opening_seller_drafts d
       WHERE d.applied_operation_id = p_operation_id
     );
$$;

REVOKE ALL ON FUNCTION public.seller_ledger_is_setup_opening_row(text, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.seller_ledger_is_setup_opening_row(text, uuid) TO postgres;

DO $$
DECLARE
  v_op uuid;
  v_def text;
BEGIN
  v_def := pg_get_functiondef('public.seller_ledger_is_setup_opening_row(text,uuid)'::regprocedure);
  IF v_def !~ 'opening_seller_drafts' THEN
    RAISE EXCEPTION 'opening-row helper must join opening_seller_drafts';
  END IF;
  IF v_def ~ 'seller_ledger_is_setup_opening_comment' THEN
    RAISE EXCEPTION 'opening-row helper still classifies by comment';
  END IF;

  IF has_function_privilege('anon', 'public.seller_ledger_is_setup_opening_row(text,uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.seller_ledger_is_setup_opening_row(text,uuid)', 'EXECUTE')
     OR EXISTS (
       SELECT 1
       FROM pg_proc p
       JOIN pg_namespace n ON n.oid = p.pronamespace
       JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f'::"char", p.proowner))) e ON true
       WHERE n.nspname = 'public'
         AND p.proname = 'seller_ledger_is_setup_opening_row'
         AND e.grantee = 0
         AND e.privilege_type = 'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'opening-row helper EXECUTE leak';
  END IF;

  IF public.seller_ledger_is_setup_opening_row('opening_balance', NULL) THEN
    RAISE EXCEPTION 'NULL operation_id must not classify as SETUP opening';
  END IF;
  IF public.seller_ledger_is_setup_opening_row('opening_balance', '00000000-0000-4000-8000-000000000001') THEN
    RAISE EXCEPTION 'spoof opening_balance comment without draft must not classify';
  END IF;
  IF public.seller_ledger_is_setup_opening_row('live adjustment', NULL) THEN
    RAISE EXCEPTION 'live adjustment comment must not classify';
  END IF;

  SELECT d.applied_operation_id
    INTO v_op
  FROM public.opening_seller_drafts d
  WHERE d.applied_operation_id IS NOT NULL
  LIMIT 1;
  IF v_op IS NULL THEN
    RAISE EXCEPTION 'applied opening_seller_drafts row required';
  END IF;
  IF NOT public.seller_ledger_is_setup_opening_row('T075 opening seller', v_op) THEN
    RAISE EXCEPTION 'applied draft operation_id must classify as SETUP opening';
  END IF;
  IF NOT public.seller_ledger_is_setup_opening_row('opening_balance', v_op) THEN
    RAISE EXCEPTION 'draft provenance must win even if comment is opening_balance';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.seller_ledger l
    WHERE l.entry_type = 'adjustment'
      AND public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id)
      AND NOT EXISTS (
        SELECT 1 FROM public.opening_seller_drafts d
        WHERE d.applied_operation_id = l.operation_id
      )
  ) THEN
    RAISE EXCEPTION 'classified opening row missing draft provenance';
  END IF;
END $$;

COMMIT;
