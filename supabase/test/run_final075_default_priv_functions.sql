-- Safe app-owner default privileges only. Does not touch supabase_admin / storage / graphql.
-- FOR ROLE postgres IN SCHEMA public: new functions must not inherit PUBLIC EXECUTE.

\set ON_ERROR_STOP on

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;
END $$;

-- PG merges default privileges onto acldefault, so PUBLIC EXECUTE still appears
-- on new functions. Per-function REVOKE (existing GRANT_CLOSE) is required.
-- Optional iso event trigger strips PUBLIC after CREATE FUNCTION in schema public.
-- Does not touch supabase_admin / storage / graphql. Not for hosted without agreement.
DO $$
BEGIN
  IF current_database() IS DISTINCT FROM 'seller_app_final075_wac_iso' THEN
    RAISE EXCEPTION 'Refuse: default-priv helper is iso-only, got %', current_database();
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public._final075_revoke_new_fn_public()
RETURNS event_trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT c.objid
    FROM pg_event_trigger_ddl_commands() c
    WHERE c.command_tag IN ('CREATE FUNCTION', 'CREATE PROCEDURE')
      AND c.schema_name = 'public'
      AND c.object_type IN ('function', 'procedure')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', r.objid::regprocedure);
  END LOOP;
END;
$$;

DROP EVENT TRIGGER IF EXISTS final075_revoke_fn_public;
CREATE EVENT TRIGGER final075_revoke_fn_public
  ON ddl_command_end
  WHEN TAG IN ('CREATE FUNCTION', 'CREATE PROCEDURE')
  EXECUTE FUNCTION public._final075_revoke_new_fn_public();
