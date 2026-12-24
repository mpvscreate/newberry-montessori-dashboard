-- Newberry Stock take: reminders on a chosen date and time, once or repeating, next to the one for when a count is due.
-- Run after stocktake-reminders.sql, then deploy supabase/functions/stocktake-notify, then publish the app.
alter table public.stocktake_push alter column at_time drop not null; -- empty: no reminder when a count is due
alter table public.stocktake_push
  add column plan_date date,        -- the first day
  add column plan_time text check (plan_time ~ '^[0-2][0-9]:[0-5][0-9]$'),
  add column plan_repeat text check (plan_repeat in ('once', 'week', 'month')),
  add column plan_told date;        -- the last day this one was sent

-- stocktake_push_save stays for phones that still have the older app
create function public.stocktake_remind_save(p_token text, p_sub jsonb, p_time text, p_date date, p_at text, p_repeat text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s stocktake_sessions := stocktake_session(p_token); n timestamp := now() at time zone 'Africa/Johannesburg';
  ep text := p_sub->>'endpoint'; r jsonb; gone date;
begin
  if s.token_hash is null then return jsonb_build_object('error', 'login'); end if;
  if p_time is null and p_date is null
    or p_date is not null and (coalesce(p_at, '') !~ '^[0-2][0-9]:[0-5][0-9]$' or coalesce(p_repeat, '') not in ('once', 'week', 'month') or p_date > n::date + 800)
    then return jsonb_build_object('error', 'bad'); end if;
  -- checks the phone's address and the limit, and saves the first part
  r := stocktake_push_save(p_token, p_sub, coalesce(p_time, '08:00'));
  if r ? 'error' then return r; end if;
  if p_at <= to_char(n, 'HH24:MI') then gone := n::date; end if; -- already past today, so not sent late today
  update stocktake_push set at_time = p_time,
    plan_told = case when (plan_date, plan_time, plan_repeat) is not distinct from (p_date, p_at, p_repeat) then plan_told else gone end,
    plan_date = p_date, plan_time = case when p_date is not null then p_at end, plan_repeat = case when p_date is not null then p_repeat end
  where endpoint = ep and token_hash = s.token_hash;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.stocktake_remind_save(text, jsonb, text, date, text, text) from public, anon, authenticated;
grant execute on function public.stocktake_remind_save(text, jsonb, text, date, text, text) to anon, authenticated;

select cron.schedule('stocktake-notify', '*/15 3-21 * * *', 'select public.stocktake_tick()'); -- every day, 05:00 to 23:45 in South Africa
