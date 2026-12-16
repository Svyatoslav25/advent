-- «Наш рік»: вхід через застосунок Telegram (бот Лапки)
-- Сайт створює код (функція rik, action=tgcode) і відкриває t.me/lapka_v_lapku_bot?start=rik_<код>.
-- Бот Лапки після Start записує сюди user_id і first_name. Код живе 15 хвилин і одноразовий.
create table if not exists public.rik_login_codes (
  code text primary key,
  user_id bigint,
  first_name text,
  created_at timestamptz not null default now()
);
alter table public.rik_login_codes enable row level security;
revoke all on public.rik_login_codes from anon, authenticated;
create index if not exists rik_login_codes_created on public.rik_login_codes (created_at);
