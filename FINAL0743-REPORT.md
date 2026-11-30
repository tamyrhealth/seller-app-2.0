# FINAL-07.4.3 — Preview TEST bind + GRANT patch close-out

Дата: 2026-11-30. Production / master / maintenance lock / Standard Protection / `imbir-muslima.com` **не изменялись**. FINAL-07.5 **не начат**.

## Статус этапа: BLOCKED (staff seed)

ACL patch и admin Preview **PASS**. Manager/seller живые JWT-проверки и браузер этих ролей **BLOCKED**: нужен скрытый seed паролей владельцем (синтетические `manager.test@example.test` / `seller.test@example.test`). SQL dump `pg_default_acl` и `has_function_privilege` по всем `__session_body`/`*_internal` сигнатурам **не повторялся агентом** (нет Database password); покрытие — apply-транзакция владельца + REST PGRST202.

| Шаг | Статус |
|---|---|
| Preview URL + anon JWT = TEST `vgfsbmmcsphmuweklvby` | PASS |
| Production URL + anon = PROD (не смешивать) | PASS |
| GRANT SELECT `profiles` | PASS |
| Вход TEST admin + профиль | PASS |
| Preview service_role probe (admin Bearer, затем endpoint удалён) | PASS (`ok=true`), затем удалён из git |
| GRANT_APP_TABLE_PATCH apply + SQL CASE verify | PASS (владелец: `GRANT_APP_TABLE_PATCH_DONE`) |
| Default privileges в patch SQL | PASS (REVOKE ALL tables/functions from PUBLIC/anon; tables from authenticated; postgres-role defaults) |
| Hosted dump `pg_default_acl` агентом | BLOCKED (нет DB password) |
| Internals REST (`confirm_order__session_body`, `seller_ledger_post_internal`) | PASS (HTTP 404 PGRST202, не в schema cache) |
| `confirm_order` authenticated | PASS (400 P0001 бизнес-валидация, не 42501) |
| anon tables / `admin_begin_setup` | PASS (42501) |
| Admin pages: dashboard, orders, products, finance, users | PASS (данные/навигация, нет `permission denied` в теле) |
| `POST /api/admin/users/profile` на живом Preview до этого push | 404 (маршрут не был в деплое) |
| Manager/seller JWT + UI | **BLOCKED** до seed |
| tsc / clean `next build` | PASS (`node node_modules/typescript/bin/tsc --noEmit`; `next build` dist `.next-final0743`; route `/api/admin/users/profile` в манифесте; probe route отсутствует) |
| commit/push только `preview/final-07.5` | после этого отчёта |

## SQL verify владельца (после COMMIT)

- `profiles` SELECT=true, INSERT/UPDATE=false
- `cities` SELECT/INSERT=true
- `orders` SELECT=true, INSERT=false
- `inventory` UPDATE=false
- `products.name` SELECT=true, `products.cost_price` SELECT=false
- `order_items.qty` SELECT=true, `cost_price_snapshot` SELECT=false
- finance/WAC table SELECT=false
- `product_cost_ledger` SELECT=true
- anon `admin_begin_setup` EXECUTE=false
- authenticated `get_user_role` EXECUTE=true
- PUBLIC EXECUTE=0 (было 178)
- authenticated TRUNCATE/REFERENCES/TRIGGER=0
- anon table privileges=0

Повтор hosted: `supabase/test/run_final075_grant_exec_internal_verify.sql` (fail-closed если `session_body`/`_internal` EXECUTE у authenticated/anon).

## Воспроизводимый TEST ACL (не Production)

Файлы:

1. Точечно: GRANT SELECT `profiles` (если login «Профиль не найден» / 42501).
2. `supabase/test/run_final075_grant_app_table_patch.sql` через `scripts/final075-grant-app-table-patch.ps1 -Confirm GRANT-APP-TABLE-PATCH-VGFSBMMCSPHMUWEKLVBY`
3. Verify: `run_final075_grant_app_table_patch_verify.sql`, `run_final075_grant_exec_internal_verify.sql`
4. Rollback: `run_final075_grant_app_table_patch_rollback.sql`

Правила patch:

- Нет GRANT ALL; нет authenticated TRUNCATE/REFERENCES/TRIGGER; anon без таблиц.
- EXECUTE не `ON ALL FUNCTIONS`: RLS helpers + именованный список app RPC (без `__session_body` / `*_internal`).
- `profiles` только SELECT; запись через service_role `/api/admin/users/*`.
- `products`/`order_items` — колоночный GRANT без SELECT себестоимости.
- finance/WAC/purchase events — REVOKE table у authenticated (доступ через admin RPC).
- Default privileges: REVOKE ALL tables from PUBLIC/anon/authenticated; functions from PUBLIC/anon; плюс `FOR ROLE postgres` если роль доступна.

Preflight parser: `Assert-Final075GrantPatchPreflight` сравнивает поля `db|absent|true|N` / `present` **точно** (не `-match LOCK`; `nolock` ≠ lock).

## Profile API (код)

`POST /api/admin/users/profile`: Bearer → `requireActiveAdmin` (JWT user, `profiles.role=admin`, `is_active`, `check_active_auth_session` = `allowed` fail-closed) → UUID `id`/`city_id`, `op` link|edit, role allowlist, generic errors, без echo PostgREST, без service_role в JSON. Клиент `/admin/users` больше не делает upsert с user JWT.

Живой негатив до deploy: маршрут 404. После этого push — повторить: admin Bearer 200; manager/seller/anon 401/403; без service_role в ответе.

## Staff seed (одна команда, синтетика)

Manager profile уже есть (`TEST Manager` на `/admin/users`). Seller Auth+profile = 0.

```powershell
# TEST service_role в буфер, затем:
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\scripts\final075-seed-test-staff.ps1 -KeyFromClipboard -Confirm SEED-TEST-STAFF-VGFSBMMCSPHMUWEKLVBY
```

Скрытый ввод паролей manager и seller (≥10). Production URL отказ. Не трогает admin password.

## Live REST (admin JWT, TEST ref)

| Вызов | Результат |
|---|---|
| GET orders | 200 `[]` |
| GET products `cost_price` | 42501 |
| GET finance / WAC tables | 42501 |
| INSERT orders / PATCH profiles.role / UPDATE inventory | 42501 |
| anon GET orders / RPC `admin_begin_setup` | 42501 |
| RPC `confirm_order` | 400 P0001 city_id/seller_id |
| RPC internals | 404 PGRST202 |

## Browser (TEST Admin, Preview alias, SSO)

`/admin`, `/admin/orders`, `/admin/products`, `/admin/finance`, `/admin/users` — загрузка после «Загрузка...», навигация, `TEST Admin` + `TEST Manager` на users, нет `permission denied` в `document.body`. Network/console агентом не дампились как HAR; тело страниц без GRANT-ошибок.

## Production preflight (FINAL-07.6, не сейчас)

Не копировать TEST grant_align / service_role 350 / ops TRUNCATE. Сверить effective `has_*_privilege` (PUBLIC+authenticated). Запрет cost SELECT, profile DML, ALL FUNCTIONS, TRUNCATE/REFERENCES/TRIGGER, anon tables. Сравнить с TEST **после** этого patch.

## Далее

1. Владелец: staff seed (команда выше) → живые manager/seller.
2. После READY этого push: profile API + повтор admin crawl.
3. FINAL-07.5 — только отдельная команда. Не master / не Promote.
