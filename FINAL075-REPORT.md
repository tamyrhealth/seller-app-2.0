# FINAL-07.5 — hosted TEST acceptance

База `b63a52f` + unpushed TransfersPanel event reload. TEST `vgfsbmmcsphmuweklvby`. Production / master / lock / Protection / домен **не трогались**. FINAL-07.6 **не начат**. **CLOSED PASS не объявлять.**

## Сводка

| Блок | Статус |
|---|---|
| B0 isolation | PASS |
| B1 catalog + tariffs | **PASS** (первичный FAIL сохранён). B1-09b/c после claim: **400 `Seller commission permission denied`** (роль, не session) |
| B2 SETUP + activate | **PASS**. Остатки **527**. Активация UI `active` `2026-11-30T10:41:25Z`. Повтор `already_active` |
| Cutover staff | **PASS** один раз: `set_accounting_cutover(p_cutover_at := 2026-11-30T00:00:00+05:00)` → 200. Сейчас `cutover_at=2026-11-29T19:00:00+00:00`, `operational_allowed=true`, `locked=true`, `can_edit=false`. Повтор → 400 `Accounting cutover is locked` (обход не делался) |
| B3 orders | Cash/Kaspi/долг/предзаказ/manager PASS. Admin cancel N000005 + reverse PASS |
| B4 AI | RU **PASS** N000009. KZ primary FAILs сохранены. Retest `b63a52f` **PASS** N000010 Tea×1 800 TEST Seller / T075-A |
| B5 transfers | T000001 receive PASS (история после reload). T000002 A→C Soap×2, recv 1 + shortage 1 **PASS**. UI history stale after mutate = **FAIL** (fix в дереве) |

## B1-09 первичный FAIL (сохранён)

2026-11-30 до GRANT: admin JWT `admin_seller_tariff_plan_upsert` → **403** `permission denied for function`. Планы `items=[]`.

## B1-09 retest после `GRANT_TARIFF_PLAN_UPSERT_DONE`

| ID | Ожидание | Факт | Статус |
|---|---|---|---|
| B1-09a | admin создаёт план A/B | upsert 200 `T075 Plan A/B`, list 2 плана | **PASS** |
| B1-09b | seller отказ | JWT 200 login; upsert **400** `Active session required` (обёртка сессии **до** admin-gate) | **PASS отказ, но не role-proof** (сохранено) |
| B1-09c | manager отказ | то же **400** `Active session required` | **PASS отказ, но не role-proof** (сохранено) |
| B1-09b2 | seller + claimed session | UI login TEST Seller; `claim_active_auth_session` 200 `allowed`; upsert **400** `Seller commission permission denied`; `__session_body` **403** | **PASS role-deny** |
| B1-09c2 | manager + claimed session | UI login TEST Manager; claim 200; upsert **400** `Seller commission permission denied`; `__session_body` **403** | **PASS role-deny** |
| B1-09d | anon нет EXECUTE | **401** `permission denied for function` | **PASS** |
| B1-09e | `__session_body` недоступен | **403** permission denied for function `…__session_body` | **PASS** |
| B1-10 | ставки 6 SKU × A/B | 12× rate_set 200; rates_list A=6 B=6 | **PASS** |
| B1-11 | assign 3 продавцам план A | все 200 | **PASS** |
| B1-12 | override Ginger=180 TEST Seller | 200 | **PASS** |

Сигнатура wrap: `admin_seller_tariff_plan_upsert(uuid, text, text, boolean)` SECURITY DEFINER + `assert_active_auth_session` + body `seller_commission_require_active_admin`.

Для deny-пробы вызывался `/api/admin/users/reset-password` для TEST Seller и TEST Manager. **Их прежние пароли больше не действуют.** Restore только через `/admin/users` (пароль вручную, не sessionStorage). Extra `T075-pw-*` в sessionStorage нет.

Пароли TEST Manager / TEST Seller восстановлены через `/admin/users` (ручной ввод, не sessionStorage; ключей `T075-pw-*` нет). Повтор B1-09b/c после claim: **PASS role-deny**.

Ставки A: Ginger 150, Honey 200, Tea 80, Oil 250, Soap 40, Herb 90. B: 120/160/60/200/30/70.

