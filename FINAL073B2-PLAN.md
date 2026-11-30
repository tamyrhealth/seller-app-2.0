# FINAL-07.3B.2 — Production Execution Plan (not executed)

Дата: 2026-11-28.

**07.3B.2 выполнен:** migrations + wipe-public COMMIT. Lock **не снимать**. **BLOCKED — unlock / commit / push / deploy.** Отчёт `FINAL073B2-REPORT.md`. Post-wipe probe: `final073b2-postwipe-probe.ps1` → `FINAL073B2_PASS`.

Дальше по команде: **07.4** GitHub/Vercel/секреты; **07.5** приёмка на изолированной копии опубликованной версии (отдельный план тестов); **07.6** unlock + SETUP. До конца 07.5 реальные данные не вносить. Hosted rollback на FREE нет. Dump 21:21 и 21:41 сохранить.

Vercel Hobby: Pause Project нет. Блокировка — `REVOKE USAGE ON SCHEMA public` у `anon` / `authenticated` / `service_role` / `PUBLIC`. JWT остаются действительными, PostgREST/RPC (включая SECURITY DEFINER) без USAGE не работают. Session pooler `postgres` не трогаем. Миграции делают `GRANT EXECUTE`, но **не** `GRANT USAGE ON SCHEMA public` — lock сохраняется (проверка: после полного порядка migrations `has_schema_privilege(..., USAGE)=false`, при этом `confirm_order` EXECUTE у authenticated = true). Unlock только `GRANT USAGE` трём ролям, **без** возврата anon TRUNCATE.

Не блокируется: SQL под `postgres` (нужно для DDL), GoTrue `/auth`, schema `storage`/`auth`. Начатые транзакции API: best-effort `pg_terminate_backend` (если hosted откажет — lock всё равно держит новые запросы).

Свежий dump проверен: `prod_20261128-212127.dump`, 898079 bytes, SHA256 `D596C87EEE4DB9E582ABF3778E04D3256F7907F8E546BA8D85B39366FC78508C`.

**Hosted rollback на FREE недоступен** (нет scheduled backups / PITR). Откат live = свой dump локально или **новый** проект, не Dashboard restore того же проекта.

Production этим этапом **не** изменялся. **Не production-ready.** Ops **539**, e2e **696**, setup **3**. Commit / push / deploy / FINAL-07.4 **не** начинать.

Проект: `vkdoosnksmezigdrqsxx`. Session pooler `aws-1-ap-northeast-2.pooler.supabase.com:5432`.

## 0. Решения владельца (зафиксировано)

| Тема | Решение |
|---|---|
| Тариф | **FREE**. Scheduled backups нет. Hosted rollback / PITR **не подтверждён**. |
| Supabase Pro | **Не покупать** на этом этапе. |
| 19 seller `auth.users` | **Не удалять.** |
| Доступ продавцов | Ban + отзыв сессий + освобождение email (см. §4). |
| Admin / manager | **Сохранить** (`auth.users` + profiles, без `banned_until`). |
| Recreate продавцов в UI | Прежние email должны быть свободны (переименование disabled-адресов). |
| Production | Пока **не** менять. Нет migrations / wipe / commit / push / deploy. |

## 1. Preflight 2026-11-28 (первый прогон — ложный drift)

Stdout psql содержал `SET` / `SET` перед значением (`-f` печатает `SET` для `SET default_transaction_read_only`). Парсер принял это за counts → `dump_counts_match=false`, `drift_after_dump=true` **ложно**.

Фактические live counts (владелец / ручная сверка), совпадают с dump 27.11:

| metric | n |
|---|---|
| profiles | 21 |
| admin | 1 |
| manager | 1 |
| seller | 19 |
| auth.users | 21 |
| cities | 19 |
| products | 48 |
| orders | 41 |
| inventory | 320 |
| orders_created_after_dump | 0 |

Исправление (локально проверено, production не трогали):

- `psql -q -t -A`
- `stripPsqlNoise` + `requireCount` / `requireBool`
- `--local-parse-test` на `seller_app_lan_e2e`: `parser_ok=true`, db=`seller_app_lan_e2e`, profiles 23, orders 696, без `SET` в значении

