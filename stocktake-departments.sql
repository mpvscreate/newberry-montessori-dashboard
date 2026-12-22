-- Newberry Stock take: departments behind a PIN. Runs after stocktake-shared.sql; only adds, changes nothing that exists.
-- Each department keeps its records in its own stocktake_sheets row. Phones never learn that row's code: they hold a
-- session from the PIN login, and the functions below check on every call which department the session may open.
create table public.stocktake_setup (
  org text primary key check (org ~ '^[a-z0-9-]{3,40}$'),
  key_hash text not null,          -- sha256 of the one-time setup key
  used_at timestamptz
);
create table public.stocktake_access (
  org text not null references public.stocktake_setup(org) on delete cascade,
  dept text not null check (dept in ('manager', 'maintenance', 'cleaning', 'garden')),
  pin_hash text not null,          -- bcrypt
  code text,                       -- the department's stocktake_sheets row, never sent to a phone
  fails int not null default 0,
  locked_until timestamptz,
  primary key (org, dept)
);
create table public.stocktake_sessions (
  token_hash text primary key,     -- sha256 of the session kept on the phone
  org text not null,
  dept text not null,
  created_at timestamptz not null default now(),
  foreign key (org, dept) references public.stocktake_access(org, dept) on delete cascade
);
alter table public.stocktake_setup enable row level security;
alter table public.stocktake_access enable row level security;
alter table public.stocktake_sessions enable row level security;
revoke all on public.stocktake_setup, public.stocktake_access, public.stocktake_sessions from public, anon, authenticated;

