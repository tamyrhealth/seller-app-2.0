# FINAL-07.4.3 — GitHub + Vercel Preview prep (FINAL-07.5)

Дата: 2026-11-30. **Не commit / не push / не deploy** в этом шаге. Hosted TEST и production SQL не менялись. Lock production **оставить включённым**.

## Точка остановки (2026-11-30)

| Этап | Статус |
|---|---|
| FINAL-07.4.2 hosted TEST seed | **CLOSED PASS** |
| Vercel 2FA | **снят** (поддержка + новый TOTP, вход проверен) |
| Preview vs Production env | **разделены вручную** (по 4 переменные; Preview = TEST + Test OpenAI) |
| `OPENAI_MODEL` / `OPENAI_INVOICE_MODEL` | **не обязательны**; defaults в коде |
| Redeploy | **не выполнялся** |
| Commit / push `preview/final-07.5` / Preview Deploy | **BLOCKED** до проверки Vercel env JWT `ref` (CLI недоступен) |
| GitHub | доступ есть; `master` = `4ca41d8` |
| Production lock | **включён** |

Продолжение: проверка JWT `ref` Preview → Deployment Protection → curated commit → push только `preview/final-07.5` → Preview deploy → FINAL-07.5. Не seed, не миграции, не GRANT, не unlock, не push `master`.

Hosted TEST seed: **CLOSED PASS** (`FINAL0742-REPORT.md`). TEST `vgfsbmmcsphmuweklvby`. PROD `vkdoosnksmezigdrqsxx`. GitHub `origin/master` = `4ca41d8`. Рабочее дерево: ~129 modified + ~403 untracked.

## 1. Стратегия ветки (production не обновлять)

Vercel Production сейчас отдаёт **master `4ca41d8`**. Любой push в `master` обновит production UI на уже wipe/смигрированную PROD БД — **запрещено** до FINAL-07.6.

1. Не пушить `master` / `main`.
2. Не `git add .`.
3. Отдельная ветка, например `preview/final-07.5` (создать только по «да» на commit).
4. В Vercel: Production Branch = `master`. Preview — только эта ветка (или all non-production branches).
5. Не включать Promote Preview → Production.
6. Не Inherit Preview env from Production.
7. Опционально: Ignored Build Step / отключить auto-deploy **Production**, пока не закончен 07.5.
8. Production maintenance lock на PROD БД **не снимать**. TEST lock нет (иначе RPC SETUP не вызовутся).

`config.toml` `site_url=http://127.0.0.1:3002` — только локальный CLI, на hosted TEST не применяется.

## 2. Allowlist будущего коммита

Секреты в предполагаемом app-коммите **не найдены** (скан `app/`, `components/`, `lib/`). JWT в `next.config.ts` — публичные **local demo** ключи Supabase, активны только при `LAN_OPS_ISOLATE` / `LAN_OPS_E2E_WEB` (на Vercel эти флаги **не** ставить).

### A. Нужно для Preview build (pathspec, не `git add .`)

```
app
components
lib
public
package.json
package-lock.json
next.config.ts
tsconfig.json
postcss.config.mjs
eslint.config.mjs
.gitignore
README.md
.env.example
.env.test.example
.env.staging.example
```

Ориентир: `app`+`components`+`lib` ≈ 222 файла.

### B. Репозиторий (не нужно Vercel, но логично в той же ветке)

```
supabase/migrations
supabase/config.toml
supabase/.gitignore
supabase/test/*.sql
supabase/test/*.ps1   ; нет — скрипты в scripts/
scripts/final075-*.ps1
PROJECT_HANDOVER.md
FINAL07*.md
FINAL0743-PREVIEW.md
FINAL075-TEST-PLAN.md
docs
```

`supabase/migrations` ≈ 87 файлов. Hosted TEST уже из dump, повторно миграции на TEST **не** накатывать.

### C. Никогда не коммитить

| Класс | Примеры |
|---|---|
| Env с секретами | `.env`, `.env.local`, `.env.test` (gitignore `.env*`) |
| Дампы / бэкапы | `*.dump`, `/snapshots/`, `/supabase/**/_generated/` |
| Сборки | `.next/`, `.next-*/`, `out/`, `node_modules/` |
| PII / ops снимки | `snapshots/**` (xlsx, png, recon.json, lan_ops dumps) |
| Опасный prod SQL | `supabase/prod/run_final073b2_wipe*.sql`, `*_maintenance_unlock.sql` — не в первый Preview commit |
| Временное | `/tmp/`, `tsconfig*.bak*` |

`.gitignore` дополнен: `/snapshots/`, `*.dump`.

## 3. Переменные Vercel (значения не печатать)

На Vercel **не** ставить `LAN_OPS_ISOLATE`, `LAN_OPS_E2E_WEB`, `LAN_OPS_OPENAI_API_KEY` — иначе URL станет `127.0.0.1`.

Проверка JWT: декодировать payload локально; `ref` и `role`; ключ не вставлять в чат.

| Имя | Preview | Production | Проверка |
|---|---|---|---|
| `NEXT_PUBLIC_SUPABASE_URL` | `https://vgfsbmmcsphmuweklvby.supabase.co` | `https://vkdoosnksmezigdrqsxx.supabase.co` | Preview **содержит** TEST ref, **не** PROD |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | TEST `anon` | PROD `anon` | JWT `ref` = тот же проект; `role=anon` |
| `SUPABASE_SERVICE_ROLE_KEY` | TEST `service_role` | PROD `service_role` | JWT `ref` тот же; `role=service_role`; **не** `NEXT_PUBLIC_*` |
| `OPENAI_API_KEY` | Test OpenAI (уже задан) | Production OpenAI | server-only |
| `OPENAI_MODEL` | **не обязателен** | не обязателен | default `gpt-4o-mini` (`lib/assistant/limits.ts`) |
| `OPENAI_INVOICE_MODEL` | **не обязателен**; если Test key без `gpt-5.4-mini` — поставить `gpt-4o-mini` | не обязателен | default `gpt-5.4-mini` |

