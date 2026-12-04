# FINAL-07.5 — Hosted WAC acceptance

**04.12:** `HOSTED_OPS_CLEANUP_DONE` / `cleanup_ops=0|0|0|legacy|preparing|opening_null`. `WAC_ACTIVATION_NOT_RUN`. Cleanup не повторять.

Post-cleanup verify (скрытый DB password):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final075-hosted-post-cleanup-verify.ps1 -Confirm POST-CLEANUP-VERIFY-VGFSBMMCSPHMUWEKLVBY
```

Последовательность (opening apply **один раз**; activation — отдельный SQL, не prod `wac_activation.sql`):

1. `setup-apply` — begin/opening drafts/ops activate + `admin_wac_opening_apply`. Повтор не пишет opening повторно (`SKIP` если уже applied/active).
2. If W10 soap sale was canceled: one DB-password repair (`post-cancel verify` + opening snapshot reset). Then JWT `setup-apply` (SETUP SKIP, opening apply). Then `final075-hosted-wac-activate.ps1`. `SETUP-catalog-costs` is catalog `cost_price`, not ledger.
3. `-Phase ops` — W3–W13 только при `status=active`.

Не вставлять `.env.test` local demo JWT (`iss=supabase-demo`, без `ref`). Нужен TEST Preview anon `vgfsbmmcsphmuweklvby`. Запуск через local `node --experimental-strip-types`, не `npx tsx`. Fetch timeout 25s. Повтор setup-apply безопасен (SKIP если opening уже applied / ops active).

SETUP + opening apply (скрытый anon: clipboard или prompt; пароль скрытый; env чистится в `finally`):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final075-hosted-wac-acceptance.ps1 -Confirm HOSTED-WAC-ACCEPT-VGFSBMMCSPHMUWEKLVBY -Phase setup-apply
```

После WAIT — одна команда preflight+activation (скрытый DB password):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final075-hosted-wac-activate.ps1 -Confirm WAC-ACTIVATE-VGFSBMMCSPHMUWEKLVBY
```

Затем `-Phase ops` (скрытые пароли seller/manager для ролевых негативов).

Не считать `WAC_ISO_LOCAL_PASS` hosted PASS. JWT/session guards не отключать. Не force-activate. Не подгонять ledger/qty.

## A. После cleanup (ожидание)

`0` orders/ledger/inventory rows, `operations_mode=legacy`, WAC `preparing`, opening NULL, 3 города, 6 SKU, тарифы на месте, GRANT/RLS без изменений.

## B. SETUP (UI TEST Admin, claimed session)

1. `/admin/setup` → begin setup (`admin_begin_setup`).
2. Cutover + lock по штатному UI/RPC.
3. Opening stock 3×6: qty как в B2 (физические остатки согласованы между городами). SQL: `product_cost_ledger` **пусто**.
4. Seller draft net 1500; in-transit A→B при необходимости сценария reserved/in-transit.
5. Ack → `admin_activate_operations`.
6. Freeze: никто не Confirm.

Проверка zero-ops перед WAC:

```sql
SELECT COUNT(*) FROM orders
WHERE status='confirmed' AND COALESCE(is_historical,false)=false AND COALESCE(is_opening,false)=false;
-- ожидается 0
SELECT status, opening_applied_at FROM wac_system_state WHERE id=true;
-- preparing / null
SELECT COUNT(*) FROM product_cost_ledger; -- 0
```

Opening qty/value preview: `admin_wac_opening_preview('[]')` → `can_apply=true`. Зафиксировать fingerprint, `qty_wac`, `inventory_value`, reserved, in-transit.

## C. WAC opening + activation

1. `admin_wac_opening_apply(fingerprint, '[]')` под admin JWT.
2. `opening_applied_at` NOT NULL, status ещё `preparing`, qty inventory не изменилась.
3. Активация **не** `supabase/prod/wac_activation.sql`.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final075-hosted-wac-activate.ps1 -Confirm WAC-ACTIVATE-VGFSBMMCSPHMUWEKLVBY
```

