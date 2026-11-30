# FINAL-07.2 — Opening Balances & Self-Service Production Setup

**Дата:** 2026-11-27.  
**Изоляция:** мутации только `seller_app_lan_e2e`. Ops 3081 **read-only**. Production / 3080 **не трогались**. Commit / push / deploy **не выполнялись**. FINAL-07.3 **не начинался**.

## 1. Что уже существовало (переиспользовано)

- Каталог товаров и розничные цены: `/admin/products`, скрытие `is_active`.
- Города/склады, остатки, WAC-корректировки, перемещения, непокрытые предзаказы: `/admin/locations`.
- Тарифы/бонусы: `/admin/seller-tariffs`. Балансы и выплаты: `/admin/seller-balances` (`admin_seller_cash_payout`, `entry_type=adjustment|cash_payout`).
- Роли и права менеджера: `/admin/users` (профиль, city, can_*).
- Cutover: `accounting_settings.cutover_at`, карточка на админке, блокировка после наступления границы (`FINAL-07.1`).
- WAC: `qty_on_hand` / `qty_reserved`, `inventory_set_physical` / `inventory_reserve_up_to`, `product_cost_ledger` opening/adjust **без** `purchase_lots`.
- Долги: `record_debt_payment`, обычный UI долгов.
- Предзаказы: `fulfill_preorder` (списание при выдаче, без повторного бонуса на opening-заказе — бонус начисляется только `confirm_order`).
- Исторические накладные: `confirm_historical_order` (без склада/текущего ledger).

## 2. Что добавлено

| Механизм | Где |
|---|---|
| `operations_mode`: `legacy` (по умолчанию) / `setup` / `active` | `accounting_settings`. Существующие БД **не** переводятся в SETUP автоматически |
| Триггеры блокировки оперативных продаж, sale-движений, receipts, новых перемещений | Пока `setup` **или** `active` но `now() < cutover_at` |
| Черновики начальных данных | `opening_*_drafts` |
| RPC сохранения / сводки / активации | `admin_begin_setup`, `admin_opening_*_upsert`, `admin_setup_bundle`, `admin_setup_preview`, `admin_activate_operations` |
| Хаб «Начальные данные» | `/admin/setup`, пункт меню RU/KZ |
| Создание пользователя и смена пароля без Dashboard | `POST /api/admin/users/create`, `.../reset-password` (service role **только на сервере**) |
| Opening stock SET (100→100, не +=) + WAC value без закупки | `admin_opening_stock_upsert` |
| Opening долг / предзаказ / in-transit / баланс продавца | apply при активации; долг `is_historical+is_opening`, paid-before = `order_payments.kind=prior_opening` |
| Связь исторической накладной с обязательством | явный `opening_link_id` в `confirm_historical_order` (без авто-merge) |
| Аудит активации | `opening_activation_audit` |

`admin_begin_setup` **отказывает**, если уже есть подтверждённые оперативные заказы. Для e2e режим SETUP выставляется postgres-сессией, не через UI force.

## 3. Как владелец заполнит данные сам (без Cursor / SQL / PowerShell)

1. После выкладки войти **админом**.
2. На **чистой** базе: `/admin/setup` → «Начать подготовку». На базе с живыми заказами SETUP через UI **не включится** (нужен согласованный FINAL-07.3).
3. Согласовать дату cutover с инвентаризацией (карточка границы, план 01.12.2026 00:00 Asia/Almaty). После наступления даты правка cutover блокируется как в 07.1.
4. Справочники по ссылкам: товары, города, пользователи/пароли, тарифы.
5. Таблица остатков: город, товар, физ. кол-во, себестоимость (пусто при qty>0 **запрещено**). Сохранение частичное, refresh поднимает черновики.
6. Долги / балансы продавцов / предзаказы / в пути — по формам. Пустые категории отметить чекбоксами.
7. Сводка → явное «Подтвердить начало оперативного учёта». Повторный клик идемпотентен.
8. После ACTIVE операционные продажи доступны **только если** наступила дата cutover. Исторические накладные — ИИ-чат админа; долг/предзаказ только с выбором `opening_link_id`.

