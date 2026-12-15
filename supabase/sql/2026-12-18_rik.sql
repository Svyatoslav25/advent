-- «Наш рік» — гра-подарунок про рік пари (сторінки dliadvokh.com.ua/rik/, функція rik).
-- Запустити руками в Supabase → SQL Editor. Повторний запуск безпечний.

create table if not exists public.rik_gifts (
  id          uuid primary key default gen_random_uuid(),
  edit_key    uuid not null unique default gen_random_uuid(),  -- секрет автора: редагування і оплата
  view_key    text not null unique,                             -- коротке посилання для отримувача (?g=)
  data        jsonb not null default '{}'::jsonb,               -- імена, персонажі, місяці, записки, лист
  paid        boolean not null default false,
  paid_at     timestamptz,
  price_kop   integer,
  invoice_id  text unique,
  client_ip   text,
  client_ua   text,
  fbp         text,
  fbc         text,
  utm         jsonb,
  tg_id       bigint,                                           -- якщо автор увійшов через Telegram (бот Лапки)
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
alter table public.rik_gifts add column if not exists tg_id bigint;
create index if not exists rik_gifts_paid_idx on public.rik_gifts (paid, paid_at);

-- Доступ лише через функцію rik (service_role). Браузер напряму таблицю не бачить.
alter table public.rik_gifts enable row level security;
revoke all on public.rik_gifts from anon, authenticated;

-- Приватний кошик для фото й голосових: файли віддаються тільки тимчасовими підписаними посиланнями.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('rik', 'rik', false, 26214400,
        array['image/jpeg','image/webp','image/png','audio/webm','audio/mp4','audio/mpeg','audio/ogg','audio/aac','audio/x-m4a','video/mp4','video/quicktime','video/webm'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
