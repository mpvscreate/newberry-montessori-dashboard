-- Newberry Build 3: let the team see each other's emoji reactions on site log posts and updates.
-- Run on 2026-12-24 (migration build3_reactions_visible).
--
-- Reactions are saved as 'rcpt' records: {k:'logs'|'msgs', on:<post id>, p:<person>, from:<sender>, rx:<emoji or ''>, t}.
-- Saving needs no change: people can already write only their own 'rcpt' records.
-- Today a 'rcpt' record is sent only to the person who made it and to the sender. After this, a reaction (it has an
-- "rx" field) is also sent to everyone who can see the post it belongs to. Read records and OKs stay as private as before.
-- The only change to the live function (read on 2026-12-24) is the 'rcpt' line.
--
-- To undo: run this again with the 'rcpt' line back to:
--   when 'rcpt' then (b.data->>'p'=w.pid or b.data->>'from'=w.pid)

create or replace function public.build3_pull(p_code text, p_key text, p_since timestamp with time zone, p_lim integer default 40)
 returns table(kind text, id text, data jsonb, deleted boolean, u bigint, updated_at timestamp with time zone)
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare w public.build3_people; ar jsonb; mv int; mg boolean;
begin
  w:=public.b3_who(p_code,p_key); ar:=public.b3_areas(w.perm); mv:=(ar->>'money')::int; mg:=coalesce((w.perm->>'manage')::boolean,false);
  update public.build3_people p set last_seen=now() where p.code=p_code and p.pid=w.pid and (p.last_seen is null or p.last_seen<now()-interval '1 minute');
  return query select b.kind,b.id,
      case when b.kind='settings' and mv=0 and not mg then b.data-'budget'-'contract'-'estimate' else b.data end,
      b.deleted,b.u,b.updated_at
    from public.build3_records b
    where b.code=p_code and (p_since is null or b.updated_at>=p_since)
      and case b.kind
        when 'msgs' then ((b.data->'to') ? w.pid or (b.data->'to') ? 'all' or b.data->>'from'=w.pid)
        when 'rcpt' then (b.data->>'p'=w.pid or b.data->>'from'=w.pid
          or (b.data ? 'rx' and case b.data->>'k'
            when 'logs' then (mg or (ar->>'log')::int>=1)
            when 'msgs' then exists(select 1 from public.build3_records x
              where x.code=p_code and x.kind='msgs' and x.id=b.data->>'on'
                and ((x.data->'to') ? w.pid or (x.data->'to') ? 'all' or x.data->>'from'=w.pid))
            else false end))
        else (mg or case b.kind
          when 'costs' then mv>=1
          when 'pays' then mv>=1
          when 'trades' then mv>=1
          when 'docs' then case when coalesce(b.data->>'type','') in ('contract','quote','invoice') then mv>=1
                                when coalesce(b.data->>'type','')='drawing' then true
                                when coalesce(b.data->>'type','')='delivery' then (ar->>'docs')::int>=1 or (ar->>'mats')::int>=1
                                else (ar->>'docs')::int>=1 end
          when 'plans' then true
          when 'logs' then (ar->>'log')::int>=1
          when 'mats' then (ar->>'mats')::int>=1
          when 'sups' then (ar->>'mats')::int>=1
          when 'diary' then (ar->>'diary')::int>=1
          when 'furn' then (ar->>'furn')::int>=1
          when 'acts' then mv>=1 or coalesce(b.data->>'m','0')<>'1'
          when 'media' then mv>=1 or coalesce(b.data->>'m','0')<>'1'
          else true end) end
    order by b.updated_at limit least(coalesce(p_lim,40),100);
end $function$;
