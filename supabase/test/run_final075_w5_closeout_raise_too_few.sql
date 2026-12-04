-- Negative compile fixture: old mismatched RAISE. Must fail with 42601.
DO $$
DECLARE
  v_acc numeric := 400;
  v_rev numeric := -400;
  v_receipt numeric := 1500;
  v_refund numeric := 1500;
  v_hidden boolean := true;
BEGIN
  RAISE NOTICE 'comm=%/%/% pay=%/% hidden_col=%',
    v_acc, v_rev, v_receipt, v_refund, v_hidden;
END $$;
