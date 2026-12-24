-- Newberry Productivity: one shared list for the team, behind one PIN. Only adds, changes nothing that exists.
-- The tables are closed to everyone. Phones hold a session from the PIN login, and every function checks it.
create table public.productivity_team (
  org text primary key check (org ~ '^[a-z0-9-]{3,40}$'),
  key_hash text not null,          -- sha256 of the one-time setup code
  used_at timestamptz,
  pin_hash text,                   -- bcrypt, chosen by the user in the app
  fails int not null default 0,
  locked_until timestamptz
);
create table public.productivity_sessions (
  token_hash text primary key,     -- sha256 of the session kept on the phone
  org text not null references public.productivity_team(org) on delete cascade,
  created_at timestamptz not null default now()
);
create table public.productivity_records (
  org text not null references public.productivity_team(org) on delete cascade,
  id text not null,
  kind text not null check (kind in ('list', 'need')),
  data jsonb not null,
  deleted boolean not null default false,
  edited bigint not null,          -- when it was changed on the phone; the newest change wins
  updated_at timestamptz not null default now(),
  primary key (org, id)
);
create index productivity_records_since on public.productivity_records (org, updated_at);
create table public.productivity_photos (
  org text not null references public.productivity_team(org) on delete cascade,
  id text not null,
  data bytea not null,
  created_at timestamptz not null default now(),
  primary key (org, id)
);
alter table public.productivity_team enable row level security;
alter table public.productivity_sessions enable row level security;
alter table public.productivity_records enable row level security;
alter table public.productivity_photos enable row level security;
revoke all on public.productivity_team, public.productivity_sessions, public.productivity_records, public.productivity_photos from public, anon, authenticated;

