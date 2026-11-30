-- Read-only fail-closed ACL predicates. TEST/lab only. No DDL.
-- PUBLIC is not a role: use aclexplode(grantee=0) and acldefault when ACL is NULL.
-- Default ACL: fail only for roles that already own public objects (or global defaults of those owners).
-- Do not require absence of unused platform defaults (e.g. supabase_admin dashboard).

SELECT 'pg_default_acl' AS section,
       defaclrole::regrole::text AS role,
       CASE WHEN defaclnamespace = 0 THEN '(global)'
            ELSE defaclnamespace::regnamespace::text END AS nsp,
       defaclobjtype AS objtype,
       defaclacl::text AS acl
FROM pg_default_acl
ORDER BY 2, 3, 4;

SELECT 'pg_default_acl_exploded' AS section,
       d.defaclrole::regrole::text AS role,
       CASE WHEN d.defaclnamespace = 0 THEN '(global)'
            ELSE d.defaclnamespace::regnamespace::text END AS nsp,
       d.defaclobjtype AS objtype,
       CASE WHEN e.grantee = 0 THEN 'PUBLIC' ELSE e.grantee::regrole::text END AS grantee,
       e.privilege_type
FROM pg_default_acl d
CROSS JOIN LATERAL aclexplode(d.defaclacl) e
ORDER BY 2, 3, 4, 5, 6;

SELECT 'public_owners' AS section,
       kind,
       owner,
       n
FROM (
  SELECT 'class'::text AS kind, pg_get_userbyid(c.relowner) AS owner, count(*)::int AS n
  FROM pg_class c
  JOIN pg_namespace ns ON ns.oid = c.relnamespace
  WHERE ns.nspname = 'public' AND c.relkind IN ('r','p','v','m','S','f')
  GROUP BY 2
  UNION ALL
  SELECT 'function', pg_get_userbyid(p.proowner), count(*)::int
  FROM pg_proc p
  JOIN pg_namespace ns ON ns.oid = p.pronamespace
  WHERE ns.nspname = 'public'
  GROUP BY 2
) o
ORDER BY 1, 2;

SELECT 'internal_sig' AS section,
       p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' AS sig,
       p.prosecdef AS secdef,
       (p.proacl IS NULL) AS acl_null,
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
  AND (
    p.proname ~ '(session_body|_internal)'
    OR p.proname ILIKE '%session_body%'
    OR p.proname ILIKE '%_internal%'
  )
ORDER BY 2;

DO $$
DECLARE
  v_bad int;
  v_anon oid;
  v_auth oid;
BEGIN
  SELECT COUNT(*) INTO v_bad
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND (
      p.proname ~ '(session_body|_internal)'
      OR p.proname ILIKE '%session_body%'
      OR p.proname ILIKE '%_internal%'
    )
    AND (
      has_function_privilege('authenticated', p.oid, 'EXECUTE')
      OR has_function_privilege('anon', p.oid, 'EXECUTE')
      OR EXISTS (
        SELECT 1
        FROM aclexplode(COALESCE(p.proacl, acldefault('f'::"char", p.proowner))) e
        WHERE e.grantee = 0 AND e.privilege_type = 'EXECUTE'
      )
    );
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'internal/session_body EXECUTE leaked to PUBLIC/anon/authenticated count=%', v_bad;
  END IF;

  SELECT oid INTO v_anon FROM pg_roles WHERE rolname = 'anon';
  SELECT oid INTO v_auth FROM pg_roles WHERE rolname = 'authenticated';

  SELECT COUNT(*) INTO v_bad
  FROM pg_default_acl d
  CROSS JOIN LATERAL aclexplode(d.defaclacl) e
  WHERE (d.defaclnamespace = 0 OR d.defaclnamespace = 'public'::regnamespace)
    AND (
      e.grantee = 0
      OR e.grantee = v_anon
      OR e.grantee = v_auth
    )
    AND d.defaclrole IN (
      SELECT c.relowner
      FROM pg_class c
      JOIN pg_namespace ns ON ns.oid = c.relnamespace
      WHERE ns.nspname = 'public' AND c.relkind IN ('r','p','v','m','S','f')
      UNION
      SELECT p.proowner
      FROM pg_proc p
      JOIN pg_namespace ns ON ns.oid = p.pronamespace
      WHERE ns.nspname = 'public'
    );
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'default ACL of public object owners grants PUBLIC/anon/authenticated count=%', v_bad;
  END IF;
END $$;
