-- Post-apply verification on hosted TEST. Prefer read-only session.
\i supabase/test/run_final075_catalog_snapshot.sql

SELECT 'anon_table_privs=' || COUNT(*)::text
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'anon';

SELECT has_table_privilege('anon', 'public.cities', 'SELECT') AS anon_sel_cities,
       has_table_privilege('anon', 'public.orders', 'INSERT') AS anon_ins_orders,
       has_schema_privilege('authenticated', 'public', 'USAGE') AS auth_usage,
       has_schema_privilege('service_role', 'public', 'USAGE') AS sr_usage;
