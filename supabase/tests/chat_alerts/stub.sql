create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
create table public.profiles (id uuid primary key default gen_random_uuid(), name text, is_admin boolean default false, chat_muted_until timestamptz);
create table public.chat_messages (id uuid primary key default gen_random_uuid(), user_id uuid references public.profiles (id), kind text default 'text', body text, media_path text, duration_ms integer, created_at timestamptz default now(), deleted_at timestamptz, deleted_by uuid, edited_at timestamptz, action_route text);
create table public.notifications (id uuid primary key default gen_random_uuid(), user_id uuid, title text, body text, action_type text, action_data jsonb);
create function public.current_tier(p uuid) returns text language sql stable as $$ select 'free'::text $$;
create view public.chat_feed with (security_invoker = false) as
  select m.id, m.user_id, m.kind, m.body, m.media_path, m.duration_ms, m.created_at, p.name as author_name,
         public.current_tier(m.user_id) as author_tier, coalesce(p.is_admin, false) as author_is_admin, m.edited_at, m.action_route
    from public.chat_messages m join public.profiles p on p.id = m.user_id where m.deleted_at is null;
create function public.notify_on_chat_message() returns trigger language plpgsql as $$ begin return new; end $$;
create trigger trg_chat_notify_all after insert on public.chat_messages for each row execute function public.notify_on_chat_message();
