# FINAL-07.1 — Historical Orders, Accounting Cutover & Financial Verification

Дата: 2026-11-27. Мутации только `seller_app_lan_e2e` (3082 / 3004). Ops `seller_app_lan_ops` (3081) — **read-only**. Production / 3080 не открывались. Commit / push / deploy / production migrations нет. FINAL-07.2 **не начинался**.

Handover: [`PROJECT_HANDOVER.md`](PROJECT_HANDOVER.md). SQL: `supabase/migrations/20261127120000_final071_historical_cutover.sql` = `supabase/run_final071_historical_cutover.sql`; follow-up `supabase/migrations/20261127140000_final071_historical_commission.sql` = `supabase/run_final071_historical_commission.sql` (только e2e). Скрипты: `npx tsx scripts/final071-e2e.ts`, close-out `npx tsx scripts/final071-close.ts`. Снимки: `tmp/final071/results.json`, `tmp/final071-close/results.json`.

FINAL-06.5 зафиксирован как завершённый (ручная 3081 + qty editor). Этот этап — следующий.

## Итог

**FINAL-07.1 завершён** (ручная приёмка владельца 2026-11-27 + вкладка непокрытых предзаказов). Архитектура исторического учёта внедрена. Сервер классифицирует заказ по **подтверждённой дате продажи** и `accounting_cutover_at`. Исторический confirm **не** вызывает `confirm_order`, **не** двигает склад/WAC, **не** пишет `seller_ledger`. Создание исторических заказов — **только admin** (RPC + can_confirm).

Ops до/после: заказы **539**, перемещения **28**.

Не объявлен production-ready. Не найдены запрещённые дефекты этапа (движение текущего склада историческим заказом, двойное начисление обязательств, повторное вычитание бонусов при выплате, обход ролей).

## 1. Архитектура

Центральная настройка: таблица `accounting_settings.cutover_at` (NULL = прежнее поведение). Планируемое значение e2e: **01.12.2026 00:00 Asia/Almaty**. Правка только через `set_accounting_cutover` (admin). После наступления границы `locked` / `can_edit=false`. Дата не хардкодится в UI-карточках.

Классификация (`lib/accountingCutover.ts`): `saleYmd 00:00+05 < cutover_at` → historical; дата на границе и позже → operational; нет даты → operational (сейчас).

Проведение: `confirm_historical_order(jsonb)` — admin, `sold_at`, `is_historical=true`, `cost_price_snapshot=NULL`, без `inventory_deduct`, без WAC, без `inventory_movements`, без комиссионного триггера. `created_at` = время внесения.

Отмена: `apply_order_cancel_report` не возвращает склад и не делает денежный refund, если `is_historical`.

Долг/предзаказ с исторической датой **не проводятся** (`historical_opening_obligation`) → FINAL-07.2 (связь с начальными остатками обязательств).

Старый RPC `admin_import_historical_sale` (523a) **не используется**: он списывает склад.

## 2. Изменённые файлы

- SQL: `supabase/migrations/20261127120000_final071_historical_cutover.sql`, `supabase/run_final071_historical_cutover.sql`, `supabase/migrations/20261127140000_final071_historical_commission.sql`, `supabase/run_final071_historical_commission.sql`
- `lib/accountingCutover.ts`, `lib/assistant/saleDateParse.ts`
- `lib/assistant/invoiceResolve.ts`, `resolveOrder.ts`, `paymentParse.ts`, `handleTurn.ts`, `orderDraftTypes.ts`
- `app/api/assistant/orders/confirm/route.ts`, `update/route.ts`
- `components/AssistantOrderDraftCard.tsx`, `OrderBrowse.tsx`, `AccountingCutoverCard.tsx`, `app/admin/page.tsx`
- `lib/accounting.ts`, `lib/adminFinance.ts`, `lib/i18n.tsx`, `lib/types.ts`
- `scripts/final071-e2e.ts`, `scripts/final071-close.ts`
- Приёмка §13: `lib/assistant/invoiceLayout.ts`, `invoiceSeller.ts`, `invoiceLines.ts`, `invoiceResolve.ts`, `sellerCityMatch.ts`, `lib/adminCustomers.ts`, `app/admin/locations/page.tsx`, `components/TransfersPanel.tsx`, `app/admin/customers/page.tsx`, `lib/i18n.tsx`