Менеджер и продавец RPC `admin_setup_*` не выполняют.

## 4. Миграции (не применять на production в этом этапе)

- `supabase/migrations/20261127160000_final072_opening_setup.sql`
- Isolate apply: `supabase/run_final072_opening_setup.sql` (нанесено **только** на `seller_app_lan_e2e`)

## 5. E2E S01–S26 (`npx tsx scripts/final072-e2e.ts`, 3082, SKU `E2E-SETUP-100`)

| ID | Результат | Комментарий |
|---|---|---|
| S01 | PASS | товар + город DST |
| S02 | PASS | остаток 100, cost 40, WAC 4000, без purchase_lot |
| S03 | PASS | повтор 100 → 100 |
| S04 | PASS | правка 80, затем возврат 100 |
| S05 | PASS | долг не списал склад (100) |
| S06 | PASS | prior 5000 + receipts 15000; остаток закрыт |
| S07 | PASS | adjustment +50000 |
| S08 | PASS | payout −20000 (не закупка / не accrual) |
| S09 | PASS | opening preorder |
| S10 | PASS | 100 / 15 / 85 |
| S11 | PASS | выдача → 85 / 0 |
| S12 | PASS | preview `preorder_uncovered_stock`, черновик удалён до активации |
| S13 | PASS | in-transit, already off source |
| S14 | PASS | приёмка 7 |
| S15 | PASS | недостача 3, `received_with_variance` |
| S16 | PASS | bundle после refresh RPC |
| S17 | PASS | SETUP блокирует `confirm_order` |
| S18 | PASS | прямой RPC продавца не продал (insufficient stock / блок) |
| S19 | PASS | manager/seller `admin_setup_bundle` отказ |
| S20 | PASS | атомарная активация |
| S21 | PASS | повтор `already_active` / duplicate |
| S22 | PASS | первая продажа 2 шт → 83 |
| S23 | PASS | historical kaspi, E2E-LAB-6000 1425→1425 |
| S24 | PASS | link без второго долга |
| S25 | PASS | lab 1425; opening WAC не раздул закупки |
| S26 | **PASS** | После перезапуска только Next `:3004`: `3082/admin/setup` HTTP 200; меню «Начальные данные»; desktop все формы и ссылки каталогов; save остатка 100 + refresh; mobile 390×844. Скрипт `scripts/final072-s26.ts`. S01–S25 не повторялись. |

После теста e2e возвращён `operations_mode=legacy`, cutover `2026-12-01 00:00+05`.

**Не объявлялись PASS непройденные сценарии.** Регрессия 07.1 целиком не гонялась; lab SKU 6000 не менялся (1425).

## 6. SQL-сверки (e2e, opening SKU)

- Физ. 100 → резерв 15 → avail 85; после выдачи 85/0; после продажи 83.
- `prior_opening` 5000 не входит в операционные receipts 15000.
- Seller opening adjustment 50000, payout −20000, без `purchase_lots` на SETUP SKU.
- Historical link: один opening-долг на телефон.

## 7. tsc / ESLint / isolate build

- `npx tsc --noEmit` **PASS**
- ESLint затронутых admin setup/users: **PASS** после disable one-shot load
- `$env:LAN_OPS_ISOLATE='1'; $env:NEXT_DIST_DIR='.next-final072-build'; npx next build` **PASS**, маршрут `/admin/setup` в выдаче

`tsconfig.json` снова дополнен include `.next-final072-build/types` (как в прошлых isolate build).

## 8. Ops baseline

| | Заказы | Перемещения |
|---|---|---|
| До | 539 | 28 |
| После | 539 | 28 |

## 9. Блокеры

