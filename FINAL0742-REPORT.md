# FINAL-07.4.2 — Hosted TEST Auth Seed (clipboard + profiles)

Дата: 2026-11-28. Production **не изменялась**. Lock production **не снимался**. Commit / push / deploy **не выполнялись**.

## Что сломалось

Auth Admin API (clipboard JWT) создал:

- `admin.test@example.test` `b2b6ba7b-212b-4bfe-841d-60d32020f574`
- `manager.test@example.test` `1005e3a4-70dd-4169-ba17-71dc75ec6bbb`

UPSERT `public.profiles` через Session pooler упал: `P0001 Not allowed to change role` в `profiles_prevent_privilege_escalation` (строка 8).

## Причина

`profiles_prevent_privilege_escalation` (BEFORE INSERT/UPDATE, invoker):

- пропускает только `public.is_admin()`;
- `is_admin()` = `get_user_role() = 'admin'`;
- `get_user_role()` = `SELECT role FROM profiles WHERE id = auth.uid()`.

Session pooler: `current_user=postgres`, JWT claims нет, `auth.uid()` NULL → `is_admin()` ложен → INSERT `role=admin|manager` запрещён.

`auth_session_guard_profiles` здесь не виноват: при `auth.uid() IS NULL` и при `auth_session_role() = 'service_role'` он пропускает запись.

Штатный путь приложения после появления первого админа: залогиненный admin (`is_admin()` true) или `createServiceClient()` → PostgREST. JWT `role=service_role` **не** делает `is_admin()` true (нет строки profiles на `auth.uid()`). Первый админ — курица и яйцо. Функции/триггеры/GRANT/RLS не менялись.

## Исправление seed

- Auth: GET по email, не создавать повторно, пароли существующих не менять (пароль спрашивается только если Auth-пользователь отсутствует).
- Profiles: читает фактические строки, затем `SET LOCAL session_replication_role = replica` **только если нужен INSERT**. Не DROP/DISABLE TRIGGER, не `CREATE OR REPLACE` защитных функций, не GRANT.
- Существующий профиль с той же ролью: UPDATE имени/`is_active` без смены `role` (триггер это позволяет без `is_admin()`).
- Роль не совпала — отказ, replica не используется для повышения привилегий.
- JWT по-прежнему: `role=service_role`, `ref=vgfsbmmcsphmuweklvby`, `iss=supabase` или TEST URL; read-only GET Auth Admin до мутаций Auth.

## Локальная приёмка

Изолят `seller_app_final075_seed` (TEMPLATE `seller_app_final075_schema`). Ops/e2e/setup/production не трогались.

| Проверка | Результат |
|---|---|
| Pooler INSERT admin без replica | blocked (`Not allowed to change role`) |
| JWT service_role INSERT admin без replica | blocked |
| Bootstrap 0 profiles → admin+manager | 1+1 |
| Повторный bootstrap | всё ещё 2 профиля |
| seller → admin | blocked |
| JWT service_role INSERT третьего admin | blocked |
| cities/products/orders | 0 |
| Триггеры profiles | оба на месте |
| Staff после уборки extra seller | 1,1,0 |

`SEED_AUTH_ACCEPT_PASS`. JWT/clipboard selftest: `SEED_AUTH_SELFTEST_PASS steps=16`.

## Hosted TEST — PASS (владелец, 2026-11-28)

`SEED_AUTH_PROFILES_READY`. Auth users reused, passwords not changed.

| Метрика | Факт |
|---|---|
| admin / manager / seller | 1 / 1 / 0 |
| profiles | 2 |
| cities / products / orders | 0 / 0 / 0 |
| `auth_session_guard_profiles` | присутствует |
| `profiles_prevent_privilege_escalation` | присутствует |

Seed / миграции / wipe / GRANT **не повторять**. Production lock **включён**. Далее: Preview GitHub+Vercel — `FINAL0743-PREVIEW.md`. Не сидировать повторно.
