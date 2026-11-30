-- Read-only catalog fingerprint of public schema. No data dump.
\pset tuples_only off
\pset format aligned

SELECT 'tables=' || COUNT(*)::text FROM pg_tables WHERE schemaname = 'public';
SELECT 'views=' || COUNT(*)::text FROM pg_views WHERE schemaname = 'public';
SELECT 'fns=' || COUNT(*)::text
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public';
SELECT 'policies=' || COUNT(*)::text FROM pg_policies WHERE schemaname = 'public';
SELECT 'triggers=' || COUNT(*)::text FROM information_schema.triggers WHERE trigger_schema = 'public';
SELECT 'indexes=' || COUNT(*)::text FROM pg_indexes WHERE schemaname = 'public';
SELECT 'constraints=' || COUNT(*)::text
FROM pg_constraint c JOIN pg_namespace n ON n.oid = c.connamespace WHERE n.nspname = 'public';
SELECT 'rls_on=' || COUNT(*)::text
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r' AND c.relrowsecurity;
SELECT 'grants_authenticated=' || COUNT(*)::text
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'authenticated';
SELECT 'grants_anon=' || COUNT(*)::text
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'anon';
SELECT 'grants_service_role=' || COUNT(*)::text
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'service_role';
SELECT 'exec_authenticated=' || COUNT(*)::text
FROM information_schema.routine_privileges
WHERE specific_schema = 'public' AND grantee = 'authenticated';

SELECT 'wac_status=' || COALESCE((SELECT status FROM public.wac_system_state WHERE id), 'MISSING');
SELECT 'ops_mode=' || COALESCE((SELECT operations_mode FROM public.accounting_settings WHERE id), 'MISSING');
SELECT 'acct_locked=' || COALESCE((SELECT locked::text FROM public.accounting_settings WHERE id), 'MISSING');
SELECT 'mop=' || COALESCE((SELECT COUNT(*)::text FROM public.missed_order_policy), '0');
SELECT 'cities=' || COALESCE((SELECT COUNT(*)::text FROM public.cities), '0');
SELECT 'products=' || COALESCE((SELECT COUNT(*)::text FROM public.products), '0');
SELECT 'orders=' || COALESCE((SELECT COUNT(*)::text FROM public.orders), '0');
SELECT 'sellers=' || COALESCE((SELECT COUNT(*)::text FROM public.profiles WHERE role = 'seller'), '0');
SELECT 'lock_table=' || EXISTS (
  SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
)::text;
