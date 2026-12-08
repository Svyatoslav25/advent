# Контракт v2: бот Лапки ↔ тематичні календарі «Для двох і не тільки»

> **Кнопки — тільки `url`, не `web_app`** (правило обох репозиторіїв: платний сервіс з оплатою mono відкривається лише в браузері). Якщо в v1 для грудневого адвенту ще стоїть `web_app`, заміни на `url` і там.

Доповнення до `ADVENT_BOT_CONTRACT.md` (v1, грудневий адвент). **Усе з v1 працює далі без змін** для грудневих покупок.
v2 додає календарі на 14 або 30 днів зі стартом у день оплати. Робить зміни в боті чат Лапки.

Поки v2 не виконано, сайт не показує кнопку «Зберегти в Telegram» у тематичних календарях (`CONFIG.BOT_THEMES = false` в `index.html`).
Після виконання поставити `true` і перезалити сайт.

## Що змінилося в базі (уже є після `supabase.sql`)

```
advent_access   + theme text        -- null = грудневий адвент; інакше slug теми
                + days int          -- 14 або 30 (для теми)
                + start_date date   -- день 1 за Києвом (ставиться сам при оплаті)
advent_themes   (читає)  slug PK, title, emoji, audience ('pair' | 'one' | 'group')
advent_theme_tasks (читає) theme, day 1..30, short bool, title
advent_current_day(token uuid) → int   -- RPC (тільки service role)
```

`advent_current_day(token)` повертає номер сьогоднішнього дня в календарі:
- грудневий: день грудня (0 до 1.12, null після 31.12) — як `поточний_день()` у v1;
- тема: `сьогодні_Київ − start_date + 1`, якщо він у межах 1..days, інакше null (календар закінчився);
- null, якщо не оплачено.

**Назва дня N теми** (дні 14-денної версії перенумеровані 1..14):
```sql
select title from (
  select title, row_number() over (order by day) as n
  from advent_theme_tasks
  where theme = :theme and (:days = 30 or short)
) x where n = :n;
```

## 1. /start advent_<token>

Payload і перевірка ті самі. Відмінності для `theme is not null`:

- `last_sent_day` для нового рядка = `advent_current_day(token)` (якщо null, то `days`).
- Відповідь:
```
{emoji} Ваш календар «{title}» збережено!

Посилання тепер завжди тут, у чаті. А щоранку я нагадуватиму, коли відкриється нове віконце.
{рядок_статусу}
```
`{рядок_статусу}`: `Уже відкрито віконець: {N} з {days} ✨`, або якщо календар закінчився: `Усі {days} віконець відкрито 🎉`.

- Кнопки:
  1. `{emoji} Відкрити календар`: `url: ADVENT_SITE_URL + "/?k=" + token`
  2. Друга кнопка залежить від `audience`:
     - `pair`: `💌 Надіслати партнеру`, текст: `Наш календар «{title}» ✨ Натисни, щоб теж отримувати нагадування`
     - `group`: `💬 Надіслати в чат`, текст: `Наш спільний календар «{title}» ✨ Натисни, щоб теж отримувати нагадування`
     - `one`: кнопки немає
     (посилання на шер — як у v1)
- Ліміт підписників на токен: `pair`/`one` — 6, `group` — 15.

## 2. Щоденна розсилка

Те саме вікно **10:00–12:00 Київ**, але для тем щодня, не лише в грудні.

```sql
select s.id, s.tg_id, s.token, a.theme, a.days, d.day
from advent_subscribers s
join advent_access a on a.token = s.token and a.paid
cross join lateral (select advent_current_day(s.token) as day) d
where s.active and d.day is not null and d.day >= 1 and s.last_sent_day < d.day
order by s.id
limit 300;
```
«Забирати» рядок атомарно, як у v1 (`update … set last_sent_day = :day where id = :id and last_sent_day < :day returning id`).
Помилки 403/429 — як у v1. Пропущені дні не надолужувати.

Текст для теми:
```
{emoji} День {day}: {title_дня}

Нове віконце вже відкрите ✨
```
Для останнього дня (`day = days`):
```
🎉 День {day}: фінальне віконце!

Останнє завдання календаря «{title}» чекає на вас.
```
Кнопка: `🎁 Відкрити віконце` → `url: ADVENT_SITE_URL + "/?k=" + token`.

`last_sent_day` має check `0..31`, теми вкладаються (максимум 30).

## 3. /advent_stop
Без змін: вимикає всі підписки цього `tg_id` (і грудневі, і тематичні).

## 4. Сповіщення про покупки
Робить функція `advent` (не бот): тепер у повідомленні є назва теми і тривалість. Боту нічого робити не треба.