create function public.productivity_new_session(p_org text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare t text := encode(gen_random_bytes(32), 'hex');
begin
  insert into productivity_sessions (token_hash, org) values (encode(digest(t, 'sha256'), 'hex'), p_org);
  return t;
end $$;

create function public.productivity_org(p_token text) returns text
language sql stable security definer set search_path = public, extensions as $$
  select org from productivity_sessions where token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex')
$$;

-- Null when the PIN is right. After 5 wrong PINs in a row everyone waits 1 minute, then 2, 4 and so on up to an hour.
create function public.productivity_check_pin(p_org text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare t productivity_team; f int;
begin
  select * into t from productivity_team where org = p_org for update;
  if not found or t.pin_hash is null then return jsonb_build_object('error', 'setup'); end if;
  if t.locked_until > now() then
    return jsonb_build_object('error', 'wait', 'seconds', ceil(extract(epoch from t.locked_until - now())));
  end if;
  if p_pin is not null and length(p_pin) <= 12 and t.pin_hash = crypt(p_pin, t.pin_hash) then
    update productivity_team set fails = 0, locked_until = null where org = p_org;
    return null;
  end if;
  f := t.fails + 1;
  update productivity_team set fails = f,
    locked_until = case when f >= 5 then now() + least(interval '1 hour', interval '1 minute' * power(2, least(f - 5, 10))) end
  where org = p_org;
  return jsonb_build_object('error', 'pin', 'left', greatest(0, 5 - f));
end $$;

-- First use, once only: whoever has the setup code chooses the team PIN.
create function public.productivity_setup(p_org text, p_key text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform 1 from productivity_team where org = p_org and used_at is null and key_hash = encode(digest(coalesce(p_key, ''), 'sha256'), 'hex') for update;
  if not found then return jsonb_build_object('error', 'key'); end if;
  if p_pin is null or p_pin !~ '^[0-9]{6,12}$' then return jsonb_build_object('error', 'format'); end if;
  update productivity_team set pin_hash = crypt(p_pin, gen_salt('bf', 9)), used_at = now() where org = p_org;
  return jsonb_build_object('token', productivity_new_session(p_org));
end $$;

create function public.productivity_login(p_org text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e jsonb := productivity_check_pin(p_org, p_pin);
begin
  if e is not null then return e; end if;
  return jsonb_build_object('token', productivity_new_session(p_org));
end $$;

-- Anyone in the team who knows the PIN may change it. Every other phone is then logged out.
create function public.productivity_set_pin(p_token text, p_old text, p_new text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare o text := productivity_org(p_token); e jsonb;
begin
  if o is null then return jsonb_build_object('error', 'login'); end if;
  if p_new is null or p_new !~ '^[0-9]{6,12}$' then return jsonb_build_object('error', 'format'); end if;
  e := productivity_check_pin(o, p_old);
  if e is not null then return e; end if;
  update productivity_team set pin_hash = crypt(p_new, gen_salt('bf', 9)) where org = o;
  delete from productivity_sessions where org = o and token_hash <> encode(digest(p_token, 'sha256'), 'hex');
  return jsonb_build_object('ok', true);
end $$;

create function public.productivity_logout(p_token text) returns jsonb
language sql security definer set search_path = public, extensions as $$
  delete from productivity_sessions where token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
  select jsonb_build_object('ok', true)
$$;

-- Takes this phone's changes and gives back everything that changed since its last visit.
create function public.productivity_sync(p_token text, p_items jsonb, p_since timestamptz default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o text := productivity_org(p_token);
begin
  if o is null then return jsonb_build_object('error', 'login'); end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) > 200 then return jsonb_build_object('error', 'items'); end if;
  insert into productivity_records as r (org, id, kind, data, deleted, edited)
  select distinct on (i->>'id') o, i->>'id', i->>'kind', i->'data', coalesce(i->'deleted' = 'true'::jsonb, false), (i->>'edited')::numeric::bigint
  from jsonb_array_elements(p_items) i
  where i->>'id' ~ '^[A-Za-z0-9_-]{1,60}$' and i->>'kind' in ('list', 'need')
    and jsonb_typeof(i->'data') = 'object' and octet_length((i->'data')::text) <= 20000
    and i->>'edited' ~ '^[0-9]{1,15}$'
  order by i->>'id', (i->>'edited')::numeric desc
  on conflict (org, id) do update set data = excluded.data, deleted = excluded.deleted, edited = excluded.edited, updated_at = now()
    where excluded.edited > r.edited and excluded.kind = r.kind;
  return jsonb_build_object('now', now(), 'items', coalesce((
    select jsonb_agg(jsonb_build_object('id', id, 'kind', kind, 'data', data, 'deleted', deleted, 'edited', edited))
    from productivity_records where org = o and (p_since is null or updated_at >= p_since)), '[]'::jsonb));
end $$;

create function public.productivity_photo_put(p_token text, p_id text, p_data text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o text := productivity_org(p_token); b bytea;
begin
  if o is null then return jsonb_build_object('error', 'login'); end if;
  if p_id is null or p_id !~ '^[A-Za-z0-9_-]{1,60}$' or p_data is null or length(p_data) > 1400000 then return jsonb_build_object('error', 'photo'); end if;
  begin b := decode(p_data, 'base64'); exception when others then return jsonb_build_object('error', 'photo'); end;
  if substring(b from 1 for 3) <> '\xffd8ff'::bytea then return jsonb_build_object('error', 'photo'); end if; -- JPEG only
  -- photos that no need has used for 30 days make room for new ones
  delete from productivity_photos p where p.org = o and p.created_at < now() - interval '30 days' and not exists (
    select 1 from productivity_records r where r.org = o and r.kind = 'need' and r.data->'photos' ? p.id and (not r.deleted or r.updated_at > now() - interval '30 days'));
  if (select count(*) from productivity_photos where org = o) >= 1000 then return jsonb_build_object('error', 'full'); end if;
  insert into productivity_photos (org, id, data) values (o, p_id, b) on conflict do nothing;
  return jsonb_build_object('ok', true);
end $$;

create function public.productivity_photo_get(p_token text, p_id text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare o text := productivity_org(p_token);
begin
  if o is null then return jsonb_build_object('error', 'login'); end if;
  return jsonb_build_object('photo', (select replace(encode(data, 'base64'), E'\n', '') from productivity_photos where org = o and id = p_id));
end $$;

-- helpers are for the functions above only
revoke execute on function public.productivity_new_session(text), public.productivity_org(text),
  public.productivity_check_pin(text, text) from public, anon, authenticated;
revoke execute on function public.productivity_setup(text, text, text), public.productivity_login(text, text),
  public.productivity_set_pin(text, text, text), public.productivity_logout(text),
  public.productivity_sync(text, jsonb, timestamptz), public.productivity_photo_put(text, text, text),
  public.productivity_photo_get(text, text) from public;
grant execute on function public.productivity_setup(text, text, text), public.productivity_login(text, text),
  public.productivity_set_pin(text, text, text), public.productivity_logout(text),
  public.productivity_sync(text, jsonb, timestamptz), public.productivity_photo_put(text, text, text),
  public.productivity_photo_get(text, text) to anon, authenticated;
