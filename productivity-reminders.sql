-- Newberry Facilities: a phone reminder on work days with the needs that are due today or overdue. Runs after productivity-places.sql.
-- Also deploy supabase/functions/productivity-notify (verify_jwt off: it checks the cron key itself).
-- Uses the push keys and cron key already kept in build3_secrets. Nothing there is changed.
-- To stop: select cron.unschedule('productivity-notify');
create table public.productivity_push (
  endpoint text primary key,
  token_hash text not null references public.productivity_sessions(token_hash) on delete cascade, -- logging out or a new PIN ends the reminders too
  p256dh text not null,
  auth text not null,
  at_time text not null check (at_time ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'),
  who text check (length(who) between 1 and 40), -- empty: every need, otherwise only the needs for this first name
  told date                         -- the last day this phone was reminded
);
create index on public.productivity_push (token_hash);
alter table public.productivity_push enable row level security;
revoke all on public.productivity_push from public, anon, authenticated;

create function public.productivity_push_key(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if productivity_org(p_token) is null then return jsonb_build_object('error', 'login'); end if;
  return jsonb_build_object('key', (select v from build3_secrets where k = 'vapid_public'));
end $$;

create function public.productivity_push_save(p_token text, p_sub jsonb, p_time text, p_who text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare o text := productivity_org(p_token); h text := encode(digest(coalesce(p_token, ''), 'sha256'), 'hex'); w text := nullif(left(trim(coalesce(p_who, '')), 40), '');
  ep text := p_sub->>'endpoint'; d text := p_sub->'keys'->>'p256dh'; a text := p_sub->'keys'->>'auth';
  n timestamp := now() at time zone 'Africa/Johannesburg'; gone date;
begin
  if o is null then return jsonb_build_object('error', 'login'); end if;
  if ep is null or d is null or a is null or length(ep) > 1000 or length(d) > 200 or length(a) > 100
    or ep !~ '^https://([a-z0-9-]+\.)*(googleapis\.com|push\.apple\.com|mozilla\.com|notify\.windows\.com)/'
    or coalesce(p_time, '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then return jsonb_build_object('error', 'bad'); end if;
  if (select count(*) from productivity_push p join productivity_sessions x using (token_hash) where x.org = o) >= 100
    and not exists (select 1 from productivity_push where endpoint = ep) then return jsonb_build_object('error', 'full'); end if;
  if p_time <= to_char(n, 'HH24:MI') then gone := n::date; end if; -- that time has passed, so it starts on the next work day
  insert into productivity_push as p (endpoint, token_hash, p256dh, auth, at_time, who, told) values (ep, h, d, a, p_time, w, gone)
  on conflict (endpoint) do update set token_hash = excluded.token_hash, p256dh = excluded.p256dh, auth = excluded.auth, who = excluded.who,
    told = case when p.at_time = excluded.at_time then p.told else excluded.told end, at_time = excluded.at_time;
  return jsonb_build_object('ok', true);
end $$;

create function public.productivity_push_drop(p_token text, p_endpoint text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  if productivity_org(p_token) is null then return jsonb_build_object('error', 'login'); end if;
  delete from productivity_push where endpoint = p_endpoint and token_hash = encode(digest(p_token, 'sha256'), 'hex');
  return jsonb_build_object('ok', true);
end $$;

create function public.productivity_tick() returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from productivity_push) then return; end if;
  perform net.http_post(
    url := 'https://oikwudpqmbnssttatlhc.supabase.co/functions/v1/productivity-notify',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-key', (select v from build3_secrets where k = 'cron_key')),
    body := '{}'::jsonb);
end $$;

revoke all on function public.productivity_push_key(text), public.productivity_push_save(text, jsonb, text, text),
  public.productivity_push_drop(text, text), public.productivity_tick() from public, anon, authenticated;
grant execute on function public.productivity_push_key(text), public.productivity_push_save(text, jsonb, text, text),
  public.productivity_push_drop(text, text) to anon, authenticated;

select cron.schedule('productivity-notify', '*/15 3-17 * * 1-5', 'select public.productivity_tick()'); -- 05:00 to 19:45 in South Africa
