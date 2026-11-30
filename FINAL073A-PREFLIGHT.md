# FINAL-07.3A — Production Read-Only Preflight (complete)

Дата: 2026-11-27. **Только диагностика.** Backup / restore / миграции / wipe / commit / push / deploy **не** выполнялись. Ops и e2e не изменялись. Секреты не печатаются. **Не production-ready.** FINAL-07.3B **не начат**.

**Решение владельца:** чистые бизнес-данные; сохранить **одного admin и одного manager** (`profiles_keep_auth=2`). Каталог, продавцов, тарифы, остатки и обязательства владелец заполнит через UI. E2E/ops не копировать.

Источник live: один прогон `scripts/final073a-connect.ps1` → `tmp/final073a/preflight.json` (host Session pooler, `ref_ok=true`, `now=2026-11-27 12:53:23+00`). Не смешивать с e2e (`orders=696`) и dump 2026-11-12.

## 1. PARTIAL_ERRORS_1

Единственная ошибка: первый запрос `db` — DNS `could not translate host name "aws-1-ap-northeast-2.pooler.supabase.com"`. Каждый SQL — **новое** соединение psql. Следующие запросы того же прогона прошли (`pg=PostgreSQL 17.6`, counts).

Это **не** смесь старого и нового файла: `psql.raw.txt` перезаписывается с нуля. Counts совпадают с переданными владельцем (21/19/48/320/41/…). Повтор полного preflight **не нужен**. Короткая проверка перед 07.3B: `current_database`, `count(profiles/orders/auth.users)` тем же connect (или SQL Editor). Полный `--local-e2e` уже доказал парсер (`orders=696`).

## 2. Live inventory (production)

| Показатель | Значение |
|---|---|
| profiles | 21 (admin 1, manager 1, seller 19, other 0) |
| keep admin+manager с auth | 2; без auth 0 |
| auth.users | 21; orphan 0 |
| cities | 19 (все active) |
| products | 48 (active 43) |
| tariff_plans / rates | 2 / 4 |
| inventory rows | 320; onhand 8878.1; reserved 2.0 |
| orders | 41 (confirmed 34, canceled 7) |
| order_items | 63 |
| debts_active | 0 |
| preorders_pending | 2 (совпадает с reserved 2) |
| transfers / open | 12 / 1 |
| seller_ledger | 0 строк, сумма 0 |
| movements | 574 |
| assistant chats / drafts | 39 / 30 |
| storage buckets / objects | 0 / 0 |
| E2E-LAB* | 0 / 0 / 0 |
| RLS public tables | 28 |
| RPC public | 178 |
| indexes public | 91 |
| FK на orders / profiles | 4 / **24** |

`is_preorder`, `is_debt`, `qty_reserved`, `cities.is_active` — есть. `is_historical`, `is_opening`, `historical_import` — нет.

## 3. Migration diff (по объектам, history нет)

`supabase_migrations.schema_migrations` **нет**. Есть только `auth.schema_migrations` и `realtime.schema_migrations` (GoTrue/Realtime, не app). Отсутствие app-history **не** значит, что SQL не наносили вручную.

### 3.1 На production по объектам **нет** (наносить на копии, затем prod)

**WAC (не нанесён):** нет `product_cost_ledger`, `product_cost_events`, `purchase_lots`, `wac_system_is_active()`, `confirm_order` без `wac_enter_stock_op`. Файлы: `20261112120000` … `20261112260000` (+ activation **не** включать без отдельного «да»).

**523a:** нет `order_payments`, `historical_import_*`, `admin_import_historical_sale`. Файл `20261114120000_523a_historical_import.sql` нужен как **схема** (`order_payments`). RPC импорта **не вызывать**; после нанесения — `REVOKE EXECUTE` на `admin_import_historical_*` у `authenticated` (это уже изменение 07.3B).

**523d:** нет `missed_order_requests`.

**FINAL-07.1:** нет `accounting_settings`, `confirm_historical_order`, колонки `is_historical`.

**FINAL-07.2 / 07.2.1:** нет opening-drafts, `admin_begin_setup`, `operations_allow_operational`, `admin_opening_stock_upsert_batch`.

**Промежуточные (объектов нет → считать отсутствующими, проверить на копии):** `20261113100000_522g`, `20261114140000`–`20261114240000` (523b/c/f/h, 5241/5243/5244), `20261124200000`–`20261124240000` (FINAL-03b…03 cancel).