SQL hosted (от пользователя): `auth_exec_wrap=true`, anon/body/PUBLIC false, 38 internals защищены, `GRANT_CLOSE_SQL_VERIFY_PASS`.

## B1 каталог (якоря)

| Объект | ID / факт |
|---|---|
| T075-A | `1d8aad10-a67a-4078-a252-83bfb5c2b955` |
| T075-B | `f2aa6d76-b2c1-4e74-905a-69efd53b989b` |
| T075-C | `fd3d30c1-7fae-419a-abe1-37ecf1131a53` |
| Ginger | `3f5382bc-…` 1500/800 |
| Honey | `241755fb-…` 2500/1200 |
| Tea | `ec4294e5-…` 800/300 |
| Oil | `9a855b3a-…` 3200/1800 l |
| Soap | `9fcf6815-…` 450/150 |
| Herb | `40de46ab-…` 1100/400 kg |
| TEST Admin | `b2b6ba7b-…` |
| TEST Manager | `1005e3a4-70dd-4169-ba17-71dc75ec6bbb` city A |
| TEST Seller | `6a9c43dc-dfcd-46da-8faa-f9c097b97543` city A |
| T075-Seller-B | `bb78aaf0-…` city B |
| T075-Seller-C | `ee574f7a-…` city C |

## B2 SETUP

Режим при входе на `/admin/setup`: уже `setup` («Подготовка уже начата»), begin disabled. Продажи заблокированы до активации.

| ID | Ожидание | Факт | Статус |
|---|---|---|---|
| B2-01 | cutover UI | поле 2026-12-01T00:00; «Сохранить границу» | PASS (затем RPC `p_cutover_at`) |
| B2-02 | остатки 3 города × 6 SKU | UI «Сохранено строк: 6» A, затем B и C | PASS |
| B2-03 | долг UI | T075-Client-D1 15000/5000 remainder **10000**, Ginger×10 | PASS |
| B2-04 | черновик удалить | extra debt T075-Client-DRAFT + `admin_opening_draft_delete` 200 | PASS |
| B2-05 | баланс продавца | payable 2000 / owes 500 **net 1500** | PASS |
| B2-06 | предзаказ оплачен / нет | P1 Honey×2 paid 5000; P2 Tea×5 paid 0 | PASS |
| B2-07 | в пути A→B Ginger×10 already_off | 200 | PASS |
| B2-08 | мутации до activate | confirm_order 400 `Operational sales are blocked until setup is activated and cutover date is reached` | PASS |
| B2-09 | preview | physical_qty **527**, customer_debt **10000**, preorders 2, transfers 1, seller_payable 1500, can_activate true после cutover | PASS |
| B2-10 | activate UI | mode `active`, msg `active`, inventory 18 rows, `2026-11-30T10:41:25Z` | PASS |
| B2-11 | повтор activate | 200 `already_active`; begin 400 `Operations already activated` | PASS |

Независимый счёт остатков на activate: A **305** + B **143** + C **79** = **527**.

После activate (до staff-сдвига): `operations_mode=active`, `operational_allowed=false`, `cutover_at=2026-11-30T19:00:00+00:00` (= 2026-12-01 00:00 +05).

### Cutover staff (разрешённый TEST-only вызов)

`set_accounting_cutover({ p_cutover_at: "2026-11-30T00:00:00+05:00" })` **200**. Не SQL, не триггеры, не clock, SETUP не сбрасывался.

После: `cutover_at=2026-11-29T19:00:00+00:00`, `operational_allowed=true`, `locked=true`, `can_edit=false`.

Повтор того же RPC: **400** `Accounting cutover is locked` — дальнейшее изменение штатно запрещено.

## B3 (начало, admin)

