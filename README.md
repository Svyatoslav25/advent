# Для двох і не тільки (dliadvokh.com.ua)

Продає:
- **грудневий адвент** «Адвент для двох» — 31 день, прив'язаний до дат, 129 грн;
- **23 тематичні календарі** на 14 днів (129 грн) або 30 днів (179 грн) зі стартом у день оплати.

## Що де
| Шлях | Що це | Як деплоїться |
|---|---|---|
| `site/` | Статичний сайт: головна з каталогом, сторінки тем, грудневий лендінг, календар, оферта, контакти | Merge у `main` → Cloudflare Workers Builds → воркер `advent-dlia-dvokh` |
| `wrangler.jsonc` | Налаштування воркера (лише статика) | разом із сайтом |
| `supabase/functions/advent/` | Оплата mono (грудень і теми), вебхук, перевірка, сповіщення, CAPI | **вручну**: Supabase → Edge Functions → advent → Code → Deploy |
| `supabase/sql/schema.sql` | Уся схема + тексти (грудень і теми). Повторний запуск безпечний | **вручну** в Supabase SQL Editor |
| `tools/` | `tasks.json` (грудень), `themes.json` (каталог, ціни), `themes/<slug>.json` (завдання тем), `build.py` | `python3 tools/build.py` → `schema.sql`, `site/themes.js`, локальні `preview.html` і `demo/` |
| `docs/` | Опис, історія, контракти для бота Лапки (v1 — грудень, v2 — теми) | — |

## Адреси
| Адреса | Що показує |
|---|---|
| `/` | головна: велике вікно з адвентами по черзі (`CONFIG.HERO_THEMES`, грудневий першим), каталог, «як це працює», питання |
| `/?all` | головна, одразу на каталозі |
| `/?t=<slug>` | сторінка теми (для реклами конкретної теми), напр. `/?t=vidstan` |
| `/?december` | грудневий лендінг (для діючої реклами адвенту) |
| `/?k=<токен>` | календар покупця (грудневий або тематичний) |

## Секрети (лише назви)
Supabase Secrets: `MONO_TOKEN`, `ADVENT_SITE_URL`, `META_CAPI_TOKEN` (поки не видано Meta), опційно `ADVENT_NOTIFY_CHAT_IDS`; токен бота Лапки для сповіщень.

## Перевірка теми
```sql
insert into advent_access (token, paid, paid_at, theme, days) values (gen_random_uuid(), true, now(), 'vidstan', 30) returning token;
update advent_access set test_shift = interval '9 days' where token = '<token>';   -- «перемотати» на 10-й день
```
Тестовий рядок потім видаляти ТІЛЬКИ за токеном.

## Корисне
- Прибрати тему з продажу: `update advent_themes set active = false where slug = '…';` (куплені працюють далі) + прибрати з `themes.json`.
- Швидка правка тексту: `update advent_theme_tasks set body = '…' where theme = '…' and day = 5;`
- Відкат сайту: Revert у PR або Rollback у Cloudflare.