Порядок на копии: WAC B2–C1 **без** `wac_activation.sql` → 522g → 523a (схема) → 523b…5244 → FINAL-03b…03 → 07.1 → 07.2 → 07.2.1. Пропуск version, который уже создал объект (`IF NOT EXISTS`). Не делать `supabase db push` / repair history на prod вслепую.

### 3.2 Уже есть (не наносить заново blindly)

Базовый контур продаж/склада/assistant: `orders`, `inventory`+`qty_reserved`, `stock_transfers`, `seller_ledger` (пустой), тарифы, `confirm_order(jsonb)`, `fulfill_preorder(uuid)`, `user_active_sessions`, preorder/debt колонки.

Тела `confirm_order` на prod: `inventory_deduct` / WAC в обёртке **не** найдены (`confirm_order_has_deduct=no`) — списание может быть в `*_session_body`; на копии снять `pg_get_functiondef` обоих.

## 4. GRANT / RLS / SECURITY DEFINER (перед deploy)

`rls_on=28`, но table GRANT широкие:

- **anon** на `cities` и `profiles`: INSERT, UPDATE, DELETE, **TRUNCATE**, REFERENCES, TRIGGER (+ SELECT).
- **authenticated** на `cities`/`profiles`: тоже TRUNCATE; на `products`: DELETE; `inventory`/`orders`: SELECT.

В PostgreSQL **TRUNCATE обходит RLS**. Это риск даже при включённом RLS. 178 public RPC, типично SECURITY DEFINER + `GRANT EXECUTE TO authenticated`.

План проверки (на **копии**, не сейчас):

1. Список `aclexplode` / `role_table_grants` для anon/authenticated.
2. `REVOKE TRUNCATE, REFERENCES, TRIGGER` у anon (и лишний DML, если политики RLS покрывают только SELECT).
3. Функции: `prosecdef` + `has_function_privilege(authenticated, …, 'EXECUTE')`; опасные 523a import — revoke.
4. Анонимный REST: попытка INSERT/TRUNCATE (ожидание отказ после revoke).
5. Seller JWT: не видит чужие заказы; не вызывает admin RPC.
6. Не ослаблять RLS ради wipe.

Текущий PostgREST ранее отдавал 401 на orders для anon (GRANT в кэше API мог отличаться от `role_table_grants`) — сверить после restore.

## 5. Backup / restore workflow (план, не запускать)

`backup_main.ps1` **недостаточен**: только `public`, без `auth`.

1. Session pooler `:5432`, тот же connect, пароль не в git.  
2. `pg_dump -Fc --no-owner` схем: `public`, `auth`, `storage` (пусто, но метаданные), плюс `pg_dump --schema-only` расширений. Каталог `supabase/prod/_generated/<stamp>/` (gitignore).  
3. Отдельно data-only public+auth.  
4. `pg_restore --list` без подключения к БД; TOC содержит `orders`, `inventory`, `auth.users`.  
5. Контрольные числа: 21 / 21 / 19 / 48 / 41 / 320.  
6. Restore **не** в production, **не** в `seller_app_lan_ops`, **не** в `seller_app_lan_e2e`.  
7. Storage objects = 0 — файловый dump не обязателен, зафиксировать пусто.  
8. Rollback 07.3B = restore этого dump на prod только по команде. Down-migration 07.x нет.  
9. Ограничения: не port 6543; IPv4/allowlist; PITR не замена; после restore сверить GRANT ролей `authenticator` / `service_role`.

## 6. Изолированная копия (только план)

Новая пустая Postgres (отдельный локальный Docker volume **или** новый hosted project), имя не ops/e2e/setup. Restore dump → сравнить counts §2 → на ней миграции и wipe-репетиция → только затем prod. Копию не подключать к `.env.local`.

## 7. Wipe-план (не выполнять; без TRUNCATE CASCADE)

Сохранить: **1 admin + 1 manager**, их `auth.users`, `profiles`, роль. Не сохранять 19 seller. Не сохранять города/товары/тарифы/остатки/заказы (владелец заполнит UI).

`wipe_dep_profiles=24`, `wipe_dep_orders=4`. Слепой `TRUNCATE … CASCADE` с `profiles` снесёт keep-аккаунты.

Порядок на **копии** после инвентаря `pg_constraint`:

