create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.sub', true), '')::uuid $$;
grant usage on schema auth, public to anon, authenticated;
create table public.push_tokens (id uuid primary key default gen_random_uuid(), user_id uuid not null, token text unique not null, platform text not null, created_at timestamptz not null default now(), last_seen_at timestamptz not null default now(), is_active boolean not null default true, channel_set smallint not null default 1);
alter table public.push_tokens enable row level security;
create policy "Users can manage own tokens" on public.push_tokens for all using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
grant select, insert, update, delete on public.push_tokens to authenticated;
create table public.push_daily_count (user_id uuid, sent_on date, n integer, primary key (user_id, sent_on));
