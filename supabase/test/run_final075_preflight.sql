-- Read-only hosted TEST preflight.
-- Session pooler maps postgres.<project_ref> → role postgres. current_user is NOT project identity.
-- Identity: PowerShell connection pin. Server fatal: unexpected role, this-backend session ids, production lock table.
-- pg_settings substring is NOT database identity (may be a stray GUC or platform URL). Names only, never values.

SELECT current_user AS db_user,
       session_user AS session_user,
       current_database() AS db_name,
       inet_server_addr() AS server_addr,
       version() AS version;

-- Needles assembled at runtime so this file's source is not a contiguous production ref
-- (avoids matching our own SQL if a view ever mirrored query text).
WITH n AS (
  SELECT ('vkdoo' || 'snksmezigdrqsxx') AS prod_ref,
         ('vgfsb' || 'mmcsphmuweklvby') AS test_ref
)
SELECT
  (current_user::text LIKE '%' || n.prod_ref || '%'
    OR session_user::text LIKE '%' || n.prod_ref || '%') AS session_mentions_prod_ref,
  EXISTS (
    SELECT 1 FROM pg_stat_activity a
    WHERE a.pid = pg_backend_pid()
      AND (
        a.usename::text LIKE '%' || n.prod_ref || '%'
        OR a.datname::text LIKE '%' || n.prod_ref || '%'
        OR a.application_name LIKE '%' || n.prod_ref || '%'
      )
  ) AS backend_mentions_prod_ref
FROM n;

-- Informational: GUC *names* and which column matched. Never print setting/boot_val/reset_val.
WITH n AS (
  SELECT ('vkdoo' || 'snksmezigdrqsxx') AS prod_ref,
         ('vgfsb' || 'mmcsphmuweklvby') AS test_ref
),
hits AS (
  SELECT s.name,
         (position(n.prod_ref in coalesce(s.setting, '')) > 0) AS prod_in_setting,
         (position(n.prod_ref in coalesce(s.boot_val, '')) > 0) AS prod_in_boot_val,
         (position(n.prod_ref in coalesce(s.reset_val, '')) > 0) AS prod_in_reset_val,
         (position(n.test_ref in coalesce(s.setting, '')) > 0) AS test_in_setting,
         (position(n.test_ref in coalesce(s.boot_val, '')) > 0) AS test_in_boot_val,
         (position(n.test_ref in coalesce(s.reset_val, '')) > 0) AS test_in_reset_val
  FROM pg_settings s CROSS JOIN n
)
SELECT name, prod_in_setting, prod_in_boot_val, prod_in_reset_val,
       test_in_setting, test_in_boot_val, test_in_reset_val
FROM hits
WHERE prod_in_setting OR prod_in_boot_val OR prod_in_reset_val
   OR test_in_setting OR test_in_boot_val OR test_in_reset_val
ORDER BY name;

SELECT COUNT(*) AS pg_settings_ref_hit_count
FROM pg_settings s
CROSS JOIN (SELECT ('vkdoo' || 'snksmezigdrqsxx') AS prod_ref, ('vgfsb' || 'mmcsphmuweklvby') AS test_ref) n
WHERE position(n.prod_ref in coalesce(s.setting, '')) > 0
   OR position(n.prod_ref in coalesce(s.boot_val, '')) > 0
   OR position(n.prod_ref in coalesce(s.reset_val, '')) > 0
   OR position(n.test_ref in coalesce(s.setting, '')) > 0
   OR position(n.test_ref in coalesce(s.boot_val, '')) > 0
   OR position(n.test_ref in coalesce(s.reset_val, '')) > 0;

-- Role/database GUCs: keys only (left of '='), never values.
SELECT split_part(cfg, '=', 1) AS guc_key,
       (position(('vkdoo' || 'snksmezigdrqsxx') in cfg) > 0) AS prod_hit,
       (position(('vgfsb' || 'mmcsphmuweklvby') in cfg) > 0) AS test_hit
FROM pg_db_role_setting
CROSS JOIN LATERAL unnest(setconfig) AS cfg
WHERE position(('vkdoo' || 'snksmezigdrqsxx') in cfg) > 0
   OR position(('vgfsb' || 'mmcsphmuweklvby') in cfg) > 0;

DO $$
DECLARE
  v_user text := current_user::text;
  v_sess text := session_user::text;
  v_db   text := current_database()::text;
  v_prod text := 'vkdoo' || 'snksmezigdrqsxx';
BEGIN
  IF position(v_prod in v_user) > 0
     OR position(v_prod in v_sess) > 0
     OR position(v_prod in v_db) > 0 THEN
    RAISE EXCEPTION 'Refuse: production project ref in session identity';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_stat_activity a
    WHERE a.pid = pg_backend_pid()
      AND (
        position(v_prod in coalesce(a.usename::text, '')) > 0
        OR position(v_prod in coalesce(a.datname::text, '')) > 0
        OR position(v_prod in coalesce(a.application_name, '')) > 0
      )
  ) THEN
    RAISE EXCEPTION 'Refuse: production project ref in this backend session ids';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;

  -- postgres (unqualified) is the mapped pooler role. It does not identify TEST vs production.
  IF v_user NOT IN ('postgres', 'supabase_admin') THEN
    RAISE EXCEPTION 'Refuse: unexpected current_user %', v_user;
  END IF;
END $$;

SELECT COUNT(*) AS public_tables
FROM pg_tables WHERE schemaname = 'public';

SELECT relname AS existing_app_tables
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r'
  AND relname IN ('orders','profiles','wac_system_state','accounting_settings','purchase_lots')
ORDER BY 1;

SELECT (
  NOT EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind = 'r'
      AND relname IN ('orders','profiles','wac_system_state','accounting_settings','purchase_lots')
  )
) AS empty_app_schema;

SELECT EXISTS (
  SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
) AS has_prod_lock_table;

SELECT nspname
FROM pg_namespace
WHERE nspname IN ('auth','storage','extensions','realtime')
ORDER BY 1;
