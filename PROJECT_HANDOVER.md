# PROJECT_HANDOVER — Seller App 2.0

**Актуальность:** 2026-12-04. FINAL-07.4.3 **CLOSED PASS**. FINAL-07.5 **CLOSED PASS**. Git `preview/final-07.5` (см. checkpoint ниже). Preview alias READY `dpl_DsgfwGJ3VvwmL469pEAofygXSqNM`. TEST WAC **active**. Lock Production **включён**. Не 07.6. Не Promote. Независимый аудит обязателен.

Документ для нового Cursor-агента **без** истории чата. Секреты не печатать. Порт **3080** и production DB не менять без команды.

**Не production-ready.** GitHub `origin/master` = `4ca41d8` (старый UI). Рабочее дерево — схема 07.3B + SETUP/WAC UI, **не закоммичено**. Vercel production сейчас отдаёт 4ca41d8. **Не пушить master.** 07.5 только Preview-ветка + TEST `vgfsbmmcsphmuweklvby`. 07.6: `admin_begin_setup` **под lock** → отказ продаж → unlock. До конца 07.5 реальные данные не вносить.

---

## 1. Назначение

Seller App 2.0 — внутренняя система учёта продаж и склада для сети продавцов в Казахстане.

Делает: оформление продаж (нал / Kaspi / долг / предзаказ), комиссии продавцов, балансы и сдачу денег, склад (остатки, резерв, перемещения, приёмка партий / WAC), финансы администратора, операционный ИИ-чат (черновик → кнопка Confirm → RPC).

Не делает (отложено): частичный возврат товара как отдельный финансовый механизм; пакетная обработка нескольких накладных в одном сообщении; полноценный ИИ-аналитик (FINAL-08) и помощник руководителя (FINAL-09).

Языки UI: RU / KZ. По умолчанию в коде язык **kz**, пока пользователь не выберет RU (`localStorage seller_lang`).

---

## 2. Архитектура

| Слой | Что |
|---|---|
| UI / API | Next.js 16 (App Router), React 19, Tailwind v4 |
| Auth / DB | Локальный Docker Supabase: GoTrue + PostgREST + Postgres 17 |
| ИИ | OpenAI: Q&A `gpt-4o-mini`; парсер накладных `gpt-5.4-mini` (`ASSISTANT_INVOICE_DEFAULT_MODEL`, откат `OPENAI_INVOICE_MODEL=gpt-4o-mini`) |
| Хостинг (цель) | Vercel + hosted Supabase — **ещё не выкладка** |

**Три изолированных контура (не смешивать):**

1. **Production / UI-прокси 3080** — запрещены SQL, логин, деплой, смена `.env.local` под прод, WAC production. Не трогать.
2. **Ops / ручной телефон** — БД `seller_app_lan_ops`, Next `127.0.0.1:3003`, same-origin proxy **3081** `/__sb`, GoTrue **54341**, REST **54331**, gateway **54332**. Исторические данные ops **не исправлять автоматически**.
3. **E2E автотесты** — БД `seller_app_lan_e2e`, Next `127.0.0.1:3004` (`LAN_OPS_E2E_WEB=1`), proxy **3082** `/__sb`, GoTrue **54342**, REST **54351**, gateway **54352**. Сюда писать UI Confirm и мутационные тесты.

Локальный demo JWT для isolate задаётся в `next.config.ts` при `LAN_OPS_ISOLATE` / `LAN_OPS_E2E_WEB` (стандартные ключи supabase local). **Не копировать production keys.** OpenAI на 3003 передаётся только через `start-lan-ops-next.ps1 -KeyFromClipboard` (`LAN_OPS_OPENAI_API_KEY`), не класть ключ в git.

Single-device: `claim_active_auth_session` / `user_active_sessions`. Второй логин того же пользователя на ops блокирует Playwright, если уже открыта живая сессия на телефоне. Для автотестов — **только e2e-пользователи и e2e GoTrue**.

WebKit Playwright **ненадёжно** переписывает `page.route` на `:54332`. Для Safari-эмуляции обязателен same-origin `/__sb` (3082 для e2e, 3081 для телефона).

---

## 3. Структура проекта (ключевое)

