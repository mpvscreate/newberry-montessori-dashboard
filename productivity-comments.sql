-- Newberry Productivity: comments on needs. Runs after productivity-shared.sql.
-- Every comment is a record of its own, so two people can comment at the same time. Existing records are not touched.
alter table public.productivity_records drop constraint productivity_records_kind_check,
  add constraint productivity_records_kind_check check (kind in ('list', 'need', 'comment'));

-- the same as before, and now also takes comments
create or replace function public.productivity_sync(p_token text, p_items jsonb, p_since timestamptz default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o text := productivity_org(p_token);
begin
  if o is null then return jsonb_build_object('error', 'login'); end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) > 200 then return jsonb_build_object('error', 'items'); end if;
  insert into productivity_records as r (org, id, kind, data, deleted, edited)
  select distinct on (i->>'id') o, i->>'id', i->>'kind', i->'data', coalesce(i->'deleted' = 'true'::jsonb, false), (i->>'edited')::numeric::bigint
  from jsonb_array_elements(p_items) i
  where i->>'id' ~ '^[A-Za-z0-9_-]{1,60}$' and i->>'kind' in ('list', 'need', 'comment')
    and jsonb_typeof(i->'data') = 'object' and octet_length((i->'data')::text) <= 20000
    and i->>'edited' ~ '^[0-9]{1,15}$'
  order by i->>'id', (i->>'edited')::numeric desc
  on conflict (org, id) do update set data = excluded.data, deleted = excluded.deleted, edited = excluded.edited, updated_at = now()
    where excluded.edited > r.edited and excluded.kind = r.kind;
  return jsonb_build_object('now', now(), 'items', coalesce((
    select jsonb_agg(jsonb_build_object('id', id, 'kind', kind, 'data', data, 'deleted', deleted, 'edited', edited))
    from productivity_records where org = o and (p_since is null or updated_at >= p_since)), '[]'::jsonb));
end $$;
