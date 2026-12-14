"""Генерує supabase.sql, public/themes.js і preview.html.

Джерела:
  tools/tasks.json          — грудневий адвент (31 день, прив'язаний до дат)
  tools/themes.json         — каталог тем зі стартом у будь-який день (назви, ціни, порядок)
  tools/themes/<slug>.json  — 30 завдань теми; 14 із них позначені "short": true (14-денна версія)

Запуск: python3 tools/build.py
"""
import json, pathlib, re

root = pathlib.Path(__file__).resolve().parent.parent
tools = root / "tools"

tasks = json.loads((tools / "tasks.json").read_text(encoding="utf-8"))
assert [t["day"] for t in tasks] == list(range(1, 32))

themes = json.loads((tools / "themes.json").read_text(encoding="utf-8"))
CATEGORIES = {c["id"] for c in themes["categories"]}
theme_tasks = {}
for th in themes["themes"]:
    slug = th["slug"]
    assert re.fullmatch(r"[a-z0-9-]{2,40}", slug), slug
    assert th["category"] in CATEGORIES, slug
    assert th["audience"] in ("pair", "one", "group"), slug
    tt = json.loads((tools / "themes" / f"{slug}.json").read_text(encoding="utf-8"))
    assert [t["day"] for t in tt] == list(range(1, 31)), f"{slug}: потрібні дні 1..30"
    short = [t["day"] for t in tt if t.get("short")]
    assert len(short) == 14, f"{slug}: у 14-денній версії {len(short)} завдань, а треба 14"
    assert short[0] == 1 and short[-1] == 30, f"{slug}: 14-денна версія має починатися днем 1 і закінчуватися днем 30"
    for t in tt:
        assert t["title"].strip() and t["body"].strip(), f"{slug} день {t['day']}"
        assert set(t) <= {"day", "title", "body", "tip", "link", "link_label", "short"}, f"{slug} день {t['day']}: {set(t)}"
    for s in th["samples"]:
        assert 1 <= s <= 30
    theme_tasks[slug] = tt


def q(v):
    if v is None:
        return "null"
    assert "$t$" not in v
    return "$t$" + v + "$t$"


december_rows = ",\n".join(
    f"({t['day']}, {q(t['title'])}, {q(t['body'])}, {q(t.get('tip'))}, {q(t.get('link'))}, {q(t.get('link_label'))})"
    for t in tasks)

theme_rows = ",\n".join(
    f"({q(th['slug'])}, {q(th['category'])}, {q(th['title'])}, {q(th['tagline'])}, {q(th['emoji'])}, "
    f"{q(th['audience'])}, {i * 10}, {th.get('price14_kop', themes['price14_kop'])}, {th.get('price30_kop', themes['price30_kop'])})"
    for i, th in enumerate(themes["themes"], 1))

task_rows = ",\n".join(
    f"({q(slug)}, {t['day']}, {'true' if t.get('short') else 'false'}, {q(t['title'])}, {q(t['body'])}, "
    f"{q(t.get('tip'))}, {q(t.get('link'))}, {q(t.get('link_label'))})"
    for slug, tt in theme_tasks.items() for t in tt)

slugs_sql = ", ".join(q(th["slug"]) for th in themes["themes"])

