# FINAL-07.5 — план (не начат)

Цель: синтетический операционный контур на hosted TEST + Preview, пока lock на Production включён. **Не** unlock, **не** `admin_begin_setup` на PROD, **не** master/Promote, **не** `imbir-muslima.com`.

Контур: Preview `preview/final-07.5` → TEST `vgfsbmmcsphmuweklvby`. Standard Protection остаётся ON.

Пустые таблицы **не** доказывают изоляцию. 07.5 обязан создать ≥2 города и ≥2 продавца с реальными строками.

## 0. Входные условия (уже есть после 07.4.3)

- ACL patch + `GRANT_CLOSE_SQL_VERIFY_PASS`
- Auth: `admin.test@example.test`, `manager.test@example.test`, `seller.test@example.test`
- Profile API: только активный admin + активная сессия
- Seller seed **без** `city_id` — в 07.5 назначить город через Profile API, не через client GRANT

## 1. Синтетический каталог (только TEST)

Минимум, всё с префиксом `T075-`, без реальных ФИО/телефонов клиентов:

| Объект | Минимум | Как |
|---|---|---|
| Города | 2 (`T075-A`, `T075-B`) | admin UI `/admin` locations/cities или RPC/API, не SQL Editor от supabase_admin |
| Продавцы | 2, разные города | Auth create + Profile API `op=link`; пароли скрыто, не в git |
| Менеджер | 1 (уже есть) | при необходимости `city_id` |
| Товары | ≥2 SKU, розница + `cost_price` только через admin/WAC путь | UI `/admin/products` + costs RPC |
| Тарифы | план + ставки на обоих продавцов | `/admin/seller-tariffs` |
| Opening | остатки, долг, предзаказ, в пути — по одному черновику на город | `/admin/setup` **на TEST** (`operations_mode` setup→active только TEST) |
| Склад | qty_on_hand > 0 в обоих городах | opening apply / restock RPC |

Не копировать ops-историю (N000475 / 17 unrefunded / 91 pending).

После seed: SQL row counts > 0 для `cities`, `products`, `inventory`, `profiles` role=seller.

## 2. Активация операций на TEST

- `admin_begin_setup` / opening / `admin_activate_operations` **только TEST**
- Проверить отказ повторного begin после operational orders
- Cutover согласован с opening dates
- WAC: opening costs + `admin_wac_system_status` admin-only

## 3. Позитивные процессы (все роли, живой Preview)

Повторить каждый сценарий **дважды** (повторный запрос / идемпотентность Confirm).

**Seller (город A):** новый заказ нал; Kaspi; долг; предзаказ; свои orders/inventory/balance/debts/goods/preorders; `seller_my_balance` / `seller_my_ledger`; ИИ-черновик если есть кабинет.

**Manager:** заказ в своём/разрешённом городе с явным `seller_id`+`city_id`; остатки; ИИ; seller-balances **без** admin finance; отмена только если карточка/право.

**Admin:** то же + перемещение A↔B; finance expense; purchase lot + receive; WAC adjust; stats; users Profile API; setup journal.

**ИИ parsing (реальный OpenAI на Preview):** живой текст накладной (синтетика) → карточка → Confirm. Не мок. Проверить модель Preview ≠ отсутствие ключа (503).

## 4. Изоляция на непустой базе (обязательно)

Два продавца S-A / S-B, два города.

| Проба | Ожидание |
|---|---|
| S-A GET orders | только свои; **не** `[]` если у S-A есть заказы; **0** чужих `seller_id` |
| S-A GET inventory | только город A (или политика RLS — зафиксировать фактическое правило и проверить) |
| S-A REST `customer_phone` / чужие profiles | нет чужих PII |
| Manager | видит продавцов по политике staff; не видит cost_price / finance tables / WAC |
| Admin | видит оба города; cost только через admin RPC, не `select=cost_price` |
| Прямой REST обход UI | те же запреты, что в 07.4.3, плюс **ненулевые** выборки |

Зафиксировать SQL: `count(*) FILTER (WHERE seller_id <> auth.uid())` = 0 для seller JWT.

## 5. Финансовые сверки

На синтетике после N заказов:

- сумма `order_items` = `orders.total_sum`
- комиссии = тариф на дату × qty (снимок)
- `seller_ledger` vs UI balance
- WAC: списание партии = продажа; P&L периода = RPC `admin_finance_seller_pnl` / expenses
- долг: mark paid / partial; предзаказ fulfill списывает резерв
- Excel/stats админа vs SQL якоря

Расхождение → FAIL, не «потом».

## 6. Конкурентность и повторы

- Два Confirm одного черновика: один заказ, второй отказ
- Два продавца одновременно бьют один остаток: не уйти в минус (`qty_on_hand`/`reserved`)
- Single-device session: второй login того же user → `check_active_auth_session` deny
- Повтор RPC (idempotency key / order_number)

## 7. Мобильный UI

Preview, viewport ~390×844 и 1280:

- seller new-order, orders, keyboard, sticky CTA
- manager assistant composer
- admin setup tabs без горизонтального overflow
- Standard Protection: SSO на узком экране не ломает логин

## 8. Негативный security pack (после появления данных)

Повторить 07.4.3 REST **и** добавить:

- seller JWT читает заказ другого seller по `id=eq.` → 0 rows или 42501, не 200 с чужим телом
- manager PATCH/INSERT profiles, orders, inventory
- anon все таблицы/RPC
- internals с **полной** сигнатурой payload
- Profile API manager/seller/anon
- cost_price / cost_price_snapshot / finance / WAC / purchase_lots
- GRANT не расширять «чтобы e2e прошёл»

После любой миграции 07.5: `final075-grant-close-sql-verify.ps1` (или урезанный post-migration hook) **PASS**.

## 9. Что не делать в 07.5

- Production SQL, unlock, wipe, WAC production activate
- Push `master`, Promote, смена Protection, домен
- Реальные клиенты/телефоны
- Ослабление RLS/GRANT
- Считать UI «открылось» достаточным без Network 4xx и SQL якорей

## 10. Критерий CLOSE 07.5

- Синтетика >0 во всех операционных таблицах
- Изоляция доказана **ненулевыми** чужими строками, которые **не** возвращаются
- Все роли: позитив + негатив REST/RPC + Preview browser + mobile
- Финансовые сверки PASS
- Живой AI Confirm PASS
- Конкурентность/повторы PASS
- ACL verify PASS
- Отчёт `FINAL075-REPORT.md`

Старт — только отдельная команда владельца.