**Совпадение counts ≠ неизменность содержимого строк.** Нет построчного checksum live vs dump. `row_content_unchanged=UNKNOWN`. Перед любым DDL обязателен **новый** dump и проверка TOC/размера/SHA256, даже если counts = 27.11.

Ожидаемый verdict после повторного production preflight:

`COUNTS_MATCH_DUMP_20261127_BACKUP_STILL_REQUIRED`

(не «можно apply без backup»). Если counts разойдутся — `DRIFT_COUNTS_NEW_DUMP_REQUIRED`.

Dump 27.11: `supabase/prod/_generated/final073b1/prod_20261127-183328.dump`, **897751** bytes, SHA256 `edabab6aa2848e30722cc62ecfcc6607622143629bbcddfde7daef20fcdeabdf`. Это **не** dump для apply — только эталон counts и rehearsal restore.

## 2. Hosted rollback без PITR (FREE)

| Механизм | Статус | Что даёт |
|---|---|---|
| Daily backups / PITR | нет на FREE | in-place rollback **недоступен** |
| Свой `pg_dump` custom | да, скрипт backup | офлайн копия public+auth+storage |
| Restore **того же** hosted project | **не** штатный путь | особенно `auth` |
| Restore в **локальную** копию | **воспроизведено** 07.3B.1 / 07.3B.2 | схема + бизнес-данные + auth hashes |
| Restore в **новый** Supabase project | авария | нужна смена URL/keys; JWT/Auth settings проекта не переносятся |
| Down-migration 07.x | нет | откат схемы = restore dump, не SQL down |

Проверка пригодности dump (обязательна после каждого backup):

1. Файл > 0, есть `.meta.json` с SHA256.
2. `pg_restore --list` содержит `orders`, `profiles`, `users`.
3. Локальный restore на `seller_app_prod_rehearsal` (не ops/e2e/setup) поднимает те же counts, что preflight.

Локальный restore dump **не** заменяет hosted rollback.

## 3. Окно работ (когда владелец скажет apply)

Параллельные продажи во время DDL опасны. Перед apply:

1. Остановить пользовательский трафик.
2. Повторный **исправленный** preflight.
3. Свежий dump (`final073b2-backup.ps1`) + TOC/SHA256 + (рекомендуется) restore на rehearsal.
4. Затем migrations → verify → wipe-public (ban sellers, **без** DELETE auth) → SETUP в UI.

## 4. Wipe на FREE (проверено на копии)

**Не** `TRUNCATE CASCADE`. **Не** `session_replication_role=replica` (отключает FK). **Не** `DISABLE TRIGGER ALL` (RI, postgres не superuser).

**Phase A (единственный разрешённый wipe):** `DISABLE TRIGGER USER` (protect + session-guard, не FK) → NULL `profiles.city_id` (иначе `cities` держит 19 seller FK) → NULL self-FK → многопроходный `DELETE`, продавцов из `profiles` **в том же цикле** (keep admin/manager) → ban 19 sellers (`banned_until=infinity`) → удалить их `auth.sessions` / `refresh_tokens` / `mfa_factors` → email `disabled.<uuid>@invalid.local` + `identity_data.email` / `provider_id` (колонка `auth.identities.email` **generated**, её не UPDATE) → `ENABLE TRIGGER`. Guard: prod `current_database()=postgres` и нет `seller_app_lan_*`.

`wipe-seller-auth` (DELETE 19 users): скрипт **отказывается** (`REFUSE wipe-seller-auth: FREE plan`). Не включать.

Локальный rehearsal 2026-11-28 (`npx tsx scripts/final073b2-rehearse-wipe.ts` на `seller_app_prod_rehearsal` только):

| check | result |
|---|---|
| wipe_ok | true |
| profiles / seller | 2 / 0 |
| auth.users | 21 (никто не удалён) |
| banned / keep_unbanned | 19 / 2 |
| former emails in users + identities | 0 / 0 → UI create с прежним email **не** конфликтует по unique |
| sessions non-keep | 0 |
| finance protect `tgenabled` | `O` |
| ops / e2e | untouched |

Если production wipe когда-либо **отличается** от этого SQL — сначала снова `final073b2-rehearse-wipe.ts`, не apply на live.

## 5. SETUP после wipe

