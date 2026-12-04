-- Read-only: internals must not be executable by authenticated/anon after PUBLIC revoke.
-- TEST only. No DDL.

SELECT p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' AS sig,
       p.prosecdef AS secdef,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_exec,
       has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_exec,
       EXISTS (
         SELECT 1
         FROM aclexplode(COALESCE(p.proacl, acldefault('f'::"char", p.proowner))) e
         WHERE e.grantee = 0 AND e.privilege_type = 'EXECUTE'
       ) AS public_exec
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname ~ '(session_body|_internal)'
ORDER BY 1;

SELECT defaclrole::regrole AS role,
       CASE WHEN defaclnamespace = 0 THEN '(global)' ELSE defaclnamespace::regnamespace::text END AS nsp,
       defaclobjtype,
       defaclacl::text AS acl
FROM pg_default_acl
ORDER BY 1, 2, 3;

DO $$
DECLARE
  v_bad int;
BEGIN
  SELECT COUNT(*) INTO v_bad
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proname ~ '(session_body|_internal)'
    AND (
      has_function_privilege('authenticated', p.oid, 'EXECUTE')
      OR has_function_privilege('anon', p.oid, 'EXECUTE')
    );
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'internal/session_body EXECUTE leaked to API roles count=%', v_bad;
  END IF;

  IF to_regprocedure('public.apply_order_cancel_report(uuid, text)') IS NOT NULL
     AND (
       has_function_privilege('authenticated', 'public.apply_order_cancel_report(uuid, text)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.apply_order_cancel_report(uuid, text)', 'EXECUTE')
     ) THEN
    RAISE EXCEPTION 'apply_order_cancel_report EXECUTE leaked to API roles';
  END IF;
END $$;