sql = f"""-- Адвент для двох: схема Supabase. Виконайте цілком у SQL Editor (повторний запуск безпечний).
-- Справжні покупки в advent_access цей скрипт не чіпає: лише додає колонки і оновлює тексти.

-- ============ Грудневий адвент (31 день, прив'язаний до дат) ============
create table if not exists public.advent_tasks (
  day int primary key check (day between 1 and 31),
  title text not null,
  body text not null,
  tip text,
  link text,
  link_label text
);

create table if not exists public.advent_access (
  token uuid primary key,
  invoice_id text unique,
  paid boolean not null default false,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  test_shift interval,           -- лише для тестів: зсув часу для конкретного токена
  client_ip text,                -- для Meta Conversions API
  client_ua text,
  fbp text,
  fbc text
);
alter table public.advent_access add column if not exists client_ip text;
alter table public.advent_access add column if not exists client_ua text;
alter table public.advent_access add column if not exists fbp text;
alter table public.advent_access add column if not exists fbc text;

-- Підписки на нагадування в Telegram (пише і читає бот Лапки через service role)
create table if not exists public.advent_subscribers (
  id bigserial primary key,
  token uuid not null references public.advent_access(token) on delete cascade,
  tg_id bigint not null,
  active boolean not null default true,
  last_sent_day int not null default 0 check (last_sent_day between 0 and 31),
  created_at timestamptz not null default now(),
  unique (token, tg_id)
);
create index if not exists advent_subscribers_due on public.advent_subscribers (last_sent_day) where active;
alter table public.advent_subscribers enable row level security;

-- ============ Теми зі стартом у будь-який день (14 або 30 днів) ============
create table if not exists public.advent_themes (
  slug text primary key,
  category text not null,          -- pairs | distance | self | family | friends | bonus
  title text not null,
  tagline text not null,
  emoji text not null,
  audience text not null check (audience in ('pair', 'one', 'group')),  -- кому ділитися посиланням
  sort int not null default 0,
  price14_kop int not null default 12900,
  price30_kop int not null default 17900,
  finish_kop int not null default 4900,  -- «завершити календар»: дні 15–30 для тих, хто купив 14 днів
  active boolean not null default true   -- false = прибрати з продажу (куплені календарі працюють далі)
);

create table if not exists public.advent_theme_tasks (
  theme text not null references public.advent_themes(slug) on delete cascade,
  day int not null check (day between 1 and 30),
  short boolean not null default false,  -- входить у 14-денну версію (рівно 14 завдань, серед них день 1 і день 30)
  title text not null,
  body text not null,
  tip text,
  link text,
  link_label text,
  primary key (theme, day)
);

-- Покупка теми: theme + days. У грудневих покупок theme = null, для них усе як раніше.
alter table public.advent_access add column if not exists theme text references public.advent_themes(slug);
alter table public.advent_access add column if not exists days int check (days in (14, 30));
alter table public.advent_access add column if not exists price_kop int;   -- сума рахунку; null = грудневий (12900)
alter table public.advent_access add column if not exists start_date date;  -- день 1 = день оплати за Києвом
alter table public.advent_themes add column if not exists finish_kop int not null default 4900;
-- Джерело покупки і позначка «Purchase у Meta вже надіслано» (2026-12-15)
alter table public.advent_access add column if not exists utm text;
alter table public.advent_access add column if not exists px_at timestamptz;
-- «Завершити календар» (2026-12-15): замовлення-доплата посилається на календар (extends),
-- а сам календар після оплати отримує days = 30 і extended_at. Дні 1–14 лишаються як були,
-- дні 15–30 — це решта завдань теми; день 15+ відкривається не раніше, ніж через (N-15) днів після доплати.
alter table public.advent_access add column if not exists extends uuid references public.advent_access(token);
alter table public.advent_access add column if not exists extended_at timestamptz;
-- «Подарувати» (2026-12-16): подарунок стартує не в день оплати, а коли отримувач натисне «Почати» (start_advent_gift).
-- gift_from / gift_note — підпис і побажання від дарувальника (необов'язкові, показуються отримувачу).
alter table public.advent_access add column if not exists gift boolean not null default false;
alter table public.advent_access add column if not exists gift_from text;
alter table public.advent_access add column if not exists gift_note text;
-- Набір «3 теми» (2026-12-17): оплачується перший календар (bundle_themes = ще дві теми),
-- після оплати функція створює два календарі з bundle_of = токен першого. Вони стартують, коли людина натисне «Почати».
alter table public.advent_access add column if not exists bundle_themes text[];
alter table public.advent_access add column if not exists bundle_of uuid references public.advent_access(token);
create index if not exists advent_access_bundle_of on public.advent_access (bundle_of) where bundle_of is not null;
-- Ціни спецпропозицій (лише з бази): bundle3 = 3 теми по 30 днів
create table if not exists public.advent_offers (
  slug text primary key,
  price_kop int not null,
  active boolean not null default true
);
alter table public.advent_offers enable row level security;
insert into public.advent_offers (slug, price_kop) values ('bundle3', 39900) on conflict (slug) do nothing;

-- start_date ставиться сам у момент першої оплати (у подарунка — коли отримувач натисне «Почати»)
create or replace function public.advent_set_start()
returns trigger language plpgsql as $$
begin
  if new.theme is not null and new.paid and not coalesce(old.paid, false) and new.start_date is null
     and not coalesce(new.gift, false) then
    new.start_date := (coalesce(new.paid_at, now()) at time zone 'Europe/Kiev')::date;
  end if;
  return new;
end $$;
drop trigger if exists advent_set_start on public.advent_access;
create trigger advent_set_start before insert or update of paid on public.advent_access
  for each row execute function public.advent_set_start();

-- Позначки «Виконано»: спільні для пари і на всіх пристроях (і для грудня, і для тем)
create table if not exists public.advent_done (
  token uuid not null references public.advent_access(token) on delete cascade,
  day int not null check (day between 1 and 31),
  done_at timestamptz not null default now(),
  primary key (token, day)
);

-- RLS увімкнено і політик немає: з браузера таблиці не читаються взагалі.
alter table public.advent_done enable row level security;
alter table public.advent_tasks enable row level security;
alter table public.advent_access enable row level security;
alter table public.advent_themes enable row level security;
alter table public.advent_theme_tasks enable row level security;

-- Єдиний вхід із сайту. Текст дня віддається тільки якщо день уже настав (00:00 Київ).
create or replace function public.get_advent(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
stable
as $$
declare
  a record;
  v_now timestamptz;
  v_start date;
  th record;
begin
  select * into a from advent_access where token = p_token;
  if not found then return jsonb_build_object('status', 'invalid'); end if;
  if not a.paid then return jsonb_build_object('status', 'pending'); end if;
  -- посилання на доплату «завершити календар» відкриває сам календар
  if a.extends is not null then
    p_token := a.extends;
    select * into a from advent_access where token = p_token;
    if not found or not a.paid then return jsonb_build_object('status', 'invalid'); end if;
  end if;
  v_now := now() + coalesce(a.test_shift, interval '0');

  -- Грудневий адвент
  if a.theme is null then
    return jsonb_build_object(
      'status', 'ok',
      'kind', 'december',
      'now', v_now,
      'done', (select coalesce(jsonb_agg(d.day order by d.day), '[]'::jsonb) from advent_done d where d.token = p_token),
      'days', (
        select jsonb_agg(jsonb_build_object(
          'day', t.day,
          'unlock_at', u.at,
          'open', u.at <= v_now,
          'title', case when u.at <= v_now then t.title end,
          'body', case when u.at <= v_now then t.body end,
          'tip', case when u.at <= v_now then t.tip end,
          'link', case when u.at <= v_now then t.link end,
          'link_label', case when u.at <= v_now then t.link_label end
        ) order by t.day)
        from advent_tasks t
        cross join lateral (select make_timestamptz(2026, 12, t.day, 0, 0, 0, 'Europe/Kiev') as at) u
      )
    );
  end if;

  -- Тема: день N відкривається о 00:00 Києва на (N-1)-й день після дня оплати
  select * into th from advent_themes where slug = a.theme;
  -- Подарунок або календар із набору, який ще не почали: лише назва і листівка, без завдань
  if a.gift and a.start_date is null then
    return jsonb_build_object(
      'status', 'gift',
      'kind', 'theme',
      'theme', jsonb_build_object('slug', th.slug, 'title', th.title, 'emoji', th.emoji,
                                  'audience', th.audience, 'category', th.category, 'tagline', th.tagline),
      'length', a.days,
      'from', a.gift_from,
      'note', a.gift_note,
      'bundle_of', a.bundle_of
    );
  end if;
  v_start := coalesce(a.start_date, (coalesce(a.paid_at, now()) at time zone 'Europe/Kiev')::date);
  return jsonb_build_object(
    'status', 'ok',
    'kind', 'theme',
    'now', v_now,
    'done', (select coalesce(jsonb_agg(d.day order by d.day), '[]'::jsonb) from advent_done d where d.token = p_token),
    'theme', jsonb_build_object('slug', th.slug, 'title', th.title, 'emoji', th.emoji,
                                'audience', th.audience, 'category', th.category),
    'length', a.days,
    'extended', a.extended_at is not null,
    'start_date', v_start,
    -- інші календарі з того самого набору (для першого — його «діти», для дитини — перший і брат)
    'bundle', (select coalesce(jsonb_agg(jsonb_build_object('token', b.token, 'title', bt.title, 'emoji', bt.emoji,
                                                           'started', b.start_date is not null) order by b.created_at, b.token), '[]'::jsonb)
               from advent_access b join advent_themes bt on bt.slug = b.theme
               where b.paid and b.token <> p_token
                 and (b.bundle_of = coalesce(a.bundle_of, p_token) or b.token = a.bundle_of)),
    'days', (
      select jsonb_agg(jsonb_build_object(
        'day', x.n,
        'unlock_at', x.at,
        'open', x.at <= v_now,
        'title', case when x.at <= v_now then x.title end,
        'body', case when x.at <= v_now then x.body end,
        'tip', case when x.at <= v_now then x.tip end,
        'link', case when x.at <= v_now then x.link end,
        'link_label', case when x.at <= v_now then x.link_label end
      ) order by x.n)
      from (
        select s.*, ((case when a.extended_at is not null and s.n > 14
                             then greatest(v_start + (s.n - 1), (a.extended_at at time zone 'Europe/Kiev')::date + (s.n - 15))
                             else v_start + (s.n - 1) end)::timestamp at time zone 'Europe/Kiev') as at
        from (
          select t.*, row_number() over (order by
                   case when a.extended_at is not null and not t.short then 1 else 0 end, t.day)::int as n
          from advent_theme_tasks t
          where t.theme = a.theme and (a.days = 30 or t.short)
        ) s
      ) x
    )
  );
end $$;

revoke all on function public.get_advent(uuid) from public;
grant execute on function public.get_advent(uuid) to anon, authenticated;

-- Позначити / зняти «Виконано». Лише для оплаченого календаря і лише для вже відкритого дня.
create or replace function public.set_advent_done(p_token uuid, p_day int, p_done boolean)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  a record;
  v_now timestamptz;
  v_start date;
  v_at timestamptz;
begin
  select * into a from advent_access where token = p_token;
  if not found or a.paid is distinct from true then return jsonb_build_object('ok', false, 'error', 'not_paid'); end if;
  v_now := now() + coalesce(a.test_shift, interval '0');

  if a.theme is null then
    if p_day is null or p_day < 1 or p_day > 31 then return jsonb_build_object('ok', false, 'error', 'bad_day'); end if;
    v_at := make_timestamptz(2026, 12, p_day, 0, 0, 0, 'Europe/Kiev');
  else
    if p_day is null or p_day < 1 or p_day > a.days then return jsonb_build_object('ok', false, 'error', 'bad_day'); end if;
    if a.gift and a.start_date is null then return jsonb_build_object('ok', false, 'error', 'not_started'); end if;
    v_start := coalesce(a.start_date, (coalesce(a.paid_at, now()) at time zone 'Europe/Kiev')::date);
    v_at := ((case when a.extended_at is not null and p_day > 14
                   then greatest(v_start + (p_day - 1), (a.extended_at at time zone 'Europe/Kiev')::date + (p_day - 15))
                   else v_start + (p_day - 1) end)::timestamp at time zone 'Europe/Kiev');
  end if;
  if v_at > v_now then return jsonb_build_object('ok', false, 'error', 'day_locked'); end if;

  if p_done then
    insert into advent_done (token, day) values (p_token, p_day) on conflict do nothing;
  else
    delete from advent_done where token = p_token and day = p_day;
  end if;

  return jsonb_build_object('ok', true,
    'done', (select coalesce(jsonb_agg(day order by day), '[]'::jsonb) from advent_done where token = p_token));
end $$;

revoke all on function public.set_advent_done(uuid, int, boolean) from public;
grant execute on function public.set_advent_done(uuid, int, boolean) to anon, authenticated;

-- Отримувач подарунка натискає «Почати»: день 1 = сьогодні за Києвом. Повторний виклик нічого не змінює.
create or replace function public.start_advent_gift(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  update advent_access
     set start_date = ((now() + coalesce(test_shift, interval '0')) at time zone 'Europe/Kiev')::date
   where token = p_token and paid and gift and theme is not null and start_date is null;
  return get_advent(p_token);
end $$;
revoke all on function public.start_advent_gift(uuid) from public;
grant execute on function public.start_advent_gift(uuid) to anon, authenticated;

-- Для бота Лапки: який сьогодні день у календарі (0 = ще не почався, null = уже закінчився/не оплачено).
create or replace function public.advent_current_day(p_token uuid)
returns int
language sql
security definer
set search_path = public
stable
as $$
  select case
    when not a.paid then null
    when a.theme is not null and a.gift and a.start_date is null then 0
    when a.theme is null then
      case when (now() at time zone 'Europe/Kiev')::date between date '2026-12-01' and date '2026-12-31'
           then extract(day from now() at time zone 'Europe/Kiev')::int
           when (now() at time zone 'Europe/Kiev')::date < date '2026-12-01' then 0 end
    else
      case when d.n between 1 and a.days then
        case when a.extended_at is not null and d.n > 14
             then greatest(14, least(d.n, (now() at time zone 'Europe/Kiev')::date - (a.extended_at at time zone 'Europe/Kiev')::date + 15))
             else d.n end
      end
  end
  from advent_access a
  cross join lateral (
    select ((now() at time zone 'Europe/Kiev')::date
            - coalesce(a.start_date, (coalesce(a.paid_at, now()) at time zone 'Europe/Kiev')::date) + 1) as n
  ) d
  where a.token = p_token
$$;
revoke all on function public.advent_current_day(uuid) from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.advent_current_day(uuid) to service_role;
  end if;
end $$;

-- ============ Тексти ============
-- Грудень (можна редагувати будь-коли, правка діє миттєво)
insert into public.advent_tasks (day, title, body, tip, link, link_label) values
{december_rows}
on conflict (day) do update set
  title = excluded.title, body = excluded.body, tip = excluded.tip,
  link = excluded.link, link_label = excluded.link_label;

-- Каталог тем. Ціни тут; щоб змінити ціну потім: update advent_themes set price30_kop = 14900 where slug = '…';
-- Повторний запуск скрипта поверне ціни з themes.json, тож міняйте їх і там.
insert into public.advent_themes (slug, category, title, tagline, emoji, audience, sort, price14_kop, price30_kop) values
{theme_rows}
on conflict (slug) do update set
  category = excluded.category, title = excluded.title, tagline = excluded.tagline, emoji = excluded.emoji,
  audience = excluded.audience, sort = excluded.sort,
  price14_kop = excluded.price14_kop, price30_kop = excluded.price30_kop;

-- Завдання тем
insert into public.advent_theme_tasks (theme, day, short, title, body, tip, link, link_label) values
{task_rows}
on conflict (theme, day) do update set
  short = excluded.short, title = excluded.title, body = excluded.body, tip = excluded.tip,
  link = excluded.link, link_label = excluded.link_label;

-- Контроль: у кожній темі 30 завдань, із них 14 short (має повернути 0 рядків)
select theme, count(*) as total, count(*) filter (where short) as short
from public.advent_theme_tasks where theme in ({slugs_sql})
group by theme having count(*) <> 30 or count(*) filter (where short) <> 14;
"""
(root / "supabase/sql/schema.sql").write_text(sql, encoding="utf-8")