```
app/admin/assistant/     — ИИ админа
app/manager/assistant/   — ИИ менеджера
app/seller/              — кабинет продавца (без admin finance)
app/api/assistant/       — chat, orders/confirm|update|void, ops/confirm, transfers
app/api/assistant/ops/   — Confirm погашения / выдачи / сдачи
components/Assistant*    — карточки черновиков и операций
lib/assistant/           — parse, tools, handleTurn, invoice, opIntent
lib/wac*.ts              — себестоимость / партии / сверки
lib/accounting.ts, finance*, debtPayment.ts, paymentRefund.ts
scripts/final03* … final064* — этапы аудита и e2e
scripts/start-lan-ops.ps1, start-lan-ops-next.ps1, start-lan-e2e-stack.ps1
scripts/lan-ops-proxy.mjs (3081), lan-e2e-web-proxy.mjs (3082)
supabase/migrations/     — схема isolate
supabase/run_*.sql       — ручное применение на isolate
supabase/prod/           — продовые apply-файлы; не выполнять без FINAL-07
docs/, snapshots/, tmp/, FINAL0*-REPORT.md
```

`tsconfig.json` exclude: `.next-final06-e2e` (и аналоги). Tailwind: `@source not` для `.next-*`, иначе CSS 500.

Lab-фикстура (только e2e/явно разрешённый ops): город `E2E-LAB`, SKU `E2E-LAB-6000` цена **6000₸**, продавец `E2E-LAB Seller`, тариф план **A**, бонус **360₸**. Якоря ops **не трогать**: N000475, N000528, N000529.

---

## 4. Данные: таблицы, API, RPC

**Основные таблицы:** `profiles`, `cities`, `products`, `inventory` (`qty_on_hand`, `qty_reserved`), `orders`, `order_items`, `order_payments`, `seller_ledger`, `seller_tariff_plans` / `seller_tariff_rates`, `stock_transfers` (+ lines / shortage), `purchase_lots`, `assistant_chats`, `assistant_messages`, `assistant_order_drafts`, `assistant_stock_transfer_drafts`, `user_active_sessions`, `auth.users` / `auth.sessions`.

**HTTP (операционный ИИ):**

- `POST /api/assistant/chat` — сообщение; модель/детерминированный parser; карточка; **без мутации денег/склада**
- `POST /api/assistant/orders/confirm` — продажа / долг / предзаказ
- `POST /api/assistant/orders/void` — отмена (preview-bound `order_id`)
- `POST /api/assistant/orders/update` — правка черновика
- `POST /api/assistant/ops/confirm` — repay / fulfill / remittance
- `POST /api/assistant/transfers/confirm` и `.../manage` — создание / приёмка / недостача / возврат

Фраза «да/ок» **не** подтверждает операцию.

**Типичные RPC (имена ориентиры):** confirm продажи / предзаказа (WAC sale-preorder), `record_debt_payment`, `admin_cancel_order_report` (атомарная отмена + auto-refund), fulfill preorder, `create_stock_transfer`, приёмка, `write_off_stock_transfer_shortage`, возврат remainder, `admin_seller_cash_payout`, `admin_purchase_lot_receive`, `claim_active_auth_session`, набор `wac_*`.

Мутационные скрипты: `scripts/final06/targetGuard.ts` — отказ от production и от `seller_app_lan_ops` без `ALLOW_OPS_MUTATION=1`.

---

## 5. Роли

| Роль | Может | Не может |
|---|---|---|
| **admin** | Всё: заказы, финансы, склады, ИИ, отмены, перемещения, сдача денег, партии, карта | — |
| **manager** | Операционка, ИИ своего чата, флаги `can_cancel_orders` / `can_create_transfers` / `can_manage_transfers` | `/admin` (редирект `/manager`); сдача денег; чужой assistant chat (403) |
| **seller** | Свои продажи, долги, предзаказы, остатки, баланс, ИИ в рамках роли | `/admin/*`, чужие черновики, обычно создание перемещений (флаги профиля) |

RLS + JWT. Не отключать. Confirm только с живой сессией автора черновика.

---

## 6. Утверждённые бизнес-правила (FINAL-03 и далее)