Ожидание: `wac_system_state.status=active`. Повтор без preparing → ROLLBACK/RAISE.

## D. Операционные кейсы (после active)

| ID | Сценарий | Ожидание |
|---|---|---|
| W1 | opening qty/value | ledger value = preview; unit = catalog/opening |
| W2 | reserved / in-transit | `wac_qty_reserved` / `wac_qty_in_transit` совпадают с SETUP; opening qty_wac не путает in-transit |
| W3 | lot receive | `admin_purchase_lot_save` + `receive`; WAC unit меняется |
| W4 | lot receive повтор | один `product_cost_events` purchase на lot |
| W5 | продажа | `cost_price_snapshot` = `wac_current_unit` на confirm |
| W6 | COGS snapshot | item snapshot не плывёт после следующего lot |
| W7 | cancel | qty restore; commission reversal once |
| W8 | transfer | qty city A/B; WAC unit SKU не ломается |
| W9 | confirm idempotency_key | тот же order id, один accrual |
| W10 | negative: sale before opening apply | `preparing` **разрешает** production `confirm_order`; acceptance больше не вызывает продажу. Preflight: 0 live sales. |
| W11 | negative: `apply_inventory_restock` | отказ при WAC active |
| W12 | negative: preview fingerprint stale | `WAC stock changed since preview` |
| W13 | P&L | period recon: revenue − COGS(WAC snapshots) − commission net − opex; SETUP adj excluded; unclassified 0 |

Негативы seller/manager на WAC admin RPC — штатный deny (session/role), без GRANT expansion.

### Hosted baseline after diagnostic JWT lot (do not delete)

- Diagnostic lot `a71c1296-b825-4b49-aa6f-1828699776bd` received, Ginger +2 / +1040.
- Freight live: only `f873cb3e-8768-488b-b9be-798ac25d1bbb` = 200. Dup `8ee976a9` voided.
- W1 before T075-WAC-1: Ginger 152 / 121040 / unit `round(121040/152,6)=796.315789`; Soap 107 / 16050 / 150.
- After T075-WAC-1 receive 10 @ 5000+200: Ginger 162 / 126240 / `779.259259`. Sale COGS `round(779.259259,2)=779.26`.
- After T075-WAC-2 receive 5 @ 4000 and W7 cancel: Ginger 167 / 130240 / `779.880240`.
- Resume: reuse freight 200, do not recreate expenses/lots/orders/transfers. Assertions are exact values, not `qty>0`.
- W5 historical COGS: `admin_order_item_cost_snapshots` → `cost_price_snapshot=779.26` (`numeric(12,2)`). `product_cost_events.unit_cost` sale **and** cancel_restore = `779.259259` (`numeric(14,6)`). `round(unit_cost,2)=snapshot`. `value_delta` −779.26 / +779.26. Do not compare 6dp unit to 2dp snapshot.
- After W5 FAIL (`line={}`): `scripts/final075-hosted-w5-cogs-closeout.ps1` (COGS + privs + recon, one DB password).
- 04.12 hosted FAIL `commission acc=180.00 rev=-180.00 net_abs=0.00 expected 400 / 400 / 0`: verifier mixed last-W5 ledger with PnL aggregate. Evidence `tmp/final075-w5-cogs-commission-scope-fail-evidence.json`. Per-order `84531da5` = Ginger 180 / -180 / 0. Aggregate three canceled sales = 400 / -400 / 0 (W10 40 + prev W5 180 + last W5 180). Opening adj 1500 excluded. Local rehearse must seed that leftover set, not a single 400 row.
- Versioned future prod (not applied in 07.5): `supabase/migrations/20261204180000_wac_lot_internal_definer_acl.sql`, `supabase/migrations/20261204190000_wac_lot_balance_protect_definer.sql`.


## E. После hosted WAC PASS (ещё не сейчас)

Финальные регрессии, security gate, secret scan, точечный commit/push `preview/final-07.5`, Preview READY, smoke, закрывающий отчёт FINAL-07.5. **CLOSED PASS только тогда.**