| ID | Факт | Статус |
|---|---|---|
| B3-cash-1 | UI `/admin/new-order` TEST Seller · T075-A; Ginger ×1; нал; comment `T075-B3-cash-1` | **PASS** |
| | Заказ **N000004** id `48e094a5-b0a0-4a15-a343-6ae000af60b6`; 1500 ₸; 30.11.26 15:46; автор TEST Admin | PASS |
| | После продажи UI seller: Ginger **доступно 99** (было 100) | PASS якорь qty |
| B3-seller-cash-1 | `/seller/new-order` Ginger ×1 нал `T075-B3-seller-cash-1`; предупреждение похожего N000004; «Это другой заказ — продолжить» | **PASS** |
| | Заказ **N000005** id `9b6e0ec4-75c4-47b2-9a5a-47f12b127799`; 1500 ₸ cash | PASS |
| B3-kaspi-1 | Seller Honey ×1 Kaspi `T075-B3-seller-kaspi-1` | **PASS** |
| | **N000006** `0786b972-9c0f-490a-a085-f7468903c193` total 2500 kaspi confirmed; `order_payments` receipt 2500 kaspi; Honey A `qty_on_hand` **49** (было 50) | PASS DB |
| B3-debt | Opening N000001 remainder 10000 (prior_opening 5000). UI «Внести часть» 3000 cash → remainder **7000**. «Погасить остаток» 7000 cash | **PASS DB** |
| | Payments 5000+3000+7000=**15000**; `debt_status=paid` `debt_paid_at` set. UI карточка на миг оставила «Остаток 7000» при статусе «Погашен» — stale render, SQL верен | PASS с оговоркой UI |
| B3-preorder | Soap ×1 cash предзаказ **N000007** `95f4edaa-6e11-4d88-8fe9-ba45b55876d7` pending; soap on_hand **40** reserved **1**; Tea opening reserved **5** без изменений | PASS |
| | `fulfill_preorder` 204; soap **39 / reserved 0**; `preorder_status=fulfilled` | PASS |
| B3-bonus | `seller_my_balance` после cash×2 Ginger 180 + Honey 200 = accrued **560** + opening adj **1500** = balance **2060** (до soap fulfill) | PASS якорь |
| B3-mgr | Manager UI `/manager/new-order` TEST Seller · T075-A Herb ×1 cash **N000008** `ed6eb79b-34de-4958-b502-44318cad88d6` 1100; Herb on_hand **14** (было 15) | **PASS** |
| B3-cancel | Manager `admin_cancel_order` N000008 → 400 Only admin; `cancel_order` → Cancel permission denied; inner 403 | PASS deny |
| | Admin JWT inner dummy **403**. Preview N000005: return_stock true, refund 1500, bonus_reverse **180**. `admin_cancel_order` **204**. Status **canceled**. Ginger **98→99**. Payments receipt 1500 + refund 1500. `admin_seller_balance` accrued 690 reversed **-180** balance **2010** (=1500+690-180) | **PASS reverse** |

City A vs opening (305): Ginger net −1, Honey −1, Soap −1, Herb −1 → **301**. B **143**, C **79**. Σ on_hand **523** = opening **527** − 4. reserved **7** (Tea 5 + P1 Honey B 2). `admin_wac_system_status` earlier: preparing, WAC not active.

### Изоляция (seller JWT, непустая база)

TEST Seller: 6 своих orders. `orders?seller_id=eq.` T075-Seller-B → **200 `[]`** (у B есть opening P1 — чужие не видны). `inventory` city B → **[]**. Не `[]` из-за пустой базы.

Побочный эффект GRANT-probe: `open_empty_assistant_chat()` 200 создал пустой чат `0d33c8f1-4584-4abe-9093-ca0d5d065da2` на TEST. Не Production.

## cancel_order_report / admin_cancel_order_report

Точные сигнатуры (wrap + body):

- `public.cancel_order_report(uuid)` / `__session_body(uuid)` — user JWT, `assert_active_auth_session`, body `auth.uid`
- `public.admin_cancel_order_report(uuid, text)` / `__session_body(uuid, text)` — admin body `role = 'admin'`
- Inner `apply_order_cancel_report(uuid, text)` — foundation postgres-only

Live REST (admin JWT, dummy uuid):

| RPC | HTTP | Сообщение | Вывод |
|---|---|---|---|
| `cancel_order_report` | 400 | Order not found | EXECUTE **уже есть** |
| `admin_cancel_order_report` | **403** до GRANT; после GRANT admin dummy **400** Order not found | EXECUTE восстановлен | **PASS после GRANT_CANCEL_ORDER_REPORT_DONE** |
| `__session_body` обоих | 403 | permission denied | body закрыт — PASS |
| anon (ранее) | 401 | permission denied | PASS |
| `apply_order_cancel_report` | seller JWT до REVOKE: 400 Order not found; после `REVOKE_APPLY_ORDER_CANCEL_REPORT_DONE` — ждать 403 | inner postgres-only restore |