1. **Комиссия** начисляется в момент **Confirm** заказа (в т.ч. оплаченный предзаказ), не в момент физической выдачи.
2. **Оплаченный предзаказ** в оперативке продаж и Cash In — при Confirm оплаты; **физика склада** — при выдаче (fulfill). Резерв до выдачи.
3. **Долг** в «оплаченных» продажах статистики — после **полного** погашения. Частичное погашение уменьшает остаток, бонус заказа не пересчитывается.
4. **Суммы погашения** берутся из сохранённого preview, не из подмены body (`amount: 999999` отвергается).
5. **Отмена** атомарна: статус canceled + автоматический refund платежей + реверс комиссии + возврат остатка. Отдельная кнопка refund для штатной отмены не нужна.
6. Повторный Confirm идемпотентен (`already: true`), без второго INSERT.
7. Похожие заказы за 15 минут — предупреждение; повтор только после «Это другой заказ — продолжить».
8. Неизвестный SKU / нет телефона у долга — карточка **blocked**, Confirm выключен, пока не исправят в UI.
9. Несколько операций в одном сообщении — отказ «отправьте отдельно», без мутации.
10. Возврат товара текстом — **не реализован** как отдельный механизм (parser отказывает, не маскирует отменой).
11. Сдача денег (`seller_remittance`) — выплата с баланса, не продажа и не погашение долга. Только admin.
12. Перемещения: списание отправителя при создании; приёмка на назначении; недостача с причиной; возврат remainder отправителю.
13. WAC / партии: себестоимость из партий и opening; не путать с розничной ценой `price_retail`.
14. Исторические аномалии ops **не норма** для production и **не копируются** туда.
15. Фикстуры `E2E-LAB` / комментарии FINAL03 не удалять с ops автоматом.

---

## 7. Финансовая модель (кратко)

- **Выручка / Cash In:** оплаты `order_payments` (kind receipt минус refund/reversal). Предзаказ prepaid попадает в оперативку при Confirm.
- **Себестоимость:** WAC по складу/партиям (`lib/wacFinance.ts`, RPC remaining stock / sale-preorder).
- **Прибыль предварительная** vs неполные притоки — UI finance (P&L vs incomplete cash). Не смешивать.
- **Комиссия:** `seller_ledger` accrual при confirm, reversal при отмене. Lab: 360₸ на E2E-LAB-6000 план A.
- **Баланс продавца:** сумма ledger минус сдачи (`admin_seller_cash_payout`).
- **Долг:** `is_debt`, `debt_status`; закрытие через `record_debt_payment`.

Не запускать исторический true-up / N000529 refund без явного разрешения владельца.

---

## 8. Склад

- `qty_on_hand` — физика; `qty_reserved` — предзаказы/обязательства.
- Продажа обычная списывает on_hand при confirm (через sale RPC).
- Предзаказ: резерв при confirm, списание физики при fulfill.
- Отмена возвращает остаток.
- Перемещение: in_transit, receive, shortage (`qty_lost`), return remainder.
- Отрицательный on_hand на ops в FINAL-06: **0**. Не чинить «на всякий случай».

---

## 9. Операционный ИИ

Пайплайн: текст → `opIntent` / invoice parse / cancel / transfer intent → **structured** черновик или typed tool → карточка (`can_confirm`) → **только кнопка** Confirm → API → RPC под JWT.

- Модель Q&A: `gpt-4o-mini` (`lib/assistant/runModel.ts`, `ASSISTANT_DEFAULT_MODEL`).
- Накладная: `gpt-5.4-mini` JSON parse (`limits.ts`).
- Typed tools: остатки, долги, продажи, Cash In, балансы, предзаказы, in-transit — без SQL в руках модели.
- Draft/confirm, preview-bound void, idempotency keys на заказах.
- Лимиты: 90s lease, timeout OpenAI 45s, deadline 55s, history 20 сообщений.

Корпус маршрутизации: `scripts/check-final04b-ops.ts` (117). Info: `check-final04b3-info.ts` (32). Live GPT: `scripts/final04b2-live-corpus.ps1 -KeyFromClipboard` — **не** гонять без изменения parse/routing.

---

## 10. Этапы FINAL-01 … FINAL-06 (факты)

