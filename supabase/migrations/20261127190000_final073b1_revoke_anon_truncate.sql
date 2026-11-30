-- FINAL-07.3B.1 security: revoke TRUNCATE (bypasses RLS) and unused DML from anon.
-- Does not disable RLS. Does not change admin/manager/seller RPC contracts.
-- Safe to apply on rehearsal; production only after 07.3B.2.

BEGIN;

REVOKE TRUNCATE, REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON public.cities FROM anon;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON public.profiles FROM anon;
REVOKE TRUNCATE, REFERENCES, TRIGGER ON public.cities FROM authenticated;
REVOKE TRUNCATE, REFERENCES, TRIGGER ON public.profiles FROM authenticated;

DO $$
BEGIN
  IF to_regprocedure('public.admin_import_historical_sale(jsonb)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.admin_import_historical_sale(jsonb) FROM PUBLIC, anon, authenticated;
  END IF;
  IF to_regprocedure('public.admin_import_historical_opening_stock(text, uuid, uuid, numeric, timestamptz, numeric)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.admin_import_historical_opening_stock(text, uuid, uuid, numeric, timestamptz, numeric) FROM PUBLIC, anon, authenticated;
  END IF;
  IF to_regprocedure('public.admin_import_historical_purchase(text, uuid, uuid, numeric, timestamptz, numeric)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.admin_import_historical_purchase(text, uuid, uuid, numeric, timestamptz, numeric) FROM PUBLIC, anon, authenticated;
  END IF;
  IF to_regprocedure('public.admin_import_historical_cancel(text, timestamptz, text)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.admin_import_historical_cancel(text, timestamptz, text) FROM PUBLIC, anon, authenticated;
  END IF;
  IF to_regprocedure('public.admin_import_historical_transfer(text, uuid, uuid, timestamptz, jsonb)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.admin_import_historical_transfer(text, uuid, uuid, timestamptz, jsonb) FROM PUBLIC, anon, authenticated;
  END IF;
  IF to_regprocedure('public.admin_import_historical_expense(text, uuid, date, text, numeric, uuid, text)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.admin_import_historical_expense(text, uuid, date, text, numeric, uuid, text) FROM PUBLIC, anon, authenticated;
  END IF;
  IF to_regprocedure('public.admin_import_historical_payout(text, uuid, uuid, numeric, timestamptz, text)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.admin_import_historical_payout(text, uuid, uuid, numeric, timestamptz, text) FROM PUBLIC, anon, authenticated;
  END IF;
  IF to_regprocedure('public.admin_import_historical_payment(text, text, timestamptz, numeric, text, uuid)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.admin_import_historical_payment(text, text, timestamptz, numeric, text, uuid) FROM PUBLIC, anon, authenticated;
  END IF;
END $$;

COMMIT;