# Каталог для сайту: без текстів завдань, лише по 2 приклади на тему (вони й так видні на сторінці теми)
pub = {
    "categories": themes["categories"],
    "themes": [
        {
            "slug": th["slug"], "category": th["category"], "title": th["title"], "tagline": th["tagline"],
            "emoji": th["emoji"], "audience": th["audience"], "about": th["about"], "points": th["points"],
            "price14": th.get("price14_kop", themes["price14_kop"]) // 100,
            "price30": th.get("price30_kop", themes["price30_kop"]) // 100,
            "samples": [{"day": s, "title": theme_tasks[th["slug"]][s - 1]["title"],
                         "body": theme_tasks[th["slug"]][s - 1]["body"]} for s in th["samples"]],
        }
        for th in themes["themes"]
    ],
}
(root / "site/themes.js").write_text(
    "/* Згенеровано tools/build.py — не редагувати вручну */\nwindow.ADVENT_THEMES = "
    + json.dumps(pub, ensure_ascii=False, indent=1) + ";\n", encoding="utf-8")

# Превʼю з демо-даними (НЕ деплоїти — у ньому всі тексти завдань)
html = (root / "site/index.html").read_text(encoding="utf-8")
html = re.sub(r"<!-- META PIXEL -->.*?<!-- /META PIXEL -->\n", "", html, flags=re.S)
html = html.replace('<script src="/themes.js"></script>', '<script src="site/themes.js"></script>')
demo = {"now": "2026-12-10T21:14:30+02:00", "days": tasks,
        "themes": {slug: tt for slug, tt in theme_tasks.items()}}
