-- Newberry Stock take: only wake the reminder sender when a phone could be due one, and give it 20 seconds to answer instead of 5.
-- The sender still decides for itself; this only skips the runs where there is nothing to do.
create or replace function public.stocktake_tick() returns void
language plpgsql security definer set search_path = public as $$
declare n timestamp := now() at time zone 'Africa/Johannesburg'; m int := extract(hour from n)::int * 60 + extract(minute from n)::int;
begin
  if not exists (select 1 from stocktake_push where
      told is distinct from n::date and m - (left(at_time, 2)::int * 60 + right(at_time, 2)::int) between 0 and 181
      or plan_date <= n::date and plan_told is distinct from n::date and m - (left(plan_time, 2)::int * 60 + right(plan_time, 2)::int) between 0 and 181)
    then return; end if;
  perform net.http_post(
    url := 'https://oikwudpqmbnssttatlhc.supabase.co/functions/v1/stocktake-notify',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-key', (select v from build3_secrets where k = 'cron_key')),
    body := '{}'::jsonb, timeout_milliseconds := 20000);
end $$;
