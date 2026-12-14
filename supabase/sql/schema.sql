-- Адвент для двох: схема Supabase. Виконайте цілком у SQL Editor (повторний запуск безпечний).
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
(1, $t$Старт адвенту$t$, $t$Напишіть одне одному коротке повідомлення: чого ви найбільше чекаєте від цього грудня?

Збережіть його. 31 грудня ви його перечитаєте.$t$, null, null, null),
(2, $t$Список фільмів на місяць$t$, $t$Складіть разом список із 5 новорічних фільмів на грудень. Кожен пропонує по 2–3, а якщо не можете домовитися, вирішує монетка.$t$, $t$Перший можна подивитися вже на вихідних.$t$, null, null),
(3, $t$Підказки для подарунків$t$, $t$Кожен пише 3 речі, які був би радий отримати: від дрібниці за 50 гривень до мрії. Обміняйтеся списками.$t$, $t$Ці списки ще знадобляться 19 і 25 грудня.$t$, null, null),
(4, $t$П'ятнична вечеря$t$, $t$Сьогодні готуєте вечерю разом. Один ріже, другий мішає, куштуєте обоє.

Правило вечора: жодних доставок.$t$, $t$Не можете вирішити, що готувати? У «Що їмо?» в Лапці кожен гортає страви окремо, а збіг показує, чого хочете ви обоє.$t$, $t$https://t.me/lapka_v_lapku_bot$t$, $t$Відкрити Лапку$t$),
(5, $t$Прикрасьте дім$t$, $t$Сьогодні день гірлянд. Прикрасьте разом хоча б один куточок вдома і зробіть спільне фото на його фоні.$t$, null, null, null),
(6, $t$Миколай і День ЗСУ$t$, $t$Покладіть одне одному під подушку маленький подарунок: шоколадку, записку, шкарпетки з оленями.

А ще сьогодні День Збройних Сил. Зробіть разом донат на збір, який вам близький. 💙💛$t$, null, null, null),
(7, $t$Записка на тиждень$t$, $t$Сховайте записку там, де партнер точно знайде її сьогодні: у кишені куртки, в сумці, на дзеркалі у ванній. Кілька теплих слів на початок тижня.$t$, null, null, null),
(8, $t$П'ять запитань$t$, $t$Поставте одне одному ці запитання і чесно відповідайте:

1. Коли ти вперше зрозумів(-ла), що я тобі подобаюсь?
2. Який наш день цього року ти б прожив(-ла) ще раз?
3. Що я роблю такого, від чого тобі тепло?
4. Що ти хочеш спробувати разом наступного року?
5. Чим ти пишаєшся у своєму 2026?$t$, null, null, null),
(9, $t$Без телефонів$t$, $t$30 хвилин без телефонів. Покладіть їх екраном донизу в іншій кімнаті. Тільки чай, плед і розмова.$t$, null, null, null),
(10, $t$Купон кохання$t$, $t$Напишіть одне одному купон, наприклад: «масаж 15 хвилин», «сніданок у ліжко», «тиждень мию посуд я».

Купон діє до кінця зими.$t$, null, null, null),
(11, $t$Запрошення на побачення$t$, $t$Запросіть партнера на побачення на ці вихідні. Гарно запросіть, а не «го кудись?».$t$, $t$Можна надіслати інтерактивне запрошення-сюрприз через «Скажи «Так»».$t$, $t$https://skazhy-tak.com.ua$t$, $t$Скажи «Так»$t$),
(12, $t$Зимове побачення$t$, $t$Ковзанка, різдвяний ярмарок або просто прогулянка вечірнім містом у вогнях. Головне, щоб ви були разом і з гарячим напоєм у руках.$t$, null, null, null),
(13, $t$Пряники наосліп$t$, $t$Спечіть разом печиво або імбирні пряники. Кожен прикрашає один пряник для іншого, і підглядати не можна. Обмін наприкінці.$t$, null, null, null),
(14, $t$Половина шляху$t$, $t$Ви вже на півдорозі! Пригадайте, яке завдання за ці два тижні сподобалося найбільше, і повторіть його сьогодні.$t$, null, null, null),
(15, $t$Момент року$t$, $t$Кожен окремо записує найкращий спільний момент 2026 року. Потім прочитайте вголос. Чи збіглося?$t$, null, null, null),
(16, $t$Як добре ти мене знаєш?$t$, $t$Кожен придумує 5 запитань про себе: улюблена страва з дитинства, найбільший страх, дитяча мрія… Другий відповідає.

Хто вгадав більше, той обирає наступний фільм.$t$, null, null, null),
(17, $t$Вечір при свічках$t$, $t$Вимкніть світло і запаліть свічки чи гірлянду. Без серіалів, тільки музика і розмова.

Якщо світло вимкнуть самі, ви вже готові. 🕯$t$, null, null, null),
(18, $t$Кіно і какао$t$, $t$Сьогодні вечір кіно. Оберіть фільм зі списку, який ви склали 2 грудня. Какао з маршмелоу обов'язкове.$t$, null, null, null),
(19, $t$День подарунків$t$, $t$Ідіть по подарунки разом чи окремо, але з підказками зі списків від 3 грудня.

І купіть одну спільну ялинкову іграшку на згадку про цей рік.$t$, null, null, null),
(20, $t$Новорічна фотосесія$t$, $t$Влаштуйте фотосесію вдома: светри, гірлянда, улюбленці (якщо погодяться). Одне фото поставте на заставку телефона обом.$t$, null, null, null),
(21, $t$Найдовша ніч$t$, $t$Сьогодні найдовша ніч року. Кожен пише на папірці, що хоче залишити у 2026. Потім разом порвіть ці папірці або обережно спаліть.$t$, null, null, null),
(22, $t$Лист у 2027$t$, $t$Напишіть одне одному листа, якого відкриєте наступного грудня. Запечатайте в конверт, підпишіть дату і сховайте.$t$, null, null, null),
(23, $t$Три «дякую»$t$, $t$Скажіть одне одному 3 речі, за які вдячні цього року. Конкретно: не «за все», а «за той вечір, коли…».$t$, null, null, null),
(24, $t$Святвечір$t$, $t$Запаліть свічку на вікні і приготуйте разом хоча б одну святкову страву. Традиційну чи свою, головне, щоб разом.$t$, null, null, null),
(25, $t$Різдво$t$, $t$Час обмінятися подарунками! 🎁 А тепер перевірте: хто краще вгадав зі списку бажань?$t$, null, null, null),
(26, $t$Лінивий день$t$, $t$Сьогодні офіційно нічого не робимо: ковдра, серіал, піца. Сьогоднішнє завдання саме в цьому.$t$, null, null, null),
(27, $t$Зимова прогулянка$t$, $t$Довга прогулянка туди, де ви ще не гуляли разом. Візьміть із собою гарячий напій і зробіть фото на згадку.$t$, null, null, null),
(28, $t$Цілі на 2027$t$, $t$Запишіть 3 спільні цілі на наступний рік: одну велику, одну приємну і одну смішну.$t$, null, null, null),
(29, $t$Святкове меню$t$, $t$Сплануйте меню на новорічну ніч і одразу складіть список покупок, щоб 31-го не бігати магазинами.$t$, $t$У «Що їмо?» страви, які ви обрали, одразу потрапляють у ваш спільний список покупок у Лапці.$t$, $t$https://t.me/lapka_v_lapku_bot$t$, $t$Відкрити Лапку$t$),
(30, $t$Підсумок року$t$, $t$Відповідайте по черзі:

• Найсмішніший момент року?
• Найважчий день, який ми пережили разом?
• Найкраща поїздка чи вихідні?
• Чого ти навчився(-лась) від мене?
• Одне слово, яким ти описав(-ла) б наш рік?$t$, null, null, null),
(31, $t$Фінал 🎆$t$, $t$Ви пройшли весь адвент!

Перечитайте повідомлення з 1 грудня. А тепер кожен напишіть одне бажання на 2027, складіть папірець і не показуйте. Відкриєте наступного 31 грудня.

З Новим роком! 🥂$t$, null, null, null)
on conflict (day) do update set
  title = excluded.title, body = excluded.body, tip = excluded.tip,
  link = excluded.link, link_label = excluded.link_label;

-- Каталог тем. Ціни тут; щоб змінити ціну потім: update advent_themes set price30_kop = 14900 where slug = '…';
-- Повторний запуск скрипта поверне ціни з themes.json, тож міняйте їх і там.
insert into public.advent_themes (slug, category, title, tagline, emoji, audience, sort, price14_kop, price30_kop) values
($t$blyzhche$t$, $t$pairs$t$, $t$30 днів ближче$t$, $t$Для пар, які разом давно і хочуть знову відчути одне одного$t$, $t$💞$t$, $t$pair$t$, 10, 12900, 17900),
($t$pochatok$t$, $t$pairs$t$, $t$Тільки почали$t$, $t$Для пар у перші місяці стосунків$t$, $t$🌱$t$, $t$pair$t$, 20, 12900, 17900),
($t$batky$t$, $t$pairs$t$, $t$Батьки, але ще пара$t$, $t$Для пар з маленькою дитиною: 15 хвилин після того, як вона заснула$t$, $t$🍼$t$, $t$pair$t$, 30, 12900, 17900),
($t$shliub$t$, $t$pairs$t$, $t$Перший рік шлюбу$t$, $t$Для молодят. Готовий подарунок на весілля$t$, $t$💍$t$, $t$pair$t$, 40, 12900, 17900),
($t$reset$t$, $t$pairs$t$, $t$Перезавантаження$t$, $t$Коли заїла рутина або було багато сварок$t$, $t$🔄$t$, $t$pair$t$, 50, 12900, 17900),
($t$ne-vbyty$t$, $t$pairs$t$, $t$30 днів не вбити одне одного$t$, $t$Для тих, хто щойно з'їхався. Шкарпетки, посуд, ковдра, пульт$t$, $t$🧦$t$, $t$pair$t$, 60, 12900, 17900),
($t$posud$t$, $t$pairs$t$, $t$Хто миє посуд?$t$, $t$Щодня міні-змагання. Програвший миє посуд$t$, $t$🏆$t$, $t$pair$t$, 70, 12900, 17900),
($t$kryndzh$t$, $t$pairs$t$, $t$Кринж-побачення$t$, $t$Навмисно дивні побачення, після яких ви будете сміятися тиждень$t$, $t$🤪$t$, $t$pair$t$, 80, 12900, 17900),
($t$pikantnyi$t$, $t$pairs$t$, $t$Пікантний$t$, $t$Для дорослих пар, які хочуть більше іскри. 18+$t$, $t$🌶$t$, $t$pair$t$, 90, 12900, 17900),
($t$vidstan$t$, $t$distance$t$, $t$Близько на відстані$t$, $t$Для пар у різних містах чи країнах$t$, $t$📱$t$, $t$pair$t$, 100, 12900, 17900),
($t$chekaiu$t$, $t$distance$t$, $t$Чекаю тебе$t$, $t$Для пар, де хтось служить. Без вимоги бути на зв'язку щодня$t$, $t$🤍$t$, $t$pair$t$, 110, 12900, 17900),
($t$dlia-sebe$t$, $t$self$t$, $t$30 днів для себе$t$, $t$Маленька турбота про себе щодня$t$, $t$🌿$t$, $t$one$t$, 120, 12900, 17900),
($t$pislia$t$, $t$self$t$, $t$Після розставання$t$, $t$М'яка підтримка, щоб повернути собі себе$t$, $t$🌤$t$, $t$one$t$, 130, 12900, 17900),
($t$sam-sobi$t$, $t$self$t$, $t$Сам собі побачення$t$, $t$Водіть себе на побачення. Ви на це заслуговуєте$t$, $t$😎$t$, $t$one$t$, 140, 12900, 17900),
($t$simia$t$, $t$family$t$, $t$Сімейні вечори$t$, $t$Для батьків з дітьми 4–10 років. Вечір без телефонів$t$, $t$🏡$t$, $t$group$t$, 150, 12900, 17900),
($t$pidlitok$t$, $t$family$t$, $t$Розмовити підлітка$t$, $t$Завдання, на які підліток не закотить очі. Принаймні не одразу$t$, $t$🙄$t$, $t$pair$t$, 160, 12900, 17900),
($t$mama-donka$t$, $t$family$t$, $t$Мама і донька$t$, $t$Для дорослих доньок і мам. Навіть якщо живете в різних містах$t$, $t$👩‍👧$t$, $t$pair$t$, 170, 12900, 17900),
($t$tato$t$, $t$family$t$, $t$Тато і дитина$t$, $t$Для дорослих дітей і їхніх тат$t$, $t$👨‍👦$t$, $t$pair$t$, 180, 12900, 17900),
($t$onuky$t$, $t$family$t$, $t$Онуки і бабуся з дідусем$t$, $t$Для онуків будь-якого віку і їхніх бабусь і дідусів$t$, $t$👵$t$, $t$group$t$, 190, 12900, 17900),
($t$druzi$t$, $t$friends$t$, $t$Ближче з друзями$t$, $t$Для компанії 3–6 друзів. Посилання кидаєте в спільний чат$t$, $t$🥂$t$, $t$group$t$, 200, 12900, 17900),
($t$chat$t$, $t$friends$t$, $t$Реанімація чату$t$, $t$Для чату друзів, де останнє повідомлення було «з днем народження»$t$, $t$💬$t$, $t$group$t$, 210, 12900, 17900),
($t$ofis$t$, $t$friends$t$, $t$Офісний адвент$t$, $t$Для команди. Коротко, в робочому чаті і без кринжового тімбілдингу$t$, $t$💼$t$, $t$group$t$, 220, 12900, 17900),
($t$z-uliublentsem$t$, $t$bonus$t$, $t$30 днів з котом чи псом$t$, $t$Завдання для вас і вашого улюбленця$t$, $t$🐾$t$, $t$one$t$, 230, 12900, 17900)
on conflict (slug) do update set
  category = excluded.category, title = excluded.title, tagline = excluded.tagline, emoji = excluded.emoji,
  audience = excluded.audience, sort = excluded.sort,
  price14_kop = excluded.price14_kop, price30_kop = excluded.price30_kop;

-- Завдання тем
insert into public.advent_theme_tasks (theme, day, short, title, body, tip, link, link_label) values
($t$blyzhche$t$, 1, true, $t$Старт$t$, $t$Напишіть одне одному коротке повідомлення: за що ти мене любиш саме зараз, не тоді, коли ми познайомилися?

Збережіть повідомлення. Наприкінці ви його перечитаєте.$t$, null, null, null),
($t$blyzhche$t$, 2, false, $t$Наша перша зустріч$t$, $t$Розкажіть по черзі, як кожен з вас пам'ятає вашу першу зустріч. Що ти подумав(-ла) про мене тоді?

Порівняйте версії. Хто пам'ятає більше деталей?$t$, null, null, null),
($t$blyzhche$t$, 3, true, $t$Три компліменти$t$, $t$Сьогодні кожен робить партнеру три компліменти протягом дня. Не за зовнішність, а за те, що він робить чи який він.

Ввечері зізнайтеся, який запам'ятався найбільше.$t$, null, null, null),
($t$blyzhche$t$, 4, true, $t$Вечеря з того, що є$t$, $t$Відкрийте холодильник і приготуйте вечерю тільки з того, що там є. Ніяких магазинів і доставок.

Дайте страві назву, як у ресторані.$t$, $t$Чим дивніший результат, тим кращий вечір.$t$, null, null),
($t$blyzhche$t$, 5, false, $t$Плейлист нашої історії$t$, $t$Складіть разом плейлист із 10 пісень, які щось означають для вас двох: перший танець, поїздка, пісня з того літа.

Увімкніть його ввечері фоном.$t$, null, null, null),
($t$blyzhche$t$, 6, false, $t$Без телефонів$t$, $t$Година без телефонів. Покладіть їх в іншій кімнаті екраном донизу.

Чай, плед, розмова. Можна просто мовчати поруч, теж рахується.$t$, null, null, null),
($t$blyzhche$t$, 7, true, $t$Маленька турбота$t$, $t$Зробіть сьогодні для партнера одну дрібницю, про яку він не просив: кава в ліжко, зарядка на його боці, улюблений снек у сумці.

Не кажіть, хай сам помітить.$t$, null, null, null),
($t$blyzhche$t$, 8, false, $t$П'ять запитань$t$, $t$Поставте одне одному по черзі:

• Що тебе останнім часом тішить?
• Що тебе втомлює?
• Чого тобі зараз бракує від мене?
• Коли ти востаннє відчув(-ла) себе щасливим(-ою)?
• Про що ти мрієш, але не кажеш уголос?$t$, null, null, null),
($t$blyzhche$t$, 9, false, $t$Старі фото$t$, $t$Знайдіть найстаріші ваші спільні фото. Розкажіть, що було в той день до і після кадру.

Виберіть одне і поставте на заставку телефону.$t$, null, null, null),
($t$blyzhche$t$, 10, true, $t$Побачення вдома$t$, $t$Влаштуйте побачення, ніби ви ще зустрічаєтеся: перевдягніться, накрийте стіл, вимкніть світло і запаліть свічки.

Правило вечора: не говорити про побут, роботу і гроші.$t$, $t$Не виходить сьогодні? Перенесіть на вихідні, але не далі.$t$, null, null),
($t$blyzhche$t$, 11, false, $t$Записка в кишені$t$, $t$Напишіть партнеру коротку записку і сховайте туди, де він її знайде завтра: кишеня куртки, гаманець, коробка з обідом.$t$, null, null, null),
($t$blyzhche$t$, 12, false, $t$Чого я в тебе навчився(-лась)$t$, $t$Кожен називає три речі, яких навчився від партнера за час стосунків. Від серйозного до дрібниць на кшталт «правильно складати футболки».$t$, null, null, null),
($t$blyzhche$t$, 13, true, $t$Прогулянка без мети$t$, $t$Вийдіть погуляти без маршруту і мети. На кожному перехресті по черзі вирішуєте, куди повертати.

Зайдіть туди, де ще ніколи не були.$t$, null, null, null),
($t$blyzhche$t$, 14, true, $t$Масаж$t$, $t$10 хвилин масажу для кожного. Спочатку один, потім другий. Можна плечі, можна стопи, можна голову.

Той, кому роблять масаж, каже, як краще. Той, хто робить, слухає.$t$, null, null, null),
($t$blyzhche$t$, 15, false, $t$Мова любові$t$, $t$Як ти відчуваєш, що тебе люблять? Слова, дотики, подарунки, допомога чи час разом?

Нехай кожен назве свої два головні способи. Часто вони не збігаються, і це багато пояснює.$t$, null, null, null),
($t$blyzhche$t$, 16, true, $t$Наші традиції$t$, $t$Згадайте, які маленькі традиції вже є тільки у вас: слівця, ритуали, жарти.

Придумайте одну нову, яку почнете вже цього тижня.$t$, null, null, null),
($t$blyzhche$t$, 17, false, $t$Танець на кухні$t$, $t$Увімкніть пісню, під яку ви колись танцювали, або будь-яку повільну, і потанцюйте прямо на кухні.

Одна пісня. Не відмовлятися.$t$, null, null, null),
($t$blyzhche$t$, 18, false, $t$Дитячі історії$t$, $t$Розкажіть одне одному історію з дитинства, яку партнер ще не чув. Смішну, сумну або дурну, головне, щоб нову.$t$, null, null, null),
($t$blyzhche$t$, 19, true, $t$Лист від руки$t$, $t$Напишіть одне одному лист від руки, хоча б пів сторінки. Що ти цінуєш у нас, що пам'ятаєш, чого чекаєш.

Обміняйтеся і прочитайте мовчки.$t$, null, null, null),
($t$blyzhche$t$, 20, false, $t$Спільна мрія$t$, $t$Що ви хочете зробити разом, але все відкладаєте? Поїздка, курс, ремонт, собака.

Виберіть одне і запишіть перший маленький крок з датою.$t$, null, null, null),
($t$blyzhche$t$, 21, false, $t$Сніданок для двох$t$, $t$Завтра хтось один встає раніше і готує сніданок. Сьогодні вирішіть хто: камінь-ножиці-папір.

Наступного разу міняєтеся.$t$, null, null, null),
($t$blyzhche$t$, 22, true, $t$Що я ціную в нас$t$, $t$Закінчіть по черзі речення:

• Мені з тобою легко, коли…
• Я пишаюся нами, бо…
• Найкраще в наших буднях — це…$t$, null, null, null),
($t$blyzhche$t$, 23, false, $t$Ремонт дрібниці$t$, $t$Разом полагодьте щось дрібне, що давно дратує: лампочка, шафка, що скрипить, купа речей на стільці.

Команда, яка разом прикрутила полицю, витримає все.$t$, null, null, null),
($t$blyzhche$t$, 24, false, $t$Фільм на вибір партнера$t$, $t$Сьогодні фільм обирає один, а другий дивиться без коментарів «ну і нудьга». Наступного разу навпаки.$t$, null, null, null),
($t$blyzhche$t$, 25, true, $t$Складна розмова, м'яко$t$, $t$Чи є тема, яку ви давно обходите? Сьогодні можна її торкнутися.

Правила: говорити про себе («я відчуваю»), а не про партнера («ти завжди»). Не перебивати. Зупинитися, якщо стає гаряче, і повернутися завтра.$t$, $t$Якщо такої теми немає, просто скажіть одне одному, що для вас зараз найважливіше.$t$, null, null),
($t$blyzhche$t$, 26, false, $t$Обійми на 20 секунд$t$, $t$Обійміться і не відпускайте 20 секунд. Саме стільки треба, щоб тіло по-справжньому розслабилось.

Сьогодні зробіть це тричі.$t$, null, null, null),
($t$blyzhche$t$, 27, true, $t$Ми через 5 років$t$, $t$Опишіть разом звичайний день через 5 років: де ви живете, що робите зранку, хто з вами поруч.

Що з цього можна почати вже зараз?$t$, null, null, null),
($t$blyzhche$t$, 28, false, $t$Дякую за дрібниці$t$, $t$Кожен називає п'ять дрібниць, за які вдячний партнеру. Чим буденніше, тим краще: «що завжди купуєш мій хліб».$t$, null, null, null),
($t$blyzhche$t$, 29, true, $t$Побачення як уперше$t$, $t$Сходіть кудись, де ви були на одному з перших побачень. Або туди, куди ходили б, якби познайомилися сьогодні.

Вдавайте, що бачитеся вдруге в житті.$t$, null, null, null),
($t$blyzhche$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях!

Перечитайте повідомлення з першого дня. А тепер напишіть нові: що змінилося за ці дні? Що з цього ви хочете залишити назавжди?$t$, null, null, null),
($t$pochatok$t$, 1, true, $t$Перше враження$t$, $t$Розкажіть одне одному чесно: що ти подумав(-ла) про мене, коли побачив(-ла) вперше? І коли зрозумів(-ла), що хочеш побачитися ще?

Запишіть відповіді. Наприкінці вони знадобляться.$t$, null, null, null),
($t$pochatok$t$, 2, false, $t$Улюблене все$t$, $t$Швидкий обмін: улюблена страва, фільм, пісня, місто, пора року, слово, запах.

Хто вгадає більше відповідей партнера до того, як він скаже?$t$, null, null, null),
($t$pochatok$t$, 3, true, $t$Запитання, яких не ставлять$t$, $t$По черзі:

• Чого ти боїшся найбільше?
• Ким ти мріяв(-ла) стати в дитинстві?
• Що тебе найлегше розсмішити?
• Який вчинок ти найбільше в собі цінуєш?$t$, null, null, null),
($t$pochatok$t$, 4, false, $t$Мапа мого міста$t$, $t$Покажіть одне одному свої місця: де ви виросли, вчилися, де ваша кав'ярня. Вживу або на карті в телефоні.

Домовтеся сходити в одне з них разом.$t$, null, null, null),
($t$pochatok$t$, 5, true, $t$Перша спільна вечеря$t$, $t$Приготуйте разом страву, яку жоден з вас ще ніколи не готував.

Неважливо, що вийде. Важливо, як ви будете командою на кухні.$t$, null, null, null),
($t$pochatok$t$, 6, false, $t$Дитячі фото$t$, $t$Покажіть одне одному свої дитячі фото і розкажіть історію хоча б одного з них.$t$, null, null, null),
($t$pochatok$t$, 7, true, $t$Наш жарт$t$, $t$У кожної пари є свої жарти. Згадайте, з чого почався ваш перший, або придумайте слівце, яке розумітимете тільки ви.$t$, null, null, null),
($t$pochatok$t$, 8, false, $t$Друзі і родина$t$, $t$Розкажіть одне одному про трьох найважливіших людей у вашому житті. Чим вони для вас особливі?

Кого з них ти хотів(-ла) б, щоб я знав(-ла) першим?$t$, null, null, null),
($t$pochatok$t$, 9, true, $t$Побачення-сюрприз$t$, $t$Один з вас організовує побачення, і другий не знає куди. Підказка тільки одна: як одягтися.

Наступного разу міняєтеся.$t$, $t$Не обов'язково дорого: парк, нова кав'ярня чи дах із краєвидом.$t$, null, null),
($t$pochatok$t$, 10, false, $t$Мій ідеальний вихідний$t$, $t$Опишіть кожен свій ідеальний вихідний від ранку до ночі. Що з цього збігається? Зробіть план вихідного, де є шматочок від кожного.$t$, null, null, null),
($t$pochatok$t$, 11, false, $t$Як я сварюся$t$, $t$Без сварки, просто розкажіть: як ви поводитеся, коли засмучені? Мовчите, говорите, потрібен час?

Що краще робити партнеру в такий момент?$t$, null, null, null),
($t$pochatok$t$, 12, true, $t$36 запитань: частина 1$t$, $t$Відомий експеримент психологів про близькість. Сьогодні перші питання:

• З ким у світі ти хотів(-ла) б повечеряти?
• Ти хотів(-ла) б бути відомим(-ою)? Чим?
• Який для тебе ідеальний день?
• За що ти найбільше вдячний(-а) в житті?$t$, null, null, null),
($t$pochatok$t$, 13, false, $t$Спільний плейлист$t$, $t$Створіть спільний плейлист. Кожен додає 5 пісень і пояснює, чому вони важливі.$t$, null, null, null),
($t$pochatok$t$, 14, true, $t$Прогулянка з питаннями$t$, $t$Підіть гуляти. Правило: розмовляти можна тільки питаннями. Хто перший відповість реченням без знаку питання, купує какао.$t$, null, null, null),
($t$pochatok$t$, 15, false, $t$Мої дивацтва$t$, $t$Кожен зізнається у трьох своїх дивних звичках. Краще ви розповісте зараз, ніж партнер дізнається сам 🙂$t$, null, null, null),
($t$pochatok$t$, 16, false, $t$Фото дня$t$, $t$Протягом дня надсилайте одне одному фото того, що бачите. Без підписів. Увечері вгадайте, де і чому сфотографовано.$t$, null, null, null),
($t$pochatok$t$, 17, true, $t$36 запитань: частина 2$t$, $t$Продовжуємо:

• Який твій найдорожчий спогад?
• Що для тебе означає дружба?
• Яку роль у твоєму житті грає любов?
• Чим ти пишаєшся найбільше?$t$, null, null, null),
($t$pochatok$t$, 18, false, $t$Навчи мене$t$, $t$Кожен навчає партнера чогось, що вміє: рецепт, гра на гітарі, трюк з картами, фраза іноземною. 15 хвилин на кожного.$t$, null, null, null),
($t$pochatok$t$, 19, false, $t$Перше фото разом$t$, $t$Зробіть гарне спільне фото: не селфі нашвидкуруч, а з думкою про кадр. Можна попросити перехожого.

Це фото колись буде «одним з перших».$t$, null, null, null),
($t$pochatok$t$, 20, true, $t$Що для мене важливо$t$, $t$Розкажіть одне одному про три свої цінності: те, без чого ви не уявляєте життя. Свобода, родина, чесність, творчість…

Де ваші цінності перетинаються?$t$, null, null, null),
($t$pochatok$t$, 21, false, $t$Гра в кіно$t$, $t$Подивіться фільм, який улюблений у одного з вас, а другий його не бачив. Після фільму: що зачепило?$t$, null, null, null),
($t$pochatok$t$, 22, false, $t$Наш перший сніданок у ліжко$t$, $t$Хтось один готує сніданок у ліжко. Простий: чай і бутерброд теж рахуються. Наступного разу інший.$t$, null, null, null),
($t$pochatok$t$, 23, true, $t$36 запитань: частина 3$t$, $t$Останні питання експерименту:

• Що ти досі не зробив(-ла), бо боїшся?
• Що тобі в мені подобається, назви три речі?
• Яким був найщасливіший момент твого дитинства?

А потім 4 хвилини просто дивіться одне одному в очі. Мовчки.$t$, null, null, null),
($t$pochatok$t$, 24, false, $t$Місце для нас$t$, $t$Знайдіть «ваше» місце: лавка, кав'ярня, вид на місто. Місце, куди ви будете повертатися.

Сходіть туди сьогодні або на вихідних.$t$, null, null, null),
($t$pochatok$t$, 25, false, $t$Список «колись разом»$t$, $t$Складіть список із 10 речей, які хочете зробити разом: від «з'їсти найгострішу шаурму в місті» до «поїхати в гори».$t$, null, null, null),
($t$pochatok$t$, 26, true, $t$Перша традиція$t$, $t$Придумайте свою першу традицію: кава в неділю в одному місці, фільм у п'ятницю, слово «на добраніч» тільки ваше.

Почніть її вже на цьому тижні.$t$, null, null, null),
($t$pochatok$t$, 27, false, $t$Лист у майбутнє$t$, $t$Напишіть разом лист собі через рік. Які ви зараз, що вам подобається одне в одному, чого ви чекаєте.

Сховайте і поставте нагадування в телефоні на цю дату через рік.$t$, null, null, null),
($t$pochatok$t$, 28, true, $t$Що мене здивувало$t$, $t$Розкажіть, що здивувало вас у партнері за час стосунків. Що виявилося зовсім не таким, як ви думали спочатку?$t$, null, null, null),
($t$pochatok$t$, 29, true, $t$Велике побачення$t$, $t$Сьогодні або на вихідних справжнє побачення: виберіть місце, де ви ще не були разом, одягніться гарно і вимкніть телефони.$t$, null, null, null),
($t$pochatok$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях!

Перечитайте відповіді з першого дня. А тепер скажіть одне одному: що ти знаєш про мене тепер, чого не знав(-ла) місяць тому?$t$, null, null, null),
($t$batky$t$, 1, true, $t$Ми до дитини$t$, $t$Коли малюк засне, напишіть одне одному коротке повідомлення: що ти найбільше любиш у нас як у парі, не як у батьках?

Збережіть. Наприкінці перечитаєте.$t$, null, null, null),
($t$batky$t$, 2, true, $t$Чай удвох$t$, $t$Сьогодні 10 хвилин чаю удвох, без телефонів і без розмов про дитину. Про що завгодно інше.

Заборонені слова: підгузок, сон, зубки, садочок.$t$, null, null, null),
($t$batky$t$, 3, false, $t$Комплімент пошепки$t$, $t$Перед сном скажіть партнеру пошепки одну річ, якою ви в ньому захоплюєтесь як у батькові чи матері. І одну, яка вам подобається в ньому просто як у людині.$t$, null, null, null),
($t$batky$t$, 4, true, $t$Хто сьогодні відпочиває$t$, $t$Кинь монетку: хто виграв, той сьогодні має годину для себе. Ванна, книжка, прогулянка, сон. Другий бере все на себе.

Завтра міняєтеся.$t$, null, null, null),
($t$batky$t$, 5, false, $t$Наше фото до$t$, $t$Знайдіть фото, де ви ще удвох, до дитини. Згадайте той день. Що з тодішніх нас хочеться повернути?$t$, null, null, null),
($t$batky$t$, 6, false, $t$Вечеря після сну$t$, $t$Коли дитина засне, повечеряйте за столом, а не на ходу. Можна навіть доставку, але на тарілках і зі свічкою.$t$, null, null, null),
($t$batky$t$, 7, true, $t$Що мені допомагає$t$, $t$Розкажіть одне одному: яка твоя допомога найбільше полегшує мій день? І чого мені зараз найбільше бракує?

Без докорів, просто як інструкція до себе.$t$, null, null, null),
($t$batky$t$, 8, false, $t$Обійми на кухні$t$, $t$Сьогодні тричі за день обійміть партнера просто так, без приводу. Не мимохідь, а секунд на 20.$t$, null, null, null),
($t$batky$t$, 9, false, $t$Записка біля кавоварки$t$, $t$Залиште партнеру записку там, де він буде зранку: на кавоварці, на дзеркалі, на пляшечці. Одне речення тепла.$t$, null, null, null),
($t$batky$t$, 10, true, $t$Перший раз, коли…$t$, $t$Згадайте по черзі: перший раз, коли ти тримав(-ла) дитину на руках. Що ти відчув(-ла)? Що ти тоді подумав(-ла) про мене?$t$, null, null, null),
($t$batky$t$, 11, false, $t$5 хвилин масажу$t$, $t$Пʼять хвилин масажу плечей для кожного. Батьківські плечі заслуговують.$t$, null, null, null),
($t$batky$t$, 12, false, $t$Плани не про дитину$t$, $t$Чого кожен з вас хоче для себе в найближчі пів року? Не для дитини, не для сім'ї, а для себе. Як партнер може допомогти?$t$, null, null, null),
($t$batky$t$, 13, true, $t$Фільм у двох серіях$t$, $t$Почніть дивитися фільм, коли дитина засне. Заснули на середині? Нічого, завтра друга серія 🙂$t$, null, null, null),
($t$batky$t$, 14, false, $t$Улюблена пісня$t$, $t$Увімкніть тихенько пісню, під яку ви колись танцювали, і потанцюйте. Можна з дитиною на руках, теж рахується.$t$, null, null, null),
($t$batky$t$, 15, true, $t$Дякую за невидиме$t$, $t$Кожен називає три речі, які партнер робить, але їх ніхто не помічає: помив пляшечки вночі, купив серветки, запам'ятав про щеплення.$t$, null, null, null),
($t$batky$t$, 16, false, $t$Ранок для одного$t$, $t$Завтра один з вас спить довше, а другий бере ранок на себе. Вирішіть сьогодні хто. Наступного тижня навпаки.$t$, null, null, null),
($t$batky$t$, 17, false, $t$Мрія на потім$t$, $t$Куди ви поїдете вдвох, коли дитина вперше залишиться з бабусею на вихідні? Сплануйте цю поїздку в деталях, хоча б подумки.$t$, null, null, null),
($t$batky$t$, 18, true, $t$Ми як команда$t$, $t$Що в батьківстві ми робимо найкраще разом? Назвіть три речі, якими ви пишаєтеся як команда.$t$, null, null, null),
($t$batky$t$, 19, false, $t$Перекус удвох$t$, $t$Купіть або приготуйте щось смачне, що любите обоє, і з'їжте разом, поки дитина спить. Ваш маленький таємний бенкет.$t$, null, null, null),
($t$batky$t$, 20, false, $t$Колискова$t$, $t$Згадайте, яку колискову співали вам батьки. Наспівайте одне одному. Можливо, ви заспіваєте її і дитині.$t$, null, null, null),
($t$batky$t$, 21, true, $t$Побачення поза домом$t$, $t$Знайдіть 2 години, коли з малюком може побути хтось інший, і сходіть кудись удвох. Навіть просто в кав'ярню поруч.

Не вдається цього тижня? Запишіть дату на наступний.$t$, $t$Не говоріть про дитину перші 30 хвилин. Можна потім 🙂$t$, null, null),
($t$batky$t$, 22, false, $t$Що ти в мені помітив(-ла)$t$, $t$Як я змінився(-лась), відколи став(-ла) батьком чи матір'ю? Тільки те, що вам подобається.$t$, null, null, null),
($t$batky$t$, 23, false, $t$Наша традиція$t$, $t$Придумайте маленький ритуал тільки для вас двох, на 5 хвилин щовечора: чай, одне запитання, обійми перед сном.$t$, null, null, null),
($t$batky$t$, 24, true, $t$Лист дитині$t$, $t$Напишіть разом короткий лист дитині, який вона прочитає, коли їй буде 18. Якими ви були, коли вона була маленькою.$t$, null, null, null),
($t$batky$t$, 25, false, $t$Без порад$t$, $t$Сьогодні кожен розповідає про те, що його втомлює. Партнер тільки слухає і не дає порад. Лише «розумію» і обійми.$t$, null, null, null),
($t$batky$t$, 26, true, $t$Ванна для мами чи тата$t$, $t$Підготуйте партнеру ванну або душ без поспіху: рушник, музика, чай поруч. А ви цей час з дитиною.$t$, null, null, null),
($t$batky$t$, 27, true, $t$Ми через рік$t$, $t$Якими ви хочете бути як пара через рік? Що ви робитимете разом, коли дитина трохи підросте?$t$, null, null, null),
($t$batky$t$, 28, false, $t$Фото втрьох$t$, $t$Зробіть гарне сімейне фото. Не для соцмереж, а для себе. І одне фото тільки вас двох.$t$, null, null, null),
($t$batky$t$, 29, true, $t$Ми молодці$t$, $t$Скажіть одне одному, чим ви пишаєтеся в партнері як у батькові чи матері. Конкретно, з прикладом.$t$, null, null, null),
($t$batky$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях, і це з малюком на руках!

Перечитайте повідомлення з першого дня. Що з цих днів ви залишите собі назавжди?$t$, null, null, null),
($t$shliub$t$, 1, true, $t$Чому саме ти$t$, $t$Напишіть одне одному: в який момент ти зрозумів(-ла), що хочеш прожити зі мною життя?

Збережіть ці повідомлення. Наприкінці перечитаєте.$t$, null, null, null),
($t$shliub$t$, 2, false, $t$Весільні спогади$t$, $t$Згадайте по черзі три моменти з вашого весілля, які пам'ятаєте найкраще. Те, чого не видно на фото.$t$, null, null, null),
($t$shliub$t$, 3, true, $t$Наша сім'я — це…$t$, $t$Закінчіть по черзі речення: «Наша сім'я — це місце, де…» Кожен дає по три відповіді.$t$, null, null, null),
($t$shliub$t$, 4, false, $t$Що взяти від батьків$t$, $t$Що з сімей ваших батьків ви хочете взяти у свою? А що точно ні? Говоріть з повагою до обох родин.$t$, null, null, null),
($t$shliub$t$, 5, true, $t$Сімейна вечеря$t$, $t$Приготуйте вечерю за рецептом із сім'ї одного з вас. Розкажіть, з якою подією ця страва пов'язана.$t$, null, null, null),
($t$shliub$t$, 6, true, $t$Наші традиції$t$, $t$Придумайте 3 сімейні традиції, які почнуться з першого року: як ви святкуєте річницю, що робите в неділю, як зустрічаєте Новий рік.$t$, null, null, null),
($t$shliub$t$, 7, false, $t$Про гроші спокійно$t$, $t$Без суперечок: як кожен з вас ставиться до грошей? Що для тебе розумна витрата, а що марнотратство?

Домовтеся про одну спільну ціль, на яку відкладатимете.$t$, null, null, null),
($t$shliub$t$, 8, false, $t$Хто що робить удома$t$, $t$Складіть список домашніх справ і чесно розподіліть. Що кожен любить робити, а що терпіти не може?$t$, $t$Нелюбу справу можна робити разом, так легше.$t$, null, null),
($t$shliub$t$, 9, true, $t$Лист у першу річницю$t$, $t$Напишіть кожен лист, який партнер відкриє в першу річницю весілля. Запечатайте в конверти і сховайте.$t$, null, null, null),
($t$shliub$t$, 10, false, $t$Наше фото тижня$t$, $t$Почніть нову традицію: щотижня одне спільне фото в один альбом. Зробіть перше сьогодні.$t$, null, null, null),
($t$shliub$t$, 11, true, $t$Як ми миримось$t$, $t$Обговоріть правила сварок: що можна, а чого ніколи. Наприклад, не лягати спати посвареними, не згадувати старе, не при гостях.$t$, null, null, null),
($t$shliub$t$, 12, true, $t$Побачення як до весілля$t$, $t$Влаштуйте побачення так, ніби ви ще зустрічаєтеся: гарний одяг, ресторан або прогулянка, фліртуйте.

Правило: жодного слова про побут.$t$, null, null, null),
($t$shliub$t$, 13, false, $t$Мрії на 5 років$t$, $t$Де ви хочете бути через 5 років? Дім, робота, діти, подорожі. Запишіть по три пункти кожен і знайдіть спільні.$t$, null, null, null),
($t$shliub$t$, 14, false, $t$Дякую твоїм батькам$t$, $t$Що ви цінуєте в батьках партнера? Назвіть три речі. Можна навіть написати їм теплі слова.$t$, null, null, null),
($t$shliub$t$, 15, true, $t$Мова любові$t$, $t$Як ти відчуваєш, що тебе люблять: слова, дотики, допомога, подарунки, час разом? Назвіть кожен свої два головні способи.$t$, null, null, null),
($t$shliub$t$, 16, false, $t$Наша полиця$t$, $t$Зробіть удома «сімейну полицю»: весільне фото, речі з поїздок, щось від кожного з вас. Почніть сьогодні.$t$, null, null, null),
($t$shliub$t$, 17, false, $t$Сніданок у ліжко$t$, $t$Завтра один з вас робить сніданок у ліжко. Вирішіть сьогодні хто, а наступного тижня навпаки.$t$, null, null, null),
($t$shliub$t$, 18, true, $t$Що я обіцяю$t$, $t$На весіллі обітниці були урочисті. А тепер напишіть по три буденні обіцянки: «завжди купувати твій сир», «не будити тебе у вихідний».$t$, null, null, null),
($t$shliub$t$, 19, false, $t$Фільм, під який закохались$t$, $t$Подивіться фільм, з яким пов'язане щось із вашої історії. Або той, що нагадує вашу пару.$t$, null, null, null),
($t$shliub$t$, 20, false, $t$Свята в нашій сім'ї$t$, $t$Як ви святкуватимете дні народження, Новий рік, Великдень? З ким, де, по черзі в чиїх батьків? Домовтеся зараз, щоб потім не сперечатися.$t$, null, null, null),
($t$shliub$t$, 21, true, $t$Наш дім мрії$t$, $t$Опишіть разом дім, у якому хочете жити колись. Яка там кухня? Що видно з вікна? Хто ще там живе: діти, собака?$t$, null, null, null),
($t$shliub$t$, 22, false, $t$Танець молодят$t$, $t$Увімкніть пісню з вашого весілля і потанцюйте вдома. Без гостей, тільки ви.$t$, null, null, null),
($t$shliub$t$, 23, false, $t$Сюрприз без приводу$t$, $t$Зробіть партнеру маленький сюрприз без приводу: улюблений десерт, квіти, записка. Не дорого, а уважно.$t$, null, null, null),
($t$shliub$t$, 24, true, $t$Чесно про важке$t$, $t$Що в першому році шлюбу виявилось складнішим, ніж ви думали? Без звинувачень, просто поділіться. Як ви можете допомогти одне одному?$t$, null, null, null),
($t$shliub$t$, 25, false, $t$Діти: так, ні, коли$t$, $t$Поговоріть спокійно: як ви бачите тему дітей? Коли, скільки, якими батьками ви хочете бути? Відповідей «не знаю» теж можна.$t$, null, null, null),
($t$shliub$t$, 26, false, $t$Вечір спогадів$t$, $t$Подивіться разом весільні фото чи відео. Виберіть три найкращі кадри і роздрукуйте.$t$, null, null, null),
($t$shliub$t$, 27, true, $t$Чим я пишаюсь у тобі$t$, $t$Розкажіть одне одному, чим пишаєтеся в партнері: конкретний вчинок за останній час.$t$, null, null, null),
($t$shliub$t$, 28, false, $t$Капсула часу$t$, $t$Покладіть у коробку щось на згадку про перший рік: квиток, записку, фото. Відкриєте на 10-ту річницю.$t$, null, null, null),
($t$shliub$t$, 29, true, $t$Велике побачення$t$, $t$Сплануйте особливе побачення: місце, де ви давно хотіли побувати разом. Можна на вихідних.$t$, null, null, null),
($t$shliub$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях!

Перечитайте повідомлення з першого дня. А тепер скажіть одне одному, яким ви бачите наш наступний рік.$t$, null, null, null),
($t$reset$t$, 1, true, $t$Чому ми тут$t$, $t$Напишіть одне одному одне речення: чого ти хочеш від цих днів для нас?

Без «щоб ти нарешті…». Тільки про «ми». Збережіть, наприкінці перечитаєте.$t$, null, null, null),
($t$reset$t$, 2, true, $t$Правила перемир'я$t$, $t$Домовтеся про три правила на всі ці дні. Наприклад:

• не підвищувати голос
• не згадувати старі сварки
• якщо гаряче, пауза 20 хвилин

Запишіть і повісьте на холодильник.$t$, null, null, null),
($t$reset$t$, 3, false, $t$Одне добре слово$t$, $t$Сьогодні кожен каже партнеру одну хорошу річ про нього. Щиро, без «але».$t$, null, null, null),
($t$reset$t$, 4, true, $t$Згадати, з чого почалося$t$, $t$Розкажіть одне одному, за що ви закохалися на початку. Що в партнері вас тоді найбільше зачепило? Чи є це зараз?$t$, null, null, null),
($t$reset$t$, 5, true, $t$Слухати, не відповідати$t$, $t$Кожен 5 хвилин говорить про свій день. Другий тільки слухає: без порад, без «а от у мене».

Потім одним реченням переказує, що почув.$t$, null, null, null),
($t$reset$t$, 6, false, $t$Вечір без сварок$t$, $t$Зробіть щось приємне разом, де немає про що сперечатися: фільм, прогулянка, гра. Просто бути поруч.$t$, null, null, null),
($t$reset$t$, 7, false, $t$Що мене засмучує$t$, $t$Кожен називає одну річ, яка засмучує його в стосунках. Формула: «Я відчуваю … коли … мені б хотілося …»

Не «ти завжди». Партнер тільки слухає.$t$, null, null, null),
($t$reset$t$, 8, true, $t$Що я роблю не так$t$, $t$Найсміливіше завдання: кожен називає одну свою звичку, яка, можливо, ускладнює стосунки. Про себе, не про партнера.$t$, null, null, null),
($t$reset$t$, 9, false, $t$Маленька турбота$t$, $t$Зробіть сьогодні для партнера щось маленьке, про що він не просив. І нічого не чекайте натомість.$t$, null, null, null),
($t$reset$t$, 10, false, $t$Наші хороші часи$t$, $t$Згадайте разом три найкращі періоди ваших стосунків. Що тоді було інакше? Що з цього можна повернути?$t$, null, null, null),
($t$reset$t$, 11, true, $t$Обійми без слів$t$, $t$Обійміться і постійте так хвилину. Мовчки. Навіть якщо незвично.$t$, null, null, null),
($t$reset$t$, 12, false, $t$Список приємного$t$, $t$Кожен пише 5 дрібниць, які йому приємні: «коли ти питаєш про мій день», «коли робиш мені чай». Обміняйтеся списками і збережіть.$t$, null, null, null),
($t$reset$t$, 13, false, $t$Сміх$t$, $t$Подивіться разом комедію, яка смішить вас обох. Або старі смішні відео з телефона. Сміх відновлює більше, ніж здається.$t$, null, null, null),
($t$reset$t$, 14, true, $t$Пробачити дрібницю$t$, $t$Чи є дрібна образа, яку ви носите? Скажіть про неї спокійно і відпустіть: «Я тобі пробачаю за…» Тільки дрібницю, не все одразу.$t$, null, null, null),
($t$reset$t$, 15, false, $t$Побачення як раніше$t$, $t$Сходіть туди, де вам було добре на початку стосунків. Або просто на прогулянку, як колись.$t$, null, null, null),
($t$reset$t$, 16, false, $t$Як ти відчуваєш любов$t$, $t$Як ти розумієш, що тебе люблять: слова, дотики, допомога, подарунки, час разом? Може, ви весь час «говорили» різними мовами.$t$, null, null, null),
($t$reset$t$, 17, true, $t$Вдячність$t$, $t$Кожен називає три речі, за які вдячний партнеру за останній тиждень. Навіть зовсім маленькі.$t$, null, null, null),
($t$reset$t$, 18, false, $t$Сварка за правилами$t$, $t$Візьміть невелику тему, з якої часто сваритеся (посуд, гроші, телефони). Обговоріть за правилами з дня 2. Мета — не перемогти, а знайти один маленький компроміс.$t$, null, null, null),
($t$reset$t$, 19, false, $t$Без телефонів$t$, $t$Вечір без телефонів, хоча б 1 годину. Розмова, гра, чай. Помітьте, як змінюється атмосфера.$t$, null, null, null),
($t$reset$t$, 20, true, $t$Що я ціную в тобі$t$, $t$Напишіть одне одному лист від руки: що я в тобі ціную, навіть коли ми сваримося.$t$, null, null, null),
($t$reset$t$, 21, false, $t$Спільна справа$t$, $t$Зробіть щось руками разом: приготуйте складну страву, зберіть пазл, переставте меблі. Команда, а не суперники.$t$, null, null, null),
($t$reset$t$, 22, false, $t$Мій біль, твій біль$t$, $t$Яка сварка далась вам найважче? Розкажіть, що ви тоді відчували. Без суперечки, хто був правий. Просто щоб партнер зрозумів.$t$, null, null, null),
($t$reset$t$, 23, true, $t$Наш ритуал примирення$t$, $t$Придумайте свій знак примирення після сварки: слово, жест, чашка чаю. Щось, що каже «я все ще з тобою».$t$, null, null, null),
($t$reset$t$, 24, false, $t$Масаж$t$, $t$10 хвилин масажу для кожного. Дотик розслабляє і мирить краще за слова.$t$, null, null, null),
($t$reset$t$, 25, false, $t$Мрія на двох$t$, $t$Чого ви хочете разом цього року? Одна спільна мрія і перший маленький крок до неї.$t$, null, null, null),
($t$reset$t$, 26, true, $t$Що змінилось$t$, $t$Що змінилося за ці дні? Що стало легше? Чесно, навіть якщо зміни маленькі.$t$, null, null, null),
($t$reset$t$, 27, false, $t$Сюрприз$t$, $t$Зробіть партнеру невеликий сюрприз: його улюблений десерт, квіти, записку в кишені.$t$, null, null, null),
($t$reset$t$, 28, true, $t$Правила назавжди$t$, $t$Які правила з цих днів ви хочете залишити назавжди? Запишіть 3–5 і повісьте замість старих.$t$, null, null, null),
($t$reset$t$, 29, true, $t$Побачення-перезапуск$t$, $t$Справжнє побачення: гарний одяг, нове місце, жодних розмов про проблеми. Тільки про вас і майбутнє.$t$, null, null, null),
($t$reset$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях, і це вже багато.

Перечитайте повідомлення з першого дня. Що вдалося? Що візьмете з собою далі?$t$, $t$Якщо складні теми лишилися, це нормально. Сімейний психолог може допомогти пройти їх легше.$t$, null, null),
($t$ne-vbyty$t$, 1, true, $t$Мирна угода$t$, $t$Підпишіть мирну угоду. Кожен пише по 3 пункти, наприклад: «Не будити, якщо я сплю у вихідний», «Не їсти мій останній шматок піци без дозволу».

Підпишіть обидва і повісьте на холодильник. Це ваша конституція на 30 днів.$t$, null, null, null),
($t$ne-vbyty$t$, 2, true, $t$Звіт про шкарпетки$t$, $t$Чесна інвентаризація: кожен рахує, скільки його шкарпеток лежить не там, де треба. Ну і хто переміг?

Переможець (той, у кого менше) обирає вечерю.$t$, null, null, null),
($t$ne-vbyty$t$, 3, true, $t$Битва за ковдру$t$, $t$Розкажіть, хто вночі забирає ковдру. Свідчення обох сторін вислуховуються без перебивань.

Вирок: дві ковдри? Чи хтось просто навчиться ділитися?$t$, null, null, null),
($t$ne-vbyty$t$, 4, true, $t$Карта обов'язків$t$, $t$Складіть список домашніх справ. Кожен ставить біля кожної: 😍 люблю, 😐 нормально, 🤮 ненавиджу.

Розподіліть так, щоб 🤮 у кожного було якнайменше.$t$, null, null, null),
($t$ne-vbyty$t$, 5, false, $t$Тюбик зубної пасти$t$, $t$Вирішальне питання: як правильно вичавлювати пасту? З кінця чи з середини? Кожен має 1 хвилину на аргументи.

Компроміс: два тюбики. Мир дорожчий.$t$, null, null, null),
($t$ne-vbyty$t$, 6, false, $t$Пульт від телевізора$t$, $t$Сьогодні пульт має той, хто першим принесе партнеру чай. Справедливо? Ні. Весело? Так.$t$, null, null, null),
($t$ne-vbyty$t$, 7, true, $t$Що мене дратує (з любов'ю)$t$, $t$Кожен називає одну дрібну звичку партнера, яка дратує. Але обов'язково ще й одну, яку він обожнює.

Тон: як ведучий ток-шоу, а не як прокурор.$t$, null, null, null),
($t$ne-vbyty$t$, 8, false, $t$Хто краще застеляє ліжко$t$, $t$Змагання: кожен застеляє ліжко, а другий ставить оцінку від 1 до 10. Фото до і після обов'язкові.$t$, null, null, null),
($t$ne-vbyty$t$, 9, true, $t$Холодильник: зона конфлікту$t$, $t$Розберіть холодильник разом. Що це за баночка? Чия вона? Скільки їй років?

Знайдіть найстаріший продукт. Його власник миє полиці.$t$, null, null, null),
($t$ne-vbyty$t$, 10, false, $t$Мій ідеальний вечір вдома$t$, $t$Опишіть кожен свій ідеальний вечір вдома. Хтось хоче тиші, хтось компанії, хтось серіал, а хтось ванну. Як поєднати обидва?$t$, null, null, null),
($t$ne-vbyty$t$, 11, false, $t$Кухонний дует$t$, $t$Приготуйте вечерю разом. Правило: кожен може готувати тільки однією рукою, а другу тримати за спиною. Кооперація неминуча.$t$, null, null, null),
($t$ne-vbyty$t$, 12, true, $t$Зона особистого простору$t$, $t$Кожен називає свій «острів»: місце в квартирі, речі або час, які тільки його. Наприклад, крісло, полиця чи 30 хвилин після роботи.

Повага до острова = мир у державі.$t$, null, null, null),
($t$ne-vbyty$t$, 13, false, $t$Шафа: розподіл територій$t$, $t$Хто займає більше місця в шафі? Порахуйте полиці і вішаки. Переможець (той, у кого більше) віддає одну полицю. Або купує новий органайзер.$t$, null, null, null),
($t$ne-vbyty$t$, 14, false, $t$Шум і тиша$t$, $t$Хто голосніше хропе, хто голосніше розмовляє по телефону, хто гримить посудом? Чесний хіт-парад шуму вдома. Посміялися? Тепер домовтеся про «тихі години».$t$, null, null, null),
($t$ne-vbyty$t$, 15, true, $t$Дякую, що ти миєш…$t$, $t$Кожен дякує партнеру за три домашні справи, які той робить. Особливо ті, яких ви навіть не помічаєте.$t$, null, null, null),
($t$ne-vbyty$t$, 16, false, $t$Прибирання на швидкість$t$, $t$Таймер на 15 хвилин. Прибирайте одну кімнату під гучну музику. Хто більше прибере, обирає фільм.$t$, null, null, null),
($t$ne-vbyty$t$, 17, false, $t$Вечір без жодного «а ти»$t$, $t$Цілий вечір не можна казати «а ти» і «ти знову». За кожне порушення 10 віджимань або 1 помита тарілка.$t$, null, null, null),
($t$ne-vbyty$t$, 18, true, $t$Сімейний бюджет без бійки$t$, $t$Скільки ви витрачаєте на продукти, доставку, таксі? Порахуйте разом за останній місяць. Без звинувачень, просто цифри. Один спільний ліміт на тиждень.$t$, null, null, null),
($t$ne-vbyty$t$, 19, false, $t$Хто останній вимикає світло$t$, $t$Ритуал перед сном: хто вимикає світло, перевіряє плиту, зачиняє двері? Розподіліть, щоб не було «я думав(-ла), що ти».$t$, $t$Хто забуде, той завтра несе сміття.$t$, null, null),
($t$ne-vbyty$t$, 20, false, $t$Ремонт дрібниць$t$, $t$Полагодьте разом щось дрібне, що давно дратує. Хто тримає, а хто крутить, вирішує монетка.$t$, null, null, null),
($t$ne-vbyty$t$, 21, true, $t$Що я люблю в нашому домі$t$, $t$Назвіть кожен три речі, які ви любите в вашому спільному житті. «Що ти завжди зустрічаєш мене» теж рахується.$t$, null, null, null),
($t$ne-vbyty$t$, 22, false, $t$Вечеря на підлозі$t$, $t$Сьогодні вечеряєте на підлозі, як на пікніку. Плед, свічки, їжа. Дім став вашим і заслуговує на свято.$t$, null, null, null),
($t$ne-vbyty$t$, 23, false, $t$Ритуал ранку$t$, $t$Хто встає першим? Хто робить каву? Придумайте спільний ранковий ритуал на 5 хвилин, щоб день починався з обіймів, а не з «де мої ключі».$t$, null, null, null),
($t$ne-vbyty$t$, 24, true, $t$День навпаки$t$, $t$Сьогодні міняєтеся домашніми обов'язками. Той, хто зазвичай готує, миє посуд, і навпаки. Зрозуміти одне одного легко: просто попрацюй на чужій посаді.$t$, null, null, null),
($t$ne-vbyty$t$, 25, false, $t$Гості$t$, $t$Як часто ви хочете приймати гостей? Хто з друзів може приходити без попередження? Домовтеся і ніяких сюрпризів.$t$, null, null, null),
($t$ne-vbyty$t$, 26, false, $t$Список «ми вдома»$t$, $t$Складіть список традицій вашого дому: піца в п'ятницю, генеральне прибирання раз на місяць, кава в ліжко в неділю.$t$, null, null, null),
($t$ne-vbyty$t$, 27, true, $t$Наш дім через рік$t$, $t$Що ви хочете змінити вдома за рік? Новий диван, кіт, нова квартира, полиці нарешті повісити?$t$, null, null, null),
($t$ne-vbyty$t$, 28, false, $t$Переглянути угоду$t$, $t$Дістаньте мирну угоду з першого дня. Хто виконав усі пункти? Хто порушував? Додайте нові пункти, приберіть ті, що не працюють.$t$, null, null, null),
($t$ne-vbyty$t$, 29, true, $t$Вечеря при свічках$t$, $t$Ви дожили до кінця, і ніхто не постраждав. Влаштуйте святкову вечерю вдома. Одяг гарний, посуд потім моє той, хто програв найбільше змагань.$t$, null, null, null),
($t$ne-vbyty$t$, 30, true, $t$Фінал$t$, $t$30 днів, і ви все ще разом! Вітаємо, це перемога.

Кожен вручає партнеру «медаль» з паперу: «За найкращу каву», «За терпіння до шкарпеток». Повісьте на холодильник поруч з угодою.$t$, null, null, null),
($t$posud$t$, 1, true, $t$Таблиця рахунку$t$, $t$Почнімо! Намалюйте таблицю рахунку на папері і повісьте на холодильник. Дві колонки, ваші імена, 30 рядків.

Перша гра: камінь-ножиці-папір до трьох перемог. Переможець отримує 1 бал.$t$, $t$Правило на весь місяць: програвший тижня миє посуд наступний тиждень. Переможець тижня обирає фільм.$t$, null, null),
($t$posud$t$, 2, true, $t$Вікторина про мене$t$, $t$Кожен пише 5 запитань про себе: улюблений колір, перша вчителька, найгірша страва. Хто більше відповість правильно про партнера, отримує бал.$t$, null, null, null),
($t$posud$t$, 3, true, $t$Паперовий літачок$t$, $t$Кожен робить паперовий літачок. Три спроби. Чий полетить найдалі, той отримує бал.

Суперечки щодо техніки складання не приймаються.$t$, null, null, null),
($t$posud$t$, 4, false, $t$Крокодил$t$, $t$Кожен показує 5 слів без звуків, другий вгадує. Хто вгадає більше за 2 хвилини, отримує бал.$t$, $t$Слова для партнера загадуйте ви. Можна підступні.$t$, null, null),
($t$posud$t$, 5, false, $t$Бутерброд на швидкість$t$, $t$Хто зробить найкрасивіший бутерброд за 3 хвилини? Оцінює третя сторона: сусід, мама по відео, кіт.$t$, null, null, null),
($t$posud$t$, 6, true, $t$Не засмійся$t$, $t$Сідайте навпроти і дивіться одне одному в очі. Один намагається розсмішити, другий тримається. Потім навпаки. Хто протримається довше, отримує бал.$t$, null, null, null),
($t$posud$t$, 7, false, $t$Підсумки тижня$t$, $t$Порахуйте бали за тиждень. Переможець обирає фільм на вечір. Переможений… ну, ви знаєте, де раковина.

Бонусна гра: хто швидше помиє 5 тарілок без бою, отримує ще бал.$t$, null, null, null),
($t$posud$t$, 8, false, $t$Угадай пісню$t$, $t$По черзі вмикайте пісні по 5 секунд. Хто швидше назве виконавця, отримує бал. 10 раундів.$t$, null, null, null),
($t$posud$t$, 9, true, $t$Балансування$t$, $t$Хто довше простоїть на одній нозі із заплющеними очима? Три спроби, найкраща рахується.$t$, null, null, null),
($t$posud$t$, 10, false, $t$Пам'ять$t$, $t$Один кладе на стіл 15 речей, другий дивиться 30 секунд. Потім одну річ прибирають. Яку? Хто вгадає більше з 5 разів, отримує бал.$t$, null, null, null),
($t$posud$t$, 11, true, $t$Малюнок наосліп$t$, $t$Обидва малюєте портрет одне одного із заплющеними очима. Хто намалює смішніше, обирає третя сторона або голосування в чаті друзів.$t$, null, null, null),
($t$posud$t$, 12, false, $t$Шашки або шахи$t$, $t$Одна партія в шашки, шахи, нарди або будь-яку настолку, яка є вдома. Переможець отримує бал.$t$, null, null, null),
($t$posud$t$, 13, false, $t$Слова на букву$t$, $t$Таймер на 1 хвилину. Називайте по черзі слова на одну букву. Хто перший замовкне або повториться, програв.$t$, null, null, null),
($t$posud$t$, 14, true, $t$Підсумки другого тижня$t$, $t$Рахуємо бали. Переможець обирає фільм, переможений бере губку. Зробіть фото таблиці для історії.$t$, null, null, null),
($t$posud$t$, 15, false, $t$Найгірший жарт$t$, $t$Кожен розповідає 3 найгірші жарти. Хто перший засміється з жарту партнера, віддає бал.$t$, null, null, null),
($t$posud$t$, 16, false, $t$Шкарпетки в кошик$t$, $t$Скрутіть 10 пар шкарпеток у клубки. Кидайте в кошик з 3 метрів. Хто більше влучить, отримує бал.$t$, null, null, null),
($t$posud$t$, 17, true, $t$Кулінарний батл$t$, $t$Кожен готує одну просту страву з однакових продуктів. Оцінюєте наосліп. Найсмачніше отримує бал.$t$, null, null, null),
($t$posud$t$, 18, false, $t$Чесно чи ні$t$, $t$Кожен розповідає 3 історії про себе: дві правдиві, одна вигадана. Хто вгадає більше вигадок партнера, отримує бал.$t$, null, null, null),
($t$posud$t$, 19, false, $t$Віджимання$t$, $t$Хто більше віджиметься (або присяде) за 1 хвилину. Фора дозволена, якщо домовитеся заздалегідь.$t$, null, null, null),
($t$posud$t$, 20, true, $t$Пазл на швидкість$t$, $t$Знайдіть пазл або розріжте стару листівку на 12 частин. Хто швидше збере, отримує бал.$t$, null, null, null),
($t$posud$t$, 21, false, $t$Підсумки третього тижня$t$, $t$Рахуємо бали. Хто веде в загальному заліку? Хто вже тиждень миє посуд і хоче реваншу?$t$, null, null, null),
($t$posud$t$, 22, false, $t$Вгадай по запаху$t$, $t$Один закриває очі, другий дає понюхати 5 продуктів з кухні. Скільки вгадав? Потім навпаки.$t$, null, null, null),
($t$posud$t$, 23, true, $t$Вежа зі всього$t$, $t$Хто побудує найвищу вежу з речей на кухні за 2 хвилини? Чашки, коробки, книжки. Вежа має простояти 10 секунд.$t$, null, null, null),
($t$posud$t$, 24, false, $t$Дуель компліментів$t$, $t$По черзі кажіть одне одному компліменти. Хто перший замовкне на 5 секунд, програв. Тут виграють обидва, але бал отримує тільки один 🙂$t$, null, null, null),
($t$posud$t$, 25, false, $t$Цукерки палочками$t$, $t$Хто перекладе більше цукерок, горошин або макаронин палочками з тарілки на тарілку за хвилину?$t$, null, null, null),
($t$posud$t$, 26, true, $t$Вікторина про нас$t$, $t$Кожен пише 5 запитань про ваші стосунки: де було перше побачення, що ти подарував(-ла) мені на перший день народження. Хто знає більше?$t$, null, null, null),
($t$posud$t$, 27, false, $t$Танцювальна битва$t$, $t$Увімкніть пісню. Кожен танцює 30 секунд соло. Переможця визначає хтось третій, хоча б по відеодзвінку.$t$, null, null, null),
($t$posud$t$, 28, true, $t$Підсумки четвертого тижня$t$, $t$Рахуємо бали. Залишилося два дні. Хто відстає, має шанс усе змінити.$t$, null, null, null),
($t$posud$t$, 29, true, $t$Півфінал: подвійні бали$t$, $t$Сьогодні гру обирає той, хто відстає. Переможець отримує 2 бали.$t$, null, null, null),
($t$posud$t$, 30, true, $t$Фінальна битва$t$, $t$Фінал! Три раунди: камінь-ножиці-папір, вікторина з 5 запитань про партнера і змагання «не засмійся». Кожен раунд 3 бали.

Чемпіон місяця обирає ресторан. Програвший платить. І миє посуд ще тиждень 🏆$t$, null, null, null),
($t$kryndzh$t$, 1, true, $t$Кринж-клятва$t$, $t$Покладіть руку на серце (або на піцу) і урочисто пообіцяйте: «Протягом 30 днів я не відмовлятимуся від жодного дивного завдання».

Запишіть клятву на відео. Покажете онукам.$t$, null, null, null),
($t$kryndzh$t$, 2, true, $t$Вечеря без приборів$t$, $t$Сьогодні вечеряєте тільки руками. Навіть суп. Ну, суп можна пити з чашки.

Серветки дозволені. Гідність — ні.$t$, null, null, null),
($t$kryndzh$t$, 3, true, $t$Розмова тільки питаннями$t$, $t$30 хвилин розмовляєте тільки питаннями. «Як день?» — «А чого ти питаєш?» — «А чому ти відповідаєш питанням?»

Хто зірветься на звичайне речення, робить партнеру чай.$t$, null, null, null),
($t$kryndzh$t$, 4, false, $t$Акценти$t$, $t$Цілу вечерю розмовляйте з вигаданим акцентом. Французьким, британським, грузинським, піратським. Ролі не виходити.$t$, null, null, null),
($t$kryndzh$t$, 5, true, $t$Побачення в образі$t$, $t$Вигадайте собі персонажів: імена, професії, історії. Сьогодні ви бачитеся вперше в цих ролях.

«Привіт, я Жорж, дегустатор гірчиці». Тримайтеся до кінця вечора.$t$, null, null, null),
($t$kryndzh$t$, 6, false, $t$Мода навпаки$t$, $t$Кожен вибирає партнеру образ із власного гардеробу. Ходіть у ньому весь вечір. Фото обов'язкове.$t$, null, null, null),
($t$kryndzh$t$, 7, false, $t$Повільний танець під швидку пісню$t$, $t$Увімкніть найшвидшу пісню, яку знайдете, і танцюйте під неї повільний романтичний танець. Серйозно. З поглядами.$t$, null, null, null),
($t$kryndzh$t$, 8, true, $t$Макіяж наосліп$t$, $t$Кожен робить партнеру макіяж із заплющеними очима. Помада, тіні, стрілки. Потім фото і жодного стирання 10 хвилин.$t$, $t$Косметику можна дешеву. Або ручки, які легко змиваються.$t$, null, null),
($t$kryndzh$t$, 9, false, $t$Вірш про партнера$t$, $t$Кожен пише вірш про партнера на 8 рядків. Римувати «кохаю» з «тролейбусом» дозволено. Прочитайте з виразом, стоячи на стільці.$t$, null, null, null),
($t$kryndzh$t$, 10, false, $t$Ресторан удома$t$, $t$Один кухар, другий офіціант. Офіціант обслуговує з надмірною офіційністю і називає страви вигаданими французькими назвами. Потім міняєтеся.$t$, null, null, null),
($t$kryndzh$t$, 11, true, $t$Пантоміма вечора$t$, $t$Протягом години спілкуєтеся без слів. Тільки жести. Спробуйте домовитися, що замовити на вечерю.$t$, null, null, null),
($t$kryndzh$t$, 12, false, $t$Портрет ногою$t$, $t$Намалюйте портрет одне одного, тримаючи олівець пальцями ноги. Повісьте шедеври на видне місце на тиждень.$t$, null, null, null),
($t$kryndzh$t$, 13, false, $t$Караоке без музики$t$, $t$Кожен співає пісню без мінусовки, з повною віддачею. Як на фіналі «Євробачення». Партнер аплодує стоячи.$t$, null, null, null),
($t$kryndzh$t$, 14, true, $t$Пікнік у ванній$t$, $t$Влаштуйте пікнік у ванній кімнаті. Плед у ванну, бутерброди, свічки. Чому? Тому що ніхто так не робить.$t$, null, null, null),
($t$kryndzh$t$, 15, false, $t$Прогулянка задом наперед$t$, $t$Пройдіть 100 кроків задом наперед, тримаючись за руки. Подумайте, що думають перехожі. Помахайте їм.$t$, null, null, null),
($t$kryndzh$t$, 16, false, $t$Інтерв'ю зірки$t$, $t$Один — зірка, другий — пафосний журналіст. Інтерв'ю на камеру 5 хвилин. «Розкажіть, як ви досягли такого успіху в митті посуду?»$t$, null, null, null),
($t$kryndzh$t$, 17, true, $t$Обмін голосами$t$, $t$Ввечері кожен говорить як партнер: його слівцями, інтонаціями, жестами. Хто кого краще пародіює? Не ображатися!$t$, null, null, null),
($t$kryndzh$t$, 18, false, $t$Фото як у 2007$t$, $t$Зробіть фото в стилі 2007 року: селфі зверху, губки бантиком, знак «піс», підпис з помилками. Обов'язково поставте на заставку на день.$t$, null, null, null),
($t$kryndzh$t$, 19, false, $t$Вечеря навпаки$t$, $t$Почніть вечерю з десерту, потім основна страва, наприкінці салат. І говоріть «на добраніч» замість «привіт».$t$, null, null, null),
($t$kryndzh$t$, 20, true, $t$Серенада$t$, $t$Кожен виконує серенаду для партнера: під вікном, на балконі або з-за дверей ванної. Можна з каструлею замість гітари.$t$, null, null, null),
($t$kryndzh$t$, 21, false, $t$Нові імена$t$, $t$Цілий день називайте одне одного найдивнішими ніжними прізвиськами: «мій пиріжечку з капустою», «моя королево мікрохвильовки».$t$, null, null, null),
($t$kryndzh$t$, 22, false, $t$Мовчазне кіно$t$, $t$Подивіться фільм без звуку і озвучте героїв самі. Чим абсурдніше, тим краще.$t$, null, null, null),
($t$kryndzh$t$, 23, true, $t$Кринж-фотосесія$t$, $t$Фотосесія в стилі весільних фото 90-х: романтичні пози, серце руками, погляд у далечінь. Мінімум 10 кадрів.$t$, null, null, null),
($t$kryndzh$t$, 24, false, $t$Квест «Знайди шкарпетку»$t$, $t$Сховайте одне одному по 5 шкарпеток у квартирі. Хто швидше знайде всі, отримує право на масаж.$t$, null, null, null),
($t$kryndzh$t$, 25, false, $t$Лист від імені кота$t$, $t$Напишіть одне одному любовний лист від імені вашого кота, собаки або кімнатної рослини. З помилками і претензіями.$t$, null, null, null),
($t$kryndzh$t$, 26, true, $t$Дегустація дивного$t$, $t$Кожен купує для партнера найдивніший продукт у магазині. Куштуєте разом і ставите оцінки з серйозним виглядом експерта.$t$, null, null, null),
($t$kryndzh$t$, 27, false, $t$Прогноз погоди$t$, $t$Знімайте прогноз погоди для вашої квартири. «На кухні очікується спека, у ванній туман, біля холодильника шквальний голод».$t$, null, null, null),
($t$kryndzh$t$, 28, true, $t$Церемонія нагородження$t$, $t$Влаштуйте церемонію «Кринж-Оскар»: найкращий кринж-момент цих днів, найгірший вірш, найкращий акцент. Промови переможців обов'язкові.$t$, null, null, null),
($t$kryndzh$t$, 29, true, $t$Нормальне побачення$t$, $t$Сюрприз: сьогодні звичайне, навіть романтичне побачення. Свічки, гарний одяг, нормальна розмова.

Подивіться, наскільки дивно це тепер відчувається 🙂$t$, null, null, null),
($t$kryndzh$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь кринж!

Подивіться відео клятви з першого дня. Зберіть усі фото в один альбом і назвіть його. Це найкращий доказ того, що з вами не нудно.$t$, null, null, null),
($t$pikantnyi$t$, 1, true, $t$Правила гри$t$, $t$Перед стартом домовтеся: будь-яке завдання можна пропустити або змінити словом-стопом. Виберіть його разом, наприклад «ананас».

А тепер напишіть одне одному: що тебе в мені найбільше приваблює?$t$, null, null, null),
($t$pikantnyi$t$, 2, true, $t$Флірт у повідомленнях$t$, $t$Протягом дня обмінюйтеся повідомленнями, ніби ви тільки познайомилися і ще не були разом. Флірт, натяки, компліменти.

Зустріч увечері — як перше побачення.$t$, null, null, null),
($t$pikantnyi$t$, 3, false, $t$Погляд$t$, $t$Сядьте навпроти і 3 хвилини дивіться одне одному в очі без слів. Помітьте, що відчуваєте. Сміятися можна, відводити погляд — ні.$t$, null, null, null),
($t$pikantnyi$t$, 4, true, $t$Масаж зі свічками$t$, $t$Приглушене світло, свічки, олія або крем. 15 хвилин масажу для кожного. Той, кому роблять, підказує, як приємніше.$t$, null, null, null),
($t$pikantnyi$t$, 5, false, $t$Що мене заводить$t$, $t$Кожен називає три речі в партнері, які його заводять. Не обов'язково про тіло: голос, сміх, руки, як ти дивишся.$t$, null, null, null),
($t$pikantnyi$t$, 6, true, $t$Танець для одного глядача$t$, $t$Кожен танцює для партнера під одну пісню. Глядач сидить і не торкається. Сміливість на ваш розсуд.$t$, null, null, null),
($t$pikantnyi$t$, 7, false, $t$Записка з натяком$t$, $t$Залиште партнеру записку з натяком на вечір. Туди, де він знайде її вдень: у кишені, в сумці, на дзеркалі.$t$, null, null, null),
($t$pikantnyi$t$, 8, true, $t$Побачення як незнайомці$t$, $t$Домовтеся зустрітися в барі чи кав'ярні, ніби ви незнайомці. Один підходить і знайомиться. Ролі тримайте весь вечір.$t$, null, null, null),
($t$pikantnyi$t$, 9, false, $t$Пов'язка на очі$t$, $t$Один із зав'язаними очима. Другий торкається його рук, шиї, плечей різними предметами: пір'ям, шовком, кубиком льоду. Потім міняєтеся.$t$, null, null, null),
($t$pikantnyi$t$, 10, false, $t$Ванна для двох$t$, $t$Ванна або душ удвох. Свічки, музика, піна. Нікуди не поспішайте.$t$, null, null, null),
($t$pikantnyi$t$, 11, true, $t$Відверті запитання$t$, $t$По черзі:

• Коли ти найбільше мене хотів(-ла)?
• Що тобі найбільше подобається, коли я…?
• Про що ти фантазуєш, але не казав(-ла)?

Можна пропустити будь-яке.$t$, null, null, null),
($t$pikantnyi$t$, 12, false, $t$Дрескод$t$, $t$Сьогодні кожен вибирає для партнера, що вдягнути на вечір вдома. Можна гарну білизну, можна сорочку на голе тіло.$t$, null, null, null),
($t$pikantnyi$t$, 13, false, $t$Поцілунки$t$, $t$10 хвилин тільки поцілунків. Більше нічого. Не поспішайте, згадайте, як цілувалися на початку.$t$, null, null, null),
($t$pikantnyi$t$, 14, true, $t$Гра в кубики$t$, $t$Напишіть на 6 папірцях частини тіла, на інших 6 дії: поцілувати, погладити, легенько вкусити, прошепотіти. Тягніть по папірцю з кожної купки по черзі.$t$, null, null, null),
($t$pikantnyi$t$, 15, false, $t$Повільна вечеря$t$, $t$Вечеря, де ви годуєте одне одного. Полуниця, шоколад, виноград. Руками.$t$, null, null, null),
($t$pikantnyi$t$, 16, false, $t$Голосове з натяком$t$, $t$Запишіть партнеру голосове повідомлення: що ти хочеш з ним зробити сьогодні ввечері. Відправте вдень, коли він на роботі.$t$, null, null, null),
($t$pikantnyi$t$, 17, true, $t$Список бажань$t$, $t$Кожен пише 5 речей, які хотів би спробувати. Обміняйтеся і позначте: ✅ так, 🤔 може, ❌ ні. Збіги — ваш план на найближчі вечори.$t$, null, null, null),
($t$pikantnyi$t$, 18, false, $t$Нова кімната$t$, $t$Сьогодні все відбувається не в спальні. Вітальня, кухня, балкон з пледом: вирішуйте самі.$t$, null, null, null),
($t$pikantnyi$t$, 19, false, $t$Повільний роздяг$t$, $t$По одній речі за раз. Між кожною — поцілунок або комплімент. Не поспішайте.$t$, null, null, null),
($t$pikantnyi$t$, 20, true, $t$Твоя ніч$t$, $t$Сьогодні вечір повністю присвячений одному з вас: усе, як він хоче. Хто перший — вирішує монетка. Другому дістанеться наступний вечір, який ви оберете.$t$, null, null, null),
($t$pikantnyi$t$, 21, false, $t$Моя ніч$t$, $t$Сьогодні вечір присвячений тому, хто вчора дарував. Усе, як хоче він.$t$, null, null, null),
($t$pikantnyi$t$, 22, false, $t$Шепіт$t$, $t$Цілий вечір розмовляйте тільки пошепки, на вухо. Навіть про звичайне.$t$, null, null, null),
($t$pikantnyi$t$, 23, true, $t$Готель удома$t$, $t$Перетворіть спальню на номер готелю: свіжа білизна, рушники, шоколадка на подушці, «не турбувати» на дверях. Сьогодні ви в подорожі.$t$, null, null, null),
($t$pikantnyi$t$, 24, false, $t$Комплімент тілу$t$, $t$Кожен називає п'ять улюблених місць на тілі партнера і пояснює чому. Можна показати.$t$, null, null, null),
($t$pikantnyi$t$, 25, false, $t$Фотосесія для двох$t$, $t$Зробіть красиві чуттєві фото одне одного. Тільки для вас і на ваш розсуд. Не залишайте їх у хмарі, якщо не хочете.$t$, null, null, null),
($t$pikantnyi$t$, 26, true, $t$Таймер$t$, $t$Поставте таймер на 15 хвилин. До сигналу можна тільки торкатися і цілуватися. Що буде після сигналу — вирішуйте самі.$t$, null, null, null),
($t$pikantnyi$t$, 27, false, $t$Новий ранок$t$, $t$Розбудіть партнера завтра так, як ніколи не будили. Ніжно, гаряче або з кавою в ліжко — на ваш вибір.$t$, null, null, null),
($t$pikantnyi$t$, 28, true, $t$Фантазія$t$, $t$Поверніться до списку бажань з дня 17. Виберіть одне «так» від кожного і здійсніть.$t$, null, null, null),
($t$pikantnyi$t$, 29, true, $t$Вечір без поспіху$t$, $t$Цілий вечір тільки для вас двох: телефони вимкнені, двері зачинені, нікуди не треба. Свічки, музика, ніжність.$t$, null, null, null),
($t$pikantnyi$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях 🔥

Скажіть одне одному, яке завдання запам'яталося найбільше. І що з цього ви хочете повторювати завжди.$t$, null, null, null),
($t$vidstan$t$, 1, true, $t$Відлік почався$t$, $t$Напишіть одне одному повідомлення: за чим ти найбільше сумуєш, коли ми не поруч?

Збережіть. Наприкінці перечитаєте.$t$, null, null, null),
($t$vidstan$t$, 2, true, $t$Вечеря по відео$t$, $t$Домовтеся про час і приготуйте однакову страву кожен у себе. Повечеряйте разом по відеодзвінку, телефон поставте навпроти, ніби за одним столом.$t$, $t$Виберіть страву, продукти для якої легко знайти в обох містах.$t$, null, null),
($t$vidstan$t$, 3, false, $t$Вид з мого вікна$t$, $t$Надішліть одне одному фото з вікна прямо зараз. Розкажіть, що там відбувається зазвичай: хто гуляє з собакою, де ваша кав'ярня.$t$, null, null, null),
($t$vidstan$t$, 4, true, $t$Аудіолист$t$, $t$Запишіть партнеру голосове на 2–3 хвилини: опишіть ваш ідеальний день разом, від пробудження до ночі.$t$, null, null, null),
($t$vidstan$t$, 5, false, $t$Фільм синхронно$t$, $t$Увімкніть один фільм одночасно: рахуєте «три, два, один, старт». Переписуйтеся або будьте на дзвінку під час перегляду.$t$, null, null, null),
($t$vidstan$t$, 6, true, $t$Мій день у 10 фото$t$, $t$Протягом дня надішліть партнеру 10 фото свого звичайного дня: сніданок, дорога, робочий стіл, вечір. Щоб він був поруч хоча б так.$t$, null, null, null),
($t$vidstan$t$, 7, true, $t$Посилка-сюрприз$t$, $t$Відправте партнеру невелику посилку: смаколик із вашого міста, записку, щось, що пахне вами. Можна поштою, кур'єром або через знайомих.$t$, null, null, null),
($t$vidstan$t$, 8, false, $t$Спільний плейлист$t$, $t$Створіть спільний плейлист. Кожен додає 5 пісень, які нагадують про партнера. Слухайте його, коли сумуєте.$t$, null, null, null),
($t$vidstan$t$, 9, false, $t$Гра у 20 запитань$t$, $t$Один загадує предмет, людину чи місце з вашого спільного життя. Другий вгадує запитаннями «так/ні». Максимум 20 запитань.$t$, null, null, null),
($t$vidstan$t$, 10, true, $t$Прогулянка по відео$t$, $t$Вийдіть погуляти одночасно, кожен у своєму місті. Будьте на відеодзвінку і показуйте одне одному, що бачите.$t$, $t$Навушники дуже допомагають.$t$, null, null),
($t$vidstan$t$, 11, false, $t$Лист від руки$t$, $t$Напишіть справжній лист від руки. Сфотографуйте і надішліть, а оригінал відправте поштою або віддасте при зустрічі.$t$, null, null, null),
($t$vidstan$t$, 12, false, $t$Однаковий десерт$t$, $t$Купіть кожен однаковий десерт або цукерки. Їжте разом на дзвінку і обговорюйте смак, як професійні дегустатори.$t$, null, null, null),
($t$vidstan$t$, 13, true, $t$Плани на зустріч$t$, $t$Сплануйте наступну зустріч до дрібниць: що ви робитимете першу годину, перший вечір, куди підете. Запишіть план у спільну нотатку.$t$, null, null, null),
($t$vidstan$t$, 14, false, $t$Засинаємо разом$t$, $t$Залиште дзвінок увімкненим, поки засинаєте. Можна мовчати, можна шепотіти. Просто чути дихання поруч.$t$, null, null, null),
($t$vidstan$t$, 15, false, $t$Фото з минулого$t$, $t$Надішліть одне одному три найулюбленіші ваші спільні фото. Розкажіть, що ви пам'ятаєте про той день.$t$, null, null, null),
($t$vidstan$t$, 16, true, $t$Відверто про відстань$t$, $t$Що для тебе найважче на відстані? А що, як не дивно, стало краще? Чим я можу допомогти, щоб тобі було легше?$t$, null, null, null),
($t$vidstan$t$, 17, false, $t$Онлайн-гра$t$, $t$Зіграйте разом у будь-яку онлайн-гру: шахи, слова, вікторину чи щось у телефоні. Програвший співає пісню на дзвінку.$t$, null, null, null),
($t$vidstan$t$, 18, false, $t$Доставка-сюрприз$t$, $t$Замовте партнеру доставку їжі або квітів у його місто. Не попереджайте.$t$, null, null, null),
($t$vidstan$t$, 19, true, $t$Ранок разом$t$, $t$Завтра зранку зідзвоніться відразу після пробудження. Кава разом, хоч і на відстані.$t$, null, null, null),
($t$vidstan$t$, 20, false, $t$Книга на двох$t$, $t$Виберіть коротку книгу або оповідання. Читайте одночасно і обговорюйте розділ за розділом. Або читайте одне одному вголос по черзі.$t$, null, null, null),
($t$vidstan$t$, 21, false, $t$Скриншоти серця$t$, $t$Знайдіть у вашому листуванні три повідомлення, які вам найбільше запам'яталися. Надішліть скриншоти партнеру.$t$, null, null, null),
($t$vidstan$t$, 22, true, $t$Твоє місто моїми очима$t$, $t$Розкажіть партнеру про три місця у своєму місті, куди ви поведете його, коли він приїде. Надішліть фото.$t$, null, null, null),
($t$vidstan$t$, 23, false, $t$Дзвінок без приводу$t$, $t$Зателефонуйте посеред дня на 2 хвилини, просто щоб сказати, що думаєте про нього.$t$, null, null, null),
($t$vidstan$t$, 24, false, $t$Відеотур$t$, $t$Проведіть партнеру відеотур по своїй квартирі. Покажіть те, чого він ще не бачив: шафу, полицю з дрібницями, улюблену чашку.$t$, null, null, null),
($t$vidstan$t$, 25, true, $t$Наше майбутнє разом$t$, $t$Коли відстань закінчиться? Де ви хочете жити разом? Що буде першим вашим спільним днем без «до побачення»?$t$, null, null, null),
($t$vidstan$t$, 26, false, $t$Однакова річ$t$, $t$Купіть собі однакові дрібниці: браслети, чашки, брелоки. Щоб щодня тримати в руках те, що є і в партнера.$t$, null, null, null),
($t$vidstan$t$, 27, false, $t$Ти поруч, коли…$t$, $t$Напишіть партнеру: у які моменти дня ти найбільше відчуваєш, що я поруч, навіть на відстані?$t$, null, null, null),
($t$vidstan$t$, 28, true, $t$Список «коли будемо разом»$t$, $t$Складіть список із 20 дрібниць, які ви зробите, коли будете разом: від «обійматися 10 хвилин» до «готувати разом сніданок».$t$, null, null, null),
($t$vidstan$t$, 29, true, $t$Святковий вечір по відео$t$, $t$Влаштуйте святковий вечір по відеодзвінку: гарний одяг, свічки, келих. Ніби це ваше справжнє побачення.$t$, null, null, null),
($t$vidstan$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях, і відстань виявилась меншою, ніж здавалось.

Перечитайте повідомлення з першого дня. А тепер напишіть одне одному, що ви зробите першим, коли зустрінетесь.$t$, null, null, null),
($t$chekaiu$t$, 1, true, $t$Як це працює$t$, $t$Ці завдання не потребують бути на зв'язку щодня. Кожен виконує свою частину, коли може, і надсилає, коли з'явиться зв'язок. Пропущений день чекатиме.

Перше завдання: напишіть одне одному одне речення, яке хочете, щоб партнер пам'ятав у важкий момент.$t$, $t$Важливо: не надсилайте фото чи деталі, з яких можна зрозуміти, де перебуває той, хто служить.$t$, null, null),
($t$chekaiu$t$, 2, true, $t$Спогад про нас$t$, $t$Напишіть партнеру один спогад про вас двох, від якого вам тепло. Коротко, кілька речень. Він прочитає, коли зможе.$t$, null, null, null),
($t$chekaiu$t$, 3, true, $t$Голос$t$, $t$Запишіть коротке голосове на хвилину: просто розкажіть про свій день або побажайте доброї ночі. Голос тримає краще за текст.

Якщо записати складно, достатньо одного слова.$t$, null, null, null),
($t$chekaiu$t$, 4, false, $t$Фото з дому$t$, $t$Той, хто вдома, надсилає фото того, що чекає: улюблена чашка, ваш куточок, кіт на дивані. Нагадування, куди повертатися.$t$, null, null, null),
($t$chekaiu$t$, 5, false, $t$Що я роблю для себе$t$, $t$Той, хто вдома: зробіть сьогодні щось для себе і розкажіть про це партнеру. Йому спокійніше, коли він знає, що ви дбаєте про себе.$t$, null, null, null),
($t$chekaiu$t$, 6, true, $t$План на «після»$t$, $t$Почніть спільний список «Коли ти повернешся». Перший пункт пише кожен. Додаватимете до нього весь цей час.$t$, null, null, null),
($t$chekaiu$t$, 7, false, $t$Пісня$t$, $t$Надішліть одне одному пісню, яка нагадує про вас. Без пояснень або з одним реченням.$t$, null, null, null),
($t$chekaiu$t$, 8, false, $t$Лист від руки$t$, $t$Напишіть паперовий лист. Його можна передати з посилкою, з волонтерами або віддати при зустрічі. Головне, що він буде.$t$, null, null, null),
($t$chekaiu$t$, 9, true, $t$Одне слово$t$, $t$Сьогодні завдання на 10 секунд: надішліть одне одному одне слово, яке описує ваші почуття зараз. Без пояснень.$t$, null, null, null),
($t$chekaiu$t$, 10, true, $t$Як ти, насправді$t$, $t$Коли буде можливість поговорити, запитайте: «Як ти насправді?» І просто вислухайте, без порад і без «тримайся».$t$, null, null, null),
($t$chekaiu$t$, 11, false, $t$Смаколик у посилку$t$, $t$Той, хто вдома, додає в наступну посилку щось особливе: домашнє печиво, улюблені цукерки, записку з малюнком.$t$, null, null, null),
($t$chekaiu$t$, 12, true, $t$Перше, що ми зробимо$t$, $t$Допишіть у список «Коли ти повернешся» те, що ви зробите в перший день. Деталізуйте: який сніданок, куди підете, що одягнете.$t$, null, null, null),
($t$chekaiu$t$, 13, false, $t$Наше фото$t$, $t$Виберіть ваше улюблене спільне фото і поставте на заставку. Надішліть партнеру, яке обрали.$t$, null, null, null),
($t$chekaiu$t$, 14, false, $t$Смішне$t$, $t$Надішліть партнеру щось смішне: мем, історію з дня, кумедне фото кота. Посміятися разом теж близькість.$t$, null, null, null),
($t$chekaiu$t$, 15, true, $t$Тримаюся завдяки тобі$t$, $t$Напишіть партнеру, що допомагає вам триматися. Яка його фраза, звичка чи спогад.$t$, null, null, null),
($t$chekaiu$t$, 16, false, $t$Поїздка мрії$t$, $t$Куди ви поїдете вдвох, коли все закінчиться? Опишіть цю поїздку: море чи гори, скільки днів, що їсти.$t$, null, null, null),
($t$chekaiu$t$, 17, false, $t$Аудіоказка$t$, $t$Той, хто вдома, записує аудіо: прочитайте уривок улюбленої книги або вигадайте коротку історію про вас двох. Для вечорів, коли важко заснути.$t$, null, null, null),
($t$chekaiu$t$, 18, true, $t$Дякую$t$, $t$Напишіть партнеру три речі, за які ви вдячні йому саме зараз. Для того, хто служить, і для того, хто чекає, — обидва роблять дуже багато.$t$, null, null, null),
($t$chekaiu$t$, 19, false, $t$Новини з дому$t$, $t$Той, хто вдома, розповідає маленькі новини: що нового у друзів, хто що сказав, як там рідні. Звичайне життя, яке чекає.$t$, null, null, null),
($t$chekaiu$t$, 20, false, $t$Ти мені снився(-лась)$t$, $t$Розкажіть партнеру будь-який сон чи мрію про нього. Або вигадайте, який сон хотіли б побачити разом.$t$, null, null, null),
($t$chekaiu$t$, 21, true, $t$Наш дім$t$, $t$Яким буде ваш дім через кілька років? Що на кухні, хто в ньому живе, що видно з вікна?$t$, null, null, null),
($t$chekaiu$t$, 22, false, $t$Пишаюся тобою$t$, $t$Напишіть, чим ви пишаєтеся в партнері. Не тільки службою, а й тим, яка він людина.$t$, null, null, null),
($t$chekaiu$t$, 23, false, $t$Моя турбота про себе$t$, $t$Обидва: напишіть, що ви сьогодні зробили для себе. Поспали, поїли, подзвонили другу. Обіцяйте одне одному дбати про себе.$t$, null, null, null),
($t$chekaiu$t$, 24, true, $t$Наш знак$t$, $t$Придумайте свій знак: слово чи емодзі, що означає «я думаю про тебе, все гаразд». Його можна надіслати за секунду навіть у найважчий день.$t$, null, null, null),
($t$chekaiu$t$, 25, false, $t$Список із 10 дрібниць$t$, $t$Напишіть 10 дрібниць, які ви любите в партнері. Його сміх, як він п'є каву, як говорить уві сні.$t$, null, null, null),
($t$chekaiu$t$, 26, false, $t$Що ти відчув(-ла), коли…$t$, $t$Згадайте разом найщасливіший день, який ви провели вдвох. Що кожен відчував тоді? Опишіть кількома реченнями.$t$, null, null, null),
($t$chekaiu$t$, 27, true, $t$Обіцянка на «після»$t$, $t$Пообіцяйте одне одному одну річ на «після». Не велику, а справжню: «щонеділі сніданок у ліжко», «навчимося танцювати».$t$, null, null, null),
($t$chekaiu$t$, 28, false, $t$Голос на заставку$t$, $t$Запишіть голосове, яке партнер слухатиме, коли сумно. Скажіть усе, що хочеться, щоб він чув.$t$, null, null, null),
($t$chekaiu$t$, 29, true, $t$Перечитати список$t$, $t$Перечитайте ваш список «Коли ти повернешся». Скільки там пунктів? Додайте ще по одному.$t$, null, null, null),
($t$chekaiu$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях разом, навіть на відстані.

Перечитайте повідомлення з першого дня. І напишіть одне одному, що чекає вас попереду: «Я чекаю тебе. Ми впораємося».$t$, $t$Якщо стає важко, це нормально. Поговоріть із психологом: для військових і їхніх родин є безкоштовна підтримка.$t$, null, null),
($t$dlia-sebe$t$, 1, true, $t$Лист собі$t$, $t$Напишіть собі короткого листа: чого ви хочете від цих днів? Більше відпочинку, тиші, радості, сил?

Збережіть. Наприкінці перечитаєте.$t$, null, null, null),
($t$dlia-sebe$t$, 2, false, $t$Склянка води і вікно$t$, $t$Зранку, до телефону, випийте склянку води біля вікна. Подивіться, яка сьогодні погода і яке небо. Дві хвилини тільки для себе.$t$, null, null, null),
($t$dlia-sebe$t$, 3, true, $t$Прогулянка без навушників$t$, $t$20 хвилин прогулянки без навушників і телефону в руці. Помічайте звуки, запахи, людей. Голова дякуватиме.$t$, null, null, null),
($t$dlia-sebe$t$, 4, false, $t$Улюблена страва дитинства$t$, $t$Приготуйте або купіть те, що любили в дитинстві: млинці, вареники, какао з пінкою. Їжте повільно і без екрана.$t$, null, null, null),
($t$dlia-sebe$t$, 5, true, $t$Три добрі речі$t$, $t$Перед сном запишіть три хороші речі, які сталися сьогодні. Навіть зовсім дрібні: «смачна кава», «ніхто не дзвонив».$t$, null, null, null),
($t$dlia-sebe$t$, 6, false, $t$Квіти для себе$t$, $t$Купіть собі квіти або гілочку евкаліпта. Без приводу. Поставте туди, де бачите щодня.$t$, null, null, null),
($t$dlia-sebe$t$, 7, true, $t$День без новин$t$, $t$Сьогодні жодних новин і стрічок соцмереж. Якщо щось важливе, вам скажуть. Помітьте, як змінюється настрій до вечора.$t$, null, null, null),
($t$dlia-sebe$t$, 8, false, $t$Розтяжка$t$, $t$10 хвилин розтяжки під спокійну музику. Без мети схуднути чи бути гнучким. Просто щоб тілу стало приємно.$t$, null, null, null),
($t$dlia-sebe$t$, 9, true, $t$Ванна або душ-ритуал$t$, $t$Влаштуйте собі довгу ванну або неспішний душ: музика, свічка, улюблений гель. Телефон за дверима.$t$, null, null, null),
($t$dlia-sebe$t$, 10, false, $t$Розібрати одну шухляду$t$, $t$Розберіть одну шухляду чи полицю. Не всю квартиру, лише одну. Порядок навколо дає трохи порядку всередині.$t$, null, null, null),
($t$dlia-sebe$t$, 11, true, $t$Подзвонити людині$t$, $t$Подзвоніть комусь, з ким давно не говорили, але хочеться. Не написати, а саме подзвонити.$t$, null, null, null),
($t$dlia-sebe$t$, 12, false, $t$Нове місце$t$, $t$Сходіть туди, де ви ніколи не були: кав'ярня, вулиця, парк, книгарня. Маленька подорож у своєму місті.$t$, null, null, null),
($t$dlia-sebe$t$, 13, true, $t$Лист собі 10-річному$t$, $t$Напишіть листа собі, коли вам було 10. Що б ви йому розповіли? Чим би він пишався у вас теперішньому?$t$, null, null, null),
($t$dlia-sebe$t$, 14, false, $t$Рання ніч$t$, $t$Сьогодні ляжте спати на годину раніше. Без серіалу «ще одна серія». Просто сон.$t$, null, null, null),
($t$dlia-sebe$t$, 15, true, $t$Я молодець, бо…$t$, $t$Запишіть 10 речей, які ви зробили за останній рік і якими можете пишатися. Великі і маленькі. Перечитуйте, коли сумно.$t$, null, null, null),
($t$dlia-sebe$t$, 16, false, $t$Музика з минулого$t$, $t$Увімкніть плейлист пісень, які ви слухали в 15–17 років. Підспівуйте. Танцювати теж можна.$t$, null, null, null),
($t$dlia-sebe$t$, 17, true, $t$Сказати «ні»$t$, $t$Сьогодні відмовтеся від однієї справи, яку не хочете робити і яка не обов'язкова. Без пояснень і почуття провини.$t$, null, null, null),
($t$dlia-sebe$t$, 18, false, $t$Нова навичка на 15 хвилин$t$, $t$Спробуйте щось нове на 15 хвилин: малювати, в'язати, жонглювати, вивчити 10 слів іноземною. Не треба вміти, треба спробувати.$t$, null, null, null),
($t$dlia-sebe$t$, 19, true, $t$Кава як ритуал$t$, $t$Приготуйте собі каву чи чай повільно: гарна чашка, щось смачне поруч. Випийте, нічого не роблячи. Тільки ви і чашка.$t$, null, null, null),
($t$dlia-sebe$t$, 20, false, $t$Добра справа$t$, $t$Зробіть щось хороше для когось: донат, допомога сусідці, комплімент незнайомцю, корм для притулку. Добро повертається теплом.$t$, null, null, null),
($t$dlia-sebe$t$, 21, true, $t$Мрія на рік$t$, $t$Чого ви хочете для себе цього року? Не для роботи і не для інших. Запишіть одну мрію і перший маленький крок.$t$, null, null, null),
($t$dlia-sebe$t$, 22, false, $t$Фото дня$t$, $t$Протягом дня фотографуйте красиве: світло на стіні, людей, сніг, вітрину. Увечері виберіть найкраще фото.$t$, null, null, null),
($t$dlia-sebe$t$, 23, false, $t$Цифровий детокс$t$, $t$Видаліть 3 застосунки, які забирають час і нічого не дають. Відпишіться від 10 акаунтів, після яких стає гірше.$t$, null, null, null),
($t$dlia-sebe$t$, 24, true, $t$Комплімент у дзеркало$t$, $t$Подивіться в дзеркало і скажіть собі три компліменти вголос. Так, ніяково. Тому й треба.$t$, null, null, null),
($t$dlia-sebe$t$, 25, false, $t$Кіно для себе$t$, $t$Подивіться фільм, який давно хотіли, але відкладали. Плед, смаколики, жодних «паралельно щось поробити».$t$, null, null, null),
($t$dlia-sebe$t$, 26, false, $t$Сніданок як у готелі$t$, $t$Завтра зробіть собі сніданок, як у готелі: гарна тарілка, сік, фрукти, все красиво. Ви на це заслуговуєте.$t$, null, null, null),
($t$dlia-sebe$t$, 27, true, $t$Подякувати тілу$t$, $t$Перелічіть, що ваше тіло зробило для вас цього тижня: донесло сумки, обійняло друга, вилікувало застуду. Подякуйте йому чимось приємним.$t$, null, null, null),
($t$dlia-sebe$t$, 28, false, $t$Відпустити$t$, $t$Напишіть на папері те, що хочеться відпустити: образу, тривогу, стару звичку. Порвіть або спаліть безпечно.$t$, null, null, null),
($t$dlia-sebe$t$, 29, false, $t$День «як я хочу»$t$, $t$Якщо можете, проведіть вихідний повністю так, як хочеться вам. Без планів для інших і списків справ.$t$, null, null, null),
($t$dlia-sebe$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях — для себе.

Перечитайте лист з першого дня. Що змінилося? Які три звички з цих днів ви залишите собі назавжди?$t$, null, null, null),
($t$pislia$t$, 1, true, $t$Почати з себе$t$, $t$Напишіть собі кілька речень: як ви почуваєтеся сьогодні? Чесно, без «я в порядку».

Збережіть. Наприкінці перечитаєте і побачите, як далеко пройшли.$t$, null, null, null),
($t$pislia$t$, 2, false, $t$Дозволити собі сумувати$t$, $t$Сьогодні можна сумувати. Поплачте, якщо хочеться, послухайте сумні пісні. Але поставте собі межу: 30 хвилин. А потім чай і щось смачне.$t$, null, null, null),
($t$pislia$t$, 3, true, $t$Вода, їжа, сон$t$, $t$Найпростіше і найважливіше: сьогодні нормально поїжте тричі, випийте 6 склянок води і ляжте вчасно. Тіло зараз потребує турботи.$t$, null, null, null),
($t$pislia$t$, 4, false, $t$Прибрати нагадування$t$, $t$Зберіть речі, які нагадують про колишні стосунки, в одну коробку. Не викидайте, якщо не готові, просто приберіть з очей.$t$, null, null, null),
($t$pislia$t$, 5, true, $t$Подзвонити другу$t$, $t$Подзвоніть другу чи подрузі, з ким легко. Не обов'язково говорити про розставання. Просто почути рідний голос.$t$, null, null, null),
($t$pislia$t$, 6, false, $t$Прогулянка$t$, $t$Пройдіться 30 хвилин. Можна з музикою, можна без. Рух допомагає думкам впорядкуватися.$t$, null, null, null),
($t$pislia$t$, 7, true, $t$Пауза в соцмережах$t$, $t$Сховайте або приглушіть сторінки колишнього(-ньої). Не з образи, а щоб дати собі спокій. Повернетеся, якщо захочете, але не сьогодні.$t$, null, null, null),
($t$pislia$t$, 8, false, $t$Чим я любив(-ла) займатися$t$, $t$Згадайте, чим ви любили займатися до стосунків або на що не вистачало часу. Запишіть список. Виберіть одне на цей тиждень.$t$, null, null, null),
($t$pislia$t$, 9, true, $t$Новий ранок$t$, $t$Змініть щось у ранку: інша чашка, інша дорога на роботу, новий сніданок. Маленька зміна каже мозку: «почалося нове».$t$, null, null, null),
($t$pislia$t$, 10, false, $t$Лист, який не треба відправляти$t$, $t$Напишіть лист колишньому(-ній): усе, що не сказали. Злість, вдячність, сум. Не відправляйте. Порвіть або сховайте.$t$, null, null, null),
($t$pislia$t$, 11, true, $t$Зустріч з друзями$t$, $t$Домовтеся зустрітися з друзями цього тижня. Кіно, кава, настолки. Люди поруч зараз важливіші, ніж здається.$t$, null, null, null),
($t$pislia$t$, 12, false, $t$Мої сильні сторони$t$, $t$Запишіть 10 своїх якостей, які вам у собі подобаються. Попросіть друга дописати ще три.$t$, null, null, null),
($t$pislia$t$, 13, true, $t$Оновити простір$t$, $t$Переставте щось у кімнаті: ліжко, стіл, фото. Купіть нову подушку чи постіль. Ваш простір тепер тільки ваш.$t$, null, null, null),
($t$pislia$t$, 14, false, $t$Тіло в русі$t$, $t$Спробуйте нову активність: танці, басейн, йога, бокс. Одне пробне заняття. Хай тіло відчує щось нове.$t$, null, null, null),
($t$pislia$t$, 15, true, $t$Чого я навчився(-лась)$t$, $t$Чого ці стосунки вас навчили? Що ви візьмете з собою далі, а що точно залишите позаду? Без звинувачень себе.$t$, null, null, null),
($t$pislia$t$, 16, false, $t$Побачення з собою$t$, $t$Сходіть кудись самі: кіно, ресторан, виставка. Сидіти одному за столиком — це сміливо і приємно.$t$, null, null, null),
($t$pislia$t$, 17, true, $t$Пробачити собі$t$, $t$Напишіть: «Я пробачаю собі за…» і продовжіть. За помилки, за те, що терпіли, за те, що пішли або не пішли.$t$, null, null, null),
($t$pislia$t$, 18, false, $t$Плейлист нового початку$t$, $t$Зберіть плейлист пісень, від яких хочеться жити: енергійні, світлі, ваші. Слухайте зранку.$t$, null, null, null),
($t$pislia$t$, 19, true, $t$Допомогти комусь$t$, $t$Зробіть щось хороше для іншої людини: допоможіть другові, задонатьте, погодуйте тварин у притулку. Це повертає відчуття сенсу.$t$, null, null, null),
($t$pislia$t$, 20, false, $t$Новий образ$t$, $t$Змініть щось у вигляді: стрижка, колір, новий светр, новий парфум. Не для когось, а для себе.$t$, null, null, null),
($t$pislia$t$, 21, true, $t$Чого я хочу в майбутньому$t$, $t$Якими ви хочете бачити свої наступні стосунки, коли будете готові? Що для вас обов'язково, а що неприйнятно? Не поспішайте, це просто ваша карта.$t$, null, null, null),
($t$pislia$t$, 22, false, $t$Курс чи книга$t$, $t$Почніть курс або книгу, яка вас цікавить давно. Вкладайте в себе.$t$, null, null, null),
($t$pislia$t$, 23, false, $t$Сміх$t$, $t$Подивіться стендап або комедію, від якої ви завжди смієтеся. Сміх — найдешевші ліки.$t$, null, null, null),
($t$pislia$t$, 24, true, $t$Подорож$t$, $t$Сплануйте поїздку, хоча б на день: в інше місто, на природу, до друзів. Купіть квиток або оберіть дату.$t$, null, null, null),
($t$pislia$t$, 25, false, $t$Дякую собі$t$, $t$Подякуйте собі за ці тижні. Ви вставали вранці, ходили на роботу, виконували завдання. Це багато.$t$, null, null, null),
($t$pislia$t$, 26, false, $t$Нова традиція$t$, $t$Придумайте собі нову традицію: недільна кава в улюбленому місці, вечірня прогулянка, п'ятничне кіно.$t$, null, null, null),
($t$pislia$t$, 27, true, $t$Як я тепер$t$, $t$Що змінилося в вас за ці дні? Що стало легше? Запишіть. Навіть маленькі зміни — це рух вперед.$t$, null, null, null),
($t$pislia$t$, 28, false, $t$Вечір для себе$t$, $t$Влаштуйте собі ідеальний вечір: улюблена їжа, фільм, ванна, книжка. Усе, як хочеться вам.$t$, null, null, null),
($t$pislia$t$, 29, false, $t$Лист у майбутнє$t$, $t$Напишіть лист собі через рік. Що б ви хотіли, щоб у вас було? Який ви будете? Поставте нагадування відкрити.$t$, null, null, null),
($t$pislia$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях.

Перечитайте те, що написали першого дня. Подивіться, як далеко ви вже пройшли. Попереду багато хорошого, і ви на нього заслуговуєте.$t$, $t$Якщо стан не покращується або важко щодня, поговоріть із психологом. Це сила, а не слабкість.$t$, null, null),
($t$sam-sobi$t$, 1, true, $t$Перше побачення$t$, $t$Вітаємо, у вас побачення з найкращою людиною, яку ви знаєте. З собою.

Напишіть собі запрошення: «Дорогий(-а) я, запрошую тебе на 30 днів побачень». Підпис, дата, серце. Повісьте на видне місце.$t$, null, null, null),
($t$sam-sobi$t$, 2, false, $t$Квіти собі$t$, $t$Купіть собі квіти. На питання продавця «Для кого?» відповідайте гордо: «Для неї» і показуйте на себе.$t$, null, null, null),
($t$sam-sobi$t$, 3, true, $t$Вечеря при свічках на одного$t$, $t$Сервіруйте стіл на одну персону: гарна тарілка, свічка, серветка. Приготуйте щось смачне або замовте. Вимкніть телефон. Ви чудова компанія.$t$, null, null, null),
($t$sam-sobi$t$, 4, false, $t$Комплімент у дзеркало$t$, $t$Підійдіть до дзеркала і скажіть собі три компліменти, ніби фліртуєте. Підморгніть. Так, ніяково. Ви неперевершені.$t$, null, null, null),
($t$sam-sobi$t$, 5, true, $t$Кіно для одного$t$, $t$Сходіть у кіно самі. Купіть найбільший попкорн. Займіть найкраще місце. Ніхто не коментує, ніхто не забирає підлокітник.$t$, null, null, null),
($t$sam-sobi$t$, 6, false, $t$Сніданок у ліжко$t$, $t$Зробіть собі сніданок у ліжко. Принесіть, подякуйте собі і з'їжте з виглядом людини, яку дуже люблять.$t$, null, null, null),
($t$sam-sobi$t$, 7, true, $t$Подарунок без приводу$t$, $t$Купіть собі невеликий подарунок. Загорніть його. Відкрийте з удаваним здивуванням: «Ой, не треба було!»$t$, null, null, null),
($t$sam-sobi$t$, 8, false, $t$Танцюй, ніби ніхто не бачить$t$, $t$Увімкніть улюблену пісню на повну і танцюйте по квартирі. Сусіди не рахуються.$t$, null, null, null),
($t$sam-sobi$t$, 9, true, $t$Ресторан на одного$t$, $t$Сходіть у ресторан або кав'ярню самі. Замовте десерт. Якщо офіціант запитає «Ви чекаєте когось?» — «Ні, я вже прийшов(-ла)».$t$, null, null, null),
($t$sam-sobi$t$, 10, false, $t$Любовний лист собі$t$, $t$Напишіть собі любовний лист. Що ви в собі обожнюєте? Не скромничайте, ніхто не побачить.$t$, null, null, null),
($t$sam-sobi$t$, 11, true, $t$СПА-вечір$t$, $t$Маска на обличчя, ванна, огірки на очі, музика для медитації. Повний пакет. Ви це заслужили.$t$, null, null, null),
($t$sam-sobi$t$, 12, false, $t$Нова зачіска$t$, $t$Спробуйте нову зачіску, хоч би й удома. Зробіть фото. Скажіть собі: «Вау, хто це?»$t$, null, null, null),
($t$sam-sobi$t$, 13, true, $t$Музей для себе$t$, $t$Сходіть на виставку чи в музей. Стійте біля картин скільки хочете. Ніхто не тягне до виходу.$t$, null, null, null),
($t$sam-sobi$t$, 14, false, $t$Розмова з собою$t$, $t$Прогуляйтеся і поговоріть із собою вголос, як із найкращим другом. Навушники у вухах — і всі думають, що ви на дзвінку.$t$, null, null, null),
($t$sam-sobi$t$, 15, true, $t$Пікнік для одного$t$, $t$Візьміть плед, термос і бутерброди. Влаштуйте пікнік у парку чи на підвіконні, якщо надворі зима.$t$, null, null, null),
($t$sam-sobi$t$, 16, false, $t$Пісня про себе$t$, $t$Перепишіть слова улюбленої пісні про себе. «Я найкраща людина в світі, я сам(-а) собі купую цукерки…» Заспівайте.$t$, null, null, null),
($t$sam-sobi$t$, 17, true, $t$Фотосесія$t$, $t$Влаштуйте собі фотосесію. Гарний одяг, світло з вікна, таймер на телефоні. Мінімум 20 кадрів. Хоч один буде шедевр.$t$, null, null, null),
($t$sam-sobi$t$, 18, false, $t$Вивчити щось нове$t$, $t$Сходіть на майстер-клас: кераміка, кулінарія, танці. Познайомтеся з людьми. Або просто з собою в новій ролі.$t$, null, null, null),
($t$sam-sobi$t$, 19, true, $t$День без «треба»$t$, $t$Сьогодні ніяких «треба». Тільки «хочу». Хочете лежати? Лежіть. Хочете морозиво на обід? Будь ласка.$t$, null, null, null),
($t$sam-sobi$t$, 20, false, $t$Прогулянка новим маршрутом$t$, $t$Прогуляйтеся районом, де ви ніколи не були. Знайдіть найкрасивіший будинок і зробіть із ним селфі.$t$, null, null, null),
($t$sam-sobi$t$, 21, true, $t$Готувати як шеф$t$, $t$Приготуйте собі складну страву з рецептом, як у ресторані. Подайте красиво. Поставте собі 10 з 10.$t$, null, null, null),
($t$sam-sobi$t$, 22, false, $t$Листівка собі в майбутнє$t$, $t$Напишіть листівку собі через пів року. Відправте поштою на свою адресу або поставте нагадування.$t$, null, null, null),
($t$sam-sobi$t$, 23, false, $t$Книгарня$t$, $t$Сходіть у книгарню. Годину просто гортайте книжки. Купіть одну, яка вибере вас сама.$t$, null, null, null),
($t$sam-sobi$t$, 24, true, $t$Нагорода собі$t$, $t$Згадайте три речі, які ви зробили цього місяця і якими пишаєтеся. Вручіть собі паперову медаль.$t$, null, null, null),
($t$sam-sobi$t$, 25, false, $t$Ранок без телефону$t$, $t$Перша година після пробудження без телефону. Кава, вікно, тиша. Найкраще побачення — з власним ранком.$t$, null, null, null),
($t$sam-sobi$t$, 26, false, $t$Караоке$t$, $t$Влаштуйте собі караоке вдома. Пісні, які ви соромитеся співати при людях. Тут глядач лояльний.$t$, null, null, null),
($t$sam-sobi$t$, 27, true, $t$Бажання собі$t$, $t$Виконайте одне своє маленьке бажання, яке давно відкладали. Ви для себе важливі.$t$, null, null, null),
($t$sam-sobi$t$, 28, false, $t$Вечір улюбленого$t$, $t$Улюблена їжа, улюблений фільм, улюблена піжама. Свято найулюбленішої людини.$t$, null, null, null),
($t$sam-sobi$t$, 29, false, $t$Подякувати собі$t$, $t$Напишіть собі «дякую» за все, що ви робите. За роботу, за терпіння, за те, що ви є.$t$, null, null, null),
($t$sam-sobi$t$, 30, true, $t$Фінал: річниця$t$, $t$30 днів побачень із собою! Це вже серйозні стосунки.

Перечитайте запрошення з першого дня. Відзначте річницю тортиком. І пообіцяйте собі не розлучатися 🥂$t$, null, null, null),
($t$simia$t$, 1, true, $t$Сімейна обіцянка$t$, $t$Сядьте разом і пообіцяйте: щодня відкривати нове віконце і робити завдання разом.

Кожен малює свою долоньку на одному аркуші. Це ваш сімейний герб на ці дні. Повісьте на видне місце.$t$, null, null, null),
($t$simia$t$, 2, true, $t$Найкраще за день$t$, $t$За вечерею кожен по черзі розповідає: що найкраще сталося сьогодні? А що найсмішніше?$t$, null, null, null),
($t$simia$t$, 3, true, $t$Фортеця з подушок$t$, $t$Побудуйте разом фортецю з подушок, ковдр і стільців. Залізьте всередину з ліхтариком і розкажіть історії.$t$, null, null, null),
($t$simia$t$, 4, true, $t$Вечеря навпаки$t$, $t$Сьогодні вечеря починається з десерту! А потім основна страва. Діти будуть у захваті, батьки — трохи в шоці.$t$, null, null, null),
($t$simia$t$, 5, false, $t$Сімейний портрет$t$, $t$Кожен малює портрет усієї сім'ї. Порівняйте, хто кого як намалював. Хто найсмішніший?$t$, null, null, null),
($t$simia$t$, 6, false, $t$Танцювальна пауза$t$, $t$Кожен вибирає одну пісню, і вся сім'я танцює під неї. Головне правило: танцюють усі, навіть тато.$t$, null, null, null),
($t$simia$t$, 7, true, $t$Пошук скарбів$t$, $t$Батьки ховають «скарб» (цукерку, маленьку іграшку) і малюють карту квартири з хрестиком. Діти шукають.$t$, null, null, null),
($t$simia$t$, 8, false, $t$Кухарі$t$, $t$Діти готують бутерброди або салат для всієї сім'ї. Батьки тільки допомагають і хвалять.$t$, null, null, null),
($t$simia$t$, 9, false, $t$Тіньовий театр$t$, $t$Вимкніть світло, увімкніть ліхтарик і показуйте тіні руками на стіні. Хто зробить найсмішнішу тварину?$t$, null, null, null),
($t$simia$t$, 10, true, $t$Коли я був(-ла) маленьким(-ою)$t$, $t$Батьки розповідають історію зі свого дитинства: найсмішнішу, найнеслухнянішу або найстрашнішу. Діти ставлять питання.$t$, null, null, null),
($t$simia$t$, 11, false, $t$Сімейні олімпійські ігри$t$, $t$Три змагання: хто довше простоїть на одній нозі, хто далі кине шкарпетку, хто швидше збере пазл. Медалі з картону.$t$, null, null, null),
($t$simia$t$, 12, false, $t$Список бажань$t$, $t$Кожен пише або малює, чого хоче на свято чи в житті. Маленькі діти малюють, батьки допомагають підписати.$t$, null, null, null),
($t$simia$t$, 13, true, $t$Вечір без екранів$t$, $t$Сьогодні ніяких телефонів, планшетів і телевізора. Настільні ігри, книжки, пазли. Батьки теж!$t$, null, null, null),
($t$simia$t$, 14, false, $t$Ми — оркестр$t$, $t$Кожен бере «інструмент»: каструлю, ложки, пляшку з крупою. Зіграйте разом відому пісню.$t$, null, null, null),
($t$simia$t$, 15, false, $t$Читання вголос$t$, $t$Батьки читають дітям книгу, але з різними голосами для кожного героя. А потім діти читають або переказують батькам.$t$, null, null, null),
($t$simia$t$, 16, true, $t$Комплімент кожному$t$, $t$За вечерею кожен каже кожному члену сім'ї один комплімент. Конкретно: «Мені подобається, як ти сьогодні…»$t$, null, null, null),
($t$simia$t$, 17, false, $t$Пікнік у кімнаті$t$, $t$Розстеліть плед на підлозі у вітальні і повечеряйте як на пікніку. Можна з іграшками в гостях.$t$, null, null, null),
($t$simia$t$, 18, true, $t$Сімейний альбом$t$, $t$Подивіться разом старі фото: як діти були немовлятами, як батьки були маленькими. Розкажіть історії до фото.$t$, null, null, null),
($t$simia$t$, 19, false, $t$Хто я?$t$, $t$Кожен по черзі загадує тварину, а інші вгадують питаннями «так чи ні». Або показують без слів.$t$, null, null, null),
($t$simia$t$, 20, false, $t$Добра справа$t$, $t$Зробіть разом добру справу: печиво для сусідів, малюнок для бабусі, корм для пташок.$t$, null, null, null),
($t$simia$t$, 21, true, $t$Мильні бульбашки або фарби$t$, $t$Пускайте мильні бульбашки у ванній або малюйте пальчиковими фарбами на великому аркуші. Брудно, весело, незабутньо.$t$, null, null, null),
($t$simia$t$, 22, false, $t$Інтерв'ю$t$, $t$Діти беруть інтерв'ю у батьків: «Ким ти хотів стати?», «Яке твоє улюблене морозиво?» Запишіть на відео.$t$, null, null, null),
($t$simia$t$, 23, false, $t$Ліпимо$t$, $t$Ліпіть з пластиліну, тіста або глини всю сім'ю. Поставте фігурки на полицю.$t$, null, null, null),
($t$simia$t$, 24, true, $t$Сімейне кіно$t$, $t$Виберіть разом мультфільм чи фільм, попкорн, плед. Діти вибирають, батьки не заперечують.$t$, null, null, null),
($t$simia$t$, 25, true, $t$Ролі навпаки$t$, $t$На годину діти — батьки, а батьки — діти. Діти кажуть, коли мити руки і що їсти. Сміх гарантовано.$t$, null, null, null),
($t$simia$t$, 26, false, $t$Сімейне правило$t$, $t$Придумайте разом три сімейні правила, які всім подобаються: «обійматися перед сном», «у неділю млинці».$t$, null, null, null),
($t$simia$t$, 27, true, $t$Прогулянка-пригода$t$, $t$Ідіть на прогулянку, де діти обирають, куди повертати. Знайдіть 5 цікавих речей по дорозі.$t$, null, null, null),
($t$simia$t$, 28, false, $t$За що я люблю нашу сім'ю$t$, $t$Кожен називає одну річ, за яку любить вашу сім'ю. Запишіть усі відповіді на аркуші і повісьте поруч із гербом.$t$, null, null, null),
($t$simia$t$, 29, false, $t$Свято без приводу$t$, $t$Влаштуйте домашнє свято: торт, повітряні кульки, музика. Привід: ви чудова сім'я.$t$, null, null, null),
($t$simia$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях разом!

Подивіться на ваш сімейний герб з першого дня. Кожен розповідає, яке завдання сподобалося найбільше. А тепер вирішіть, яке з них стане вашою традицією назавжди.$t$, null, null, null),
($t$pidlitok$t$, 1, true, $t$Угода$t$, $t$Домовтеся на старті: ці завдання — не виховання. Кожен може раз на тиждень сказати «пас» і пропустити.

Перше завдання: кожен називає одну річ, яку хоче отримати від цих днів. Можна «щоб ти відчепився(-лась)» 🙂$t$, null, null, null),
($t$pidlitok$t$, 2, true, $t$Твоя музика$t$, $t$Підліток вмикає три свої улюблені пісні. Батько чи мати слухає до кінця, без коментарів «це не музика». Потім навпаки: одна пісня з вашої юності.$t$, null, null, null),
($t$pidlitok$t$, 3, true, $t$Фастфуд-дегустація$t$, $t$Замовте або купіть кілька видів картоплі фрі, бургерів чи шаурми. Влаштуйте сліпу дегустацію з оцінками від 1 до 10.$t$, null, null, null),
($t$pidlitok$t$, 4, false, $t$Навчи мене$t$, $t$Підліток вчить батька чи матір чогось свого: гра, тренд у соцмережі, монтаж відео, сленг. Учень старається, вчитель терплячий.$t$, null, null, null),
($t$pidlitok$t$, 5, true, $t$Чесно чи брехня$t$, $t$Кожен розповідає три історії про себе в його віці: дві правдиві, одна вигадана. Хто вгадає вигадку?$t$, null, null, null),
($t$pidlitok$t$, 6, false, $t$Поїздка в машині$t$, $t$Поїдьте кудись без мети: за кавою, на заправку, по нічному місту. Музику обирає підліток. Найкращі розмови часто відбуваються в машині.$t$, null, null, null),
($t$pidlitok$t$, 7, false, $t$Рейтинг усього$t$, $t$Складіть разом рейтинги: топ-5 фільмів, топ-5 страв, топ-5 найдратівливіших речей у світі. Сперечайтеся.$t$, null, null, null),
($t$pidlitok$t$, 8, true, $t$Мем-батл$t$, $t$Кожен надсилає по 5 мемів. Хто кого більше розсмішить? Батьківські меми з «Однокласників» дозволені, але оцінюються суворо.$t$, null, null, null),
($t$pidlitok$t$, 9, false, $t$Кухня без правил$t$, $t$Готуйте разом щось, що вибере підліток. Навіть якщо це піца з ананасами і чипсами. Без коментарів про корисність.$t$, null, null, null),
($t$pidlitok$t$, 10, false, $t$Що мене бісить$t$, $t$Кожен називає одну річ, яка його бісить у світі (не одне в одному). Школа, робота, люди в метро. Просто поскаржитися разом.$t$, null, null, null),
($t$pidlitok$t$, 11, true, $t$Гра на вибір підлітка$t$, $t$Зіграйте в гру, яку обере підліток: відеогра, мобільна гра, настолка. Батько чи мати старається, навіть якщо програє з тріском.$t$, null, null, null),
($t$pidlitok$t$, 12, false, $t$Фото з минулого$t$, $t$Покажіть фото себе в його віці. Зачіска, одяг, вираз обличчя. Дозвольте посміятися.$t$, null, null, null),
($t$pidlitok$t$, 13, false, $t$Ідеальний вихідний$t$, $t$Кожен описує свій ідеальний вихідний. Знайдіть, що можна зробити разом, і заплануйте.$t$, null, null, null),
($t$pidlitok$t$, 14, true, $t$Запитання без нотацій$t$, $t$Підліток може поставити будь-яке запитання батькові чи матері. Чесна відповідь, без моралей. Потім навпаки, але підліток може сказати «пас».$t$, null, null, null),
($t$pidlitok$t$, 15, false, $t$Прогулянка з кавою$t$, $t$Купіть каву, какао чи бабл-ті і пройдіться. Телефони в кишенях. Розмовляйте про що завгодно, крім оцінок.$t$, null, null, null),
($t$pidlitok$t$, 16, false, $t$Кіно на вибір$t$, $t$Підліток обирає фільм чи серіал. Дивитеся разом без «ну що за дурня». Потім обговоріть.$t$, null, null, null),
($t$pidlitok$t$, 17, true, $t$Таємний талант$t$, $t$Покажіть одне одному те, що вмієте, але ніхто не знає: свист, жонглювання, вірш напам'ять, крутити ручку.$t$, null, null, null),
($t$pidlitok$t$, 18, false, $t$Твій світ$t$, $t$Підліток розповідає про блогера, гру чи серіал, яким захоплюється. Батько чи мати слухає і ставить питання з цікавістю.$t$, null, null, null),
($t$pidlitok$t$, 19, false, $t$Пранк$t$, $t$Разом придумайте невинний пранк для когось із сім'ї. Ви тепер команда змовників.$t$, null, null, null),
($t$pidlitok$t$, 20, true, $t$Мрії$t$, $t$Ким хоче бути підліток через 10 років? Без «а як же гроші». А ким мріяв бути батько чи мати в його віці?$t$, null, null, null),
($t$pidlitok$t$, 21, false, $t$Шопінг з бюджетом$t$, $t$Ідіть разом по магазинах з невеликим бюджетом. Підліток обирає щось собі, батько чи мати — щось для підлітка. Без вето.$t$, null, null, null),
($t$pidlitok$t$, 22, false, $t$Фото дня$t$, $t$Обидва протягом дня надсилаєте одне одному фото найдивнішої речі, яку побачили. Увечері голосуєте за переможця.$t$, null, null, null),
($t$pidlitok$t$, 23, true, $t$Чим я пишаюсь$t$, $t$Батько чи мати каже, чим пишається в підлітку. Конкретно і не про оцінки. А підліток каже одну річ, яку цінує в батькові чи матері. Можна одним словом.$t$, null, null, null),
($t$pidlitok$t$, 24, false, $t$Квест$t$, $t$Пройдіть разом квест-кімнату, лазертаг або батутний центр. Або вдома: квест зі сховами і підказками.$t$, null, null, null),
($t$pidlitok$t$, 25, false, $t$Зміна ролей$t$, $t$На годину підліток — батько чи мати. Він вирішує, що на вечерю і хто миє посуд. Цікаво, хто впорається краще?$t$, null, null, null),
($t$pidlitok$t$, 26, true, $t$Наша традиція$t$, $t$Придумайте свою традицію на двох: бургер у п'ятницю, нічна поїздка за морозивом, плейлист у машині.$t$, null, null, null),
($t$pidlitok$t$, 27, false, $t$Порада$t$, $t$Яку пораду батько чи мати дав(-ла) б собі у віці підлітка? А яку пораду підліток дав би батькам?$t$, null, null, null),
($t$pidlitok$t$, 28, true, $t$Рейтинг завдань$t$, $t$Складіть рейтинг усіх завдань: що було найкраще, а що найкринжовіше. Чесно.$t$, null, null, null),
($t$pidlitok$t$, 29, true, $t$Особливий вечір$t$, $t$Сходіть кудись разом: концерт, кіно, ресторан, куди хоче підліток. Ваш вечір.$t$, null, null, null),
($t$pidlitok$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях, і ніхто не втік з дому!

Кожен пише одне одному коротке повідомлення: що нового дізнався про іншого. Можна три слова. Можна три смайлики.$t$, null, null, null),
($t$mama-donka$t$, 1, true, $t$Почнімо$t$, $t$Напишіть одна одній повідомлення: що ти найбільше цінуєш у нас?

Збережіть, наприкінці перечитаєте. Якщо живете окремо, всі завдання можна робити по телефону.$t$, null, null, null),
($t$mama-donka$t$, 2, true, $t$Мамин рецепт$t$, $t$Мама диктує рецепт страви, яку донька любила в дитинстві. Донька записує від руки і готує. Можна разом, можна по відео.$t$, null, null, null),
($t$mama-donka$t$, 3, false, $t$Коли ти була як я$t$, $t$Мама розповідає: якою вона була у віці доньки? Що її хвилювало, про що мріяла, що носила?$t$, null, null, null),
($t$mama-donka$t$, 4, false, $t$Дитячі фото$t$, $t$Знайдіть дитячі фото доньки і мами. Порівняйте: в якому віці ви були найбільш схожі?$t$, null, null, null),
($t$mama-donka$t$, 5, true, $t$Спогад дитинства$t$, $t$Донька розповідає свій найтепліший спогад дитинства з мамою. Мама розповідає свій спогад про маленьку доньку.$t$, null, null, null),
($t$mama-donka$t$, 6, false, $t$Манікюр разом$t$, $t$Зробіть одна одній манікюр або маску для обличчя. Якщо далеко — одночасно по відео.$t$, null, null, null),
($t$mama-donka$t$, 7, false, $t$Бабусині історії$t$, $t$Мама розповідає про свою маму: якою вона була, що казала, чого навчила. Донька записує найважливіше.$t$, null, null, null),
($t$mama-donka$t$, 8, true, $t$Запитання, які не ставили$t$, $t$По черзі:

• Чого ти найбільше боїшся?
• Коли ти була найщасливішою?
• Що ти хотіла б змінити в своєму житті?
• Що ти ніколи мені не розповідала?$t$, null, null, null),
($t$mama-donka$t$, 9, false, $t$Шопінг або вітрини$t$, $t$Сходіть разом по магазинах. Або подивіться онлайн і виберіть одна одній по образу.$t$, null, null, null),
($t$mama-donka$t$, 10, false, $t$Улюблений фільм$t$, $t$Мама показує свій улюблений фільм юності, донька — свій. Дивіться разом або одночасно.$t$, null, null, null),
($t$mama-donka$t$, 11, true, $t$Дякую за…$t$, $t$Донька пише мамі листа подяки: за що конкретно вона вдячна. Мама пише доньці: чим вона пишається.$t$, null, null, null),
($t$mama-donka$t$, 12, false, $t$Сімейне дерево$t$, $t$Намалюйте разом сімейне дерево. Скільки поколінь ви пам'ятаєте? Запишіть імена і по одній історії про кожного.$t$, null, null, null),
($t$mama-donka$t$, 13, false, $t$Прогулянка$t$, $t$Пройдіться разом там, де гуляли, коли донька була маленькою. Або зателефонуйте одна одній під час прогулянки.$t$, null, null, null),
($t$mama-donka$t$, 14, true, $t$Порада$t$, $t$Яку найкращу пораду мама дала доньці? Чи пам'ятає її мама? А яку пораду донька тепер дала б мамі?$t$, null, null, null),
($t$mama-donka$t$, 15, false, $t$Мамина пісня$t$, $t$Яку пісню мама співала доньці в дитинстві? Заспівайте разом. Знайдіть її в інтернеті і додайте в плейлист.$t$, null, null, null),
($t$mama-donka$t$, 16, false, $t$Чай і печиво$t$, $t$Спечіть разом печиво або пиріг за маминим рецептом. Якщо далеко, печіть одночасно на дзвінку.$t$, null, null, null),
($t$mama-donka$t$, 17, true, $t$Чим ми схожі$t$, $t$Назвіть три речі, у яких ви схожі, і три — у яких зовсім різні. Чому так?$t$, null, null, null),
($t$mama-donka$t$, 18, false, $t$Таємниця$t$, $t$Розкажіть одна одній маленьку таємницю, яку ніколи не розповідали. Наприклад, як донька колись щось розбила і сховала.$t$, null, null, null),
($t$mama-donka$t$, 19, false, $t$Подарунок руками$t$, $t$Зробіть одна одній щось своїми руками: листівку, браслет, малюнок, варення.$t$, null, null, null),
($t$mama-donka$t$, 20, true, $t$Мамина молодість$t$, $t$Мама розповідає про своє перше кохання, першу роботу, першу поїздку. Донька ставить питання.$t$, null, null, null),
($t$mama-donka$t$, 21, true, $t$Що я в тобі люблю$t$, $t$Кожна пише 10 речей, які любить в іншій. Обміняйтеся списками.$t$, null, null, null),
($t$mama-donka$t$, 22, false, $t$Разом у новому$t$, $t$Спробуйте разом щось нове: майстер-клас, басейн, новий ресторан, онлайн-курс.$t$, null, null, null),
($t$mama-donka$t$, 23, true, $t$Відверто$t$, $t$Чи є щось, що вас ображало одна в одній? Поговоріть м'яко, без звинувачень. І скажіть «вибач», якщо є за що.$t$, null, null, null),
($t$mama-donka$t$, 24, false, $t$Фото разом$t$, $t$Зробіть гарне спільне фото. Роздрукуйте і поставте в рамку обидві.$t$, null, null, null),
($t$mama-donka$t$, 25, false, $t$Мамина мрія$t$, $t$Про що мріє мама зараз? Не для дітей, а для себе. Як донька може допомогти?$t$, null, null, null),
($t$mama-donka$t$, 26, true, $t$Сімейні рецепти$t$, $t$Запишіть разом три сімейні рецепти, які треба передати далі. Зробіть маленьку книжку рецептів.$t$, null, null, null),
($t$mama-donka$t$, 27, false, $t$Вечір спогадів$t$, $t$Подивіться разом старі відео або фото з сімейних свят. Згадайте найсмішніші моменти.$t$, null, null, null),
($t$mama-donka$t$, 28, true, $t$Наша традиція$t$, $t$Придумайте свою традицію: щомісячна кава вдвох, дзвінок у неділю, спільна поїздка раз на рік.$t$, null, null, null),
($t$mama-donka$t$, 29, true, $t$Лист у майбутнє$t$, $t$Напишіть разом лист, який прочитаєте через 5 років. Які ви зараз, що для вас важливо.$t$, null, null, null),
($t$mama-donka$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях разом.

Перечитайте повідомлення з першого дня. Скажіть одна одній, що нового ви дізналися. І обійміться, навіть якщо по відео.$t$, null, null, null),
($t$tato$t$, 1, true, $t$Старт$t$, $t$Напишіть одне одному коротке повідомлення: що ти цінуєш у наших стосунках?

Татам можна відповісти одним реченням, це теж рахується. Збережіть, наприкінці перечитаєте. Якщо живете окремо, все можна робити по телефону.$t$, null, null, null),
($t$tato$t$, 2, false, $t$Перша машина$t$, $t$Тато розповідає про свою першу машину, велосипед чи мотоцикл. Яка була, куди їздив, що з нею сталося.$t$, null, null, null),
($t$tato$t$, 3, true, $t$Коли тобі було як мені$t$, $t$Тато розповідає, яким він був у вашому віці. Чим займався, про що мріяв, чого боявся.$t$, null, null, null),
($t$tato$t$, 4, false, $t$Майстер-клас від тата$t$, $t$Тато вчить чогось, що вміє: полагодити кран, зав'язати краватку, розпалити вогонь, засмажити м'ясо.$t$, null, null, null),
($t$tato$t$, 5, true, $t$Перша робота$t$, $t$Яка була перша робота тата? Скільки заробляв, що купив з першої зарплати? А яка перша робота у вас?$t$, null, null, null),
($t$tato$t$, 6, false, $t$Футбол, риболовля чи шахи$t$, $t$Зробіть разом те, що любить тато: подивіться матч, сходіть на риболовлю, зіграйте партію в шахи.$t$, null, null, null),
($t$tato$t$, 7, false, $t$Дитячі спогади$t$, $t$Ви розповідаєте свій найкращий спогад дитинства з татом. Тато розповідає свій спогад про вас маленьких.$t$, null, null, null),
($t$tato$t$, 8, true, $t$Татова музика$t$, $t$Тато вмикає пісні своєї молодості і розповідає, з чим вони пов'язані. Ви вмикаєте свої.$t$, null, null, null),
($t$tato$t$, 9, false, $t$Дідусь$t$, $t$Тато розповідає про свого батька: яким він був, чого навчив, що казав. Запишіть найважливіше.$t$, null, null, null),
($t$tato$t$, 10, false, $t$Майстерня$t$, $t$Зробіть щось руками разом: полиця, шпаківня, ремонт велосипеда, збирання меблів.$t$, null, null, null),
($t$tato$t$, 11, true, $t$Чесні запитання$t$, $t$По черзі:

• Чим ти найбільше пишаєшся в житті?
• Про що шкодуєш?
• Що найважче в тому, щоб бути батьком?
• Що ти хотів би зробити, але не встиг?$t$, null, null, null),
($t$tato$t$, 12, false, $t$Фото з минулого$t$, $t$Подивіться старі фото тата: армія, весілля, молодість. Хай розповість історію хоча б трьох із них.$t$, null, null, null),
($t$tato$t$, 13, false, $t$Обід удвох$t$, $t$Пообідайте вдвох у кафе, яке вибере тато. Без мами, без братів і сестер, тільки ви.$t$, null, null, null),
($t$tato$t$, 14, true, $t$Порада від тата$t$, $t$Попросіть тата дати пораду, яку він хотів би, щоб ви запам'ятали на все життя. Запишіть.$t$, null, null, null),
($t$tato$t$, 15, false, $t$Фільм юності$t$, $t$Тато обирає фільм своєї молодості. Подивіться разом і обговоріть.$t$, null, null, null),
($t$tato$t$, 16, false, $t$Прогулянка$t$, $t$Пройдіться разом місцями, де тато виріс, або де ви гуляли разом, коли ви були маленькі.$t$, null, null, null),
($t$tato$t$, 17, true, $t$Чим ми схожі$t$, $t$У чому ви схожі з татом? А в чому зовсім різні? Посмійтеся з того, що успадкували.$t$, null, null, null),
($t$tato$t$, 18, false, $t$Смажимо$t$, $t$Приготуйте разом щось на вогні, грилі або хоча б на сковорідці. Тато головний кухар, ви асистент.$t$, null, null, null),
($t$tato$t$, 19, true, $t$Як ти познайомився з мамою$t$, $t$Хай тато розповість, як познайомився з мамою. Детально: де, що сказав, що вона відповіла.$t$, null, null, null),
($t$tato$t$, 20, true, $t$Дякую, тату$t$, $t$Напишіть татові лист: за що конкретно ви вдячні. Тато пише вам, чим він пишається.$t$, null, null, null),
($t$tato$t$, 21, false, $t$Гра$t$, $t$Зіграйте разом у гру: карти, доміно, нарди, приставка. Програвший готує чай.$t$, null, null, null),
($t$tato$t$, 22, false, $t$Татова мрія$t$, $t$Про що тато мріє зараз? Подорож, хобі, справа? Як ви можете допомогти?$t$, null, null, null),
($t$tato$t$, 23, true, $t$Важке$t$, $t$Чи є щось, про що ви ніколи не говорили, але хотіли б? Почніть з малого. Без тиску, тато може відповісти «не зараз».$t$, null, null, null),
($t$tato$t$, 24, false, $t$Поїздка$t$, $t$Поїдьте кудись разом на день: на природу, в інше місто, на рибалку. Тільки ви двоє.$t$, null, null, null),
($t$tato$t$, 25, false, $t$Історії роду$t$, $t$Звідки ваша родина? Хто такі прадідусі? Запишіть усе, що тато пам'ятає.$t$, null, null, null),
($t$tato$t$, 26, true, $t$Фото разом$t$, $t$Зробіть гарне спільне фото. Роздрукуйте і подаруйте татові в рамці.$t$, null, null, null),
($t$tato$t$, 27, false, $t$Чого я навчився від тебе$t$, $t$Назвіть три речі, яких навчилися від тата. Хай тато назве, чого він навчився від вас.$t$, null, null, null),
($t$tato$t$, 28, true, $t$Наша традиція$t$, $t$Придумайте свою традицію: щомісячний обід удвох, рибалка навесні, дзвінок у неділю.$t$, null, null, null),
($t$tato$t$, 29, true, $t$Відео на згадку$t$, $t$Запишіть відео, де тато розповідає свою улюблену історію. Збережіть його назавжди.$t$, null, null, null),
($t$tato$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях разом.

Перечитайте повідомлення з першого дня. Скажіть одне одному, що нового ви дізналися. Обійміться. Татам теж можна.$t$, null, null, null),
($t$onuky$t$, 1, true, $t$Знайомство заново$t$, $t$Онуки запитують: «Бабусю, дідусю, як вас звали в дитинстві? Яке у вас було прізвисько?» А бабуся з дідусем розповідають, яким був онук, коли тільки народився.

Якщо живете окремо, все можна робити по телефону чи відео.$t$, null, null, null),
($t$onuky$t$, 2, false, $t$Бабусин рецепт$t$, $t$Бабуся чи дідусь диктує рецепт фірмової страви. Онук записує від руки і пробує приготувати.$t$, null, null, null),
($t$onuky$t$, 3, true, $t$Коли я був(-ла) маленьким(-ою)$t$, $t$Бабуся чи дідусь розповідає: як вони гралися в дитинстві? Які були іграшки, що їли, у що вдягалися?$t$, null, null, null),
($t$onuky$t$, 4, false, $t$Старі фото$t$, $t$Подивіться разом старий фотоальбом. Хай бабуся з дідусем розкажуть історію хоча б п'яти фото. Онук фотографує їх на телефон.$t$, null, null, null),
($t$onuky$t$, 5, false, $t$Навчи мене$t$, $t$Бабуся чи дідусь вчить онука чогось: в'язати, пришити ґудзик, грати в шашки, співати стару пісню.$t$, null, null, null),
($t$onuky$t$, 6, true, $t$Онук вчить$t$, $t$Онук вчить бабусю чи дідуся чогось нового: відправити фото в месенджер, зробити селфі, увімкнути відео.$t$, null, null, null),
($t$onuky$t$, 7, true, $t$Перше кохання$t$, $t$Як познайомилися бабуся і дідусь? Хай розкажуть детально: де, хто перший заговорив, яке було перше побачення.$t$, null, null, null),
($t$onuky$t$, 8, false, $t$Пісня з дитинства$t$, $t$Бабуся чи дідусь співає пісню, яку співали їм. Онук записує на відео.$t$, null, null, null),
($t$onuky$t$, 9, true, $t$Сімейне дерево$t$, $t$Намалюйте разом сімейне дерево. Скільки поколінь пам'ятають бабуся і дідусь? Запишіть імена і по історії про кожного.$t$, null, null, null),
($t$onuky$t$, 10, true, $t$Перша робота$t$, $t$Ким працювали бабуся і дідусь? Яка була перша зарплата і що на неї купили?$t$, null, null, null),
($t$onuky$t$, 11, false, $t$Разом на кухні$t$, $t$Спечіть разом пиріжки, печиво або вареники. Якщо далеко, печіть одночасно на відеодзвінку.$t$, null, null, null),
($t$onuky$t$, 12, false, $t$Гра$t$, $t$Зіграйте в гру, яку любили бабуся з дідусем: доміно, лото, карти, шашки.$t$, null, null, null),
($t$onuky$t$, 13, true, $t$Порада на життя$t$, $t$Яку найважливішу пораду бабуся чи дідусь дали б онукові? Запишіть її.$t$, null, null, null),
($t$onuky$t$, 14, false, $t$Листівка$t$, $t$Онук робить бабусі чи дідусю листівку своїми руками і відправляє поштою або віддає особисто.$t$, null, null, null),
($t$onuky$t$, 15, false, $t$Як було раніше$t$, $t$Порівняйте, як було тоді і зараз: школа, телефони, свята, ціни. Що було краще тоді? А що зараз?$t$, null, null, null),
($t$onuky$t$, 16, true, $t$Прогулянка$t$, $t$Прогуляйтеся разом, повільно, в темпі бабусі чи дідуся. Хай розкажуть про місця, повз які проходите.$t$, null, null, null),
($t$onuky$t$, 17, false, $t$Найсмішніша історія$t$, $t$Яка найсмішніша історія сталася з бабусею чи дідусем? А з онуком?$t$, null, null, null),
($t$onuky$t$, 18, false, $t$Садівник$t$, $t$Посадіть разом щось: квітку на підвіконні, цибулю в банці, насіння. Стежте, як росте.$t$, null, null, null),
($t$onuky$t$, 19, true, $t$Дякую$t$, $t$Онук каже бабусі чи дідусю, за що він вдячний. Бабуся чи дідусь каже онукові, чим пишається.$t$, null, null, null),
($t$onuky$t$, 20, false, $t$Улюблений фільм$t$, $t$Подивіться старий фільм, який любить бабуся чи дідусь. Онук пригощає чаєм.$t$, null, null, null),
($t$onuky$t$, 21, false, $t$Важкі часи$t$, $t$Як бабуся і дідусь пережили найскладніші часи в житті? Що допомагало триматися? Розмовляйте м'яко і тільки якщо їм хочеться.$t$, null, null, null),
($t$onuky$t$, 22, true, $t$Сімейні рецепти$t$, $t$Запишіть разом три сімейні рецепти в зошит. Цей зошит стане сімейною реліквією.$t$, null, null, null),
($t$onuky$t$, 23, false, $t$Ремесло$t$, $t$Зробіть разом щось руками: прикраса, шкарпетки, малюнок, вишивка, дерев'яна фігурка.$t$, null, null, null),
($t$onuky$t$, 24, false, $t$Мрія$t$, $t$Про що мріють бабуся з дідусем зараз? Можливо, онук допоможе її здійснити.$t$, null, null, null),
($t$onuky$t$, 25, true, $t$Відео на згадку$t$, $t$Запишіть відео-інтерв'ю: бабуся чи дідусь розповідає про своє життя 10 хвилин. Збережіть для всієї сім'ї.$t$, null, null, null),
($t$onuky$t$, 26, false, $t$Сімейне свято$t$, $t$Зберіть усю сім'ю на чай. Бабуся з дідусем — почесні гості.$t$, null, null, null),
($t$onuky$t$, 27, true, $t$Фото разом$t$, $t$Зробіть гарне фото бабусі, дідуся та онуків. Роздрукуйте і подаруйте в рамці.$t$, null, null, null),
($t$onuky$t$, 28, false, $t$Лист у майбутнє$t$, $t$Бабуся чи дідусь пише лист онукові, який він прочитає через 10 років.$t$, null, null, null),
($t$onuky$t$, 29, true, $t$Традиція$t$, $t$Придумайте свою традицію: щонедільний дзвінок, вареники раз на місяць, спільна прогулянка.$t$, null, null, null),
($t$onuky$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях разом!

Кожен розповідає, яке завдання запам'яталося найбільше і що нового дізнався. Обійміться міцно, навіть якщо по телефону.$t$, null, null, null),
($t$druzi$t$, 1, true, $t$Старт у чаті$t$, $t$Киньте посилання в спільний чат. Перше завдання: кожен пише, з ким і як познайомився в цій компанії. Хто пам'ятає найбільше деталей?$t$, null, null, null),
($t$druzi$t$, 2, true, $t$Найстаріше фото$t$, $t$Кожен шукає найстаріше фото, де ви разом, і кидає в чат. Хто знайде найдавніше, той переміг.$t$, null, null, null),
($t$druzi$t$, 3, false, $t$Голосування: хто найімовірніше…$t$, $t$Створіть опитування в чаті:

• Хто найімовірніше стане мільйонером?
• Хто перший потрапить у новини?
• Хто проспить власне весілля?$t$, null, null, null),
($t$druzi$t$, 4, true, $t$Зустріч цього тижня$t$, $t$Домовтеся про зустріч цього тижня. Без «колись». Дата, час і місце. Хто не може, пропонує інший день.$t$, null, null, null),
($t$druzi$t$, 5, false, $t$Пісня компанії$t$, $t$Кожен кидає в чат пісню, яка асоціюється з вашою компанією. Зберіть спільний плейлист.$t$, null, null, null),
($t$druzi$t$, 6, true, $t$Компліменти по колу$t$, $t$Кожен пише в чат комплімент наступному за алфавітом. Щиро і конкретно.$t$, null, null, null),
($t$druzi$t$, 7, true, $t$Вечір настолок$t$, $t$Зустріньтеся і зіграйте в настільну гру. Немає настолок? Крокодил, мафія або «хто я?» з папірцями на лобі.$t$, null, null, null),
($t$druzi$t$, 8, false, $t$Наша легенда$t$, $t$Кожен розповідає в чаті найкращу історію, яка сталася з вашою компанією. Голосуйте за найлегендарнішу.$t$, null, null, null),
($t$druzi$t$, 9, false, $t$Фото дня$t$, $t$Протягом дня кожен кидає в чат фото того, що бачить о 15:00. Рівно о 15:00. Хто проспав, кидає фото свого обличчя.$t$, null, null, null),
($t$druzi$t$, 10, true, $t$Вечеря вскладчину$t$, $t$Зустріньтеся на вечерю, де кожен приносить одну страву. Без доставок, тільки домашнє.$t$, null, null, null),
($t$druzi$t$, 11, false, $t$Анонімні питання$t$, $t$Хтось один збирає анонімні питання для всіх (через бота або в особисті) і публікує в чаті. Відповідаєте по черзі.$t$, null, null, null),
($t$druzi$t$, 12, false, $t$Дитячі фото$t$, $t$Кожен надсилає організатору своє дитяче фото. Він публікує їх у чаті, а всі вгадують, хто є хто.$t$, null, null, null),
($t$druzi$t$, 13, true, $t$Мем про компанію$t$, $t$Кожен робить мем про вашу компанію або когось із друзів. Найкращий стає аватаркою чату на тиждень.$t$, null, null, null),
($t$druzi$t$, 14, false, $t$Прогулянка$t$, $t$Зустріньтеся на прогулянку: парк, набережна, нові вулиці. Візьміть термос.$t$, null, null, null),
($t$druzi$t$, 15, true, $t$За що я вдячний(-а) вам$t$, $t$Кожен пише в чат, за що вдячний цій компанії. Можна згадати конкретний випадок, коли друзі допомогли.$t$, null, null, null),
($t$druzi$t$, 16, false, $t$Вгадай, хто це$t$, $t$Кожен пише організатору три маловідомі факти про себе. Він публікує їх анонімно, а всі вгадують.$t$, null, null, null),
($t$druzi$t$, 17, false, $t$Кіновечір$t$, $t$Подивіться разом фільм вживу або синхронно онлайн, з обговоренням у чаті.$t$, null, null, null),
($t$druzi$t$, 18, true, $t$Добра справа разом$t$, $t$Зробіть разом добру справу: донат на збір, прогулянка з собаками з притулку, допомога другу з переїздом.$t$, null, null, null),
($t$druzi$t$, 19, false, $t$Рейтинг$t$, $t$Хто найкраще готує? Хто найпунктуальніший? Хто найкраще дає поради? Опитування в чаті.$t$, null, null, null),
($t$druzi$t$, 20, false, $t$Аудіо-вечір$t$, $t$Кожен записує голосове на хвилину: розкажіть історію, яку ніхто з компанії ще не чув.$t$, null, null, null),
($t$druzi$t$, 21, true, $t$Кулінарний батл$t$, $t$Зустріньтеся і влаштуйте батл: хто найсмачніше приготує одну страву з однакових продуктів. Журі — всі.$t$, null, null, null),
($t$druzi$t$, 22, false, $t$Що я в тобі ціную$t$, $t$Кожен пише в особисті двом друзям, що в них цінує. Без приводу.$t$, null, null, null),
($t$druzi$t$, 23, false, $t$Капсула часу$t$, $t$Кожен пише в чат передбачення для кожного друга на наступний рік. Закріпіть повідомлення і перечитайте через рік.$t$, null, null, null),
($t$druzi$t$, 24, true, $t$Велика зустріч$t$, $t$Влаштуйте зустріч, на яку прийдуть усі: караоке, боулінг, квест чи просто вечеря вдома в когось.$t$, null, null, null),
($t$druzi$t$, 25, false, $t$Фото як тоді$t$, $t$Відтворіть одне ваше старе спільне фото: ті самі пози, той самий ракурс. Покладіть поруч старе і нове.$t$, null, null, null),
($t$druzi$t$, 26, false, $t$Плани на рік$t$, $t$Що компанія зробить разом цього року? Поїздка, похід, фестиваль? Складіть список із 5 пунктів.$t$, null, null, null),
($t$druzi$t$, 27, true, $t$Подорож$t$, $t$Почніть планувати спільну поїздку: дата, місце, бюджет. Хоча б на один день за місто.$t$, null, null, null),
($t$druzi$t$, 28, false, $t$Ваші прізвиська$t$, $t$Згадайте всі прізвиська, які були в компанії. Звідки вони взялися? Розкажіть історії.$t$, null, null, null),
($t$druzi$t$, 29, true, $t$Нагороди$t$, $t$Вручіть одне одному номінації: «Душа компанії», «Найкращий тост», «Завжди запізнюється». Голосування в чаті.$t$, null, null, null),
($t$druzi$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях разом!

Кожен пише в чат одне речення: що для нього значить ця компанія. А потім домовтеся про наступну зустріч.$t$, null, null, null),
($t$chat$t$, 1, true, $t$Дефібрилятор$t$, $t$Киньте посилання в чат і напишіть: «Чат, ти живий? Мені лікар сказав робити тобі реанімацію 30 днів».

Перше завдання: кожен пише, що сталося в його житті за час, поки чат мовчав. Одним реченням.$t$, null, null, null),
($t$chat$t$, 2, false, $t$Найгірше фото$t$, $t$Кожен кидає своє найгірше фото з галереї. Без фільтрів, без відмазок. Голосування за найкринжовіше.$t$, null, null, null),
($t$chat$t$, 3, true, $t$Що ти зараз їси$t$, $t$Кожен кидає фото того, що їсть прямо зараз або їв останнім. Без прикрас. Хто їсть найдивніше?$t$, null, null, null),
($t$chat$t$, 4, false, $t$Емодзі-біографія$t$, $t$Опишіть своє життя за останній рік тільки емодзі. Інші вгадують, що сталося.$t$, null, null, null),
($t$chat$t$, 5, true, $t$Чесний рейтинг$t$, $t$Опитування в чаті: «Хто першим не відповість на це повідомлення?» Подивіться, чи справдиться прогноз.$t$, null, null, null),
($t$chat$t$, 6, false, $t$Вид з вікна$t$, $t$Кожен кидає фото з вікна прямо зараз. Хто вгадає, де це?$t$, null, null, null),
($t$chat$t$, 7, true, $t$Мем-день$t$, $t$Кожен кидає мем, який найкраще описує його понеділок. Або будь-який день.$t$, null, null, null),
($t$chat$t$, 8, false, $t$Скрин екрана$t$, $t$Кожен кидає скриншот головного екрана свого телефона. Обговорюйте, хто скільки застосунків тримає і чому в когось 400 непрочитаних.$t$, null, null, null),
($t$chat$t$, 9, true, $t$Найдавніше повідомлення$t$, $t$Прокрутіть чат на самий початок. Кидайте скриншоти найсмішніших старих повідомлень.$t$, null, null, null),
($t$chat$t$, 10, false, $t$Опитування: піца з ананасами$t$, $t$Створіть опитування: піца з ананасами — так чи ні? Дивіться, як дружба тріщить по швах.$t$, null, null, null),
($t$chat$t$, 11, true, $t$Голосове на 30 секунд$t$, $t$Кожен записує голосове: розкажіть, як минув ваш день, але голосом спортивного коментатора.$t$, null, null, null),
($t$chat$t$, 12, false, $t$Ваша музика$t$, $t$Кожен кидає пісню, яку зараз слухає найбільше. Ніякого сорому, навіть якщо це хіт із 2005-го.$t$, null, null, null),
($t$chat$t$, 13, true, $t$Дитяче фото$t$, $t$Кожен кидає своє дитяче фото. Вгадайте, хто є хто, якщо раптом незнайомі.$t$, null, null, null),
($t$chat$t$, 14, false, $t$Анекдот дня$t$, $t$Кожен розповідає найгірший анекдот, який знає. Хто розсмішить хоч когось, отримує титул «Гуморист тижня».$t$, null, null, null),
($t$chat$t$, 15, true, $t$Тест на дружбу$t$, $t$Хтось створює 5 запитань «Наскільки ти мене знаєш?» Інші відповідають. Переможець отримує право змінити назву чату.$t$, null, null, null),
($t$chat$t$, 16, false, $t$Фото робочого місця$t$, $t$Кожен кидає фото свого робочого місця чи столу прямо зараз. Без прибирання.$t$, null, null, null),
($t$chat$t$, 17, false, $t$Порада дня$t$, $t$Кожен дає найгіршу пораду, яку можна дати. «Якщо не знаєш, що робити — з'їж ще одну шоколадку».$t$, null, null, null),
($t$chat$t$, 18, true, $t$Ностальгія$t$, $t$Кожен пише одну річ, яку ви робили разом і яку варто повторити. Голосуйте за найкращу.$t$, null, null, null),
($t$chat$t$, 19, false, $t$Вгадай фільм$t$, $t$Кожен описує фільм трьома емодзі. Інші вгадують.$t$, null, null, null),
($t$chat$t$, 20, false, $t$Перша фраза$t$, $t$Кожен пише першу фразу, яку колись сказав комусь із чату. Хто пам'ятає?$t$, null, null, null),
($t$chat$t$, 21, true, $t$Моє селфі зараз$t$, $t$Кожен кидає селфі прямо зараз, де б він не був. Без підготовки. Зараз — значить зараз.$t$, null, null, null),
($t$chat$t$, 22, false, $t$Рейтинг талантів$t$, $t$Опитування: хто найкраще готує, хто найкраще співає, хто найкраще паркується.$t$, null, null, null),
($t$chat$t$, 23, false, $t$Дивна покупка$t$, $t$Кожен ділиться найдивнішою покупкою за останній рік. Фото обов'язкове.$t$, null, null, null),
($t$chat$t$, 24, true, $t$Голосування за зустріч$t$, $t$Ну все, чат реанімовано. Створіть опитування: «Коли нарешті зустрінемось?» З датами.$t$, null, null, null),
($t$chat$t$, 25, false, $t$Прогноз на рік$t$, $t$Кожен робить прогноз для кожного учасника на наступний рік. Закріпіть повідомлення і перевірте через рік.$t$, null, null, null),
($t$chat$t$, 26, false, $t$Фото з минулого року$t$, $t$Кожен кидає фото з того ж дня минулого року. Що змінилося?$t$, null, null, null),
($t$chat$t$, 27, true, $t$Чесне зізнання$t$, $t$Кожен зізнається, скільки разів за ці роки читав чат і не відповідав. Чесно.$t$, null, null, null),
($t$chat$t$, 28, false, $t$Нова назва чату$t$, $t$Кожен пропонує нову назву чату. Голосування. Переможна назва діє до наступної реанімації.$t$, null, null, null),
($t$chat$t$, 29, true, $t$Подяка$t$, $t$Кожен пише одне тепле повідомлення в чат: за що вдячний цим людям. Без іронії, хоча б раз.$t$, null, null, null),
($t$chat$t$, 30, true, $t$Пульс стабільний$t$, $t$Вітаємо, чат живий! Пульс стабільний.

Останнє завдання: призначте «чергового», який раз на тиждень кидатиме в чат питання дня. І зустріньтеся нарешті!$t$, null, null, null),
($t$ofis$t$, 1, true, $t$Старт$t$, $t$Киньте посилання в робочий чат. Перше завдання: кожен пише одне слово, яке описує його робочий тиждень. Без пояснень.$t$, null, null, null),
($t$ofis$t$, 2, false, $t$Робоче місце$t$, $t$Кожен кидає фото свого робочого місця прямо зараз. Без прибирання! Голосування за найзатишніше і найхаотичніше.$t$, null, null, null),
($t$ofis$t$, 3, true, $t$Улюблений снек$t$, $t$Кожен ділиться своїм улюбленим робочим снеком. Найпопулярніший можна принести в офіс завтра.$t$, null, null, null),
($t$ofis$t$, 4, false, $t$Перша робота$t$, $t$Кожен розповідає про свою найпершу роботу. Хто був офіціантом, хто роздавав листівки, хто продавав морозиво?$t$, null, null, null),
($t$ofis$t$, 5, true, $t$Пʼятничний плейлист$t$, $t$Кожен додає одну пісню в спільний робочий плейлист. Увімкніть його в кінці дня.$t$, null, null, null),
($t$ofis$t$, 6, false, $t$Чашка$t$, $t$Кожен кидає фото своєї робочої чашки і розповідає її історію. Звідки вона, чому саме вона.$t$, null, null, null),
($t$ofis$t$, 7, true, $t$Анонімна подяка$t$, $t$Кожен пише анонімну подяку колезі (через організатора або анонімну форму). Організатор публікує їх у чаті.$t$, null, null, null),
($t$ofis$t$, 8, true, $t$Дитяча мрія$t$, $t$Ким кожен мріяв стати в дитинстві? Чим ближче до космонавта, тим краще.$t$, null, null, null),
($t$ofis$t$, 9, false, $t$Лайфхак$t$, $t$Кожен ділиться одним робочим лайфхаком: гаряча клавіша, застосунок, спосіб не заснути після обіду.$t$, null, null, null),
($t$ofis$t$, 10, false, $t$Вгадай колегу$t$, $t$Організатор збирає по одному маловідомому факту про кожного. Публікує анонімно. Хто вгадає більше?$t$, null, null, null),
($t$ofis$t$, 11, true, $t$Хобі$t$, $t$Кожен розповідає про своє хобі поза роботою. Фото вітається. Можливо, у вас у команді таємний гончар.$t$, null, null, null),
($t$ofis$t$, 12, false, $t$Вид з вікна$t$, $t$Кожен кидає фото з вікна, біля якого працює. Особливо цікаво для тих, хто працює з дому.$t$, null, null, null),
($t$ofis$t$, 13, false, $t$Обідня рулетка$t$, $t$Сьогодні обідайте з колегою, з яким зазвичай не обідаєте. Організатор розподіляє пари випадково.$t$, null, null, null),
($t$ofis$t$, 14, true, $t$Голосування$t$, $t$Опитування в чаті: хто найкраще пише листи? Хто знає все про всіх? Хто ніколи не запізнюється? Позитивні номінації.$t$, null, null, null),
($t$ofis$t$, 15, false, $t$Робочий кринж$t$, $t$Кожен ділиться своїм найкринжовішим робочим моментом: відповів «всім» замість одного, забув вимкнути мікрофон на дзвінку.$t$, null, null, null),
($t$ofis$t$, 16, false, $t$Тварини команди$t$, $t$Кожен кидає фото свого кота, собаки, рибки чи кімнатної рослини. Переможець отримує титул «Маскот тижня».$t$, null, null, null),
($t$ofis$t$, 17, true, $t$Порада новачку$t$, $t$Яку пораду кожен дав би новачку в команді? Зберіть усі в один документ — це ваш неофіційний онбординг.$t$, null, null, null),
($t$ofis$t$, 18, false, $t$Емодзі-статус$t$, $t$Кожен описує свій настрій на роботі трьома емодзі. Хто кого краще розуміє?$t$, null, null, null),
($t$ofis$t$, 19, false, $t$Робочий ранок$t$, $t$Як починається ранок кожного? Будильник, кава, дорога. Кидайте фото свого ранку.$t$, null, null, null),
($t$ofis$t$, 20, true, $t$Подяка вголос$t$, $t$Кожен згадує колегу, який допоміг йому цього місяця, і дякує в чаті публічно. Конкретно, за що.$t$, null, null, null),
($t$ofis$t$, 21, false, $t$Найкраща відпустка$t$, $t$Кожен ділиться фото з найкращої відпустки. Куди поїхати наступного разу, порадить команда.$t$, null, null, null),
($t$ofis$t$, 22, false, $t$Хто я?$t$, $t$Організатор загадує колегу. Інші вгадують питаннями «так/ні» в чаті.$t$, null, null, null),
($t$ofis$t$, 23, true, $t$Командний обід$t$, $t$Пообідайте всією командою: в офісі, кафе чи онлайн з доставкою кожному.$t$, null, null, null),
($t$ofis$t$, 24, false, $t$Цитати команди$t$, $t$Згадайте найкращі фрази, які звучали на роботі. Зберіть «Золотий фонд цитат» в один документ.$t$, null, null, null),
($t$ofis$t$, 25, false, $t$Скріншот робочого столу$t$, $t$Кожен кидає скріншот робочого столу комп'ютера. 400 іконок? Ідеальний порядок? Шпалери з котами?$t$, null, null, null),
($t$ofis$t$, 26, true, $t$Таланти$t$, $t$Яким незвичним талантом володіє кожен? Готує ідеальний борщ, співає оперу, знає всі столиці світу?$t$, null, null, null),
($t$ofis$t$, 27, false, $t$Книга чи серіал$t$, $t$Кожен рекомендує одну книгу чи серіал. Зберіть список рекомендацій команди.$t$, null, null, null),
($t$ofis$t$, 28, true, $t$Номінації$t$, $t$Голосування: «Душа команди», «Найкращі меми», «Завжди допоможе», «Майстер дедлайнів». Переможці отримують паперові медалі.$t$, null, null, null),
($t$ofis$t$, 29, true, $t$Плани$t$, $t$Що команда хоче зробити разом: тімбілдинг, поїздка, спільний сніданок раз на місяць? Обговоріть і оберіть одне.$t$, null, null, null),
($t$ofis$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях разом!

Кожен пише одне слово, яке описує команду. Порівняйте з першим днем. А тепер — заслужена кава для всіх ☕$t$, null, null, null),
($t$z-uliublentsem$t$, 1, true, $t$Офіційне знайомство$t$, $t$Зробіть улюбленцю «паспорт»: ім'я, повне ім'я (у кота точно є), дата народження, улюблена їжа, найгірша звичка, суперсила.

Роздрукуйте або напишіть від руки і повісьте на холодильник.$t$, null, null, null),
($t$z-uliublentsem$t$, 2, true, $t$Фотосесія$t$, $t$Влаштуйте улюбленцю фотосесію: гарне світло біля вікна, смаколик у руці над камерою. Мінімум 20 кадрів. Хоч один буде шедевр.$t$, null, null, null),
($t$z-uliublentsem$t$, 3, false, $t$Іграшка з підручних засобів$t$, $t$Зробіть нову іграшку: м'ячик з фольги, вудочку з палички і мотузки, лабіринт з коробки. Що сподобалося найбільше?$t$, null, null, null),
($t$z-uliublentsem$t$, 4, true, $t$Новий маршрут$t$, $t$Для пса: прогуляйтеся новим маршрутом, хай нюхає нові запахи. Для кота: відкрийте йому нову кімнату чи шафу під наглядом.$t$, null, null, null),
($t$z-uliublentsem$t$, 5, false, $t$Масаж$t$, $t$5 хвилин масажу для улюбленця: за вушками, підборіддя, спинка. Дивіться, де йому найприємніше.$t$, null, null, null),
($t$z-uliublentsem$t$, 6, false, $t$День гурмана$t$, $t$Купіть новий смаколик для тварин або приготуйте безпечний домашній. Оцініть реакцію за 10-бальною шкалою.$t$, $t$Перевірте, що продукт безпечний саме для вашого виду тварин.$t$, null, null),
($t$z-uliublentsem$t$, 7, true, $t$Новий трюк$t$, $t$Почніть вчити улюбленця новому трюку: «дай лапу», «покрутись», «дай п'ять». Котів теж можна вчити. Ну, теоретично.$t$, null, null, null),
($t$z-uliublentsem$t$, 8, false, $t$Озвучка$t$, $t$Зніміть коротке відео з улюбленцем і озвучте, що він думає. Чим драматичніше, тим краще.$t$, null, null, null),
($t$z-uliublentsem$t$, 9, true, $t$Коробка$t$, $t$Дайте улюбленцю велику картонну коробку. Можна прорізати дірки. Спостерігайте за щастям.$t$, null, null, null),
($t$z-uliublentsem$t$, 10, false, $t$Вичісування$t$, $t$Ретельно вичешіть улюбленця. Скільки шерсті назбирали? Можна зробити з неї маленьку «копію» тварини.$t$, null, null, null),
($t$z-uliublentsem$t$, 11, false, $t$Друзі$t$, $t$Влаштуйте улюбленцю зустріч з другом: інший пес на прогулянці або гості, які люблять котів.$t$, null, null, null),
($t$z-uliublentsem$t$, 12, true, $t$День ліні$t$, $t$Проведіть з улюбленцем ледачий день: подрімайте разом на дивані. Він робить це щодня, а ви сьогодні.$t$, null, null, null),
($t$z-uliublentsem$t$, 13, true, $t$Лист від улюбленця$t$, $t$Напишіть лист від імені улюбленця до вас. Про що він скаржиться? За що дякує? Що вимагає?$t$, null, null, null),
($t$z-uliublentsem$t$, 14, true, $t$Полювання$t$, $t$Сховайте смаколики по квартирі і нехай шукає. Для собак — по нюху, для котів — на висоті, в коробках.$t$, null, null, null),
($t$z-uliublentsem$t$, 15, false, $t$Куточок$t$, $t$Облаштуйте улюбленцю новий затишний куточок: плед, подушка, улюблена іграшка. Поставте біля вікна чи батареї.$t$, null, null, null),
($t$z-uliublentsem$t$, 16, false, $t$Відео-щоденник$t$, $t$Знімайте улюбленця протягом дня по 5 секунд. Увечері змонтуйте «один день з життя».$t$, null, null, null),
($t$z-uliublentsem$t$, 17, true, $t$Перевірка здоров'я$t$, $t$Огляньте вушка, зуби, кігті, лапи. Підстрижіть кігті, якщо треба. Запишіться до ветеринара, якщо давно не були.$t$, null, null, null),
($t$z-uliublentsem$t$, 18, false, $t$Гра в хованки$t$, $t$Сховайтеся в квартирі і покличте улюбленця. Знайде? Нагорода — смаколик і обійми.$t$, null, null, null),
($t$z-uliublentsem$t$, 19, false, $t$Портрет$t$, $t$Намалюйте портрет улюбленця. Не вмієте малювати? Тим краще. Повісьте на холодильник поруч з паспортом.$t$, null, null, null),
($t$z-uliublentsem$t$, 20, true, $t$Допомога безпритульним$t$, $t$Зробіть щось для тварин, яким пощастило менше: корм у притулок, донат, перепост оголошення про пошук дому.$t$, null, null, null),
($t$z-uliublentsem$t$, 21, false, $t$Музика$t$, $t$Увімкніть улюбленцю різну музику: класику, рок, звуки природи. Що йому подобається найбільше?$t$, null, null, null),
($t$z-uliublentsem$t$, 22, false, $t$Свято$t$, $t$Влаштуйте улюбленцю день народження (навіть якщо не сьогодні): особливий смаколик, нова іграшка, капелюшок на 3 секунди для фото.$t$, null, null, null),
($t$z-uliublentsem$t$, 23, true, $t$Біганина$t$, $t$Активний день: для пса — довга прогулянка або біг, для кота — 15 хвилин гри з вудочкою або лазерною указкою.$t$, null, null, null),
($t$z-uliublentsem$t$, 24, false, $t$Дзеркало$t$, $t$Покажіть улюбленцю дзеркало. Зніміть реакцію на відео.$t$, null, null, null),
($t$z-uliublentsem$t$, 25, false, $t$Згадати маленьким$t$, $t$Знайдіть фото улюбленця, коли він був малим. Порівняйте з теперішнім. Розкажіть історію, як він з'явився у вашому житті.$t$, null, null, null),
($t$z-uliublentsem$t$, 26, true, $t$Сімейний портрет$t$, $t$Зробіть гарне спільне фото: ви і улюбленець. Роздрукуйте і поставте в рамку.$t$, null, null, null),
($t$z-uliublentsem$t$, 27, false, $t$Нова смакота$t$, $t$Спробуйте новий корм або ласощі. Улюбленець — головний критик. Що скаже?$t$, null, null, null),
($t$z-uliublentsem$t$, 28, true, $t$Найкращі моменти$t$, $t$Зберіть 10 найкращих фото і відео за ці дні в один альбом. Назвіть його.$t$, null, null, null),
($t$z-uliublentsem$t$, 29, false, $t$Дякую$t$, $t$Скажіть улюбленцю вголос, за що ви йому вдячні. Так, вголос. Він усе розуміє.$t$, null, null, null),
($t$z-uliublentsem$t$, 30, true, $t$Фінал$t$, $t$Ви пройшли весь шлях разом 🐾

Оновіть паспорт улюбленця: що нового ви про нього дізналися? Нова суперсила? Новий трюк? Новий улюблений смаколик? Обійміть його (якщо він дозволить).$t$, null, null, null)
on conflict (theme, day) do update set
  short = excluded.short, title = excluded.title, body = excluded.body, tip = excluded.tip,
  link = excluded.link, link_label = excluded.link_label;

-- Контроль: у кожній темі 30 завдань, із них 14 short (має повернути 0 рядків)
select theme, count(*) as total, count(*) filter (where short) as short
from public.advent_theme_tasks where theme in ($t$blyzhche$t$, $t$pochatok$t$, $t$batky$t$, $t$shliub$t$, $t$reset$t$, $t$ne-vbyty$t$, $t$posud$t$, $t$kryndzh$t$, $t$pikantnyi$t$, $t$vidstan$t$, $t$chekaiu$t$, $t$dlia-sebe$t$, $t$pislia$t$, $t$sam-sobi$t$, $t$simia$t$, $t$pidlitok$t$, $t$mama-donka$t$, $t$tato$t$, $t$onuky$t$, $t$druzi$t$, $t$chat$t$, $t$ofis$t$, $t$z-uliublentsem$t$)
group by theme having count(*) <> 30 or count(*) filter (where short) <> 14;
