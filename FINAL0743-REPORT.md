# FINAL-07.4.3 — CLOSED PASS

Дата закрытия: 2026-11-30. Production / master / maintenance lock / Standard Protection / `imbir-muslima.com` **не изменялись**. FINAL-07.5 **не начат**.

## Статус: CLOSED PASS

Hosted TEST `vgfsbmmcsphmuweklvby`. Ветка `preview/final-07.5`. Preview alias `https://seller-app-2-0-git-preview-final-075-tamyrhealths-projects.vercel.app`.

| Шаг | Статус | Доказательство |
|---|---|---|
| Preview env = TEST, Production ≠ TEST | PASS | anon JWT `ref` |
| GRANT SELECT `profiles` + GRANT_APP_TABLE_PATCH | PASS | `GRANT_APP_TABLE_PATCH_DONE` + CASE verify владельца |
| Staff seed manager+seller | PASS | `SEED_TEST_STAFF_DONE` manager_ready/seller_ready |
| Profile API | PASS | admin edit **200**; без токена **401**; manager/seller **403**; нет `service_role` в JSON |
| REST PATCH profiles role/city/is_active | PASS | **403 42501** все роли |
| cost / finance / WAC table SELECT | PASS | **42501** |
| Internals REST | PASS | `confirm_order__session_body`+payload **42501**; `seller_ledger_post_internal` PGRST202 |
| Admin/manager/seller UI Preview | PASS | кабинеты грузятся; чужие кабинеты редирект; console error/reject пусто |
| Hosted SQL close verify | PASS | **`GRANT_CLOSE_SQL_VERIFY_PASS`** |
| Probe endpoint | PASS | удалён (commit `29122f2`) |
| Local ACL regression | PASS | `GRANT_CLOSE_SQL_VERIFY_ACCEPT_PASS` |

### Hosted SQL (финальный прогон владельца)

- `public_execute=0`
- `public_exec_effective=0` (`aclexplode` + `grantee=0` + `acldefault` при NULL)
- `auth_truncate=0`, `auth_references=0`, `auth_trigger=0`
- `anon_table_privs=0`
- 38 `__session_body` / `*_internal`: `auth_exec=false`, `anon_exec=false`, `public_exec=false`, SECURITY DEFINER
- `public_owners`: class **54 postgres**, function **301 postgres** (нет `supabase_admin`)
- fail-closed DO завершён без EXCEPTION

Пустые `orders` **не** считаются доказательством полной изоляции строк. Это ограничение 07.4.3; изоляция на непустой базе — **FINAL-07.5**.

Seller без `city_id` — seed, не GRANT-дефект.

## Воспроизводимый TEST ACL

1. При login 42501 на profiles: `scripts/final075-grant-profiles-select.ps1`
2. Patch: `scripts/final075-grant-app-table-patch.ps1 -Confirm GRANT-APP-TABLE-PATCH-VGFSBMMCSPHMUWEKLVBY` → `supabase/test/run_final075_grant_app_table_patch.sql`
3. Verify: `scripts/final075-grant-close-sql-verify.ps1 -Confirm GRANT-CLOSE-SQL-VERIFY-VGFSBMMCSPHMUWEKLVBY`
4. Rollback: `supabase/test/run_final075_grant_app_table_patch_rollback.sql`
5. Lab: `scripts/final075-grant-close-sql-verify-accept.ps1`

Правила patch: нет GRANT ALL; нет EXECUTE ON ALL FUNCTIONS; нет authenticated TRUNCATE/REFERENCES/TRIGGER; anon без таблиц; cost columns без SELECT; `profiles` без INSERT/UPDATE (запись — `/api/admin/users/*` + service_role).

## Правила дальнейшей разработки (обязательные)

1. **Миграции приложения только под `postgres`** (Session pooler `postgres.<TEST_REF>` / тот же owner, что `public_owners`). Не CREATE от `supabase_admin` — его default ACL выдаёт anon/authenticated ALL.
2. **Явные минимальные GRANT** на каждый новый объект. Не полагаться на default privileges и не `GRANT … TO PUBLIC`.
3. **После каждой миграции** — автоматический ACL/RLS/SECURITY DEFINER verify (fail-closed): `final075_acl_failclosed.sql` + `final075_acl_public_exec_guard.sql` + RLS policies + `prosecdef` internals без EXECUTE у API-ролей.
4. Проверять **global** (`defaclnamespace=0`) и **schema-specific** default privileges; `aclexplode`; NULL ACL через `acldefault`.
5. **Не менять системные ACL Supabase** (`supabase_admin` dashboard defaults) без отдельного обоснования. Hosted: `postgres` defaults безопасны для app-объектов; `supabase_admin` defaults опасны только при владении объектами.

## Production ACL preflight (обязательно перед FINAL-07.6)

Не копировать TEST patch / grant_align / ops TRUNCATE / service_role 350 вслепую.

Read-only на PROD `vkdoosnksmezigdrqsxx` **под lock**:

1. Snapshot table/column/function ACL vs живые вызовы UI/API.
2. Effective `has_*_privilege` + `aclexplode`/`grantee=0`/`acldefault` (не только `information_schema` grantee=authenticated).
3. `public_owners` — только ожидаемые роли; нет app-объектов у `supabase_admin`.
4. Default ACL global+public для ролей-владельцев.
5. Запрет: authenticated TRUNCATE/REFERENCES/TRIGGER; anon tables; PUBLIC EXECUTE; cost SELECT; profiles INSERT/UPDATE у authenticated; EXECUTE internals/`__session_body`.
6. Сопоставить с TEST **после** этого patch, затем отдельный PROD apply-скрипт, не `psql` TEST-файла на PROD.

## Далее

План: `FINAL075-PLAN.md`. Старт только по отдельной команде. Не master / не Promote.