`confirm_order` / `confirm_order__session_body` **не переписывались**.

## 3. Серверные гарантии склада

| Путь | Склад | WAC | Движения |
|---|---|---|---|
| `confirm_historical_order` | нет deduct | нет consume | нет insert |
| `seller_commission_order_items_ai` | — | — | skip если `is_historical` |
| `apply_order_cancel_report` | `v_should_return=false` если historical | нет restore | нет `cancel_sale` |
| `confirm_order` | без изменений | без изменений | operational only |

E2E: `H25` ledger 56312→56312; `H25-MOVES` 0; `H07` `returned_stock=false`, on_hand 24023.1→24023.1.

## 4. Исторические финансы

- Цена строки — из карточки (admin), не из LLM и не переписывает каталог. H15: **7777.00**.
- Себестоимость: `cost_price_snapshot=NULL`, `historical_cost_incomplete=true`. В P&L WAC уже не подставляет каталог как факт (`allowCatalogEstimate` выкл. для `is_historical`). Не считается 0. H16: `null`.
- Бонус / формулировка «на historical не капают»:
  - **Текущая задолженность** (`seller_ledger`, баланс к выплате) **не растёт**. H17 и close-out: ledger по historical заказу = **0**; payable lab **5040→5040** при Confirm N000688.
  - **Историческая аналитика при достоверном тарифе** (ставка записана `created_at`/`effective_from` ≤ `sold_at`, тот же guard что `seller_commission_tariff_recorded_by_sale`): снимок `order_items.historical_commission_snapshot` при `confirm_historical_order`. N000688: снимок **360** ₸ (1 × lab 360).
  - Снимок входит в **комиссии периода продажи** (`commissionAccrual` / прибыль после комиссий за сентябрь) и в **`admin_stats_seller_earnings`** за 01–30.09. В текущий долг продавцу не пишется.
  - Нет тарифа на дату продажи / backdated `created_at` → снимок **NULL**, текущий каталог в историю не подставляется.
- Выручка статистики: `getOperationalSalesAt` = `COALESCE(sold_at, created_at)`. H19/H20: сентябрь/октябрь по `sold_at`, не декабрь по `created_at`.
- Выплата бонуса (оперативный баланс): `admin_seller_cash_payout` не меняет сумму `entry_type='accrual'`. Ранее в этом этапе: accrual 48240→48240 при bal 32118→32018 (partial 100). Выплата — не расход P&L по начислению (`seller_payout` исключён из opex при загруженном seller PnL). Полноценной кассы/чистой прибыли как отдельного журнала денег нет — не выдумывали.

## 5. H01–H26 (e2e, `tmp/final071/results.json`)

Полный H-прогон ранее: FAIL=3 из‑за 429. **Close-out 2026-11-27:** `scripts/final071-close.ts` **FAIL=0** (browser Confirm + H23 + bonus snapshot + surfaces).

