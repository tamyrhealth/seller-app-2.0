-- Read-only ACL snapshot. TEST only.
SELECT current_user AS current_user_name,
       current_database() AS db,
       EXISTS (
         SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
         WHERE n.nspname='public' AND c.relname='_final073b2_maintenance'
       ) AS lock_table;

SELECT c.relname AS table_name,
       has_table_privilege('authenticated', c.oid, 'SELECT') AS sel,
       has_table_privilege('authenticated', c.oid, 'INSERT') AS ins,
       has_table_privilege('authenticated', c.oid, 'UPDATE') AS upd,
       has_table_privilege('authenticated', c.oid, 'DELETE') AS del,
       has_table_privilege('authenticated', c.oid, 'TRUNCATE') AS trunc,
       has_table_privilege('anon', c.oid, 'SELECT') AS anon_sel,
       c.relrowsecurity AS rls
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r'
ORDER BY 1;

SELECT grantee, privilege_type, COUNT(*) AS n
FROM information_schema.table_privileges
WHERE table_schema='public' AND grantee IN ('anon','authenticated','PUBLIC')
GROUP BY 1, 2
ORDER BY 1, 2;

SELECT COUNT(*) AS exec_authenticated
FROM information_schema.routine_privileges
WHERE specific_schema='public' AND grantee='authenticated' AND privilege_type='EXECUTE';
SELECT COUNT(*) AS exec_public
FROM information_schema.routine_privileges
WHERE specific_schema='public' AND grantee='PUBLIC' AND privilege_type='EXECUTE';

SELECT p.proname, p.prosecdef,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_exec,
       has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_exec
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname='public' AND p.prosecdef
ORDER BY 1;
