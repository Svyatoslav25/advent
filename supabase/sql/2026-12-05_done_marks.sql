-- «Виконано» в базі: спільне для пари і на всіх пристроях. Виконати цілком у SQL Editor.

create table if not exists public.advent_done (
  token uuid not null references public.advent_access(token) on delete cascade,
  day int not null check (day between 1 and 31),
  done_at timestamptz not null default now(),
  primary key (token, day)
);
alter table public.advent_done enable row level security;   -- політик немає: доступ лише через функції нижче

-- get_advent тепер віддає ще й "done": [номери виконаних днів]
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
end $$;

-- Позначити / зняти «Виконано». Лише для оплаченого календаря і лише для вже відкритого дня.
create or replace function public.set_advent_done(p_token uuid, p_day int, p_done boolean)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_paid boolean;
  v_now timestamptz;
begin
  select paid, now() + coalesce(test_shift, interval '0') into v_paid, v_now
  from advent_access where token = p_token;

  if v_paid is distinct from true then return jsonb_build_object('ok', false, 'error', 'not_paid'); end if;
  if p_day is null or p_day < 1 or p_day > 31
     or make_timestamptz(2026, 12, p_day, 0, 0, 0, 'Europe/Kiev') > v_now then
    return jsonb_build_object('ok', false, 'error', 'day_locked');
  end if;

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
revoke all on function public.get_advent(uuid) from public;
grant execute on function public.get_advent(uuid) to anon, authenticated;
