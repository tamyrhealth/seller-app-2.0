-- TEST-only (vgfsbmmcsphmuweklvby). Not production.
-- Minimal login fix: GRANT SELECT on public.profiles to authenticated.
-- No GRANT ALL. No TRUNCATE/REFERENCES/TRIGGER. RLS unchanged.

\echo === BEFORE privileges ===
SELECT has_table_privilege('authenticated', 'public.profiles', 'SELECT') AS auth_sel_profiles,
       has_table_privilege('authenticated', 'public.profiles', 'INSERT') AS auth_ins_profiles,
       has_table_privilege('authenticated', 'public.profiles', 'TRUNCATE') AS auth_trunc_profiles,
       has_table_privilege('anon', 'public.profiles', 'SELECT') AS anon_sel_profiles,
       has_table_privilege('authenticated', 'public.orders', 'SELECT') AS auth_sel_orders,
       has_table_privilege('authenticated', 'public.cities', 'SELECT') AS auth_sel_cities,
       has_table_privilege('authenticated', 'public.products', 'SELECT') AS auth_sel_products,
       has_table_privilege('authenticated', 'public.inventory', 'SELECT') AS auth_sel_inventory;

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

\echo === REPRODUCE authenticated SELECT profiles (expect permission denied) ===
DO $$
BEGIN
  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM 1 FROM public.profiles LIMIT 1;
  RAISE EXCEPTION 'expected permission denied for authenticated SELECT profiles';
EXCEPTION
  WHEN insufficient_privilege THEN
    RAISE NOTICE 'REPRODUCED: authenticated SELECT profiles permission denied';
  WHEN OTHERS THEN
    RAISE EXCEPTION 'unexpected: %', SQLERRM;
END $$;
RESET ROLE;

BEGIN;
GRANT SELECT ON TABLE public.profiles TO authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.profiles FROM authenticated;
REVOKE ALL ON TABLE public.profiles FROM anon;
REVOKE ALL ON TABLE public.profiles FROM PUBLIC;

DO $$
BEGIN
  IF has_table_privilege('authenticated', 'public.profiles', 'SELECT') IS NOT TRUE THEN
    RAISE EXCEPTION 'GRANT SELECT profiles failed';
  END IF;
  IF has_table_privilege('authenticated', 'public.profiles', 'TRUNCATE') THEN
    RAISE EXCEPTION 'TRUNCATE leaked to authenticated on profiles';
  END IF;
  IF has_table_privilege('anon', 'public.profiles', 'SELECT') THEN
    RAISE EXCEPTION 'anon SELECT profiles leaked';
  END IF;
END $$;
COMMIT;

\echo === AFTER: authenticated SELECT should succeed at GRANT layer ===
DO $$
DECLARE
  n int;
BEGIN
  EXECUTE 'SET LOCAL ROLE authenticated';
  SELECT COUNT(*) INTO n FROM public.profiles;
  RAISE NOTICE 'authenticated SELECT profiles after GRANT: rowcount=% (RLS may hide rows without JWT)', n;
EXCEPTION
  WHEN insufficient_privilege THEN
    RAISE EXCEPTION 'still permission denied after GRANT';
END $$;
RESET ROLE;

SELECT has_table_privilege('authenticated', 'public.profiles', 'SELECT') AS auth_sel_profiles_after,
       has_table_privilege('authenticated', 'public.profiles', 'INSERT') AS auth_ins_after,
       has_table_privilege('authenticated', 'public.profiles', 'TRUNCATE') AS auth_trunc_after,
       has_table_privilege('anon', 'public.profiles', 'SELECT') AS anon_sel_after,
       (
         SELECT COUNT(*) FROM information_schema.table_privileges
         WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='SELECT'
       ) AS authenticated_select_count;
