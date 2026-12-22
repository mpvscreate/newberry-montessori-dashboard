-- Newberry Stock take: shared lists, version 2 (items and checklists as general records).
-- Runs on the shared Supabase project after the first stocktake_shared_sheets migration.
-- Stops if there is anything in the old layout, because it removes the old columns.
do $$ begin
  if exists (select 1 from public.stocktake_items) then
    raise exception 'stocktake_items is not empty, move the data first';
  end if;
end $$;

alter table public.stocktake_items
  drop column name, drop column item_code, drop column expected, drop column counted,
  add column kind text not null default 'item' check (kind in ('item', 'list')),
  add column data jsonb not null default '{}'::jsonb check (jsonb_typeof(data) = 'object' and length(data::text) <= 20000);

create or replace function public.stocktake_push(p_code text, p_sheet jsonb, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  it jsonb;
  v_now timestamptz := clock_timestamp();
begin
  if p_code is null or p_code !~ '^[A-Za-z0-9_-]{20,64}$' then raise exception 'invalid share code'; end if;
  if jsonb_typeof(coalesce(p_items, '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p_items, '[]'::jsonb)) > 500 then
    raise exception 'invalid record list';
  end if;

  insert into public.stocktake_sheets as s (code, name, edited_ms, server_at)
  values (p_code, left(coalesce(nullif(p_sheet->>'name', ''), 'Stock take'), 120), coalesce((p_sheet->>'edited')::bigint, 0), v_now)
  on conflict (code) do update set name = excluded.name, edited_ms = excluded.edited_ms, server_at = excluded.server_at
  where s.edited_ms < excluded.edited_ms;

  for it in select value from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    insert into public.stocktake_items as t (code, item_id, kind, data, deleted, edited_ms, server_at)
    values (p_code, it->>'id', coalesce(it->>'kind', 'item'), coalesce(it->'data', '{}'::jsonb),
            coalesce((it->>'deleted')::boolean, false), coalesce((it->>'edited')::bigint, 0), v_now)
    on conflict (code, item_id) do update set
      kind = excluded.kind, data = excluded.data, deleted = excluded.deleted,
      edited_ms = excluded.edited_ms, server_at = excluded.server_at
    where t.edited_ms < excluded.edited_ms;
  end loop;
  return jsonb_build_object('ok', true, 'server_at', v_now);
end $$;

create or replace function public.stocktake_pull(p_code text, p_since timestamptz default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_sheet jsonb; v_items jsonb;
begin
  if p_code is null or p_code !~ '^[A-Za-z0-9_-]{20,64}$' then raise exception 'invalid share code'; end if;
  select jsonb_build_object('name', s.name, 'edited', s.edited_ms) into v_sheet
    from public.stocktake_sheets s where s.code = p_code;
  select coalesce(jsonb_agg(jsonb_build_object('id', t.item_id, 'kind', t.kind, 'data', t.data,
      'deleted', t.deleted, 'edited', t.edited_ms) order by t.item_id), '[]'::jsonb) into v_items
    from public.stocktake_items t
    where t.code = p_code and (p_since is null or t.server_at > p_since);
  return jsonb_build_object('sheet', v_sheet, 'items', v_items, 'now', clock_timestamp());
end $$;