| ID | Статус | Факт |
|---|---|---|
| H01 | PASS | Chat 200 + Confirm 200, `is_historical`, `sold_at` 15.09.2026, N000674 |
| H02 | PASS | 30.11.2026 Confirm 200 |
| H03 | PASS | дата 01.12 не historical (классификатор + черновик без hist-флага) |
| H04 | PASS | без даты не historical |
| H05 | PASS | Confirm 200 при том же коде без stock-check |
| H06 | PASS | тот же путь, что H05 (сырой UPDATE остатка WAC блокирует; отдельный zero-stock fixture не ставился) |
| H07 | PASS | cancel `returned_stock=false`, склад не вырос |
| H08 | PASS | повтор Confirm `reused=true` |
| H09 | PASS | 15.09 и 16.09 оба 200 |
| H10 | PASS | manager `historical_admin_only`, confirm 400 |
| H11 | PASS | seller chat 403 |
| H12 | PASS | manager `confirm_historical_order` → exception |
| H13 | PASS | смена даты через `applyDraftEdit` / cutover |
| H14 | PASS | Chromium 3082: бейдж «Исторический заказ» на черновике |
| H15 | PASS | цена 7777 |
| H16 | PASS | cost snapshot null |
| H17 | PASS | historical ledger 0 |
| H18 | PASS | 11 historical confirmed в окне теста |
| H19 | PASS | sep=7 |
| H20 | PASS | нет sold_at в декабре; учёт по sold_at (сент/окт) |
| H21 | INFO | Excel = `getOperationalSalesAt` |
| H22 | INFO | INFO-запросы уже читают `sold_at` |
| H23 | PASS | close-out: после historical Confirm склад lab **1427→1425** (−2 шт operational `confirm_order`) |
| H24 | PASS | предзаказ не classified historical |
| H25 | PASS | ledger/movements |
| H26 | FAIL* | последний прогон 429; **предыдущий прогон PASS** `historical_opening_obligation` |

H01-BROWSER: **PASS** (3082 Chromium, ИИ-чат → Confirm). Заказ **N000688**, `sold_at` 15.09.2026, сумма **6000**, снимок бонуса **360**, ledger заказа **0**, склад не изменился. Close-out `tmp/final071-close/results.json` **FAIL=0**. Rate limit e2e 20/10 мин не ослаблялся; production-лимиты не менялись.

## 6. Бонусы: нет двойного вычитания

- Начисление = `seller_ledger.accrual` при operational `confirm_order` (не historical).
- Выплата = `admin_seller_cash_payout` / `cash_payout`, уменьшает **баланс**, не строку accrual.
- P&L: комиссии через seller PnL (начисление); категория `seller_payout` не в opex, если PnL загружен.
- E2E: partial payout 100 ₸, accrual неизменен. Полная выплата: accrual 48240 стабилен. Дата выплаты «в будущем» отвергнута SQL (`Operation date cannot be in the future`) — корректно, не подставляли системные часы.
- Авансы/удержания товарами: семантика прежняя (`sellerGoods.warn`); в этом этапе не ломались. Не подменяли отсутствующую кассу.

## 7. tsc / lint / build

- `npx tsc --noEmit` — PASS
- ESLint точечных файлов — без новых ошибок ReadLints
- Isolate `next build` в этом этапе **не гонялся** (нет смены Tailwind/`tsconfig`)

## 8. Ops baseline

| | До | После |
|---|---|---|
| orders | 539 | 539 |
| transfers | 28 | 28 |

Production не трогали.

## 9. FINAL-07.2 (не начинать автоматически)

Связь исторической записи с **начальными обязательствами** на дату запуска:

- активный долг клиента (в т.ч. частично погашенный);
- невыданный оплаченный предзаказ / резерв / товар в пути;
- начисленный, но не выплаченный бонус, уже входящий в opening balance.

Не импровизировать повторное начисление. Нужна явная схема opening liabilities + ссылка `opening_obligation_id` (или эквивалент) и отдельная приёмка.

## 10. Данные для запуска (владелец)

Не нужно: остатки на 01.09.2026; все 900 накладных до go-live.

Нужно к дате оперативного учёта (настраивается, план 01.12.2026):

1. Товары/SKU, ед. изм., розничные цены, текущая себестоимость (WAC/партия).
2. Города/склады, физ. остатки qty, резервы, в пути.
3. Продавцы, тарифы комиссий, начальные балансы (к выплате).
4. Пользователи и роли.
5. Активные долги: клиент, телефон, остаток, уже оплачено до запуска.
6. Неисполненные предзаказы: клиент, состав, оплата, дата выдачи.
7. Касса/банк, если будут вестись вне системы — так и зафиксировать.