inject = "<script>window.ADVENT_DEMO=" + json.dumps(demo, ensure_ascii=False) + ";</script>\n<script>\n/* ====="
assert html.count("<script>\n/* =====") == 1
html = html.replace("<script>\n/* =====", inject, 1)
(root / "preview.html").write_text(html, encoding="utf-8")

# Демо для показу (публікується як артефакт): усі сторінки, відносні шляхи, маршрути через #якір
import shutil
demo_dir = root / "demo"
if demo_dir.exists(): shutil.rmtree(demo_dir)
shutil.copytree(root / "site", demo_dir)
def rel(x):
    for a, b2 in [('"/img/', '"img/'), ('"/about.html', '"about.html'), ('"/offer.html', '"offer.html'), ('"/privacy.html', '"privacy.html'),
                  ('"/favicon', '"favicon'), ('"/apple-touch', '"apple-touch'), ('"/page.css', '"page.css'), ('"/?home"', '"index.html"'),
                  ('"/themes.js"', '"themes.js"')]:
        x = x.replace(a, b2)
    return x
demo_html = html.replace('<script src="site/themes.js"></script>', '<script src="themes.js"></script>')
(demo_dir / "index.html").write_text(rel(demo_html), encoding="utf-8")
for f in ("about.html", "offer.html", "privacy.html"):
    x = re.sub(r"<!-- META PIXEL -->.*?<!-- /META PIXEL -->\n", "", (demo_dir / f).read_text(encoding="utf-8"), flags=re.S)
    (demo_dir / f).write_text(rel(x), encoding="utf-8")
print("ok:", len(themes["themes"]), "тем,", sum(len(v) for v in theme_tasks.values()), "завдань,", len(sql), "байт SQL")