TEST-only patch **применён пользователем**: `GRANT_CANCEL_ORDER_REPORT_DONE` + `GRANT_CLOSE_SQL_VERIFY_PASS`. SQL: `run_final075_grant_cancel_order_report.sql` + verify. Confirm `GRANT-CANCEL-ORDER-REPORT-VGFSBMMCSPHMUWEKLVBY`. Только EXECUTE wrap, REVOKE body, нет GRANT ALL.

Post-GRANT роли:

| Роль | `admin_cancel_order_report` | `cancel_order_report` |
|---|---|---|
| admin JWT | 400 Order not found | 400 Order not found |
| manager JWT | 400 `Only admin can cancel orders` | 400 Order not found |
| seller JWT | 400 `Only admin can cancel orders` | 400 Order not found |
| anon | 401 permission denied | (ранее 401) |
| `__session_body` | 403 | 403 |

`scripts/check-final075-grant-allowlist.ts` **PASS**.

## Остальные RPC (admin JWT, до операционных seller-тестов)

Не выдавать GRANT без отдельного ОК. 404 при кривой сигнатуре ≠ отсутствие EXECUTE.

| Наблюдение | Факт |
|---|---|
| Явный пропуск EXECUTE | **`admin_cancel_order_report`** был 403; **закрыт** точечным TEST GRANT |
| Internals закрыты | `operations_allow_operational` 403; оба `__session_body` cancel-report 403 |
| Assistant service_role | `save_assistant_order_draft` / `claim_assistant_generation` / `finalize_assistant_order_draft` 404 (не в user schema) — ожидаемо |
| Уже исполняются (не 403) | `cancel_order`, `cancel_order_preview`, `admin_cancel_order`, `admin_complete_canceled_order_refund`, `mark_debt_paid`, `fulfill_preorder`, `confirm_historical_order` (400 date required), `admin_wac_cutover_preflight` 200, `order_payments_signed_sum` 200 dummy=0, `admin_wac_system_status` 200, `admin_product_costs` 200, `admin_wac_opening_preview` 200, `admin_seller_tariff_plans_list` 200, `get_accounting_cutover` 200, `seller_my_balance` 400 `Seller commission permission denied` (роль, не GRANT) |
| Historical import | `admin_import_historical_transfer` / `_expense` / `admin_historical_cost_preview` — 404 без параметров (сигнатура); в `names[]` есть import transfer/expense; **не** auto-grant |
| `order_cancel_receipt_remaining(p_order_id)` | 404 schema cache — проверить имя аргумента отдельно, не GRANT вслепую |

## GRANT allowlist (репозиторий)

В `names[]` (hosted GRANT_APP_TABLE_PATCH **не** перенакатывался целиком):

- `admin_seller_tariff_plan_upsert` — точечно применён
- `cancel_order_report`, `admin_cancel_order_report` — точечно применены (`GRANT_CANCEL_ORDER_REPORT_DONE`)
- `apply_order_cancel_report` — **убран** из `names[]`; TEST REVOKE применён

Не трогать без ОК: historical import аргументы, assistant save/claim (service_role).

Regression: `scripts/check-final075-grant-allowlist.ts` **PASS**.

## apply_order_cancel_report (внутренний)

| | |
|---|---|
| Сигнатура | `public.apply_order_cancel_report(p_order_id uuid, p_reason text DEFAULT NULL) RETURNS jsonb` |
| | SECURITY DEFINER, `search_path = public` |
| Сессия | **нет** `assert_active_auth_session` (только `auth.uid() IS NOT NULL`) |
| Роль | admin; manager при `can_cancel_orders`; seller только свой `seller_id` |
| Вызовы app | **нет**. UI: `cancel_order_preview` + `admin_cancel_order` / `cancel_order`. Inner зовут wrap `cancel_order_report` / `admin_cancel_order_report` |
| Foundation | `REVOKE ALL … PUBLIC, anon, authenticated, service_role`; `GRANT EXECUTE … TO postgres` |
| Утечка | `names[]` GRANT_APP_TABLE_PATCH + миграции final03/final071 `GRANT EXECUTE TO authenticated` |

