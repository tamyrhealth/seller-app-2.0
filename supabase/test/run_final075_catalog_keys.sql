SELECT key FROM (
  SELECT 'T:' || relname AS key FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
   WHERE n.nspname='public' AND c.relkind='r'
  UNION ALL
  SELECT 'C:' || table_name || '.' || column_name || ':' || data_type || ':' || is_nullable
    FROM information_schema.columns WHERE table_schema='public'
  UNION ALL
  SELECT 'I:' || indexname FROM pg_indexes WHERE schemaname='public'
  UNION ALL
  SELECT 'K:' || conname || ':' || contype::text
    FROM pg_constraint c JOIN pg_namespace n ON n.oid=c.connamespace
   WHERE n.nspname='public'
  UNION ALL
  SELECT 'F:' || p.proname || '/' || p.pronargs::text
    FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public'
  UNION ALL
  SELECT 'P:' || policyname || ':' || tablename FROM pg_policies WHERE schemaname='public'
  UNION ALL
  SELECT 'G:' || event_object_table || ':' || trigger_name
    FROM information_schema.triggers WHERE trigger_schema='public'
  UNION ALL
  SELECT 'A:' || grantee || ':' || table_name || ':' || privilege_type
    FROM information_schema.table_privileges
   WHERE table_schema='public' AND grantee IN ('anon','authenticated','service_role')
  UNION ALL
  SELECT 'E:' || grantee || ':' || routine_name || ':' || privilege_type
    FROM information_schema.routine_privileges
   WHERE specific_schema='public' AND grantee IN ('anon','authenticated','service_role')
) s
ORDER BY 1;
