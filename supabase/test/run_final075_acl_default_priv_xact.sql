-- Local/TEST: transactional default-privilege probe. Always ROLLBACK.
-- Refuses Production maintenance lock. Does not GRANT, does not COMMIT.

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

BEGIN;

CREATE FUNCTION public._final075_acl_probe_fn()
RETURNS integer
LANGUAGE sql
AS $$ SELECT 1 $$;

-- If ALTER DEFAULT PRIVILEGES stripped PUBLIC, CREATE has no PUBLIC EXECUTE (desired).
-- Otherwise NULL ACL / acldefault still grants PUBLIC EXECUTE until REVOKE.
DO $$
DECLARE
  v_pub int;
BEGIN
  SELECT COUNT(*) INTO v_pub
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f'::"char", p.proowner))) e ON true
  WHERE n.nspname = 'public' AND p.proname = '_final075_acl_probe_fn'
    AND e.grantee = 0 AND e.privilege_type = 'EXECUTE';
  PERFORM set_config('final075.acl_probe_public_before_revoke', v_pub::text, true);
END $$;

REVOKE ALL ON FUNCTION public._final075_acl_probe_fn() FROM PUBLIC;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    EXECUTE 'REVOKE ALL ON FUNCTION public._final075_acl_probe_fn() FROM anon';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
    EXECUTE 'REVOKE ALL ON FUNCTION public._final075_acl_probe_fn() FROM authenticated';
  END IF;
END $$;

DO $$
DECLARE
  v_pub int;
  v_auth int;
  v_anon int;
BEGIN
  SELECT COUNT(*) INTO v_pub
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f'::"char", p.proowner))) e ON true
  WHERE n.nspname = 'public' AND p.proname = '_final075_acl_probe_fn'
    AND e.grantee = 0 AND e.privilege_type = 'EXECUTE';

  SELECT COUNT(*) INTO v_auth
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f'::"char", p.proowner))) e ON true
  JOIN pg_roles r ON r.oid = e.grantee
  WHERE n.nspname = 'public' AND p.proname = '_final075_acl_probe_fn'
    AND r.rolname = 'authenticated' AND e.privilege_type = 'EXECUTE';

  SELECT COUNT(*) INTO v_anon
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f'::"char", p.proowner))) e ON true
  JOIN pg_roles r ON r.oid = e.grantee
  WHERE n.nspname = 'public' AND p.proname = '_final075_acl_probe_fn'
    AND r.rolname = 'anon' AND e.privilege_type = 'EXECUTE';

  IF v_pub > 0 OR v_auth > 0 OR v_anon > 0 THEN
    RAISE EXCEPTION 'EXECUTE leaked after REVOKE public=% auth=% anon=%', v_pub, v_auth, v_anon;
  END IF;

  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated')
     AND has_function_privilege('authenticated', 'public._final075_acl_probe_fn()', 'EXECUTE') THEN
    RAISE EXCEPTION 'has_function_privilege authenticated EXECUTE leaked after REVOKE';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon')
     AND has_function_privilege('anon', 'public._final075_acl_probe_fn()', 'EXECUTE') THEN
    RAISE EXCEPTION 'has_function_privilege anon EXECUTE leaked after REVOKE';
  END IF;
END $$;

ROLLBACK;

SELECT 'ACL_DEFAULT_PRIV_XACT_PASS' AS status;
