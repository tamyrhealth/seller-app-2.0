# FINAL-07.5 — Resume 04.12.2026 (hosted W5 closeout PASS)

Hosted: `W5_COGS_VERIFY_PASS` + `LEDGER_PRIVS_INSPECT_OK` + `HOSTED_W5_COGS_CLOSEOUT_PASS`. Git **`67eda0b`**. Preview READY `dpl_6UJ2bwBWEqMbuhF2yzF7CJRY66iB`. WAC **active**. Cleanup / SETUP / opening / activation / Phase ops **не** повторять. Полный CLOSED PASS не ставится (остатки в FINAL075-REPORT).

## FAIL → PASS (не стирать evidence)

1. Deferred INVOKER lots 42501 → DEFINER (`HOSTED_WAC_LOT_DEFERRED_FIX_PASS`). App bug.
2. W5-cogs `line={}` → runner/hidden column (`tmp/final075-phase-ops-w5-cogs-fail-evidence.json`). Verifier.
3. restore unit 6dp vs snapshot 2dp (`tmp/final075-w5-cogs-restore-unit-fail-evidence.json`). Verifier.
4. RAISE 42601 (`tmp/final075-w5-cogs-raise-42601-evidence.json`). Verifier.
5. commission 180 vs expected 400 (`tmp/final075-w5-cogs-commission-scope-fail-evidence.json`). Verifier scope. Per-order 180; aggregate 400.

Local rehearse must use hosted-like leftovers, not a single 400 row.

## Не делать

Production / master / lock / 07.6 / domain / Promote. Не wipe TEST. Future prod SQL only after audit: `20261204180000_wac_lot_internal_definer_acl.sql`, `20261204190000_wac_lot_balance_protect_definer.sql` (refuse `_final073b2_maintenance`).
