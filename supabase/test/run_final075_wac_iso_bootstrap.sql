-- Local isolate seller_app_final075_wac_iso only. No hosted / ops / e2e.

\set ON_ERROR_STOP on

DO $$
BEGIN
  IF current_database() IS DISTINCT FROM 'seller_app_final075_wac_iso' THEN
    RAISE EXCEPTION 'Refuse: expected seller_app_final075_wac_iso, got %', current_database();
  END IF;
END $$;

CREATE SCHEMA IF NOT EXISTS auth;

CREATE TABLE IF NOT EXISTS auth.users (
  id uuid PRIMARY KEY
);

CREATE TABLE IF NOT EXISTS auth.sessions (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  not_after timestamptz
);

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $$ SELECT '07500000-0000-4000-8000-00000000ad01'::uuid $$;

CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
AS $$
  SELECT jsonb_build_object(
    'sub', '07500000-0000-4000-8000-00000000ad01',
    'role', 'authenticated',
    'session_id', '07500000-0000-4000-8000-00000000aa01'
  );
$$;

INSERT INTO auth.users (id) VALUES
  ('07500000-0000-4000-8000-00000000ad01'::uuid),
  ('07500000-0000-4000-8000-00000000ae01'::uuid)
ON CONFLICT (id) DO NOTHING;

INSERT INTO auth.sessions (id, user_id, created_at, updated_at, not_after)
VALUES (
  '07500000-0000-4000-8000-00000000aa01'::uuid,
  '07500000-0000-4000-8000-00000000ad01'::uuid,
  now(), now(), NULL
)
ON CONFLICT (id) DO UPDATE SET user_id = EXCLUDED.user_id, updated_at = now(), not_after = NULL;

DO $$
BEGIN
  EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC';
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM anon';
  END IF;
END $$;

SELECT 'WAC_ISO_BOOTSTRAP_OK' AS status;