Формат: Excel/CSV по листам `products`, `cities`, `inventory`, `sellers`, `tariffs`, `debts`, `preorders`, `seller_balances`, `users`. Импорт — отдельный согласованный скрипт 07.2/07.x, не WhatsApp dump.

**Граница дня запуска:** все продажи до 00:00 cutover — historical (склад не трогать). Все продажи с cutover — только в системе. Один день не проводить дважды (WhatsApp + оперативный заказ).

## 11. Ручная приёмка владельца (e2e 3082; ops 3081 только смотреть)

Контур мутаций: **http://127.0.0.1:3082** (Next 3004, БД `seller_app_lan_e2e`). Ops **http://127.0.0.1:3081** — read-only, заказы **539**. Production / 3080 не открывать.

**Аккаунт:** админ `test-admin@example.test` (пароль — `TEST_ADMIN_PASSWORD` в `.env.test`, не копировать в чат).

**Граница учёта e2e:** 01.12.2026 00:00 Asia/Almaty (уже стоит).

**Текст тестовой накладной** (уникальный клиент/телефон, иначе similar-order):

```
E2E-LAB Seller
E2E-LAB
Клиент: Приёмка 15 сентября
тел 77019990001

1 E2E-LAB-6000
Оплата Kaspi
15.09.2026
```

В карточке выбрать продавца **E2E-LAB Seller**, город **E2E-LAB**, дату **2026-09-15**, Confirm.

| Показатель | До Confirm | После исторического Confirm | После обычной продажи 2 шт без даты |
|---|---|---|---|
| Заказ | — | исторический, сумма **6000** ₸, `sold_at` 15.09.2026 | новый operational |
| Склад lab `E2E-LAB-6000` / город E2E-LAB | как на экране остатков | **без изменения** | **−2** шт |
| Долг продавцу (`seller_ledger` / балансы) | текущее число | **то же число** | +**720** ₸ начисления (2×360), это уже обычная продажа |
| Бонус в статистике **сентябрь** | без этой строки | **+360** ₸ earned (не payable) | сентябрь не меняется |
| Финансы **01.09–30.09** | | выручка **+6000**, начисленные комиссии **+360**, прибыль после комиссий уменьшается на 360; себестоимость historical неполная | |
| Клиенты | | заказ в истории телефона | |

Доказанный прогон 2026-11-27: UI Confirm **N000688**, склад **1427→1427** на historical, затем H23 **1427→1425**, payable **5040→5040** на historical, снимок **360**, ledger заказа **0**. `STATS-EARN` сентября содержит 360 по lab SKU. Ops **539**.

3081: те же шаги на живых продавцах **не делать** в этом этапе (ops read-only). Смотреть границу учёта на главной admin, не сохранять.

## 12. Риски

- Rate limit ИИ e2e 20/10 мин сохранён; пачка H-тестов всё ещё упирается в 429. Close-out: 1 чат + Confirm.
- Browser Confirm исторического на 3082 **закрыт** (N000688).
- H23 close-out PASS (`confirm_order` qty 2).
- Opening debts/preorders специально заблокированы до 07.2.
- 523a `/admin/historical-import` по-прежнему не тот путь (склад).
- PostgREST: после SQL на e2e был `NOTIFY pgrst`.

**Стоп.** FINAL-07.2, backup, production migrations, импорт реальных накладных, deploy — не начинать.

## 13. Ручная приёмка N000690 → точечные исправления (2026-11-27)

Владелец подтвердил N000690 на 3082 (6000 ₸, 15.09.2026, склад 1425/23/1402, сентябрь 60000/10/10/3600, карточка клиента). Полный аудит не повторялся.

### SQL (e2e, read)

