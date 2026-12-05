-- Newberry Build 3: let team members ask for building changes (kind 'changes').
-- NOT RUN. Needs the user's explicit go-ahead before it is applied.
--
-- Without this, only the Project Lead can save a change; the app already lets everyone read them.
-- Rules this adds:
--   * anyone who can edit at least one area may add or edit a change,
--   * only the Project Lead may approve or decline (status 'approved' / 'declined'),
--   * only people who can edit money may set or change the price.

create or replace function public.b3_can_write(w build3_people, k text, d jsonb)
 returns boolean
 language plpgsql
 immutable
as $function$
declare ar jsonb:=public.b3_areas(w.perm); m int:=(ar->>'money')::int; mon boolean:=coalesce(d->>'type','') in ('contract','quote','invoice'); dl boolean:=coalesce(d->>'type','')='delivery';
        anyw boolean:=((ar->>'tasks')::int=2 or (ar->>'log')::int=2 or (ar->>'mats')::int=2 or (ar->>'docs')::int=2 or (ar->>'diary')::int=2 or (ar->>'furn')::int=2 or (ar->>'money')::int=2);
begin
  if coalesce((w.perm->>'manage')::boolean,false) and k not in ('msgs','rcpt') then return true; end if;
  if k='tasks' then return (ar->>'tasks')::int=2; end if;
  if k='furn' then return (ar->>'furn')::int=2; end if;
  if k in ('mats','sups') then return (ar->>'mats')::int=2; end if;
  if k='plans' then return (ar->>'docs')::int=2; end if;
  if k='settings' then return (ar->>'tasks')::int=2 or m=2; end if;
  if k='logs' then return (ar->>'log')::int=2; end if;
  if k='diary' then return (ar->>'diary')::int=2; end if;
  if k='changes' then return anyw; end if;
  if k in ('costs','pays','trades') then return m=2; end if;
  if k='docs' then
    if mon then return m=2;
    elsif dl then return (ar->>'mats')::int=2 or (ar->>'docs')::int=2 or m=2;
    else return (ar->>'docs')::int=2 or m=2; end if;
  end if;
  if k in ('acts','media') then if coalesce(d->>'m','0')='1' then return m=2; else return anyw; end if; end if;
  if k='msgs' then return (ar->>'upd')::int=2 and d->>'from'=w.pid; end if;
  if k='rcpt' then return d->>'p'=w.pid; end if;
  return false;
end $function$;

-- build3_upsert: add the two checks for 'changes' next to the existing tasks/furn check.
-- (Same function as today, with the marked block added.)
create or replace function public.build3_upsert(p_code text, p_key text, p_rows jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare w public.build3_people; r jsonb; k text; i text; d jsonb; nd jsonb; del boolean; uu bigint; old public.build3_records; rej jsonb:='[]'::jsonb; hasmoney boolean; isl boolean;
begin
  w:=public.b3_who(p_code,p_key);
  isl:=coalesce((w.perm->>'manage')::boolean,false);
  hasmoney:=isl or w.perm->>'money'='edit';
  for r in select * from jsonb_array_elements(p_rows) loop
    k:=r->>'kind'; i:=r->>'id'; d:=r->'data'; if jsonb_typeof(d)='null' then d:=null; end if;
    del:=coalesce((r->>'deleted')::boolean,false); uu:=coalesce((r->>'u')::bigint,0);
    select * into old from public.build3_records where code=p_code and kind=k and id=i;
    if not public.b3_can_write(w,k,coalesce(d,old.data)) or (old.data is not null and not public.b3_can_write(w,k,old.data)) then
      rej:=rej||to_jsonb(k||'|'||i); continue;
    end if;
    if k in ('tasks','furn') and not isl and d is not null then
      if (d->>'status')='done' and coalesce(old.data->>'status','')<>'done' then rej:=rej||to_jsonb(k||'|'||i); continue; end if;
      if coalesce(old.data->>'status','')='done' and (d->>'status')<>'done' then rej:=rej||to_jsonb(k||'|'||i); continue; end if;
    end if;
    -- added: changes
    if k='changes' and not isl then
      if d is not null and coalesce(d->>'status','') in ('approved','declined') and coalesce(old.data->>'status','')<>(d->>'status') then rej:=rej||to_jsonb(k||'|'||i); continue; end if;
      if d is not null and coalesce(old.data->>'status','') in ('approved','declined') and coalesce(d->>'status','') not in ('approved','declined','built') then rej:=rej||to_jsonb(k||'|'||i); continue; end if;
      if d is not null and not hasmoney and coalesce(d->>'price','')<>coalesce(old.data->>'price','') then rej:=rej||to_jsonb(k||'|'||i); continue; end if;
      if d is null and not hasmoney and coalesce(old.data->>'status','') in ('approved','built') then rej:=rej||to_jsonb(k||'|'||i); continue; end if;
    end if;
    -- end added
    nd:=d;
    if k='settings' and d is not null and not hasmoney then
      nd:=(d-'budget'-'contract'-'estimate')
        ||case when old.data ? 'budget' then jsonb_build_object('budget',old.data->'budget') else '{}'::jsonb end
        ||case when old.data ? 'contract' then jsonb_build_object('contract',old.data->'contract') else '{}'::jsonb end
        ||case when old.data ? 'estimate' then jsonb_build_object('estimate',old.data->'estimate') else '{}'::jsonb end;
    end if;
    insert into public.build3_records(code,kind,id,data,deleted,u,updated_at) values(p_code,k,i,nd,del,uu,clock_timestamp())
    on conflict(code,kind,id) do update set data=excluded.data, deleted=excluded.deleted, u=excluded.u, updated_at=excluded.updated_at
      where excluded.u >= public.build3_records.u;
  end loop;
  return rej;
end $function$;