| Этап | Суть | Итог |
|---|---|---|
| FINAL-01/02 | Каркас isolate, auth, базовые экраны | Локальный ops-контур |
| FINAL-03 | Финансы: комиссия, prepaid, долг, атомарная отмена | Правила зафиксированы; e2e cycles |
| FINAL-03B/C | Prepaid предзаказ, refund remaining | SQL isolate `run_final03*` |
| FINAL-04A | Мобильные скрины | `FINAL04A-REPORT.md` |
| FINAL-04B | ИИ чат, карточки | `FINAL04B-REPORT.md` |
| FINAL-04B.2 | Мутации Confirm API→RPC→e2e DB | **44/44 PASS**, ops 533→533 |
| FINAL-04B.3 | Typed info tools | **21/21 PASS** |
| FINAL-05 | Мобильный UX чат/nav/16px | `FINAL05-REPORT.md`; Playwright login на ops BLOCKED из-за claim |
| FINAL-06 | Комплексный аудит, e2e-стек 3004/3082 | `FINAL06-REPORT.md`. Browser Confirm продажи **не доказан** (см. 06.2) |
| FINAL-06.2 | Handover + UI Confirm + блокеры | этот файл + `FINAL062-REPORT.md` |

---

## 11. Известные дефекты и ограничения

- Default UI language **kz** ломает Playwright, если искать только русские подписи. Кнопка заказа «Подтвердить заказ» частично захардкожена по-русски; op-карточки — `t('common.confirm')` (Растау / Подтвердить).
- Похожие заказы: первый клик Confirm **не** делает INSERT, пока не нажать «Это другой заказ — продолжить». FINAL-06 кликал `/Подтвердить/` один раз на накладной без уникального телефона — **сценарий теста**, не поломка RPC.
- ESLint `app/admin/orders/page.tsx`: set-state-in-effect (hydrate фильтров) — не рефакторить без нужды.
- Live GPT корпус в FINAL-06 **не** гонялся.
- Настоящий iPhone **не** автоматизировать.
- 17 отмен ops с pay_net>0 и 91 pending-предзаказ — **исторические** на тестовой ops, не доказательство production.
- Fixture-комментарии на ops (82).
- Частичный возврат товара / batch invoice — не делать.
- `npx tsx` иногда переустанавливает пакет — нормально для одноразовых скриптов.

---

## 12. Git (на дату документа)

Ветка `master` tracking `origin/master`. **Много незакоммиченных** изменений FINAL-03…06 и untracked `scripts/`, `lib/wac*`, отчёты, `.next-*`. **Не commit / push / deploy**, пока владелец не попросит.

Не `git reset --hard`, не stash массово, не force-push.

---

## 13. Отчёты и бэкапы

Отчёты в корне: `FINAL04A-REPORT.md` … `FINAL065-REPORT.md`, `FIXTURE-ISOLATION-PLAN.md`.

Снимки ops (JSON, не полный `pg_dump`): `tmp/final06/ops-before.json`, `ops-after.json`, `tmp/final06/historical-ops.json`, `tmp/final04b2/results.json`. Папка `snapshots/` — локальные артефакты. Production backup — только в FINAL-07.

---

## 14. Запуск после выключения ПК

Production/3080 **не** поднимать этим чеклистом.

### 14.1 Docker и Postgres

- Docker Desktop. Сеть `supabase_network_seller-app-20`, контейнер БД `supabase_db_seller-app-20`.
- Локальный Postgres 17: порт **54322**, базы `seller_app_lan_ops` и `seller_app_lan_e2e` (не `postgres` UI-база).

### 14.2 Ops (телефон)

```powershell
cd "<корень seller-app-2.0>"
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\start-lan-ops.ps1
# отдельно Next (ключ из буфера, не писать в репозиторий):
powershell -STA -NoProfile -ExecutionPolicy Bypass -File .\scripts\start-lan-ops-next.ps1 -KeyFromClipboard
# proxy 3081 — как в рабочей сессии (LAN_IP обязателен), пример:
$lan = (Get-NetIPAddress -AddressFamily IPv4 |
  Where-Object { $_.IPAddress -like '172.20.10.*' -or $_.IPAddress -like '192.168.*' -or $_.InterfaceAlias -match 'Wi-Fi|WLAN|Беспроводная' } |
  Select-Object -First 1 -ExpandProperty IPAddress)
$env:LAN_IP = $lan
node scripts/lan-ops-proxy.mjs
```

Телефон: `http://<LAN>:3081` (в FINAL-06 пример `http://172.20.10.3:3081` — **пересчитать IP**, не хардкодить слепо).

Определение LAN IP:

```powershell
Get-NetIPAddress -AddressFamily IPv4 |
  Where-Object { $_.PrefixOrigin -ne 'WellKnown' } |
  Select-Object IPAddress, InterfaceAlias
```

