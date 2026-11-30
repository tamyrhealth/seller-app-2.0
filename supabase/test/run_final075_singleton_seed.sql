-- Non-PII singleton rows required for launch-like empty DB after schema-only dump.
-- No profiles, cities, products, orders, auth.users.
-- Protect triggers: replica role if permitted; otherwise inserts match migration defaults.

DO $$
BEGIN
  BEGIN
    EXECUTE 'SET LOCAL session_replication_role = replica';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  INSERT INTO public.wac_system_state (id, status, updated_at, updated_by, note)
  VALUES (true, 'preparing', now(), NULL, 'final075 empty test')
  ON CONFLICT (id) DO UPDATE
    SET status = EXCLUDED.status
    WHERE public.wac_system_state.status IS DISTINCT FROM 'active';

  INSERT INTO public.accounting_settings (
    id, cutover_at, locked, updated_at, updated_by,
    operations_mode, operations_activated_at, operations_activated_by, setup_ack
  ) VALUES (
    true, NULL, false, now(), NULL, 'legacy', NULL, NULL, '{}'::jsonb
  )
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.missed_order_policy (id, manager_max_days, closed_before, updated_at)
  VALUES (true, 14, NULL, now())
  ON CONFLICT (id) DO NOTHING;
END $$;
