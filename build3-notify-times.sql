-- Newberry Build 3: Notification times and quiet hours.
-- Run only with the user's explicit go-ahead. Deploy the two edge functions (build3-daily, build3-notify) first.

-- 1. which scheduled notification was already sent today, per project (so each goes once a day)
create table if not exists public.build3_sent (
  code text not null,
  mode text not null,
  day  date not null,
  sent_at timestamptz not null default now(),
  primary key (code, mode, day)
);
alter table public.build3_sent enable row level security;   -- server only, no policies

-- 2. messages that arrived during quiet hours, delivered when they end
create table if not exists public.build3_held (
  id bigserial primary key,
  code text not null,
  pids text[] not null,
  payload jsonb not null,
  created_at timestamptz not null default now()
);
create index if not exists build3_held_code on public.build3_held(code, id);
alter table public.build3_held enable row level security;   -- server only, no policies

-- 3. one timer every 15 minutes instead of five fixed ones; it follows each project's Notification times
select cron.unschedule(jobname) from cron.job where jobname in ('b3-morning','b3-tip','b3-tip-pick','b3-diary','b3-friday');
select cron.schedule('b3-due', '*/15 * * * *', $$select public.b3_nudge('due')$$);

-- Today's own tips and sends are marked so nothing goes twice on the day this is switched on
insert into public.build3_sent(code, mode, day)
select t.code, x.mode, t.day from public.build3_tips t
cross join (values ('pick'),('tip')) as x(mode)
where t.day = (now() at time zone 'Africa/Johannesburg')::date and t.sent
on conflict do nothing;

-- To undo: select cron.unschedule('b3-due'); then re-create the five jobs with
--   cron.schedule('b3-tip-pick','30 4 * * 1-6',$$select public.b3_nudge('pickprompt')$$)
--   cron.schedule('b3-morning','0 5 * * 1-6',$$select public.b3_nudge('morning')$$)
--   cron.schedule('b3-tip','0 5 * * 1-6',$$select public.b3_nudge('tip')$$)
--   cron.schedule('b3-diary','30 14 * * 1-5',$$select public.b3_nudge('afternoon')$$)
--   cron.schedule('b3-friday','0 14 * * 5',$$select public.b3_nudge('friday')$$)