Не активировать учёт. Cutover-дату не ставить SQL-ом.

1. Hosted login **admin** и **manager** (приёмка Auth).
2. `/admin/setup` → Начать подготовку.
3. Операционные продажи отказаны до активации.
4. Города / товары / продавцы (новые UUID, **прежние email**) / тарифы через UI.

`admin_begin_setup` на непустых operational orders отказывает — wipe сначала.

## 6. Критерии PASS (когда apply всё же пойдёт)

| Шаг | PASS |
|---|---|
| Preflight | `COUNTS_MATCH_DUMP_20261127_BACKUP_STILL_REQUIRED` **или** drift + новый dump; parser без `SET` |
| Свежий dump | bytes>0, SHA256, TOC orders/profiles/users; желательно restore rehearsal |
| Migrations | apply без ошибки; WAC `preparing`; import EXECUTE false |
| Wipe-public | profiles=2, sellers=0, orders=0, inventory=0; protect `O`; **auth.users=21**; 19 banned; admin/manager unbanned; прежние email свободны |
| Wipe-auth | **не выполнять** на FREE |
| SETUP | hosted login admin/manager; mode=setup |
| Контуры | ops 539/28, e2e 696, setup 3 |

## 7. Подтверждение владельца (чек-лист перед apply)

- [ ] Повторный preflight с исправленным парсером (команда A)
- [ ] Свежий dump 07.3B.2 + SHA256 + TOC (команда B) — **даже если counts = 27.11**
- [ ] Понимание: без Pro/PITR откат live = только свой dump / новый проект, не Dashboard restore
- [ ] 19 sellers: только ban+rename, не DELETE
- [ ] Трафик остановлен
- [ ] Cutover-дату назовём отдельно
- [ ] Письменное «да, migrations» / отдельно «да, wipe-public»

## 8. Команды (скрытый пароль, встроенный терминал Cursor)

Корень репозитория. Production **сейчас не запускать**, кроме A (чтение) когда владелец готов.

### A. Read-only preflight (можно следующим шагом владельца)

```powershell
Set-Location "C:\Users\temir\OneDrive\Рабочий стол\seller-app-2.0"
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final073b2-preflight.ps1
```

Ожидание: `local_cluster=false`, `parser` без ошибки, `verdict=COUNTS_MATCH_DUMP_20261127_BACKUP_STILL_REQUIRED`, `fresh_backup_required_before_ddl=true`.

Локальная проверка парсера (уже PASS, не production):

```powershell
npx tsx scripts/final073b2-preflight.ts --local-parse-test
```

### B. Свежий backup (только файл; не restore в hosted)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final073b2-backup.ps1
```

Выход: `supabase/prod/_generated/final073b2/prod_<stamp>.dump` + `*.meta.json` + `*.list.txt`.

Проверка restore копии (не ops/e2e/setup) — **после** появления нового dump сменить путь в скрипте rehearsal или временно указать новый файл; текущий rehearsal всё ещё pinned на dump 27.11.

Локальный wipe-rehearsal (копия, не production):

```powershell
npx tsx scripts/final073b2-rehearse-wipe.ts
```

### C. Изменение production — только после явного «да»

```powershell
$env:FINAL073B2_CONFIRM = 'APPLY-VKDOO-PROD-07.3B.2'
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final073b2-apply.ps1 -Stage migrations
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final073b2-apply.ps1 -Stage wipe-public
# wipe-seller-auth отказывается на FREE — не запускать
Remove-Item Env:FINAL073B2_CONFIRM
```

Не включены: WAC activation, `run_5244_wac_sale_almaty_day.sql` как ops-прогон продаж, historical import RPC.

## 9. Риски

1. Counts match скрывает правки внутри строк — поэтому свежий dump обязателен.
2. Hosted `DISABLE TRIGGER USER` может отличаться от local — тогда стоп, не replica без новой команды.
3. JWT/Auth settings проекта dump-ом не откатываются.
4. GitHub `master` ≠ локальный код.
5. Ban+rename: GoTrue signup с прежним email должен пройти unique; полный UI signup на hosted **не** прогонялся (нет production writes).

FINAL-07.3B.2 **не выполнен** на production. FINAL-07.4 не начинать.
