-- Local-only. No hosted GUC. Positive + negative scale checks for W5 verifier rules.
-- Does not touch application tables.

\set ON_ERROR_STOP on

DO $$
DECLARE
  v_unit6 numeric(14,6);
  v_snap2 numeric(12,2);
  v_money2 numeric(14,2);
  v_live6 numeric(14,6);
  v_sale_unit numeric(14,6);
  v_rst_unit numeric(14,6);
  v_sale_delta numeric(14,2);
  v_rst_delta numeric(14,2);
  v_neg int := 0;
BEGIN
  v_unit6 := round(126240::numeric / 162, 6);
  v_snap2 := round(v_unit6, 2);
  v_money2 := round(v_unit6 * 1, 2);
  v_live6 := round(130240::numeric / 167, 6);

  IF v_unit6 IS DISTINCT FROM 779.259259::numeric(14,6) THEN
    RAISE EXCEPTION 'POS fail unit6=%', v_unit6;
  END IF;
  IF v_snap2 IS DISTINCT FROM 779.26::numeric(12,2) THEN
    RAISE EXCEPTION 'POS fail snap2=%', v_snap2;
  END IF;
  IF v_money2 IS DISTINCT FROM 779.26::numeric(14,2) THEN
    RAISE EXCEPTION 'POS fail money2=%', v_money2;
  END IF;
  IF v_live6 IS DISTINCT FROM 779.880240::numeric(14,6) THEN
    RAISE EXCEPTION 'POS fail live6=%', v_live6;
  END IF;
  IF round(v_unit6, 2) IS DISTINCT FROM v_snap2 THEN
    RAISE EXCEPTION 'POS fail round(unit,2) vs snapshot';
  END IF;
  IF v_unit6 IS NOT DISTINCT FROM v_snap2 THEN
    RAISE EXCEPTION 'POS fail: 6dp unit must not equal 2dp snapshot under IS NOT DISTINCT';
  END IF;
  IF v_live6 IS NOT DISTINCT FROM v_snap2 THEN
    RAISE EXCEPTION 'POS fail: live WAC must differ from snapshot';
  END IF;

  v_sale_unit := 779.259259::numeric(14,6);
  v_rst_unit := 779.259259::numeric(14,6);
  v_sale_delta := -779.26::numeric(14,2);
  v_rst_delta := 779.26::numeric(14,2);
  IF v_rst_unit IS DISTINCT FROM v_sale_unit THEN
    RAISE EXCEPTION 'POS fail restore unit != sale unit';
  END IF;
  IF (v_sale_delta + v_rst_delta) IS DISTINCT FROM 0::numeric(14,2) THEN
    RAISE EXCEPTION 'POS fail money net';
  END IF;

  -- NEG: old verifier compared restore unit_cost to snapshot 779.26
  BEGIN
    IF v_rst_unit IS DISTINCT FROM 779.26::numeric(12,2) THEN
      RAISE EXCEPTION 'old-compare';
    END IF;
    RAISE EXCEPTION 'NEG fail: 6dp restore must not match 2dp snapshot';
  EXCEPTION
    WHEN others THEN
      IF SQLERRM LIKE '%old-compare%' THEN
        v_neg := v_neg + 1;
      ELSE
        RAISE;
      END IF;
  END;

  -- NEG: restore unit drifted to 2dp-expanded 779.260000
  BEGIN
    IF 779.260000::numeric(14,6) IS DISTINCT FROM v_sale_unit THEN
      RAISE EXCEPTION 'restore-drift';
    END IF;
    RAISE EXCEPTION 'NEG fail: 779.260000 must not equal sale 779.259259';
  EXCEPTION
    WHEN others THEN
      IF SQLERRM LIKE '%restore-drift%' THEN
        v_neg := v_neg + 1;
      ELSE
        RAISE;
      END IF;
  END;

  -- NEG: sale unit at opening 800
  BEGIN
    IF 800::numeric(14,6) IS DISTINCT FROM v_unit6 THEN
      RAISE EXCEPTION 'stale-unit';
    END IF;
    RAISE EXCEPTION 'NEG fail: opening 800 must not pass as lot WAC';
  EXCEPTION
    WHEN others THEN
      IF SQLERRM LIKE '%stale-unit%' THEN
        v_neg := v_neg + 1;
      ELSE
        RAISE;
      END IF;
  END;

  -- NEG: value_delta not inverted
  BEGIN
    IF (-779.26::numeric(14,2) + (-779.26::numeric(14,2))) IS DISTINCT FROM 0::numeric(14,2) THEN
      RAISE EXCEPTION 'delta-net';
    END IF;
    RAISE EXCEPTION 'NEG fail: double consume must not net 0';
  EXCEPTION
    WHEN others THEN
      IF SQLERRM LIKE '%delta-net%' THEN
        v_neg := v_neg + 1;
      ELSE
        RAISE;
      END IF;
  END;

  -- NEG: round(unit,2) vs wrong snapshot
  BEGIN
    IF round(v_unit6, 2) IS DISTINCT FROM 779.25::numeric(12,2) THEN
      RAISE EXCEPTION 'bad-round';
    END IF;
    RAISE EXCEPTION 'NEG fail: truncated 779.25 must not pass as round-half';
  EXCEPTION
    WHEN others THEN
      IF SQLERRM LIKE '%bad-round%' THEN
        v_neg := v_neg + 1;
      ELSE
        RAISE;
      END IF;
  END;

  IF v_neg IS DISTINCT FROM 5 THEN
    RAISE EXCEPTION 'expected 5 negative hits got %', v_neg;
  END IF;

  RAISE NOTICE 'W5_COGS_ROUNDING_SELFTEST_PASS unit6=% snap2=% money2=% live6=% neg=%',
    v_unit6, v_snap2, v_money2, v_live6, v_neg;
END $$;

SELECT 'W5_COGS_ROUNDING_SELFTEST_PASS' AS verdict;
