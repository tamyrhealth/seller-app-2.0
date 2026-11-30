# FINAL-07.5 — План приёмки опубликованной версии

Дата: 2026-11-28. **Не production.** Приёмка только на **изолированной** hosted Preview / отдельном Supabase-проекте (не `vkdoosnksmezigdrqsxx`). Реальные данные владельца не вносить до FINAL-07.6.

Критические сценарии — **ручные действия в UI** (клик, ввод, Confirm), не только API. После каждого блока — сверка чисел с SQL на той же тестовой БД. Баг → фикс → повтор блока и регрессия затронутых.

Стенд: Vercel **Preview** + Supabase **`seller-app-test`**  
`https://vgfsbmmcsphmuweklvby.supabase.co` (ref `vgfsbmmcsphmuweklvby`, Tokyo).  
Пользователи (вымысел, Auth API, не копия prod): admin / manager / два seller (`*.example.test`). Города, товары, тарифы, остатки, привязка seller→город — **только UI** в этой приёмке (начальное состояние = production launch: `operations_mode=legacy`, WAC `preparing`, каталог пуст). Языки RU и KZ.

Lock на **production** не снимать. На тестовом проекте production-lock **нет** (иначе UI не вызовет RPC). Схема test: `FINAL0741-REPORT.md` (APPLY + GRANT_FIX). Auth seed: **PASS** (`FINAL0742-REPORT.md`). Preview Git: `FINAL0743-PREVIEW.md`.

## Hosted test — порядок (07.4.1)

Идентичность TEST: Session pooler логин `postgres.vgfsbmmcsphmuweklvby`, внутри БД `current_user=postgres` — это **не** доказательство проекта. Guard в PowerShell pin (`--host/--port/--username/--dbname`) + отказ production ref / `PGHOSTADDR` / `PGSERVICE` / `PROD_DB_URI`. Перед preflight не должно быть `PROD_DB_URI` в окружении.

1. Read-only preflight (скрытый пароль, не `.env.local`):

```powershell
powershell -NoProfile -File ".\scripts\final075-preflight.ps1"
```

2. Если PASS и таблиц приложения нет:  
   `.\scripts\final075-apply.ps1 -Confirm APPLY-TEST-SCHEMA-VGFSBMMCSPHMUWEKLVBY`
3. `.\scripts\final075-verify.ps1`
4. Seed Auth — **сделано** (`SEED_AUTH_PROFILES_READY`). Не повторять. Продавцов в seed нет — UI 07.5.
5. Настроить Preview env (ниже). Commit/push/deploy — только после отдельного «да». Не пушить `master`.

## Vercel Preview environment variables

Production и Preview **полностью изолированы**. Значения ключей **не** копировать из Production и **не** вставлять в чат.

В Vercel → Project → Settings → Environment Variables для **Preview** (не Production, не Development, если Development = локальный `.env.local` на прод-ref):

| Имя | Откуда | Проверка без раскрытия значения |
|---|---|---|
| `NEXT_PUBLIC_SUPABASE_URL` | Project Settings → API → Project URL тестового проекта | строка **содержит** `vgfsbmmcsphmuweklvby` и **не содержит** `vkdoosnksmezigdrqsxx` |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | API → `anon` `public` **того же** test project | JWT payload `ref` = `vgfsbmmcsphmuweklvby` (декодировать payload локально, не публиковать) |
| `SUPABASE_SERVICE_ROLE_KEY` | API → `service_role` **того же** test project | JWT payload `ref` тот же; роль `service_role`; **не** ключ Production |
| `OPENAI_API_KEY` / invoice models | по решению владельца | не класть в git; можно тот же ключ OpenAI (это не данные продавцов) |

**Соответствие одному проекту:** URL host, `anon` JWT `ref`, `service_role` JWT `ref` — все три равны `vgfsbmmcsphmuweklvby`. Если хоть один указывает на `vkdoosnksmezigdrqsxx` — Preview **запрещён**.