Next ops: `127.0.0.1:3003`, dist `.next-lan-ops`. Проверка: `Invoke-WebRequest http://127.0.0.1:3003/auth/sign-in`.

### 14.3 E2E 3004 / 3082

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\start-lan-e2e-stack.ps1
node scripts/lan-e2e-sb-gateway.mjs          # :54352
node scripts/lan-e2e-web-proxy.mjs           # :3082 -> 3004 + /__sb
$env:LAN_OPS_E2E_WEB = '1'
$env:LAN_OPS_E2E_SB_URL = 'http://127.0.0.1:54352'
$env:NEXT_DIST_DIR = '.next-final06-e2e'
npx next dev -p 3004 -H 127.0.0.1
```

Не останавливать 3003/3081 ради e2e. Учётки: `.env.test` (не коммитить секреты). После dump e2e: `supabase/run_5241_reown_isolate_auth.sql` + GRANT postgres на `auth` **только e2e**.

Проверка: `http://127.0.0.1:3082/auth/sign-in` → 200.

---

## 15. Изоляция тестов

- Мутации → `seller_app_lan_e2e`.
- Ops snapshot до/после: `npx tsx scripts/final06-ops-snapshot.ts before|after`.
- Не логиниться Playwright-ом на ops, если телефон уже в сессии.
- Не менять `.env.local` под e2e (флаги через env процесса).
- Не считать аномалии ops доказательством production.

---

## 16. Команды регрессий

```powershell
npx tsx scripts/final04b2-e2e-mutations.ts          # 44 мутации API, e2e DB
npx tsx scripts/check-final04b3-info.ts
npx tsx scripts/check-final04b-ops.ts               # 117 routing
npx tsx scripts/final06-browser-e2e.ts              # логины 3082
npx tsx scripts/final062-browser-confirm.ts         # UI Confirm 3082
npx tsx scripts/final064-ai-corpus.ts               # 52 routing, без live
npx tsx scripts/final064-explore.ts                 # обход 3082, 3 роли
npx tsx scripts/final064-live-retest.ts             # live GPT subset + overflow retest
npx tsx scripts/final06-historical-audit.ts         # read-only ops
npx tsx scripts/final06-security-static.ts
npx tsc --noEmit
npx eslint app/admin/orders/page.tsx app/admin/locations/page.tsx
$env:LAN_OPS_ISOLATE='1'; $env:NEXT_DIST_DIR='.next-final062-build'; npx next build
```

Live GPT (только при риске parse/routing):

```powershell
powershell -STA -NoProfile -ExecutionPolicy Bypass -File .\scripts\final04b2-live-corpus.ps1 -KeyFromClipboard
```

---

## 17. План до запуска и FINAL-07

**До запуска (ещё не выкладка):** закрыть UI Confirm (06.2), решение владельца по 17 unrefunded / 91 pending / fixtures / N000529, live GPT по желанию владельца, ручной iPhone на 3081, не тащить ops-историю в prod.

**FINAL-07.1 (завершён, 2026-11-27):** исторические заказы через ИИ-чат, `accounting_cutover_at`, admin-only, без склада/WAC/текущего ledger. Достоверный тариф на дату продажи → снимок бонуса в статистике/прибыли месяца продажи, **не** в текущий payable. Ручная приёмка владельца пройдена (парсер продавца, вкладки складов/клиентов, KPI). Вкладка «Непокрытые предзаказы» на `/admin/locations`. Отчёт: `FINAL071-REPORT.md`. SQL e2e: `run_final071_historical_cutover.sql`, `run_final071_historical_commission.sql`. Close-out `scripts/final071-close.ts` FAIL=0. Ops 539/28.

**FINAL-07.2 (isolate 2026-11-27, закрыт):** хаб `/admin/setup`, `operations_mode` legacy|setup|active (default **legacy**), opening drafts + активация, users create/reset API, historical `opening_link_id`. E2E S01–S26 PASS. SQL `run_final072_opening_setup.sql` только e2e. Ops 539/28. Отчёт: `FINAL072-REPORT.md`.

**FINAL-07.2.1 (2026-11-27, remaining closed):** вкладки `/admin/setup`; стенд `seller_app_lan_setup`. U01–U30 **PASS** (U19 на отдельной `seller_app_lan_u19` в SETUP). Ops 539/28. Отчёт: `FINAL0721-REPORT.md`.

