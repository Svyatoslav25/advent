import json, pathlib
root = pathlib.Path(__file__).resolve().parent.parent
tasks = json.loads((root / "tools/tasks.json").read_text(encoding="utf-8"))
assert [t["day"] for t in tasks] == list(range(1, 32))

def q(v):
    return "null" if v is None else "$t$" + v + "$t$"

rows = ",\n".join(
    f"({t['day']}, {q(t['title'])}, {q(t['body'])}, {q(t.get('tip'))}, {q(t.get('link'))}, {q(t.get('link_label'))})"
    for t in tasks)

sql = f"""-- Адвент-календар для двох: схема Supabase. Виконайте цілком у SQL Editor.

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

-- RLS увімкнено і політик немає: з браузера таблиці не читаються взагалі.
alter table public.advent_tasks enable row level security;
alter table public.advent_access enable row level security;

-- Єдиний вхід із сайту. Текст дня віддається тільки якщо день уже настав (00:00 Київ).
create or replace function public.get_advent(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
stable
as $$
declare
  v_paid boolean;
  v_now timestamptz;
begin
  select paid, now() + coalesce(test_shift, interval '0') into v_paid, v_now
  from advent_access where token = p_token;

  if v_paid is null then return jsonb_build_object('status', 'invalid'); end if;
  if not v_paid then return jsonb_build_object('status', 'pending'); end if;

  return jsonb_build_object(
    'status', 'ok',
    'now', v_now,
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
end $$;

revoke all on function public.get_advent(uuid) from public;
grant execute on function public.get_advent(uuid) to anon, authenticated;

-- Завдання (можна редагувати будь-коли, навіть під час грудня)
insert into public.advent_tasks (day, title, body, tip, link, link_label) values
{rows}
on conflict (day) do update set
  title = excluded.title, body = excluded.body, tip = excluded.tip,
  link = excluded.link, link_label = excluded.link_label;
"""
sql += "\n" + (root / "supabase/sql/2026-12-05_done_marks.sql").read_text(encoding="utf-8")
(root / "supabase/sql/schema.sql").write_text(sql, encoding="utf-8")

# Превʼю з демо-даними → preview.html у корені (у .gitignore; НЕ класти в site/ — там усі тексти завдань)
import re
html = (root / "site/index.html").read_text(encoding="utf-8")
html = re.sub(r"<!-- META PIXEL -->.*?<!-- /META PIXEL -->\n", "", html, flags=re.S)
demo = {"now": "2026-12-10T21:14:30+02:00", "days": tasks}
inject = "<script>window.ADVENT_DEMO=" + json.dumps(demo, ensure_ascii=False) + ";</script>\n<script>\n/* ====="
assert html.count("<script>\n/* =====") == 1
(root / "preview.html").write_text(html.replace("<script>\n/* =====", inject, 1), encoding="utf-8")
print("ok", len(sql), "bytes sql")
