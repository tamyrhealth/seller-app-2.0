-- Report postgres default privileges: global (nsp=0) vs schema public.
-- Does not ALTER global ACLs. Does not touch supabase_admin. ROLLBACK probe only.

\set ON_ERROR_STOP on

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;
END $$;

SELECT
  r.rolname AS role,
  CASE WHEN a.defaclnamespace = 0 THEN 'GLOBAL' ELSE n.nspname END AS scope,
  a.defaclobjtype AS kind,
  a.defaclacl AS acl
FROM pg_default_acl a
JOIN pg_roles r ON r.oid = a.defaclrole
LEFT JOIN pg_namespace n ON n.oid = a.defaclnamespace
WHERE r.rolname = 'postgres'
ORDER BY 2, 3;

BEGIN;

CREATE FUNCTION public._final075_acl_global_probe()
RETURNS integer
LANGUAGE sql
AS $$ SELECT 1 $$;

SELECT
  p.proname,
  p.proacl IS NULL AS null_acl,
  (SELECT count(*) FROM aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) e
    WHERE e.grantee = 0 AND e.privilege_type = 'EXECUTE') AS public_x
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND p.proname = '_final075_acl_global_probe';

REVOKE ALL ON FUNCTION public._final075_acl_global_probe() FROM PUBLIC;

SELECT
  (SELECT count(*) FROM pg_proc p
   JOIN pg_namespace n ON n.oid = p.pronamespace
   JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) e ON true
   WHERE n.nspname = 'public' AND p.proname = '_final075_acl_global_probe'
     AND e.grantee = 0 AND e.privilege_type = 'EXECUTE') AS public_x_after_revoke;

ROLLBACK;

SELECT 'ACL_GLOBAL_DEFAULT_PRIV_XACT_PASS' AS status;
