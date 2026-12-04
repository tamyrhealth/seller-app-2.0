# FINAL-07.5 — Hosted WAC clean rehearsal (подготовка закрыта; wipe не выполнен)

**Статус 04.12.2026:** локальная репетиция wipe + ops-data restore **PASS**. Hosted TEST **не очищать** без отдельного confirm. **CLOSED PASS нет.** Production / master / lock / Protection / домен / FINAL-07.6 / платные ресурсы не трогались.

## 1. Закрытие предыдущих hosted acceptance (до wipe)

Источник: `FINAL075-REPORT.md`, dumps в `%LOCALAPPDATA%\seller-app-final075-backups\` (вне git).

| Показатель | Факт |
|---|---|
| TEST ref | `vgfsbmmcsphmuweklvby` |
| Preview | `preview/final-07.5` HEAD `b97f991` |
| Ops snapshot | `13\|13\|14\|528.000\|17\|preparing` (orders / items / ledger / qty / payments / WAC) |
| WAC | `preparing`, `opening_applied_at` NULL |
| operations_mode | `active`, cutover `2026-11-29 19:00Z`, activated `2026-11-30` |
| P&L ноябрь (expenses complete) | выручка 27550 / себест. 14250 / вал. 13300 / комиссии 3360 / reversal 360 / net comm 3000 / opex 500 / net **9800** |
| SETUP adj | 1500 excluded (drafts-only helper) |
| unclassified | 0 |
| liability | 4500 |
| reserved / transfers | reserved 7; transfers 2 |
| ACL | `GRANT_CLOSE_SQL_VERIFY_PASS` (после patch) |
| Patch | `OPENING_ROW_DRAFTS_ONLY_PATCH_DONE` |
| W2 dump SHA256 | `C02860BAC363F609A3328809BA4495FE0307BCB3EC0F2CCC4B40BCCC6BC88A97` |
| Post-patch dump SHA256 | `FD94917A97EBC6106709740F562793F95EB8DD8D1062F76F27E1F0E113EBF66A` (1320491 bytes) |

Найденные/исправленные баги, уже закрытые на TEST (не повторять wipe ради них):

- opening-row classifier по comment → drafts-only `applied_operation_id`
- GRANT wrap на cancel/report/tariff (B1-09 primary 403)
- `apply_block5174.md` stop-phrase (локальный harness, не hosted data)
- WAC на живых 528 vs SETUP 527 и продажах **не** «чинили» подгонкой ledger — путь: re-init

`WAC_ISO_LOCAL_PASS` — только порядок, **не** hosted WAC PASS.

## 2. Allowlist wipe vs keep

Скрипт: `supabase/test/run_final075_hosted_ops_cleanup.sql`. Любая лишняя public-таблица → RAISE до DELETE.

### Wipe (synthetic operational data)

`action_logs`, `assistant_*`, `client_operations`, `finance_expense_events`, `finance_expenses`, `historical_import_*`, `inventory`, `inventory_movements`, `missed_order_requests`, `opening_*`, `order_*`, `product_cost_*`, `purchase_lot_*`, `seller_goods_*`, `seller_ledger`, `seller_missing_rate_restore_events`, `stock_transfer_*`, `user_active_sessions`.

После wipe: sequences `orders_order_number_seq`, `stock_transfers_number_seq`, `seller_goods_issues_number_seq`, `assistant_chats_chat_number_seq` → 1. `accounting_settings.operations_mode=legacy`, cutover/lock/activation cleared. `wac_system_state` остаётся `preparing`, opening fields NULL.

### Keep (не DROP, counts не менять)

| Класс | Объекты |
|---|---|
| Auth | `auth.users` / identities / sessions schema — не в wipe |
| Profiles | `profiles` |
| Города / товары / цены / себест. каталога | `cities`, `products` (T075-A/B/C, 6 SKU, cost 800/400/1200/1800/150/300) |
| Тарифы / назначения | `seller_tariff_plans`, `seller_tariff_rates`, `seller_tariff_assignments`, `seller_rate_overrides` |
| Категории / policy | `finance_expense_categories`, `missed_order_policy` |
| WAC config rows | `wac_system_state` (row kept), `wac_mutation_grant` |
| Accounting row | `accounting_settings` (row kept, mode reset) |
| Functions / RLS / GRANT / triggers | не DROP; replica только внутри транзакции wipe, затем `origin` |
| Storage | не трогать |

## 3. FK / leftover / cutover

Hosted FAIL 04.12: `postgres.vgfsbmmcsphmuweklvby` **не** superuser, `SET session_replication_role=replica` → insufficient_privilege **до DELETE** → ROLLBACK. Локальная репетиция раньше шла как `supabase_admin` (superuser) — ложный PASS.

Исправление (режим `origin`, как FINAL073B2, без replica): именованный `DISABLE TRIGGER` только user-триггеров wipe-set (38 шт., protect/session-guard; **не** FK/RI) → NULL циклов `goods_issue_id`/`ledger_id`/`reverses_id` (без нарушения CHECK reversal) → многопроходный `DELETE` с ловлей только `foreign_key_violation` → `ENABLE` + сверка `tgenabled`. Keep-триггеры (accounting/WAC/каталог/тарифы) не трогать. `wac_system_state` не UPDATE (уже preparing/opening NULL; `auth.uid()` на hosted есть, на local restore — нет).

Повтор локально как `postgres|false|origin`: wipe `0|0|0|legacy|preparing|3|6|3`, integ `origin|0|107|50`, GUC ROLLBACK `13|14|528|active|origin|0`.

Идемпотентность (`historical_import_keys`, order keys), opening drafts, activation audit, cost ledger/events, inventory, finance journal — всё в wipe. Не остаётся старого cutover/`operations_activated_at`.

## 4. Локальная репетиция (не ops/e2e/iso)

Команда (уже выполнена):

`powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final075-cleanup-rehearse-local.ps1 -Confirm REHEARSE-CLEANUP-LOCAL-POST-PATCH`

| Шаг | Результат |
|---|---|
| Clone | `seller_app_final075_post_patch_restore` → `seller_app_final075_cleanup_rehearse` |
| Wipe | `CLEANUP_REHEARSE_WIPE_OK` `0\|0\|0\|legacy\|preparing\|3\|6\|3` |
| Fail-closed | GUC null / `wrong` → ERROR, ROLLBACK; после этого всё ещё `13\|14\|528.000\|active` |
| Ops-data restore | `OPS_DATA_RESTORE_OK` `13\|13\|14\|528.000\|17\|preparing` + mode `active` |

Локальный postgres не superuser: wipe/restore шли как `supabase_admin`. Hosted Session pooler `postgres.vgfsbmmcsphmuweklvby` — superuser, replica доступен.

## 5. RLS / ACL restore — ограничение

Полный hosted restore dump **не доказан** и **не выполнять**: dump 17.12, local 17.11 `pg_attver`; `--no-acl` ≠ hosted GRANT; RLS падает без `auth.uid()`. `--no-acl` restore **не** rollback.

Проверенный откат wipe: **только TABLE DATA** wipe-set + `accounting_settings` + `wac_system_state` + SEQUENCE SET из post-patch dump, `--disable-triggers`, без смены schema/auth/ACL. Локально PASS. Hosted скрипт готов, **не запущен**: `scripts\final075-hosted-ops-data-restore.ps1 -Confirm RESTORE-OPS-DATA-VGFSBMMCSPHMUWEKLVBY` (только если wipe уже сделан и mode `legacy`). Не делает `ALTER DATABASE postgres`.

## 6. SETUP → WAC (фактический код)

1. `admin_begin_setup` — отказ если `operations_mode=active` или есть live confirmed non-opening orders. Поэтому wipe ставит **legacy**.
2. `admin_opening_stock_upsert` — только `setup`; пишет drafts + `inventory` + movement `opening_balance`; **не** `product_cost_ledger` (FINAL075).
3. ack + `admin_activate_operations` — применяет remaining drafts, mode `active`.
4. **Ноль** confirmed operational sales до WAC. Operational activation до WAC допустим при пустых продажах.
5. `admin_wac_opening_preview` / `admin_wac_opening_apply` — `wac_require_active_admin` (`auth.uid()` admin). Не SQL-bypass, не отключение guards.
6. `supabase/prod/wac_activation.sql` **нельзя** на hosted TEST: `current_database() IN ('postgres')` RAISE. Это heuristic local maintenance, не WAC-инвариант. Hosted активация: `supabase/test/run_final075_wac_activation_hosted.sql` (GUC fingerprint, T075 catalog, `opening_applied_at`, status preparing, 0 live sales, тот же DISABLE TRIGGER USER + protect). **Не запускать** до opening apply.

## 7. Hosted cleanup (не выполнять сейчас)

Транзакция BEGIN/COMMIT, fingerprint GUC, T075 3/6, ops must `13\|13\|14\|528\|17`, WAC preparing, mode active, unclassified tables refuse, keep-count, leftover refuse. Несоответствие → ROLLBACK.

Confirm-токен: `CLEANUP-OPS-VGFSBMMCSPHMUWEKLVBY`.

PowerShell-фильтр `(?i)DROP\s+SCHEMA` **сохранён**. Ложное срабатывание было в комментарии `Does not DROP schema/...` (не SQL-команда). Комментарий переформулирован. `CREATE TEMP TABLE … ON COMMIT DROP` остаётся: это temp keep-snapshot, не `DROP SCHEMA`/`DROP TABLE`. Preflight: `PREFLIGHT_ALL_OK`; локальная репетиция после правки — PASS.

## 8. Hosted WAC acceptance

Чеклист: `FINAL075-HOSTED-WAC-ACCEPTANCE.md`. Не начинать до успешного wipe + SETUP + zero-ops.

## 9. Команда владельца после отдельного подтверждения wipe

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final075-hosted-ops-cleanup.ps1 -Confirm CLEANUP-OPS-VGFSBMMCSPHMUWEKLVBY
```

Пока этого confirm нет — **стоп на очистке**.
