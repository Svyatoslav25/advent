-- 15.12.2026: джерело покупки (UTM) і позначка «Purchase уже надіслано в Meta».
-- Запустити один раз у Supabase → SQL Editor ДО ручного деплою функції advent. Нічого не видаляє.
alter table advent_access add column if not exists utm text;          -- "utm_source|utm_medium|utm_campaign|utm_content"
alter table advent_access add column if not exists px_at timestamptz; -- коли браузер отримав право надіслати Purchase

-- Старим покупкам ставимо позначку, щоб їм Purchase повторно не полетів
update advent_access set px_at = coalesce(paid_at, now()) where paid and px_at is null;

-- Звіт: продажі за джерелами
-- select coalesce(split_part(utm, '|', 1), '(невідомо)') as src, count(*) as sales, sum(coalesce(price_kop, 12900)) / 100 as uah
-- from advent_access where paid group by 1 order by 2 desc;
