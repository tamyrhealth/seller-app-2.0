# FINAL-07.3B.1 — Production Backup & Migration Rehearsal

Дата закрытия изолированной репетиции: 2026-11-28. **Не production-ready.** Production не изменялся. Commit / push / deploy не выполнялись. FINAL-07.3B.2 **не начат**.

Источник: повторный `npx tsx scripts/final073b1-rehearse.ts` на pinned dump, `tmp/final073b1/rehearse.json`, `restore.log`. Секреты и PII не печатаются.

## Итог по блокам

| Блок | Итог |
|---|---|
| Backup checksum | **PASS** |
| Restore (exit-on-error, без `CREATE SCHEMA public`) | **PASS** |
| Restore counts = 07.3A | **PASS** |
| Миграции (включая 5.24.4 migration-файл) | **PASS** (`mig_fail=[]`) |
| WAC preparing | **PASS** |
| Import RPC не вызывались; EXECUTE import у authenticated | **PASS** (`false`) |
| Revoke anon TRUNCATE/DML | **PASS** (остался SELECT) |
| SECURITY DEFINER search_path | **PASS** (unsafe list пустой; `get_user_role` = `search_path=public`) |
| Wipe keep 2 / бизнес 0 | **PASS** |
| Protect-триггеры после wipe | **PASS** (`finance_expense_events_protect_trg` / identity = `O`) |
| SETUP от авторизованного admin | **PASS** (`operations_mode=setup`) |
| Операционные мутации до активации | **PASS** (guard: sales blocked until activated) |
| Opening RPC пустой batch | **PASS** (`saved=0`) |
| Anon SELECT orders / TRUNCATE cities | **PASS** (permission denied) |
| Hosted Auth UI login | **не проверялся** (SQL identities ≠ GoTrue) |
| Ops 539 / xfer 28 | **PASS** |
| E2E 696 | **PASS** |
| Setup orders 3 | **PASS** (не меняли) |
| Production | **не изменялся** |

Изолированная репетиция **закрыта (PASS на копии)**. Выкладка на production — только FINAL-07.3B.2 по отдельной команде.

## 1. Backup — PASS

| Поле | Значение |
|---|---|
| Файл | `supabase/prod/_generated/final073b1/prod_20261127-183328.dump` (gitignore) |
| Размер | **897751** bytes |
| SHA256 | `edabab6aa2848e30722cc62ecfcc6607622143629bbcddfde7daef20fcdeabdf` |
| Проверка перед restore | совпало с эталоном 27.11 |

## 2. Restore — PASS

- TOC: исключена строка `SCHEMA - public` (`tmp/final073b1/restore.list`).
- `pg_restore --exit-on-error --no-owner --no-acl`. В `restore.log` нет `error`/`ERROR`.
- Counts: profiles 21 (1/1/19), auth.users 21, identities 21, cities 19, products 48, orders 41, inventory 320, onhand 8878.100, reserved 2.000.

Auth на копии — сверка identities, не hosted login.

## 3. Миграции — PASS

Порядок как в `scripts/final073b1-rehearse.ts`. **5.24.4:** `migrations/20261114240000_5244_wac_sale_almaty_day.sql`. Ops-guard в `run_5244_wac_sale_almaty_day.sql` **не ослабляли**. `wac_activation.sql` / `run_5242_*` / import RPC **не** наносились и не вызывались.

`orders` и `sum(qty_on_hand)` не изменились до wipe. `wac_status=preparing`. Есть `order_payments`, `accounting_settings`, `admin_begin_setup`, `admin_opening_stock_upsert_batch`, `missed_order_review_reason`.

Security: `run_final073b1_revoke_anon_truncate.sql`, затем `run_final073b1_secdef_search_path.sql` (`ALTER FUNCTION get_user_role/get_user_city_id SET search_path=public`). Тела те же; GRANT EXECUTE не расширяли. `assistant_messages_touch_chat` уже имел `search_path=public, auth`.

## 4. Wipe — PASS

`supabase/run_final073b1_wipe_rehearsal.sql`: guard `seller_app_prod_rehearsal`; `SET LOCAL session_replication_role=replica` **только в этой транзакции** (postgres не superuser, `DISABLE TRIGGER ALL` на RI запрещён). Функции protect не выхолащивали. Нет `TRUNCATE CASCADE`.

После: profiles 2, sellers 0, auth 2, identities 2, cities/products/orders/inventory 0, onhand/reserved 0. Keep admin+manager. `accounting_settings` / `wac_system_state` сохранены. Триггеры protect снова `tgenabled=O`.

