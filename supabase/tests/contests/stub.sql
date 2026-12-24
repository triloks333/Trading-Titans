create extension if not exists pgcrypto;
create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated, service_role;
grant usage on schema public to anon, authenticated, service_role;
create table public.profiles (id uuid primary key, email text, name text, is_admin boolean default false, created_at timestamptz default now(), total_xp integer default 0,
  wallet_balance numeric default 11000, total_realized_pnl numeric default 0, plan text, referred_by uuid);
create table public.quotes_cache (symbol text, market text, price numeric, updated_at timestamptz default now(), primary key(symbol, market));
create table public.instruments (symbol text, name text, market text, instrument_type text, tradeable boolean);
create table public.market_holidays (market text, holiday_date date, name text);
create table public.market_special_sessions (id bigserial, market text, name text, opens_at timestamptz, closes_at timestamptz);
create table public.notifications (id uuid primary key default gen_random_uuid(), user_id uuid, title text, body text, is_read boolean, action_type text, action_data jsonb, created_at timestamptz default now());
create function public.league_week_start(p_at timestamptz default now()) returns timestamptz language sql immutable as $$ select (date_trunc('week', p_at at time zone 'Asia/Kolkata')) at time zone 'Asia/Kolkata'; $$;
create function public.is_admin() returns boolean language sql stable security definer as $$ select coalesce((select is_admin from public.profiles where id = auth.uid()), false) $$;
grant select on all tables in schema public to authenticated;
alter default privileges in schema public grant select, insert, update, delete on tables to authenticated, service_role;
create table public.wallet_transactions (user_id uuid, amount numeric, balance_before numeric, balance_after numeric, kind text, description text);
-- The real functions live only in production (retention pushes); these keep the parts the Cup relies on.
create table public.retention_push_log (user_id uuid, kind text, sent_on date default (now() at time zone 'Asia/Kolkata')::date, primary key (user_id, kind, sent_on));
create function public.rp_eligible(p_user uuid, p_kind text, p_pref text, p_cap_exempt boolean default false) returns boolean language sql stable as $$
  select not exists (select 1 from public.retention_push_log l where l.user_id = p_user and l.kind = p_kind) $$;
create function public.rp_send(p_user uuid, p_kind text, p_title text, p_body text, p_action_type text, p_action_data jsonb) returns boolean language plpgsql as $$
begin
  insert into public.retention_push_log (user_id, kind) values (p_user, p_kind) on conflict do nothing;
  if not found then return false; end if;
  insert into public.notifications (user_id, title, body, action_type, action_data)
  values (p_user, left(p_title, 80), left(p_body, 180), p_action_type, p_action_data);
  return true;
end $$;
