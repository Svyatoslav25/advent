-- 2026-12-17 Набір «3 теми за 399 грн»: перший календар оплачується, ще два створюються після оплати
-- і стартують, коли людина натисне «Почати». Ціна набору — advent_offers.price_kop (slug 'bundle3').
-- Запустити один раз у Supabase → SQL Editor ДО ручного деплою функції advent. Покупки не чіпає.
-- Якщо SQL «Подарувати» (2026-12-16) ще не запускали — він уже всередині цього файлу.

alter table public.advent_themes add column if not exists finish_kop int not null default 4900;
alter table public.advent_access add column if not exists utm text;
alter table public.advent_access add column if not exists px_at timestamptz;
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

-- Змінити ціну набору: update advent_offers set price_kop = 44900 where slug = 'bundle3';
-- Вимкнути набір: update advent_offers set active = false where slug = 'bundle3';
