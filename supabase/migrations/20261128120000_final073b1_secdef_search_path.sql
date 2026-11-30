-- FINAL-07.3B.1: pin search_path on SECURITY DEFINER helpers that resolved
-- unqualified "profiles" (object-substitution risk). Same body and GRANTs.
-- Does not change EXECUTE grants. Does not disable RLS.

BEGIN;

ALTER FUNCTION public.get_user_role() SET search_path = public;
ALTER FUNCTION public.get_user_city_id() SET search_path = public;

COMMENT ON FUNCTION public.get_user_role() IS
  'SECURITY DEFINER; search_path=public so RLS helpers cannot be redirected via temp objects.';
COMMENT ON FUNCTION public.get_user_city_id() IS
  'SECURITY DEFINER; search_path=public so RLS helpers cannot be redirected via temp objects.';

COMMIT;
