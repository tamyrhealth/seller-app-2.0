-- Read-only negatives after drafts-only patch. No DML. Not Production.

DO $$
DECLARE
  v_setup_count integer;
  v_setup_sum numeric;
  v_unclass_count integer;
  v_unclass_sum numeric;
  v_spoof_count integer;
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;

  SELECT COUNT(*), COALESCE(SUM(l.amount), 0)
    INTO v_setup_count, v_setup_sum
  FROM public.seller_ledger l
  WHERE l.entry_type = 'adjustment'
    AND public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id);

  SELECT COUNT(*), COALESCE(SUM(l.amount), 0)
    INTO v_unclass_count, v_unclass_sum
  FROM public.seller_ledger l
  WHERE l.entry_type = 'adjustment'
    AND NOT public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id);

  SELECT COUNT(*)
    INTO v_spoof_count
  FROM public.seller_ledger l
  WHERE l.entry_type = 'adjustment'
    AND lower(btrim(COALESCE(l.comment, ''))) = 'opening_balance'
    AND NOT public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id);

  IF v_setup_count < 1 THEN
    RAISE EXCEPTION 'expected at least one SETUP opening ledger row';
  END IF;
  IF v_setup_sum IS DISTINCT FROM 1500 THEN
    RAISE EXCEPTION 'SETUP opening sum expected 1500, got %', v_setup_sum;
  END IF;
  IF v_unclass_count <> 0 OR v_unclass_sum IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 'unexpected unclassified adjustments count=% sum=%', v_unclass_count, v_unclass_sum;
  END IF;
  IF v_spoof_count <> 0 THEN
    RAISE EXCEPTION 'comment-only opening_balance rows must stay unclassified if present; count=%', v_spoof_count;
  END IF;
END $$;

SELECT 'opening_row_drafts_only' AS opening_row_kind;

SELECT concat_ws('|',
  COUNT(*)::text,
  COUNT(*) FILTER (WHERE applied_operation_id IS NOT NULL)::text,
  COALESCE(SUM(payable_to_seller - COALESCE(seller_owes_business, 0)), 0)::text
) AS opening_seller_drafts_applied
FROM public.opening_seller_drafts;

SELECT concat_ws('|',
  COUNT(*)::text,
  COALESCE(SUM(l.amount), 0)::text
) AS setup_opening_ledger
FROM public.seller_ledger l
WHERE l.entry_type = 'adjustment'
  AND public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id);

SELECT concat_ws('|',
  COUNT(*)::text,
  COALESCE(SUM(l.amount), 0)::text
) AS unclassified_adjustments
FROM public.seller_ledger l
WHERE l.entry_type = 'adjustment'
  AND NOT public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id);
