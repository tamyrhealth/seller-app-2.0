-- Read-only hosted TEST close-verify. No DDL. No values of secrets.

SELECT 'public_fn=' || COUNT(*)::text
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public';

SELECT p.proname, p.pronargs, p.prorettype::regtype AS return_type, p.prosecdef,
       pg_get_userbyid(p.proowner) AS owner,
       coalesce(array_to_string(p.proconfig, ','), '') AS proconfig
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND p.proname = 'rls_auto_enable';

SELECT e.evtname, e.evtevent, e.evtfoid::regprocedure AS fn
FROM pg_event_trigger e
JOIN pg_proc p ON p.oid = e.evtfoid
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND p.proname = 'rls_auto_enable';

SELECT CASE WHEN EXISTS (
         SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.proname = 'rls_auto_enable' AND p.pronargs = 0
       )
       THEN has_function_privilege('anon', 'public.rls_auto_enable()', 'EXECUTE')
       END AS anon_exec_rls_auto,
       CASE WHEN EXISTS (
         SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.proname = 'rls_auto_enable' AND p.pronargs = 0
       )
       THEN has_function_privilege('authenticated', 'public.rls_auto_enable()', 'EXECUTE')
       END AS auth_exec_rls_auto;

SELECT relname AS public_no_rls
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r' AND NOT c.relrowsecurity
ORDER BY 1;

SELECT grantee, privilege_type, COUNT(*) AS n
FROM information_schema.table_privileges
WHERE table_schema = 'public'
  AND grantee IN ('anon', 'authenticated', 'service_role', 'PUBLIC')
GROUP BY 1, 2
ORDER BY 1, 2;

SELECT privilege_type, COUNT(*) AS authenticated_n
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'authenticated'
GROUP BY 1 ORDER BY 1;

SELECT COUNT(*) AS authenticated_truncate
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'authenticated' AND privilege_type = 'TRUNCATE';
SELECT COUNT(*) AS authenticated_references
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'authenticated' AND privilege_type = 'REFERENCES';
SELECT COUNT(*) AS authenticated_trigger
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'authenticated' AND privilege_type = 'TRIGGER';
SELECT COUNT(*) AS authenticated_select
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'authenticated' AND privilege_type = 'SELECT';

SELECT COUNT(*) AS anon_table_privs
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'anon';

SELECT has_table_privilege('anon', 'public.cities', 'SELECT') AS anon_sel_cities,
       has_table_privilege('anon', 'public.orders', 'TRUNCATE') AS anon_trunc_orders,
       has_table_privilege('authenticated', 'public.orders', 'SELECT') AS auth_sel_orders,
       has_table_privilege('authenticated', 'public.orders', 'INSERT') AS auth_ins_orders,
       has_table_privilege('authenticated', 'public.orders', 'TRUNCATE') AS auth_trunc_orders,
       has_table_privilege('service_role', 'public.orders', 'SELECT') AS sr_sel_orders,
       has_table_privilege('service_role', 'public.orders', 'TRUNCATE') AS sr_trunc_orders;

SELECT COUNT(*) AS exec_authenticated
FROM information_schema.routine_privileges
WHERE specific_schema = 'public' AND grantee = 'authenticated' AND privilege_type = 'EXECUTE';

SELECT p.proname AS rpc,
       p.prosecdef AS secdef,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') AS authenticated_execute,
       has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_execute,
       has_function_privilege('service_role', p.oid, 'EXECUTE') AS service_role_execute
FROM pg_proc p
WHERE p.pronamespace = 'public'::regnamespace
  AND p.proname IN (
    'admin_begin_setup',
    'admin_activate_operations',
    'admin_setup_bundle',
    'claim_active_auth_session',
    'admin_opening_stock_upsert'
  )
ORDER BY 1;

SELECT event_object_schema, event_object_table, trigger_name, action_timing, event_manipulation
FROM information_schema.triggers
WHERE event_object_schema IN ('auth', 'storage')
   OR trigger_name ILIKE '%profile%'
   OR action_statement ILIKE '%handle_new_user%'
ORDER BY 1, 2, 3;

SELECT n.nspname, p.proname
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE p.proname IN ('handle_new_user', 'on_auth_user_created')
ORDER BY 1, 2;

SELECT (SELECT COUNT(*) FROM public.cities) AS cities,
       (SELECT COUNT(*) FROM public.products) AS products,
       (SELECT COUNT(*) FROM public.orders) AS orders,
       (SELECT COUNT(*) FROM public.profiles WHERE role = 'seller') AS sellers;

SELECT EXISTS (
  SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
) AS has_prod_lock_table;

SELECT c.relname, c.relrowsecurity, c.relforcerowsecurity
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relname = 'wac_mutation_grant';