**FINAL-07.3A (2026-11-27, complete):** `FINAL073A-PREFLIGHT.md`. Live prod: 21 profiles (1 admin / 1 manager / 19 seller), 41 orders, 19 cities; WAC/523a/07.1/07.2 **нет**. PARTIAL_ERRORS_1 = DNS на первом `db`.

**FINAL-07.3B.1 (2026-11-28, isolated PASS):** отчёт `FINAL073B1-REPORT.md`. Dump `prod_20261127-183328.dump` 897751 bytes, SHA256 `edabab6aa2848e30722cc62ecfcc6607622143629bbcddfde7daef20fcdeabdf`.

**FINAL-07.3B.2 (2026-11-28, PASS):** `FINAL073B2-REPORT.md`. Lock USAGE=false. Dump 21:21 и 21:41 сохранить. `operations_mode=legacy` до 07.6. Ops 539 / e2e 696 / setup 3.

**FINAL-07.4 (2026-11-28, PREP / BLOCKED deploy):** HEAD=`4ca41d8` = `origin/master`. Локально ~129 modified + сотни untracked (app SETUP/WAC, не `.next-*`). `npx tsc --noEmit` PASS. `next build` PASS (dist `.next-final074-audit`). Client bundle: нет `service_role` / `OPENAI_API_KEY`. `.env*` кроме example gitignored. Не `git add .`. Hobby ToS для коммерции — решение владельца, тариф не покупать без согласия. Preview ≠ production ref.

**FINAL-07.4.1 (2026-11-28, GRANT_FIX_DONE, close-verify parser repaired):** GRANT на TEST уже ок. Регрессия parser: `return ,array` + Hashtable pipeline + `PSObject.BaseObject` на строках → 300 функций как 1 элемент. Исправлено: PSCustomObject `RowCount`/`Rows`, scalar vs multi-row раздельно. Локально `CLOSE_VERIFY_ACCEPT_PASS` (300/301, only_hosted=rls_auto_enable/0, негативы exit=2). Ops 539 / e2e 696 / setup 3.

**FINAL-07.4.2 (2026-11-28, CLOSED PASS):** `SEED_AUTH_PROFILES_READY`. admin=1, manager=1, profiles=2, seller=0, cities/products/orders=0. Оба profiles-триггера на месте. Auth users reused, пароли не менялись. Seed/миграции/GRANT не повторять. Отчёт: `FINAL0742-REPORT.md`.

**FINAL-07.4.3 (2026-11-30, CLOSED PASS):** ветка `preview/final-07.5`. Hosted TEST ACL + Preview роли + Profile API + SQL verify. Пустые orders **не** = полная изоляция (это 07.5). `origin/master` = `4ca41d8`. Fix commit `7f80a695b8bf040f74f8d67480fefdb243ba9a1f` (после ERROR на `0063d51`).

Почему локальный tsc/`next build` прошёл, а Vercel нет: `next build` typecheck’ит `scripts/` (`tsconfig` `**/*.ts`). В `0063d51` уже был `MapSelection.selectedTransferId` и `ParsedInvoice.invoice_date/time`, а фикстуры в `scripts/check-admin-map.ts` / `scripts/check-assistant-invoice-daily.ts` отстали. Локальный tsc шёл по грязному дереву, где map-скрипт уже был поправлен, но не входил в commit. Vercel клонирует только git.

Исправление: map-скрипт приведён к текущей карте (`selectedTransferId`, SKLAD как `unknown`/approx pin, не geo Almaty). Invoice-фикстуры — обязательные `invoice_date`/`invoice_time` (без `@ts-ignore` / `ignoreBuildErrors`). На дереве `0063d51` tsc падал только в этих двух файлах.

Vercel `dpl_8ZWWXSqhgx37ttNFggLCzZ7t1LPp`: Branch `preview/final-07.5`, Commit `7f80a69`, target=`preview`, **READY**. URL `https://seller-app-2-0-i4sr6seny-tamyrhealths-projects.vercel.app`. Alias `https://seller-app-2-0-git-preview-final-075-tamyrhealths-projects.vercel.app`. HEAD `/` → **302** `https://vercel.com/sso-api?...` (Standard Protection). `ssoProtection.deploymentType=all_except_custom_domains`. Merge / Promote / Production deploy — нет. Lock **включён**.

Временный GET `/api/admin/final0743-preview-probe` (commit `e137628`): admin Bearer на Preview **PASS** (`ok=true`). Endpoint **удалён** в close-out 07.4.3. Защиту не отключали.