## 5. Приёмка SETUP / права — PASS (SQL на копии)

| Проверка | Результат |
|---|---|
| `admin_begin_setup` без JWT | `Not authenticated` |
| JWT keep-admin + `auth.sessions` + `user_active_sessions` на копии | `operations_mode=setup`, `operational_allowed=false` |
| `admin_opening_stock_upsert_batch('[]')` | `ok=true, saved=0` |
| `INSERT orders status=confirmed` | `Operational sales are blocked until setup is activated and cutover date is reached` |
| anon `SELECT orders` | permission denied |
| anon `TRUNCATE cities` | permission denied |
| authenticated EXECUTE `admin_import_historical_sale` | false |

Каталог после wipe пуст: начальные города/товары/продавцы — через UI `/admin/users`, products, locations, seller-tariffs, затем вкладки `/admin/setup`. На этой копии UI не поднимали.

**Hosted Auth login не доказан.** SQL identities keep ≠ пароль/сессия production GoTrue.

### Браузер (отдельный стенд, не запускался)

Не переключать 3080 / 3081 / 3082 и не менять `.env.local`. Нужны **новые** порты и **новый** GoTrue на БД `seller_app_prod_rehearsal` (контейнеры ops/e2e/setup не перенацеливать). Пример, когда владелец попросит отдельный запуск:

```powershell
# только после отдельного GoTrue+REST на rehearsal, порты согласовать заново
# Next 127.0.0.1:3005 + proxy 3083 /__sb  — не 3080/3081/3082
```

Пока этого стека нет, браузерная приёмка **не выполнялась**.

## 6. Контуры

| Контур | До | После |
|---|---|---|
| e2e orders | 696 | 696 |
| ops orders / transfers | 539 / 28 | 539 / 28 |
| setup orders | 3 | 3 |
| production | — | не изменялся |

## 7. План FINAL-07.3B.2 (не начинать)

Только по явной команде владельца. Мутации только production после свежей сверки.

1. **Read-only контроль production** тем же Session pooler (скрытый пароль, `final073a-connect.ps1` / короткие counts): `current_database`, profiles 21, admin 1, manager 1, seller 19, orders 41, auth.users 21. При drift — **новый dump**, не этот файл вслепую.
2. **Актуальность backup:** если counts = 27.11 — можно идти с `prod_20261127-183328.dump` (SHA256 выше) **плюс** новый dump непосредственно перед DDL (страховка). Если drift — только новый dump.
3. **Hosted rollback:** заранее в Dashboard проверить PITR / available restore window. `pg_restore` auth в живой проект **не** использовать. Откат public = PITR или restore dump **по команде**, не `migrate down` (down нет).
4. **Keep admin/manager:** не сбрасывать пароли; не удалять их `auth.users`. Wipe-скрипт для prod — **новый** guard на hosted `postgres` + явное подтверждение; **не** копировать `current_database() = seller_app_prod_rehearsal` как единственную защиту.
5. Нанести тот же порядок миграций, что на копии, **без** `wac_activation.sql` и без вызова `admin_import_historical_*`.
6. Нанести `20261127190000_final073b1_revoke_anon_truncate.sql` и `20261128120000_final073b1_secdef_search_path.sql`.
7. Wipe production тем же порядком DELETE + `SET LOCAL session_replication_role=replica` **только в одной транзакции wipe**, затем проверка protect `tgenabled`.
8. Не активировать WAC и не `operations_mode=active` в 07.3B.2.
9. Smoke: login keep admin/manager **на hosted Auth**; `/admin/setup`; операционные продажи блокируются до активации.
10. Commit/push/deploy — отдельная команда, не внутри 07.3B.2 автоматически.

## 8. Оставшиеся риски

1. Dump 27.11 может устареть к моменту 07.3B.2.
2. Hosted Auth restore ограничения; SQL keep ≠ доказанный login.
3. `session_replication_role=replica` на prod допустим **только** в транзакции wipe; ошибка без COMMIT оставит данные, но роль сессии нельзя оставлять replica.
4. GitHub `master` может расходиться с локальным 07.2.1 — не деплоить из этого этапа.
5. Transient DNS Session pooler (07.3A).
6. После миграций на prod поведение `confirm_order` изменится (WAC guards в preparing) — уже проверено на копии, что counts не сдвинулись до wipe.
7. Браузер / заполнение каталога через UI на копии не гонялись.

FINAL-07.3B.2 автоматически не начинать.