1. Снять `id` keep: `profiles.role IN ('admin','manager')` (ожидание 2 uuid). Стоп, если не 2 или `profiles_keep_no_auth≠0`.  
2. Дочерние **заказов** (не CASCADE на profiles): `order_items` → прочие FK на `orders` (4) → `orders`.  
3. Перемещения: items/events → `stock_transfers`.  
4. `inventory_movements` → `inventory`.  
5. `seller_ledger` (0), assistant drafts/messages/chats, `user_active_sessions` **кроме keep**.  
6. `seller_tariff_rates` → `seller_tariff_plans`.  
7. `products`, `cities`, прочий справочник.  
8. `DELETE FROM profiles WHERE id NOT IN keep`. Если FK RESTRICT — добить пропущенную дочернюю таблицу (список 24), не CASCADE.  
9. `DELETE FROM auth.users WHERE id NOT IN keep` (после profiles).  
10. Не удалять: функции, RLS-политики (можно позже сузить GRANT), расширения.  
11. `accounting_settings` появится только после 07.1 — оставить `legacy`, cutover NULL.  
12. Запрещено: `session_replication_role=replica` на prod без отдельного решения; копирование e2e.

Репетиция: counts keep=2; orders=0; inventory=0; cities=0; products=0; sellers=0; вход keep auth возможен.

## 8. Проверки чистой базы и SETUP (после wipe на копии, потом prod)

1. `orders=0`, `admin_begin_setup` не упирается в оперативные заказы.  
2. Login admin и manager (пароли владельца, не сбрасывать без просьбы).  
3. `/admin/setup`: Начать подготовку → вкладки остатков/долгов/балансов/предзаказов/в пути → сводка → активация.  
4. Создать город, товар, продавца, тариф через UI (`/admin/users`, products, locations, seller-tariffs).  
5. Повтор save остатка без удвоения (U07).  
6. Seller не ходит в `/admin/setup`.  
7. Первая продажа только после ACTIVE и наступившего cutover.

## 9. План FINAL-07.3B (не начинать)

| # | Действие | PASS | Rollback |
|---|---|---|---|
| B0 | Владелец подтверждает этот документ | письменно | — |
| B1 | Spot-check 21/41/19 (read-only) | совпало с §2 | стоп |
| B2 | Backup public+auth+storage meta | TOC + counts | не идти дальше |
| B3 | Restore на изолированную копию | counts = backup | переснять dump |
| B4 | Миграции на копии (порядок §3.1), без WAC activation, 523a RPC revoke | объекты 07.2.1 есть; import sale не EXECUTE у authenticated | drop копии, не трогать prod |
| B5 | Security GRANT/RLS/RPC на копии | anon без TRUNCATE; seller RLS | править только копию |
| B6 | Wipe-репетиция §7 на копии | keep=2, бизнес 0, login admin/manager | restore копии из B2 |
| B7 | SETUP UI на копии §8 | активация идемпотентна | копия |
| B8 | Только после PASS B2–B7: миграции на **production** | те же объекты | restore dump B2 |
| B9 | Wipe на production | как B6 | restore dump B2 **немедленно** |
| B10 | Commit без `.next-*`/dumps/`.env` → Vercel env → deploy → smoke login | GitHub = протестированный код | revert deploy; БД из B2 |

**Не делать в 07.3B автоматически:** `wac_activation.sql`; `supabase db push`; создание `schema_migrations` ради CLI; копирование ops/e2e; commit/push до B10.

### Риски 07.3B

1. GRANT TRUNCATE anon — исправить **до** публичного deploy.  
2. 523a RPC списывают склад, если WAC не active.  
3. Wipe без проверенного auth-dump потеряет admin.  
4. 24 FK на profiles — RESTRICT остановит DELETE; чинить список, не CASCADE.  
5. GitHub `master` (`4ca41d8`) ≠ код 07.2.1.  
6. Transient DNS Session pooler — retry; не менять пароль в файлы.  
7. `confirm_order` на prod без WAC: после нанесения WAC guards поведение продаж изменится — проверять на копии.

### Критерии PASS этапа 07.3A (этот документ)

- Live counts зафиксированы и согласованы.  
- DNS-ошибка изолирована.  
- Diff миграций по объектам, не по пустой history.  
- Wipe/backup/security/07.3B расписаны.  
- Production не изменён.

## 10. Команда владельца (если понадобится spot-check, не полный прогон)

```powershell
Set-Location "C:\Users\temir\OneDrive\Рабочий стол\seller-app-2.0"
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final073a-connect.ps1
```

Артефакты: `tmp/final073a/preflight.json`, `psql.raw.txt`, `scripts/final073a-preflight.ts`, этот файл.