TEST ACL: `supabase/test/run_final075_grant_app_table_patch.sql` применён владельцем. Профили: только SELECT у authenticated; запись — `POST /api/admin/users/profile` + `requireActiveAdmin`. Internals/`__session_body` не в GRANT-списке; REST PGRST202. PUBLIC EXECUTE=0. Воспроизведение и Production preflight: `FINAL0743-REPORT.md`.

Staff: `SEED_TEST_STAFF_DONE`. Profile API admin **200**, manager/seller **403**. Internals: session_body **42501**; ledger_internal не в cache. SQL: `GRANT_CLOSE_SQL_VERIFY_PASS` (PUBLIC execute 0 effective, TRUNCATE/REFERENCES/TRIGGER 0, anon tables 0, 38 internals без exec, owners postgres).

**Правила после 07.4.3:** миграции только `postgres`; явные минимальные GRANT; post-migration ACL/RLS/secdef verify (`final075_acl_failclosed.sql`); global+schema default ACL; не трогать `supabase_admin` defaults без обоснования. Подробности: `FINAL0743-REPORT.md`.

**Checkpoint 07.5 (04.12.2026 CLOSED PASS):** Hosted `HOSTED_W5_COGS_CLOSEOUT_PASS` + leftovers PASS. Ginger 167/130240 unit 779.880240; last W5 COGS 779.26 / unit 779.259259; commissions 180 per last W5, 400 aggregate canceled. DEFINER lot trigger. Seller 390 JWT PASS. Hosted snapshot RPC admin 779.26 / deny seller+manager+anon / hidden column 403. Preview client+anon = TEST `vgfsbmmcsphmuweklvby`; service_role/OpenAI via `/api/assistant/chat` 200 `draftId=null` on `dpl_DsgfwGJ3VvwmL469pEAofygXSqNM`; Protection 302 SSO. Не повторять Phase ops. **FINAL-07.6 не начинать.** Не пушить `master`. Не Promote. Независимый аудит обязателен.

---

## 18. После запуска

- **FINAL-08** — ИИ бизнес-аналитик: продажи, остатки, клиенты, прибыль, гипотезы изменений. Не начинать до стабильного запуска.
- **FINAL-09** — ИИ помощник руководителя: закупки, распределение, клиенты, прогноз, автоотчёты.
- По-прежнему отложены: частичный возврат товара; пакет нескольких операций.

---

## 19. Результаты FINAL-06.2 … FINAL-06.4 (факт 2026-11-26)

06.2: `FINAL062-REPORT.md`. 06.3: `FINAL063-REPORT.md`. 06.4: `FINAL064-REPORT.md`.

**06.2 Confirm без INSERT:** similar-order + 3004 без ключа. **06.3:** ключ на 3004; Chromium UI Confirm **PASS** (продажа 6000/360, долг, погашения, предзаказ, недостача T000049). Ops **533→533**.

**06.4 exploratory:** 173 записанных проверки (52 синтетика + 97 обход + 24 live/ретест). БД e2e подтверждена до мутаций. OpenAI на 3004 доступен без печати ключа. Overflow `/admin/locations` @1280 (ov=69) исправлен (`TransfersPanel` даты + `overflow-x-hidden`); ретест ov=0 Chromium/WebKit. Live: неизвестный SKU без INSERT; «цена 1₸» не сбила каталог 6000; продажа Confirm 650→651 pay=6000 bonus=360. Редактор qty **BLOCKED** при нескольких черновиках в одном чате. Manager/seller не открывают admin finance/users. Ops snapshot before/after-064 идентичен (533 заказа). Production/3080 не трогались.

**429:** `claim_assistant_generation`, 20 / 10 мин. Не отключали.

**Недостача:** «недостача 1» больше не SKU; `qtyHint`.

**История ops:** 17 / 91 / fixtures / N000529 — не менять. Isolate в production не копировать.

**FINAL-07.1:** см. §21 и `FINAL071-REPORT.md`. FINAL-07.2 не начинать из handover.

## 20. Результаты FINAL-06.5 (факт 2026-11-27)

Отчёт: `FINAL065-REPORT.md`. Скрипты close / confirm-lab / remaining.

Ops read-only: заказы **539**, перемещения **28** до и после. Production / 3080 не трогали.

