# Cleanup plan for accumulated isolate fixtures

Status: **plan + dry-run list only**. No deletes, no dump restore, no mass backfill.

## Keep (owner / audit evidence)

- Orders N000427, N000428, N000475 and any order **without** autotest comment prefixes below.
- Manual stock on Алматы-Офис and other real cities (not `E2E-LAB`).
- Seller balances for real sellers (not `E2E-LAB Seller`).
- Snapshots under `snapshots/final03/`.
- Files under `tmp/final03-audit/` (reports).

## Candidates to delete later (after owner OK)

Comment / name prefixes created by autotests:

- `FINAL03-OPS-`
- `FINAL03-E2E-`
- `FINAL03-E2EFF-`
- `E2E-TARIFF-` (should live on `seller_app_lan_e2e`, not isolate)
- Product names matching those prefixes
- Purchase lots with those lot_number prefixes
- City `E2E-LAB` and related inventory **only if** owner no longer needs UI 360 ₸ proofs on isolate

SQL dry-run (isolate): `npx tsx scripts/final03-fixture-cleanup-dryrun.ts`

## Suggested delete order (when approved)

1. `order_payments` / `seller_ledger` / `order_items` for fixture `orders`.
2. Fixture `orders`.
3. Fixture `inventory` rows for fixture products in E2E-LAB only.
4. Fixture `products`, then E2E-LAB city/seller/plan if unused.

Never `TRUNCATE` shared tables. Never restore an old dump over isolate without an explicit owner yes.
