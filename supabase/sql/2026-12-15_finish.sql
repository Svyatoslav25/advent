-- 15.12.2026: «Завершити календар» — доплата за дні 15–30 для тих, хто купив тему на 14 днів.
-- Запустити один раз у Supabase → SQL Editor ДО ручного деплою функції advent. Нічого не видаляє.
-- (Якщо SQL з PR #7 ще не запускали — колонки utm і px_at теж додадуться тут.)

alter table public.advent_themes add column if not exists finish_kop int not null default 4900;  -- ціна доплати, 49 грн
alter table public.advent_access add column if not exists utm text;
alter table public.advent_access add column if not exists px_at timestamptz;
alter table public.advent_access add column if not exists extends uuid references public.advent_access(token);
alter table public.advent_access add column if not exists extended_at timestamptz;

-- Змінити ціну доплати для всіх тем: update advent_themes set finish_kop = 3900;

-- Оновлені функції: дні 1–14 як були, дні 15–30 — решта завдань теми,
-- кожен наступний день не раніше ніж через добу після доплати.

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
