-- On top of the friends stub: what else the live database has.
alter table storage.objects add column created_at timestamptz default now(), add column metadata jsonb;
create table public.chat_reports (id uuid primary key default gen_random_uuid(),
  message_id uuid not null references public.chat_messages (id) on delete cascade,
  reporter_id uuid not null references auth.users (id) on delete cascade, reason text,
  created_at timestamptz not null default now(), unique (message_id, reporter_id));
alter table public.chat_reports enable row level security;
create policy chat_reports_insert on public.chat_reports for insert to authenticated with check (reporter_id = auth.uid());
create policy chat_reports_select on public.chat_reports for select to authenticated using (public.is_admin());
grant select, insert on public.chat_reports to authenticated;
