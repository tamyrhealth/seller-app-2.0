-- Align API roles with post-07.3B.2 verified copy. Do not grant extra to anon.
-- New hosted projects may auto-GRANT tables to anon/authenticated; revoke anon table rights.
-- Function EXECUTE for authenticated comes from the schema dump (do not GRANT ALL FUNCTIONS).

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE TRUNCATE, REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA public FROM authenticated;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM anon;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM anon;

GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

GRANT ALL ON ALL TABLES IN SCHEMA public TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO service_role;
GRANT ALL ON ALL FUNCTIONS IN SCHEMA public TO service_role;

GRANT SELECT ON TABLE public.accounting_settings TO authenticated;
GRANT SELECT ON TABLE public.historical_import_batches TO authenticated;
GRANT SELECT ON TABLE public.historical_import_keys TO authenticated;
GRANT SELECT ON TABLE public.missed_order_policy TO authenticated;
GRANT SELECT ON TABLE public.missed_order_requests TO authenticated;
GRANT SELECT ON TABLE public.order_payments TO authenticated;