create function public.stocktake_new_session(p_org text, p_dept text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare t text := encode(gen_random_bytes(32), 'hex');
begin
  insert into stocktake_sessions (token_hash, org, dept) values (encode(digest(t, 'sha256'), 'hex'), p_org, p_dept);
  return t;
end $$;

create function public.stocktake_session(p_token text) returns public.stocktake_sessions
language sql stable security definer set search_path = public, extensions as $$
  select s.* from stocktake_sessions s where s.token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex')
$$;

create function public.stocktake_pin_ok(p_dept text, p_pin text) returns boolean
language sql immutable set search_path = public as $$
  select coalesce(p_pin ~ '^[0-9]{4,12}$' and (p_dept <> 'manager' or length(p_pin) >= 6), false)
$$;

-- First use, once only: the manager opens the setup link and chooses the four PINs.
create function public.stocktake_setup_pins(p_org text, p_key text, p_pins jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d text;
begin
  perform 1 from stocktake_setup where org = p_org and used_at is null and key_hash = encode(digest(coalesce(p_key, ''), 'sha256'), 'hex') for update;
  if not found then return jsonb_build_object('error', 'key'); end if;
  foreach d in array array['manager', 'maintenance', 'cleaning', 'garden'] loop
    if not stocktake_pin_ok(d, p_pins->>d) then return jsonb_build_object('error', 'pin', 'dept', d); end if;
  end loop;
  if (select count(distinct value) from jsonb_each_text(p_pins)) < 4 then return jsonb_build_object('error', 'same'); end if;
  foreach d in array array['manager', 'maintenance', 'cleaning', 'garden'] loop
    insert into stocktake_access (org, dept, pin_hash, code)
    values (p_org, d, crypt(p_pins->>d, gen_salt('bf', 9)), case when d <> 'manager' then encode(gen_random_bytes(24), 'hex') end);
  end loop;
  update stocktake_setup set used_at = now() where org = p_org;
  return jsonb_build_object('token', stocktake_new_session(p_org, 'manager'), 'dept', 'manager');
end $$;

-- After 5 wrong PINs in a row the department waits 1 minute, then 2, 4 and so on up to an hour.
create function public.stocktake_login(p_org text, p_dept text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare a stocktake_access; f int;
begin
  select * into a from stocktake_access where org = p_org and dept = p_dept for update;
  if not found then return jsonb_build_object('error', 'setup'); end if;
  if a.locked_until > now() then
    return jsonb_build_object('error', 'wait', 'seconds', ceil(extract(epoch from a.locked_until - now())));
  end if;
  if p_pin is not null and length(p_pin) <= 12 and a.pin_hash = crypt(p_pin, a.pin_hash) then
    update stocktake_access set fails = 0, locked_until = null where org = p_org and dept = p_dept;
    return jsonb_build_object('token', stocktake_new_session(p_org, p_dept), 'dept', p_dept);
  end if;
  f := a.fails + 1;
  update stocktake_access set fails = f,
    locked_until = case when f >= 5 then now() + least(interval '1 hour', interval '1 minute' * power(2, least(f - 5, 10))) end
  where org = p_org and dept = p_dept;
  return jsonb_build_object('error', 'pin', 'left', greatest(0, 5 - f));
end $$;

-- The manager changes a PIN. Every phone using the old one is logged out, except the one the manager is holding.
create function public.stocktake_set_pin(p_token text, p_dept text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare s stocktake_sessions := stocktake_session(p_token);
begin
  if s.dept is distinct from 'manager' then return jsonb_build_object('error', 'login'); end if;
  if not stocktake_pin_ok(p_dept, p_pin) then return jsonb_build_object('error', 'pin'); end if;
  if exists (select 1 from stocktake_access where org = s.org and dept <> p_dept and pin_hash = crypt(p_pin, pin_hash)) then
    return jsonb_build_object('error', 'same');
  end if;
  update stocktake_access set pin_hash = crypt(p_pin, gen_salt('bf', 9)), fails = 0, locked_until = null where org = s.org and dept = p_dept;
  if not found then return jsonb_build_object('error', 'pin'); end if;
  delete from stocktake_sessions where org = s.org and dept = p_dept and token_hash <> s.token_hash;
  return jsonb_build_object('ok', true);
end $$;

create function public.stocktake_logout(p_token text) returns jsonb
language sql security definer set search_path = public, extensions as $$
  delete from stocktake_sessions where token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
  select jsonb_build_object('ok', true)
$$;

-- The one place that decides who may open what: your own department, or any of them for the manager.
create function public.stocktake_dept_code(p_token text, p_dept text) returns text
language plpgsql stable security definer set search_path = public as $$
declare s stocktake_sessions := stocktake_session(p_token);
begin
  if s.dept is null or (s.dept <> 'manager' and s.dept is distinct from p_dept) then return null; end if;
  return (select code from stocktake_access where org = s.org and dept = p_dept);
end $$;

create function public.stocktake_dept_push(p_token text, p_dept text, p_items jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c text := stocktake_dept_code(p_token, p_dept);
begin
  if c is null then return jsonb_build_object('error', 'login'); end if;
  return stocktake_push(c, jsonb_build_object('name', p_dept), p_items);
end $$;

create function public.stocktake_dept_pull(p_token text, p_dept text, p_since timestamptz default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c text := stocktake_dept_code(p_token, p_dept);
begin
  if c is null then return jsonb_build_object('error', 'login'); end if;
  return stocktake_pull(c, p_since);
end $$;

-- helpers are for the functions above only
revoke execute on function public.stocktake_new_session(text, text), public.stocktake_session(text),
  public.stocktake_pin_ok(text, text), public.stocktake_dept_code(text, text) from public, anon, authenticated;
revoke execute on function public.stocktake_setup_pins(text, text, jsonb), public.stocktake_login(text, text, text),
  public.stocktake_set_pin(text, text, text), public.stocktake_logout(text),
  public.stocktake_dept_push(text, text, jsonb), public.stocktake_dept_pull(text, text, timestamptz) from public;
grant execute on function public.stocktake_setup_pins(text, text, jsonb), public.stocktake_login(text, text, text),
  public.stocktake_set_pin(text, text, text), public.stocktake_logout(text),
  public.stocktake_dept_push(text, text, jsonb), public.stocktake_dept_pull(text, text, timestamptz) to anon, authenticated;
