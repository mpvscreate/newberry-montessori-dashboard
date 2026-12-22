-- Newberry Stock take: phone reminders when a count is due or late.
-- NOT APPLIED. Needs the user's yes. Then deploy supabase/functions/stocktake-notify (verify_jwt off: it checks the cron key itself).
-- Uses the push keys and cron key already kept in build3_secrets. Nothing there is changed.
-- To stop: select cron.unschedule('stocktake-notify');
create table public.stocktake_push (
  endpoint text primary key,
  token_hash text not null references public.stocktake_sessions(token_hash) on delete cascade, -- logging out or a new PIN ends the reminders too
  p256dh text not null,
  auth text not null,
  at_time text not null check (at_time ~ '^[0-2][0-9]:[0-5][0-9]$'),
  told date                         -- the last day this phone was reminded
);
create index on public.stocktake_push (token_hash);
alter table public.stocktake_push enable row level security;
revoke all on public.stocktake_push from public, anon, authenticated;

create function public.stocktake_push_key(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s stocktake_sessions := stocktake_session(p_token);
begin
  if s.token_hash is null then return jsonb_build_object('error', 'login'); end if;
  return jsonb_build_object('key', (select v from build3_secrets where k = 'vapid_public'));
end $$;

create function public.stocktake_push_save(p_token text, p_sub jsonb, p_time text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s stocktake_sessions := stocktake_session(p_token);
  ep text := p_sub->>'endpoint'; d text := p_sub->'keys'->>'p256dh'; a text := p_sub->'keys'->>'auth';
begin
  if s.token_hash is null then return jsonb_build_object('error', 'login'); end if;
  if ep is null or d is null or a is null or length(ep) > 1000 or length(d) > 200 or length(a) > 100
    or ep !~ '^https://([a-z0-9-]+\.)*(googleapis\.com|push\.apple\.com|mozilla\.com|notify\.windows\.com)/'
    or coalesce(p_time, '') !~ '^[0-2][0-9]:[0-5][0-9]$' then return jsonb_build_object('error', 'bad'); end if;
  if (select count(*) from stocktake_push p join stocktake_sessions x using (token_hash) where x.org = s.org) >= 100
    and not exists (select 1 from stocktake_push where endpoint = ep) then return jsonb_build_object('error', 'full'); end if;
  insert into stocktake_push as p (endpoint, token_hash, p256dh, auth, at_time) values (ep, s.token_hash, d, a, p_time)
  on conflict (endpoint) do update set token_hash = excluded.token_hash, p256dh = excluded.p256dh, auth = excluded.auth, at_time = excluded.at_time;
  return jsonb_build_object('ok', true);
end $$;

create function public.stocktake_push_drop(p_token text, p_endpoint text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s stocktake_sessions := stocktake_session(p_token);
begin
  if s.token_hash is null then return jsonb_build_object('error', 'login'); end if;
  delete from stocktake_push where endpoint = p_endpoint and token_hash = s.token_hash;
  return jsonb_build_object('ok', true);
end $$;

create function public.stocktake_tick() returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from stocktake_push) then return; end if;
  perform net.http_post(
    url := 'https://oikwudpqmbnssttatlhc.supabase.co/functions/v1/stocktake-notify',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-key', (select v from build3_secrets where k = 'cron_key')),
    body := '{}'::jsonb);
end $$;

revoke all on function public.stocktake_push_key(text), public.stocktake_push_save(text, jsonb, text),
  public.stocktake_push_drop(text, text), public.stocktake_tick() from public, anon, authenticated;
grant execute on function public.stocktake_push_key(text), public.stocktake_push_save(text, jsonb, text),
  public.stocktake_push_drop(text, text) to anon, authenticated;

select cron.schedule('stocktake-notify', '*/15 4-15 * * 1-5', $$select public.stocktake_tick()$$); -- 06:00 to 17:45 in South Africa
