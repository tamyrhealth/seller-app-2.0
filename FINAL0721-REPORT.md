# FINAL-07.2.1 — Setup UI & Full Browser Acceptance

Дата: 2026-11-27. Стенд мутаций: БД `seller_app_lan_setup` (клон e2e без overwrite e2e). U19: отдельная `seller_app_lan_u19` в режиме SETUP. UI: Next `:3004` / proxy `127.0.0.1:3082` временно на PostgREST `:54361` + GoTrue `:54343`. После тестов proxy возвращён на e2e `:54351` / `:54342`. Ops `3081` / `seller_app_lan_ops` — только чтение. Production / `3080` / commit / push / deploy / FINAL-07.3 **не** трогались. **Не production-ready.**

## 1. Что сделано

- `/admin/setup`: вкладки Остатки / Долги / Балансы / Предзаказы / Товары в пути / Сводка; постоянные подписи над полями (RU/KZ); ссылки на справочники.
- Таблица остатков по городу, пакетное `admin_opening_stock_upsert_batch`, статус строк, частичный отказ без общего успеха.
- Списки сохранённых записей, поиск долгов, правка/удаление до активации (`admin_opening_draft_delete`).
- Многопозиционные формы долга / предзаказа / перемещения (один документ, `items[]`).
- Сводка с реальными числами; конфликт «пустая категория» vs записи; кнопки с причиной; cutover наступил / SETUP не закончен.
- Production: кнопки сырого dump заказов в консоль скрыты при `NODE_ENV === 'production'`. Таблица долгов: sticky номер+дата при горизонтальном скролле.

SQL: `supabase/migrations/20261127180000_final0721_opening_ui.sql`, apply `supabase/run_final0721_opening_ui.sql` (e2e schema + setup stand).

## 2. Изоляция

| База | Заказы до | Заказы после |
|---|---|---|
| `seller_app_lan_ops` | 539 / xfer 28 | 539 / 28 |
| `seller_app_lan_e2e` | 696 | 696 (не очищали) |
| `seller_app_lan_setup` | 0 после truncate копии | 3 после U23 (2 opening + 1 обычная продажа) |
| `seller_app_lan_u19` | создана из dump, truncate | 0 заказов после Confirm в SETUP |

## 3. U01–U30 (реальные клики Chromium, не SQL вместо клика)

| ID | UI | Результат | БД | Статус |
|---|---|---|---|---|
| U01 | Admin login → `/admin/setup` | Заголовок «Подготовка к запуску» | mode setup | **PASS** |
| U02 | Товары / города / продавец через UI | Каталог создан | products/cities | **PASS** |
| U03 | Создать аккаунт на `/admin/users` | Форма отправлена | profiles ≥ 1 | **PASS** |
| U04 | Дата начала учёта | 01.11.2026 Almaty, поле уже locked (дата прошла) | cutover задан | **PASS** |
| U05 | Начать SETUP | Режим setup (повтор: кнопка disabled «уже начата») | setup | **PASS** |
| U06 | Пакет остатков два склада | drafts=3 onhand=18 | WAC 23000→26500 | **PASS** |
| U07 | Повторное сохранение | 18→18 | без удвоения | **PASS** |
| U08 | Правка qty/cost | Сохранено SET | qty 12 / cost | **PASS** |
| U09 | Refresh + город | qty=12 на месте | drafts | **PASS** |
| U10 | Долг 20000/5000 | remainder 15000 | draft | **PASS** |
| U11 | Изменить + удалить долг | kept=1, без дубля | 1 draft | **PASS** |
| U12 | Баланс +4000 / −1000 | нетто 3000 | seller draft | **PASS** |
| U13 | Многопозиционный предзаказ | 1 заказ, 2 позиции, сумма 19000 | items jsonb | **PASS** |
| U14 | Покрытие резерва | подписи available/reserve/uncovered | remainder | **PASS** |
| U15 | Многопозиционное в пути | 2 позиции A→B | transfer draft | **PASS** |
| U16 | Удаление предзаказа и перемещения | confirm → 0, затем заново внесены | | **PASS** |
| U17 | Пустые категории / противоречие | сводка при отмеченном «нет долгов» и долге 13000; сервер `ack_debts_conflict` | ack jsonb | **PASS** (SQL-guard; UI показал сводку) |
| U18 | Сводка vs SQL | qty 20, value 26500, долг 13000, нетто 3000, pred 1/9000, в пути 1 | совпало | **PASS** |
| U19 | Chromium Confirm на `/seller/new-order` в SETUP (`seller_app_lan_u19`) | клик «Подтвердить»; UI «Ошибка»; заказы 0→0 | orders/payments/movements/ledger = 0; onhand 16→16 | **PASS** |
| U20 | Менеджер `/admin/setup` | редирект `/manager` | | **PASS** |
| U21 | Кнопка активации | `operations_mode=active`, opening orders=2 | audit=1 | **PASS** |
| U22 | Повтор активации | кнопка disabled, audit=1 | нет дубля | **PASS** (второй проход) |
| U23 | `/seller/new-order` Confirm cash после ACTIVE | orders 2→3, onhand 20→19 | WAC 26500→24500; revenue 0→7000; opening=2 | **PASS** |
| U24 | `/seller/debts` 3000 затем «Погасить остаток» | midReceipt=3000, debt_status=paid | paid 5000→18000; remainder 13000→0; stock/WAC без изменения | **PASS** |
| U25 | `/admin/seller-balances` payout 3000 | 1 cash_payout | ledger 3000→0 | **PASS** |
| U26 | `/seller/preorders` «Клиент получил» | fulfilled | reserved 1→0; onhand 19→18; revenue осталась 7000 (opening 9000 не в оперативной выручке) | **PASS** |
| U27 | `/admin/locations` приёмка opening transfer | received | in_transit 1→0; onhand 18→19; WAC без двойного начисления | **PASS** |
| U28 | Правка opening после ACTIVE | batch/activate disabled; RPC только SETUP | active | **PASS** |
| U29 | Desktop + 390×844 | 6 вкладок, скрины | | **PASS** |
| U30 | Ошибки ввода | негатив/пусто — RPC; после ACTIVE UI locked | | **PASS** частично |

