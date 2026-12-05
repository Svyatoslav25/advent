# Адвент для двох

Платний новорічний адвент-календар для пар: https://dliadvokh.com.ua (129 грн, 31 завдання, 1–31 грудня 2026).

## Що де
| Шлях | Що це | Як деплоїться |
|---|---|---|
| `site/` | Статичний сайт (лендінг, календар, оферта, контакти) | Merge у `main` → Cloudflare Workers Builds → воркер `advent-dlia-dvokh` |
| `wrangler.jsonc` | Налаштування воркера (лише статика) | разом із сайтом |
| `supabase/functions/advent/` | Edge Function: оплата mono, вебхук, перевірка оплати, сповіщення, CAPI | **вручну**: Supabase → Edge Functions → advent → Code → Deploy |
| `supabase/config.toml` | project_id + `verify_jwt = false` для `advent` (для довідки / CLI) | — |
| `supabase/sql/` | Схема бази, 31 завдання, міграції | **руками** в Supabase SQL Editor |
| `tools/` | `tasks.json` (тексти завдань) + `build.py` (генерує `schema.sql` і локальний `preview.html`) | — |
| `docs/` | Опис проєкту, історія, контракт для бота Лапки | — |

## Секрети (лише назви, значення — у дашбордах)
- Supabase Secrets: `MONO_TOKEN`, `ADVENT_SITE_URL`, `META_CAPI_TOKEN` (поки не видано Meta), опційно `ADVENT_NOTIFY_CHAT_IDS`; токен бота Лапки для сповіщень.

## Відкат
Revert у pull request або Rollback у Cloudflare (Deployments) / попередня версія функції.