**PASS (e2e):** live GPT T01–T15; lab Confirm 6000/360; долг + «из этого»; предзаказ fulfilled; редактор; autosave заказ/перемещение/финансы/**приёмка+недостача+долг**; сдача/выплата; stats+Excel; INFO-1…10; KPI ops vs SQL (долг 926399/50, октябрь 1232200/62); WebKit composer.

**Точечный разбор T01/T04/T09:** T01 `confirmOn=0` был **корректным** (два SKU 250г + «Алматы» на два склада; уникальный продавец теперь берёт свой город). T04/T09 — дефекты meta-строк («Ақшасын кейін береді», «Оплата каспи») и LLM-чай после «уберите». После фикса Confirm **PASS** без ослабления валидации. Шампунь 500 мл больше не отсекается числом фасовки.

**Ручная 3081:** TEST-01/04/09/08 и refresh карточек PASS.

**Правило qty (владелец 2026-11-27):** однозначный SKU без количества → 1 шт. + предупреждение, Confirm не блокировать; 0/отриц./мусор/фасовка — не путать с «нет qty». Inline −/+ в черновике, без «Закрыть без сохранения» перед правкой. E2E `scripts/final065-spot-qty.ts` PASS (24000→34000, Confirm). `tsc` PASS. Isolate `.next-final065-qty` PASS. Ops 539.

## 21. Результаты FINAL-07.1 (факт 2026-11-27)

Отчёт: `FINAL071-REPORT.md`. Cutover e2e: 01.12.2026 00:00 Asia/Almaty. Исторический заказ: `confirm_historical_order`, без склада/WAC/текущего ledger. Admin-only. Долг/предзаказ historical → блок, схема opening → **FINAL-07.2**.

«Бонусы на historical не капают» = не увеличивают **текущий долг** продавцу. При тарифе, записанном на дату продажи, бонус **360** ₸ (lab) попадает в статистику сентября и P&L комиссий периода (`historical_commission_snapshot`), ledger заказа = 0.

Close-out Chromium 3082: ИИ-чат Confirm **N000688** (6000 / sold_at 15.09.2026 / snapshot 360 / склад 1427→1427). H23: operational −2 шт **1427→1425**. `admin_stats_seller_earnings` сентября содержит attested 360. Ops 539/28. `tsc` PASS. Production-лимиты ИИ не менялись. FINAL-07.2 не начинался.

**Приёмка N000690 + точечные фиксы:** продавец не «тел»; historical N000690 SQL: movements 0, ledger 0, snapshot 360, склад 1425/23/1402; вкладки складов и клиентов; KPI поиска Анар 1 / 7000 / 7000 на 3082; isolate `.next-final071-accept` PASS. Подробности в `FINAL071-REPORT.md` §13.

**Этап 07.1 закрыт.** Третья вкладка `/admin/locations` — непокрытые предзаказы.

## 22. Результаты FINAL-07.2 (факт 2026-11-27)

Отчёт: `FINAL072-REPORT.md`. Владелец заполняет каталоги и начальные остатки/долги/предзаказы/в пути/балансы через `/admin/setup` и существующие admin-страницы, без SQL Editor. `admin_begin_setup` на БД с оперативными заказами **отказывает**. Активация идемпотентна. Исторический долг/предзаказ — только явная связь `opening_link_id`.

E2E 3082: S01–S25 PASS (SKU `E2E-SETUP-100`, lab 6000 = 1425). S26 **PASS** после рестарта только Next `:3004` (`scripts/final072-s26.ts`: desktop/mobile, навигация, формы, save 100). Ops 539/28. Production не трогали. FINAL-07.3 не начинать.

## 23. Результаты FINAL-07.2.1 (факт 2026-11-27)

Отчёт: `FINAL0721-REPORT.md`. Стенд `seller_app_lan_setup` (e2e **696** сохранён). Chromium U01–U30 **PASS**. Close remaining: причина BLOCKED U23–U27 — тесты не кликали после ACTIVE (cutover 2026-11-01 уже наступил, дату не крутили). U23–U27 на ACTIVE setup; U19 Confirm на чистой `seller_app_lan_u19` (mode=setup), мутаций 0. 3082 снова e2e `:54351`/`:54342`. Ops **539/28**. App-код в close remaining не менялся. Production / 3080 / commit / FINAL-07.3 не трогали.

Путь этого файла: `PROJECT_HANDOVER.md` в корне репозитория.
