-- Адвент-календар для двох: схема Supabase. Виконайте цілком у SQL Editor.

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
