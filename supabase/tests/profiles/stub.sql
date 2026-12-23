-- What the profile migration needs on top of the contests stub and migrations.
create function auth.jwt() returns jsonb language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
create schema storage;
grant usage on schema storage to authenticated;
create table storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text);
alter table storage.objects enable row level security;
grant select, insert, delete on storage.objects to authenticated;
create function storage.foldername(name text) returns text[] language sql immutable as $$ select (string_to_array(name, '/'))[1:array_length(string_to_array(name, '/'), 1) - 1] $$;

alter table public.profiles
  add column if not exists phone text, add column if not exists wallet_balance numeric default 0, add column if not exists share_trades boolean default false,
  add column if not exists login_streak integer default 0, add column if not exists last_login_date date;
alter table public.profiles enable row level security;
revoke all on public.profiles from authenticated;
grant select on public.profiles to authenticated;
create policy own on public.profiles for select using (auth.uid() = id or public.is_admin());

create table public.orders (id uuid primary key default gen_random_uuid(), user_id uuid, side text, market text, instrument_type text,
  status text, total numeric, realized_pnl numeric not null default 0, created_at timestamptz default now(), executed_at timestamptz);
create table public.realized_pnl_log (id uuid primary key default gen_random_uuid(), user_id uuid, pnl_amount numeric, pnl_type text, "timestamp" timestamptz default now());
create table public.trader_follows (follower_id uuid, trader_id uuid);
create table public.user_challenges (id uuid primary key default gen_random_uuid(), user_id uuid, challenge_key text);
create table public.test_tiers (user_id uuid primary key, tier text);
create function public.current_tier(p uuid default auth.uid()) returns text language sql stable security definer as $$ select coalesce((select tier from public.test_tiers where user_id = p), 'free') $$;
create table public.rate_limits (bucket_key text primary key, count integer, window_start timestamptz);
create function public.check_rate_limit(p_key text, p_max integer, p_window_seconds integer) returns boolean language plpgsql security definer as $$
declare v integer;
begin
  insert into public.rate_limits as r values (p_key, 1, now()) on conflict (bucket_key) do update set count = r.count + 1 returning count into v;
  return v <= p_max;
end $$;
revoke all on function public.check_rate_limit(text, integer, integer) from public;

-- Edit profile
alter table public.profiles add column if not exists country_code text;
create table auth.users (id uuid primary key, email text);
create function public.chat_contains_link(p_text text) returns boolean language sql immutable as $$ select p_text ~* '(://|www\.|\.com)' $$;
