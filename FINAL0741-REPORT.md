# FINAL-07.4.1 — Hosted Test Environment

Дата: 2026-11-28. Production **не изменялась**. Lock production **не снимался**. Commit / push / deploy **не выполнялись**.

## Цель

Отдельный Supabase FREE `seller-app-test` (`vgfsbmmcsphmuweklvby`, Tokyo, session pooler `aws-1-ap-northeast-1.pooler.supabase.com:5432`, user `postgres.vgfsbmmcsphmuweklvby`) для FINAL-07.5. Полная схема как production после FINAL-07.3B.2, без реальных данных и без Auth dump.

## Способ развёртывания схемы

Новый проект пустой: одних «последних миграций» недостаточно.

Источник: **schema-only dump `public`** с локальной проверенной копии `seller_app_final073b2_verify` (post-07.3B.2). Не Auth, не Storage, не production dump restore, не `PROD_DB_URI`, не `.env.local`.

После dump: singleton DML (`wac_system_state=preparing`, `accounting_settings` legacy/unlocked, `missed_order_policy` 1 строка). Без PII, без `auth.users`, без `_final073b2_maintenance`.

## Локальная репетиция

БД: `seller_app_final075_schema` (чистая). Stub `auth.users` + `auth.uid()` только локально.

| Метрика | verify (эталон) | rehearsal |
|---|---|---|
| tables | 50 | 50 |
| functions | 300 | 300 |
| policies | 79 | 79 |
| triggers | 104 | 104 |
| indexes | 137 | 137 |
| constraints | 261 | 261 |
| RLS on | 49 | 49 |
| table GRANT authenticated | 6 | 6 |
| table GRANT anon | 0 | 0 |
| table GRANT service_role | 88 | 88 |
| EXECUTE authenticated | 68 (snapshot) / 83 (privilege rows) | match |
| WAC | preparing | preparing |
| operations_mode | legacy | legacy |
| lock table | false | false |
| cities/products/orders/profiles | 19 / 48 / 41 / sellers 19 | **0 / 0 / 0 / 0** |

Структурный diff ключей каталога (таблицы/колонки/индексы/constraints/fn/policies/triggers/table+EXECUTE grants): **1623 / 1623, only_left=0, only_right=0, CATALOG_MATCH**.

Изоляты не трогались: ops **539**, e2e **696**, setup **3**.

## Hosted apply + verify (2026-11-28)

APPLY_DONE. Бизнес-данные 0, lock table false, anon table privs 0.

Объекты схемы совпали с эталоном. **GRANT close: BLOCKED** до точечного REVOKE (см. root cause ниже). Не полный apply.

| Метрика | эталон (тот же `information_schema` / `pg_proc`) | hosted TEST | Смысл |
|---|---|---|---|
| tables / policies / triggers / indexes / constraints | 50 / 79 / 104 / 137 / 261 | **то же** | схема dump |
| fns | 300 | **301** | только `rls_auto_enable/0` (штатный Auto RLS; не удалять) |
| rls_on | 49 | **50** | на эталоне без RLS только `wac_mutation_grant`; hosted auto-ENABLE RLS на public |
| grants_authenticated | 6 SELECT | **156 = 6 SELECT + 50 TRUNCATE + 50 REFERENCES + 50 TRIGGER** | INSERT/UPDATE/DELETE нет. Dump/grant_align не выдавали TRUNCATE; это hosted auto-GRANT при CREATE TABLE. Fix: REVOKE трёх прав |
| grants_service_role | 88 (14 таблиц, неполный ACL dump) | **350** = 50×7 | `grant_align`: `GRANT ALL ON ALL TABLES TO service_role` (SELECT…TRIGGER). Нужно `createServiceClient` |
| grants_anon / anon SELECT/INSERT | 0 / false | **0 / false** | не расширяли |
| exec_authenticated | 68 | **68** | PostgREST RPC EXECUTE как в dump |
| WAC / mode / mop | preparing / legacy / 1 | то же | singleton seed |
| cities/products/orders/sellers | (эталон с данными) | **0** | без PII |

Close-verify: `auth_trunc_orders=true` при `auth_sel_orders=false`. Анон 0. service_role 350 не менять в этом шаге (`createServiceClient` / hosted prod ACL; dump недосчитал).

**Root cause:** hosted `CREATE TABLE` в `public` вешает API grants (TRUNCATE/REFERENCES/TRIGGER у authenticated). Dump — только 6 SELECT. `grant_align` снял anon/PUBLIC и дал service_role ALL, но **не** снял эти три права с authenticated.

**rls_auto_enable:** документация Supabase Event Triggers (`ensure_rls`, `ddl_command_end`, SECURITY DEFINER, `search_path=pg_catalog`). Только включает RLS, без политик и без GRANT. Allowlist close-verify — строго этот объект.

**wac_mutation_grant:** RLS on hosted без FORCE; WAC SECURITY DEFINER от имени owner обходит RLS. RPC не ломает.