Production env оставлять только на `vkdoosnksmezigdrqsxx`. Не включать Preview «Inherit from Production».

Hobby: Preview деплоится с ветки после push; пока push **запрещён**. После разрешения: не промоутить Preview в Production до PASS этого плана и решения по 07.6.

## A. Доступ и роли

| ID | Действие в UI | Ожидание | SQL / проверка |
|---|---|---|---|
| A1 | Login admin | вход, редирект `/admin` | `profiles.role=admin` |
| A2 | Login manager | `/manager`, нет admin finance/users/setup | 403/скрыто |
| A3 | Login seller | `/seller`, нет admin/manager | |
| A4 | Второй логин того же пользователя | single-device: старая сессия отваливается | `user_active_sessions` 1 строка |
| A5 | Refresh / повторный запрос | сессия жива, нет двойной записи | |
| A6 | Seller URL `/admin` | отказ | |
| A7 | Manager `/admin/users`, `/admin/setup` | отказ | |

## B. Каталог и SETUP (до активации)

| ID | Действие | Ожидание |
|---|---|---|
| B1 | `/admin/setup` → Начать подготовку | `operations_mode=setup` |
| B2 | Операционная продажа Confirm | **отказ** до ACTIVE |
| B3 | Город, товар, продавец (прежний email, новый UUID), тариф, бонус | созданы |
| B4 | Opening: остатки, долги, предзаказы, в пути, балансы | drafts сохраняются |
| B5 | Активация + cutover | `operations_mode=active`, WAC не `preparing` если так задумано стендом; повтор активации идемпотентен |
| B6 | Пустой opening batch | `saved=0`, без порчи |

## C. Склад и WAC

| ID | Действие | Сверка |
|---|---|---|
| C1 | Приёмка закупки | `purchase_lots`, `qty_on_hand`, себестоимость |
| C2 | Продажа списывает on_hand | inventory vs movements |
| C3 | Перемещение + недостача | transfer lines, write-off |
| C4 | Корректировка / true-up (admin) | ledger WAC |
| C5 | Предзаказ резерв → выдача | `qty_reserved` |

## D. Продажи

| ID | Действие | Сверка |
|---|---|---|
| D1 | Нал / Kaspi / долг / предзаказ | order + payments + ledger |
| D2 | Частичная оплата долга | `record_debt_payment` |
| D3 | Отмена / возврат / auto-refund | payments signed sum |
| D4 | ИИ-чат Confirm RU и KZ, реальная накладная | тот же результат, что ручная форма |
| D5 | Повтор Confirm / idempotency | одна проводка |
| D6 | Конкурентные два Confirm | нет отрицательного склада без ошибки |

## E. Финансы и отчёты

| ID | Действие | Сверка |
|---|---|---|
| E1 | Бонус продавца vs тариф на дату | `seller_ledger` / stats |
| E2 | Выплата / сдача | balances |
| E3 | Расход admin | P&L |
| E4 | Статистика, клиенты, фильтры дат/города/продавца | Excel выгрузка vs SQL |
| E5 | Historical import (тест-xlsx, не prod) | batches/keys; склад не ломается |

## F. UI / сеть / мобильный

| ID | Действие |
|---|---|
| F1 | Desktop 1280 и mobile ~390: навигация, клавиатура, таблицы |
| F2 | Offline / обрыв → сообщение, без фантомной проводки |
| F3 | Refresh на карточке черновика | черновик на месте |

## G. Безопасность (тестовый проект)

| ID | Действие |
|---|---|
| G1 | JWT seller не вызывает admin RPC | ошибка |
| G2 | Anon TRUNCATE/INSERT cities | denied |
| G3 | В клиентском bundle нет service_role / OPENAI |
| G4 | Preview env ≠ production ref |

## PASS этапа

Все критические ID (A, B2, C2, D1–D3, G) PASS на Preview. Список багов закрыт регрессией. Только тогда FINAL-07.6 (production SETUP под lock → unlock).