TEST patch **применён**: `REVOKE_APPLY_ORDER_CANCEL_REPORT_DONE` + `GRANT_CLOSE_SQL_VERIFY_PASS`. Inner убран из `names[]`. Static allowlist **PASS**.

Post-REVOKE: manager inner **403**; admin inner **403**; wraps живы. Staff `admin_cancel_order` N000005 **204** после REVOKE — inner EXECUTE у JWT не нужен.

## AI Preview (не CLOSED)

| id | expected | actual | status |
| --- | --- | --- | --- |
| B4-ai-t075-primary | Sale draft Oil×1 cash seller TEST Seller city T075-A | Карточка **перемещения T000075** «не найдено» (C000001, дважды, в т.ч. после «Не перемещение») | **FAIL** (сохранён) |
| B4-ai-t075-root | `parseTransferNumberQuery` pads `T075`→`T000075`; `parseTransferManageIntent` ставит `lookup` на любой T-номер; `T075-Oil`/`T075-A` матчились как transfer; «Не перемещение» содержало `перемещен` | Confirmed in `lib/assistant/transferManageIntent.ts` | **FAIL evidence** |
| B4-ai-t075-fix | SKU/city `T075-*` не transfer; lookup только bare/status/verbs; `T000005`/`Прими T5`/`Прими T075`/`T000010-дан` живы; one-line `T075-Oil 1 шт` — line item | Regression: `check-assistant-transfer-manage`, `check-assistant-transfers`, `check-assistant-invoice-daily` **PASS** locally | **FIX** pending Preview retest |
| B4-ai-t075-retest | Тот же исходный текст на Preview → карточка продажи Oil×1 cash TEST Seller / T075-A / 3200 | **PASS** 16:26: черновик верный. Confirm → **N000009** 16:27. Склад Oil -1 (история 16:27:39). | **PASS** |
| B4-ai-t000001 | `Статус T000001` lookup после фикса | T000001 T075-A→T075-B, в пути Ginger×10 | **PASS** |
| B4-ai-kz-tea | KZ `Қолма-қол` + `T075-Tea 1 дана` → sale draft | 16:28 C000001: «Тауар T075-Tea не найден» | **FAIL** (сохранён) |
| B4-ai-kz-tea-retest | After `f2e08ba` looksLikeInvoice | C000002 16:33: черновик Tea×1 / 800 / Наличные, но продавец/город пустые | **FAIL** (сохранён). Confirm **не** жали |
| B4-ai-kz-tea-retest2 | After `b63a52f` same KZ text | C000003 16:38: TEST Seller / T075-A / нал / Tea×1 / 800. Confirm **N000010** 16:39 | **PASS** |
| B5-xfer-recv | UI receive T000001 Ginger×10 | Статус **Получено** 16:31:15. Сразу после mutate «Событий нет»; после reload: `16:31:15 · Получение · TEST Admin`. Opening `created` нет | **FAIL** stale history (сохранён) + receive **PASS** |
| B5-xfer-create | A→C Soap×2 comment T075-B5-xfer-ac | **T000002** 16:41:25 in_transit | **PASS** |
| B5-xfer-partial-shortage | recv 1 + shortage 1 reason T075-B5-shortage-test | Закрыто с недостачей: получено 1 / списано 1 / в пути 0. History after mutate still only Отправка | **PASS** mutate; **FAIL** history refresh |

Тестовые данные исходного RU invoice **не** менялись.

## Checkpoint возобновления

- Pushed: `b63a52f`. Next commit: TransfersPanel `loadEvents` after mutate + stale-response guard.
- N000009 Oil, N000010 Tea. T000001 received, T000002 closed with shortage (Soap 1 lost). Σ expected **520** (522 − Tea − shortage Soap).
- Далее: Preview event-reload; purchase lot + WAC; expenses; payouts; Excel; mobile; concurrency; ACL; TS/build.
- **Не** CLOSED PASS. **Не** 07.6. **Не** Production.

## Следующие шаги (07.5, не 07.6)

1. Push parser fix → Preview READY → повтор исходного AI текста → Confirm только если sale card верная.
2. WAC / закупки / тарифы / расходы / Excel / mobile / concurrency.
3. Не объявлять FINAL-07.5 CLOSED PASS до полного плана.

Production не трогать. FINAL-07.6 не начинать.