Auth/profile: в репозитории **нет** `handle_new_user` / `on_auth_user_created`. Интеграция — FK `profiles.id → auth.users(id)` и INSERT профиля после Auth Admin API. Триггер на `auth.users` не обязателен; seed делает UPSERT.

RPC: `admin_begin_setup`, `admin_activate_operations`, `admin_setup_bundle`, `claim_active_auth_session` на эталоне SECURITY DEFINER + EXECUTE authenticated. Hosted exec count совпал. OpenAPI без anon key не дергали.

Точечный fix (TEST, confirmation): `scripts/final075-fix-grants.ps1` + `run_final075_fix_optional_authenticated_table_grants.sql`. REVOKE TRUNCATE/REFERENCES/TRIGGER у authenticated, сохранить 6 SELECT и RPC EXECUTE, default privileges чтобы гранты не вернулись, REVOKE EXECUTE `rls_auto_enable` у anon/authenticated. Не DROP системной функции. Не полный apply.

Полный apply не повторять.

## READY / BLOCKED

| Вопрос | Статус |
|---|---|
| Локальная репетиция полной public-схемы | **READY** |
| Скрипты жёстко на `vgfsbmmcsphmuweklvby` / отказ `vkdoosnksmezigdrqsxx` | **READY** |
| Hosted identity guard (`current_user=postgres` ≠ TEST) | **READY** |
| Hosted apply (объекты схемы) | **READY** (полный apply не повторять) |
| Hosted grant-fix | **GRANT_FIX_DONE** (TRUNCATE/REFERENCES/TRIGGER=0, SELECT=6, anon=0, exec=68) |
| Close-verify parser | **CLOSE_VERIFY_ACCEPT_PASS** локально (300 vs 301, fingerprint, все негативы exit=2). Hosted: `.\scripts\final075-close-verify.ps1` |
| Seed Auth (admin/manager only) | **HOSTED PASS** (`FINAL0742-REPORT.md`) |
| Vercel Preview env / commit / push / deploy | **BLOCKED** до отдельного разрешения |
| Production SQL / unlock | **не делать** |

## Файлы

- `scripts/final075-pg.ps1` — pooler test-only, скрытый пароль, запрет prod
- `scripts/final075-prepare-schema-dump.ps1`
- `scripts/final075-rehearse-local.ps1`
- `scripts/final075-catalog-compare.ps1`
- `scripts/final075-preflight.ps1`
- `scripts/final075-apply.ps1`
- `scripts/final075-verify.ps1`
- `scripts/final075-fix-grants.ps1` — TEST-only REVOKE; `-Confirm REVOKE-AUTH-TRUNCATE-VGFSBMMCSPHMUWEKLVBY`
- `scripts/final075-close-verify.ps1` — allowlist только `rls_auto_enable/0` + проверка GRANT
- `scripts/final075-seed-auth.ps1` — `-STA -KeyFromClipboard`; Auth idempotent; profiles bootstrap без ослабления триггеров (`FINAL0742-REPORT.md`)
- `supabase/test/run_final075_fix_optional_authenticated_table_grants.sql` — не применять автоматически
- `supabase/test/run_final075_*.sql`
- `supabase/test/_generated/public_schema.sql` (gitignore)
- `.gitignore` → `/supabase/test/_generated/`

## Hosted apply (после preflight)

1. Preflight PASS, public без `orders`/`profiles`/`wac_system_state`.
2. `.\scripts\final075-apply.ps1 -Confirm APPLY-TEST-SCHEMA-VGFSBMMCSPHMUWEKLVBY`
3. `.\scripts\final075-verify.ps1` — те же counts, бизнес-строки 0, `anon` table privs 0.
4. `.\scripts\final075-fix-grants.ps1 -Confirm REVOKE-AUTH-TRUNCATE-VGFSBMMCSPHMUWEKLVBY`
5. `.\scripts\final075-close-verify.ps1` → `CLOSE_VERIFY_PASS`
6. `powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\scripts\final075-seed-auth.ps1 -KeyFromClipboard -Confirm SEED-TEST-AUTH-VGFSBMMCSPHMUWEKLVBY`
7. Preview env: только URL/keys **этого** проекта (см. `FINAL075-TEST-PLAN.md`).

`grant_align` на hosted: **REVOKE** table rights у `anon`/`PUBLIC`; `service_role` ALL; authenticated SELECT только на 6 таблиц эталона. EXECUTE authenticated — из dump, не `GRANT ALL FUNCTIONS`. Если новый проект сам выдал authenticated DML на все таблицы — не расширяем сами; в verify зафиксировать факт. Не выдавать anon SELECT/INSERT.

## Тестовые аккаунты (вымысел)

- `admin.test@example.test` admin
- `manager.test@example.test` manager

Продавцов не сидируем. Пароли задаёт владелец при seed. Каталог/остатки/тарифы/продавцы — UI FINAL-07.5.