Не нужны на Vercel: `PGPASSWORD`, `PROD_DB_URI`, `DATABASE_URL`, `LAN_*`, `STAGING_*`, пароли test-аккаунтов.

Соответствие Preview: URL host, anon `ref`, service_role `ref` — все `vgfsbmmcsphmuweklvby`. Один mismatch → не деплоить.

Production env **не** переписывать под TEST. Preview **не** наследовать Production.

## 4. Auth, cookies, API, совместимость TEST

| Тема | Факт | Действие владельца |
|---|---|---|
| Логин | `signInWithPassword` + `profiles.role` → `/admin` `/manager` `/seller` | email+пароль TEST staff |
| Redirect OAuth | приложение **не** использует magic-link/OAuth | всё же в TEST Auth: Site URL = `https://<preview>.vercel.app`; Additional Redirect URLs = тот же URL + `http://localhost:3000` при необходимости |
| Cookies | `createClient` + `persistSession`, `storageKey=tamyr-seller-auth` (localStorage, не httpOnly cookie) | нужен HTTPS Preview; third-party cookies не нужны |
| Single-device | `claim_active_auth_session` | на TEST без prod-lock работает |
| API | `/api/admin/users/*`, `/api/assistant/*` — `nodejs`; chat/confirm `maxDuration=60` | нужен `SUPABASE_SERVICE_ROLE_KEY` + `OPENAI_API_KEY` на Preview |
| RLS/триггеры | seed подтвердил оба profiles-триггера | не отключать |
| Данные | 2 staff, 0 sellers, пустой каталог, `operations_mode=legacy`, WAC `preparing` | совпадает со стартом 07.5; sellers через UI |
| Isolate override | `next.config.ts` переписывает URL только при LAN flags | на Vercel флаги не ставить |

Локальный `supabase/config.toml` Auth URL на hosted не влияет. Redirects задаются в **Dashboard TEST** после известного Preview hostname.

## 5. Smoke после Preview deploy

Полный план: `FINAL075-TEST-PLAN.md`. Сразу после URL:

| ID | Действие | Ожидание |
|---|---|---|
| P0 | View source / Network: URL API = TEST host | нет `vkdoosnksmezigdrqsxx` |
| G3 | Client bundle | нет `service_role` / `OPENAI_API_KEY` |
| G4 | Env | Preview ≠ PROD ref |
| A1 | Login `admin.test@example.test` | `/admin` |
| A2 | Login manager | `/manager`, нет `/admin/setup` |
| A6 | Seller URL `/admin` без seller | редирект/отказ |
| B1 | `/admin/setup` → начать подготовку | `operations_mode=setup` |
| B2 | Операционная продажа Confirm | **отказ** до ACTIVE |
| G1 | manager/seller не создаёт admin | отказ API/UI |

Sellers (A3) — после B3. ИИ-чат (D4) — после OPENAI на Preview. Не вносить реальные данные продавцов.

## 6. Vercel Hobby vs коммерция

Источники: [Hobby plan](https://vercel.com/docs/plans/hobby), [ToS §4](https://vercel.com/legal/terms) (обновление 2026-10-19), [Functions limits](https://vercel.com/docs/functions/limitations).

| | Hobby (сейчас) | Для коммерческой эксплуатации |
|---|---|---|
| ToS | только personal / **non-commercial**; проект могут снять без notice | **Pro или Enterprise** |
| Function duration | max **300s**; в коде chat `maxDuration=60` — влезает | Pro: default 300s, до 800s (1800s beta) |
| Transfer | 100 GB fast / 10 GB origin / 1M function invocations | выше лимиты + оплата usage |
| Pause project | нет (lock = USAGE на PROD) | тоже нет «pause»; тариф не заменяет DB lock |
| Preview | есть | есть |
| Commercial shop network | **не соответствует Hobby ToS** | купить Pro **до** FINAL-07.6 production UI |

07.5 Preview на Hobby — только изолированная приёмка, не замена тарифа. Покупка Pro — решение владельца, не делать без согласия.

## 7. Готовность

| Вопрос | Статус |
|---|---|
| Hosted TEST seed | **CLOSED PASS** |
| Production lock | **оставить** |
| Vercel 2FA | **снят** |
| Preview env split | **DONE** (4 переменные; модели — defaults) |
| Commit/push/deploy | **BLOCKED** до «да» |
| Allowlist / secret scan app | **READY** |
| Hobby commercial | **BLOCKED** для prod; Preview 07.5 допустим как тест |

## 8. Действия владельца (порядок)

0. ~~Vercel 2FA~~ — сделано. Env split — сделано. Redeploy не делать с `master`.
1. Локально проверить Preview URL/JWT `ref=vgfsbmmcsphmuweklvby` (не печатать ключ). Deployment Protection Preview: Standard Protection **выключить** или Bypass для приёмки (иначе логин с телефона упрётся в Vercel SSO).
2. Подтвердить: Production Git branch = `master`, auto-deploy Production выключен или не пушить master.
3. Отдельное «да» на curated commit в `preview/final-07.5` (pathspec из §2, не `git add .`).
4. Отдельное «да» на `git push -u origin preview/final-07.5`.
5. TEST Auth Site URL = выданный `*.vercel.app`.
6. Smoke P0/G3/G4/A1/A2/B1/B2.
7. Дальше `FINAL075-TEST-PLAN.md`. Pro до 07.6.
