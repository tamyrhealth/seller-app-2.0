-- Local iso only. ROLLBACK. Does not change supabase_admin / storage / graphql.
\set ON_ERROR_STOP on

DO $$
BEGIN
  IF current_database() IS DISTINCT FROM 'seller_app_final075_wac_iso' THEN
    RAISE EXCEPTION 'Refuse: got %', current_database();
  END IF;
END $$;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_fn_owner_acl') THEN
    CREATE ROLE app_fn_owner_acl NOLOGIN;
  END IF;
END $$;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT EXECUTE ON FUNCTIONS TO app_fn_owner_acl;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

SELECT defaclrole::regrole AS role, defaclnamespace::regnamespace AS nsp, defaclobjtype AS kind, defaclacl AS acl
FROM pg_default_acl
ORDER BY 1, 2, 3;

BEGIN;

CREATE FUNCTION public._final075_acl_probe_after_def()
RETURNS integer
LANGUAGE sql
AS $$ SELECT 1 $$;

SELECT
  p.proname,
  p.proacl IS NULL AS null_acl,
  p.proacl,
  (SELECT count(*) FROM aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) e
    WHERE e.grantee = 0 AND e.privilege_type = 'EXECUTE') AS public_x
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND p.proname = '_final075_acl_probe_after_def';

ROLLBACK;
