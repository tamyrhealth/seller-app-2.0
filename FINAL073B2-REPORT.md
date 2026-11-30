# FINAL-07.3B.2 — Production migrations + wipe-public

Дата: 2026-11-28. **Не production-ready.** Hosted rollback на тарифе **FREE отсутствует** (нет scheduled backups / PITR). Unlock, commit, push, deploy, FINAL-07.4 **не** выполнялись. Реальные бизнес-данные не вносить до конца FINAL-07.5.

Секреты и PII не печатаются.

## Итог

| Шаг | Факт |
|---|---|
| Maintenance lock | включён до wipe; **оставить** до FINAL-07.6 |
| Preflight после lock | PASS, counts без drift |
| Dump 21:21 | `prod_20261128-212127.dump` 898079, SHA256 `D596C87EEE4DB9E582ABF3778E04D3256F7907F8E546BA8D85B39366FC78508C` — **сохранить** |
| Dump 21:41 (после lock) | `prod_20261128-214117.dump` 899203, SHA256 `4719E9AFCE79BAC09D2FF91A36C028653373CB3AF53D7E54EB6453CC1779E3E3` — **сохранить** |
| Stage migrations | все файлы COMMIT; `READY_FOR_WIPE` (postmig-probe) |
| wipe-public | COMMIT; `auth.users` **не** удалялись |
| wipe-seller-auth | не выполнялся (FREE) |
| Независимый post-wipe probe | команда ниже; PASS-строка **`FINAL073B2_PASS`** |
| Ops / e2e / setup | **539** / **696** / **3** (локально 2026-11-28, xfer ops 28) |
| Production unlock | **нет** |

Wipe SQL при COMMIT сам проверил: leftover public (кроме keep) пуст; profiles 2; auth 21; 19 banned; admin/manager unbanned; email слоты продавцов освобождены.

`operations_mode` после миграций был **`legacy`**. Wipe его не меняет. Режим **`setup`** — через `admin_begin_setup` в UI на FINAL-07.6. Пока lock держит USAGE API-ролей = false, внешние продажи закрыты даже в legacy. Unlock до 07.6 не делать: в legacy `operations_allow_operational()` = true.

## Независимая проверка после wipe

```powershell
Set-Location "C:\Users\temir\OneDrive\Рабочий стол\seller-app-2.0"; powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final073b2-postwipe-probe.ps1
```

Ожидание: JSON без PII + `isolates ops=539 e2e=696 setup=3` + **`FINAL073B2_PASS`**.

Keep UUID: admin `2689ac2f-d56b-4c71-b549-7331d8cd4264`, manager `c54db332-27f3-49f9-a24b-b90ba227a117`.

## Keep / wipe политика

- 19 seller `auth.users` **сохранены**, `banned_until=infinity`, email `disabled.<uuid>@invalid.local`, сессии/refresh сняты.
- Повторная регистрация прежним email в UI не конфликтует по unique.
- Admin/manager без бана, UUID те же.
- Anon TRUNCATE не возвращать. Unlock (когда разрешат) только `GRANT USAGE` трём API-ролям.

## Дальше (не начинать без команды владельца)

**FINAL-07.4** — GitHub, Vercel, production deployment, аудит окружения и секретов. Lock не снимать.

**FINAL-07.5** — комплексная приёмка опубликованной версии на **отдельной изолированной** тестовой БД: все бизнес-сценарии, UI, AI, финансы, склады, роли, безопасность, начальное заполнение. Отдельный план тестов. Баги → фикс → повторная регрессия. **Реальные production-данные не вносить.**

**FINAL-07.6** — чистый production launch: контролируемый unlock, реальный login admin/manager, SETUP (`admin_begin_setup` → `operations_mode=setup`), заполнение владельцем.

## Ограничения

- Откат hosted: только свои dump (локально или **новый** проект), не Dashboard restore.
- Vercel Hobby: Pause нет; lock = schema USAGE.
- 3080 / ops история / e2e **696** не «чинить» этим этапом.