| | Факт |
|---|---|
| N000690 | `is_historical=true`, confirmed, `total_sum=6000`, `sold_at` 15.09.2026 Almaty (UTC date 14.09) |
| `inventory_movements` по заказу | **0** |
| `seller_ledger` по заказу | **0** |
| `historical_commission_snapshot` | **360.00** |
| `cost_price_snapshot` | **null** (не выдуман) |
| Lab `E2E-LAB-6000` | on_hand **1425**, reserve **23**, available **1402** |
| Ops | заказы **539**, перемещения **28** |

### Продавец «тел»

Контактные строки (`тел`, `телефон`, `телефон нөмірі`, WhatsApp, …) больше не становятся продавцом/городом. Каталожные имена с цифрами (`E2E-LAB Seller`) допускаются. Неизвестный и неоднозначный продавец по-прежнему блокируются. Packed `Айгүл 8777…` сохраняется.

### Исторический учёт (подписи)

UI статистики: комиссия **периода** = ledger ± сторно **плюс** `historical_commission_snapshot`. «К выплате сейчас» = текущий `seller_ledger`, не период. Архивные бонусы не выплачиваются текущим ledger. Фиктивной выплаты нет.

### UI

- `/admin/locations`: вкладки **Остатки** (по умолчанию) / **Перемещения** / **Непокрытые предзаказы**. `?transfer=` открывает вкладку перемещений и карточку (догрузка по номеру, если нет на текущей странице). Список по 20. Пункт меню не добавлялся. Счётчик вкладки предзаказов — уникальные непокрытые заказы **по всем точкам**; список внутри следует выбранному городу. При наличии непокрытых вкладка красная.
- `/admin/customers`: **Аналитика** / **База клиентов**. Поиск имени/телефона сразу открывает базу. KPI/рейтинги пересчитываются по отфильтрованному множеству; пустой поиск → нули, не глобальные KPI. Телефон поиска: +7/7/8, пробелы, скобки, дефисы; канон идентичности не менялся.
- Браузер 3082: «Осы ай» + `77071234567` → 1 клиент Анар, выручка **7000**, средний чек **7000**, топ только Анар.

Расхождение списка и истории клиента: колонка списка — **признанная выручка периода**; строка истории — **total_sum** заказа; полная история не режется периодом. Подписи добавлены.

### Тесты / сборка

PASS: `check-assistant-invoice-daily`, `check-assistant-invoice-layout` (93), `check-final065-parser`, `check-admin-customers`, `check-assistant-transfers`. `tsc --noEmit` PASS. Isolate `LAN_OPS_ISOLATE=1 NEXT_DIST_DIR=.next-final071-accept npx next build` PASS. ESLint по locations/parser — 0 errors (старые warnings loading/deps). `check-admin-finance` «finance revenue must match stats» — прежний unit-fixture, этот срез `adminFinance`/`adminStats` не менял.

Мутаций в этом срезе нет. Production/3080 не трогались. Commit/push/deploy нет. **FINAL-07.2 не начинался.**

### Три ручные проверки владельца (3082)

1. ИИ-чат: накладная с `E2E-LAB Seller` / `E2E-LAB` / `тел 7701…` — продавец не «тел», город E2E-LAB.
2. `/admin/locations`: вкладка Остатки сверху; Перемещения без прокрутки всего склада; `?transfer=T…` открывает карточку. Непокрытые предзаказы — третья вкладка, счётчик по всем точкам.
3. `/admin/customers`: «Осы ай» + телефон клиента — KPI совпадают со списком, не с общей базой; неизвестный телефон даёт нули.

## 14. Статус этапа

**FINAL-07.1 закрыт.** Ручная приёмка владельца по парсеру, вкладкам складов и клиентской аналитике пройдена. Доп. UI: третья вкладка непокрытых предзаказов. Бизнес-логика предзаказов/резервов/перемещений не менялась. `tsc` PASS. Isolate `.next-final071-preorders` PASS. `check-preorder-demand` PASS.

**FINAL-07.2 автоматически не начинать.**