1. **SETUP на непустой БД** через UI запрещён (`admin_begin_setup`). Чистый production — FINAL-07.3.
2. После безопасного рестарта `:3004` ключ OpenAI **не** переносился из старого процесса (чтение чужой памяти запрещено). ИИ-чат на 3082 может ответить `missing_openai_key`, пока владелец не перезапустит Next с ключом (команда ниже). Хаб `/admin/setup` от ключа **не зависит**.
3. Продавец S18: `Insufficient stock`, не текст SETUP — продажа всё равно не прошла.
4. S26-MGR: логин менеджера на sign-in упёрся в занятую сессию устройства (INFO, не FAIL). Доступ к RPC уже закрыт S19.

Команда, если нужен ИИ-чат на e2e (скопировать ключ в буфер, не коммитить):

```powershell
powershell -STA -NoProfile -ExecutionPolicy Bypass -File .\scripts\start-lan-e2e-next.ps1 -KeyFromClipboard
```

Останавливает только `:3004`, не трогает 3003/3081/3080.

## 10. Ручные проверки владельца (ровно 3)

1. http://127.0.0.1:3082/admin/setup — все блоки (остатки, долги, баланс, предзаказы, в пути, пустые категории, сводка) и ссылки на товары/склады/пользователей.
2. `/admin/users`: создать продавца и сменить пароль без Dashboard.
3. На **чистой** базе после выкладки: «Начать подготовку» → сохранить остаток 100 дважды (остаётся 100) → сводка → активация.

## 11. План FINAL-07.3 (read-only, не выполнять)

См. тот же файл §11 ниже. **Не делать** backup/migrations/wipe/Vercel из этого этапа.

### Состояние production

Не читалось (запрет). Предполагается hosted Supabase + будущий Vercel. **Нельзя** считать, что текущие prod-данные можно удалить без письменного согласия владельца.

### Резервные копии (перед любым prod SQL)

1. Logical dump Postgres (schema+data) и проверка restore на **отдельной** пустой базе.
2. Storage dump, если есть файлы накладных.
3. Снимок env Vercel / Supabase (без публикации секретов в git).
4. Зафиксировать число заказов/перемещений/auth users **до** изменений.

### Миграции на prod (после backup, по списку diff isolate vs prod)

Обязательные для 07.2: `20261127160000_final072_opening_setup.sql` **плюс** все ещё не нанесённые 07.1+ WAC/debt миграции isolate. Сверить `supabase_migrations.schema_migrations`. Не копировать e2e/ops заказы.

### Чистая рабочая база

Порядок **только если владелец явно согласует wipe**:

1. Restore backup.
2. Применить недостающие миграции.
3. Оставить `operations_mode=legacy` пока нет согласия на SETUP.
4. На **пустой** операционной БД: `admin_begin_setup` из UI.
5. Не переносить `seller_app_lan_e2e` / `seller_app_lan_ops` товары, клиентов, остатки, E2E-LAB-*.

Если prod уже содержит рабочие заказы — **не** включать SETUP; согласовать отдельную новую БД.

### Что сохранить

Auth users (если уже есть владелец-админ), `accounting_settings.cutover_at` если выставлен, тарифные планы A/B если это системный справочник, **не** тестовые заказы.

### Env Vercel (имена, без значений)

`NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `OPENAI_API_KEY`, `ASSISTANT_INVOICE_DEFAULT_MODEL` / `OPENAI_INVOICE_MODEL`. Не класть service_role в `NEXT_PUBLIC_*`.

### Vercel

Новый проект → корневой Next → Production env → deploy **после** миграций и первого админа. Preview не направлять на prod DB.

### Первый админ

Создать пользователя в hosted Auth, затем `/admin/users` (create API) или одноразово Dashboard UUID+профиль. Никогда не отдавать service_role в браузер.

### Smoke после deploy

Логин админа; `/admin/setup`; создание товара; отказ продажи в SETUP; cutover 01.12.2026; не ходить в SQL Editor для бизнес-данных.

### Rollback

Вернуть предыдущий Vercel deployment; restore DB из backup, сделанного **до** миграций 07.2; не «лечить» prod e2e-данными.

---

**Остановка.** Production не изменялся. FINAL-07.3 не стартовал.
