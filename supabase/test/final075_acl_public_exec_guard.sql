-- Fail if any public function has effective PUBLIC EXECUTE (NULL ACL => acldefault).
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f'::"char", p.proowner))) e ON true
    WHERE n.nspname = 'public' AND e.grantee = 0 AND e.privilege_type = 'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'effective PUBLIC EXECUTE remains on public functions';
  END IF;
END $$;
