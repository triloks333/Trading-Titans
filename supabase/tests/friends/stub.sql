create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
create schema auth; create schema storage;
grant usage on schema public, auth, storage to anon, authenticated, service_role;
create table auth.users (id uuid primary key, is_anonymous boolean default false);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('t.uid', true), '')::uuid $$;
grant execute on function auth.uid() to public;
create table storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects (id uuid default gen_random_uuid(), bucket_id text, name text);
alter table storage.objects enable row level security;
grant select, insert, delete on storage.objects to authenticated;
create function storage.foldername(name text) returns text[] language sql immutable as $$ select (string_to_array(name, '/'))[1:array_length(string_to_array(name, '/'), 1) - 1] $$;
create table public.profiles (id uuid primary key references auth.users (id) on delete cascade, name text, email text, plan text default 'free',
  is_admin boolean default false, referral_code text, referred_by uuid, chat_muted_until timestamptz, created_at timestamptz default now());
create table public.orders (id uuid primary key default gen_random_uuid(), user_id uuid, side text, status text, total numeric, realized_pnl numeric, executed_at timestamptz, created_at timestamptz default now());
create table public.notifications (id uuid primary key default gen_random_uuid(), user_id uuid, title text, body text, is_read boolean default false, action_type text, action_data jsonb, created_at timestamptz default now());
create table public.chat_mutes (user_id uuid primary key, muted_until timestamptz);
create table public.chat_messages (id uuid primary key default gen_random_uuid(), user_id uuid references public.profiles (id), kind text default 'text', body text, media_path text, duration_ms integer, created_at timestamptz default now(), deleted_at timestamptz, deleted_by uuid, edited_at timestamptz, action_route text);
create function public.is_admin() returns boolean language sql stable security definer as $$ select coalesce((select is_admin from public.profiles where id = auth.uid()), false) $$;
create function public.current_tier(p uuid) returns text language sql stable as $$ select plan from public.profiles where id = p $$;
create function public.league_week_start(p_at timestamptz default now()) returns timestamptz language sql stable as $$ select date_trunc('week', p_at) $$;
create view public.chat_feed with (security_invoker = false) as
  select m.id, m.user_id, m.kind, m.body, m.media_path, m.duration_ms, m.created_at, p.name as author_name,
         public.current_tier(m.user_id) as author_tier, coalesce(p.is_admin, false) as author_is_admin, m.edited_at, m.action_route
    from public.chat_messages m join public.profiles p on p.id = m.user_id where m.deleted_at is null;
create function public.notify_on_chat_message() returns trigger language plpgsql as $$ begin return new; end $$;
create trigger trg_chat_notify_all after insert on public.chat_messages for each row execute function public.notify_on_chat_message();
create publication supabase_realtime;