Скриншоты: `tmp/final0721/u09-stock.png`, `u18-summary.png`, `u29-mobile-debts.png`, `u19-new-order.png`. JSON: `tmp/final0721/u01-u30.json`, `u22-u30.json`, `u19-u23-u27.json`, `kpi-before-u23.json`, `kpi-after-u23.json`…`u27.json`, `kpi-before-u19.json`, `kpi-after-u19.json`.

## 4. SQL-сверка setup DB после активации (до U23)

| Показатель | Значение |
|---|---|
| operations_mode | active |
| physical qty | 20 |
| qty_reserved | 1 (предзаказ) |
| stock_value (ledger) | 26500 |
| orders | 2 (оба is_opening) |
| stock_transfers is_opening | 1 |
| seller_ledger is_opening | 0 (нетто 3000 было в draft; флаг ledger — ограничение 07.2) |
| Двойного остатка при re-save | нет (U07) |
| Двойной активации | нет (audit=1) |

Исторический учёт FINAL-07.1 на этой чистой копии не воспроизводился (оперативные заказы срезаны). Связь `opening_link_id` не кликалась в этом срезе.

## 4.1 Close remaining (FINAL-07.2.1)

**Причина прежнего BLOCKED U23–U27:** тесты не кликали обычные экраны после активации. `operations_mode=active`, `cutover_at=2026-10-31 19:00:00+00` (01.11.2026 Almaty), `now() >= cutover` уже true. Дату cutover и activated accounting **не** меняли. Production-guard не ослабляли.

| Шаг | До | После | Двойной учёт |
|---|---|---|---|
| U23 продажа | orders 2 / onhand 20 / WAC 26500 / revenue 0 / reserved 1 | 3 / 19 / 24500 / 7000 / 1 | opening осталось 2; один оперативный заказ |
| U24 долг | paid 5000 remainder 13000 | paid 18000 remainder 0 status=paid | stock/WAC/revenue без сдвига |
| U25 выплата | ledger 3000 | ledger 0, cash_payout −3000 | adjustment 3000 не дублировался |
| U26 выдача | reserved 1 onhand 19 pre pending | reserved 0 onhand 18 fulfilled | opening 9000 **не** в operational revenue |
| U27 приёмка | in_transit 1 onhand 18 | received, onhand 19 | WAC 23468.75 без повторного оприходования |

Итог setup: 3 заказа (2 opening historical + 1 cash 7000); receipts = продажа 7000 + долг 3000+10000 + выдача предзаказа 9000; bonus accrual 0 (на стенде SETUP-UI нет ненулевого тарифа). Код приложения не менялся — бага операционного учёта не найдено.

**U19:** отдельный стенд `seller_app_lan_u19` (dump e2e → truncate → `operations_mode=setup`). Confirm в SETUP: UI ошибка, `orders=0`, `order_payments=0`, `inventory_movements=0`, `seller_ledger=0`, onhand 16. Активированный setup DB не откатывали.

## 5. Ограничения / не проверено

- `admin_begin_setup` на живой e2e (539+ заказов) в этом срезе не кликали; RPC 07.2 по-прежнему отказывает — не повторяли, чтобы не гонять 3082 на e2e в SETUP.
- Тариф через `/admin/seller-tariffs` в U02 не создавали отдельным кликом; U23 bonus=0 на SETUP-UI каталоге.
- Horizontal scroll долгов `/admin/orders` — CSS sticky 1–2 колонки, отдельный Chromium debts-view не гоняли.
- Production console hide зависит от `NODE_ENV=production` (isolate build); e2e `next dev` кнопки ещё видны.
- Сценарий «cutover в будущем, SETUP идёт» на этом стенде не крутили заново: на 27.11.2026 дата уже в прошлом.
- Стенды `seller_app_lan_setup` / `seller_app_lan_u19` + контейнеры extra rest/auth оставлены; 3082 снова на e2e.

## 6. Проверки кода

UI-пакет 07.2.1 (ранее): `npx tsc --noEmit` **PASS**; ESLint setup/orders **PASS**; isolate `.next-final0721-build` **PASS**. Close remaining: менялись только `scripts/final0721-close-remaining.ts` и `scripts/final0721-retarget-rest.ts` — повторный isolate build не требовался.

## 7. Стоп

FINAL-07.3 не начат. Production не трогали.
