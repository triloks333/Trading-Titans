create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
create schema cron;
create table cron.job (jobname text, schedule text);
create function cron.unschedule(p text) returns boolean language sql as $$ delete from cron.job where jobname = p; select true $$;
insert into cron.job values ('notify-pending-expiring-soon', ''), ('execute-pending-us-orders', ''), ('expire-pending-stock-orders', ''), ('execute-pending-orders', '');
create table public.profiles (id uuid primary key, wallet_balance numeric, total_realized_pnl numeric default 0);
create table public.charge_configurations (id uuid primary key default gen_random_uuid(), config jsonb, effective_from timestamptz default now());
insert into public.charge_configurations (config) values ('{}');
create table public.app_flags (key text primary key, enabled boolean default false, description text, updated_at timestamptz default now());
create table public.instruments (symbol text, expiry_date text, lot_size int, instrument_type text);
create table public.market_holidays (market text, holiday_date date, name text, primary key (market, holiday_date));
create table public.quotes_cache (symbol text, market text, price numeric, previous_close numeric, name text, change numeric, change_pct numeric,
  day_low numeric, day_high numeric, open numeric, source text, updated_at timestamptz default now(), primary key (symbol, market));
create table public.notifications (id uuid primary key default gen_random_uuid(), user_id uuid, title text not null, body text not null,
  is_read boolean not null default false, action_type text, action_data jsonb, created_at timestamptz default now());
create table public.holdings (id uuid primary key default gen_random_uuid(), user_id uuid, symbol text, market text, quantity numeric, avg_price numeric, name text,
  created_at timestamptz default now(), instrument_type text, strike_price numeric, option_type text, expiry_date text, native_avg_price numeric, native_currency text);
create table public.orders (
  id uuid primary key default gen_random_uuid(), user_id uuid not null references public.profiles(id), symbol text not null, name text, market text not null,
  side text not null check (side in ('buy','sell')), quantity numeric not null check (quantity > 0), price numeric not null check (price > 0), total numeric not null,
  realized_pnl numeric not null default 0, status text not null default 'executed' check (status in ('executed','pending','cancelled','executing','failed')),
  order_type text not null default 'market' check (order_type in ('market','limit','expiry_settlement')), created_at timestamptz not null default now(), executed_at timestamptz,
  instrument_type text not null default 'EQUITY', strike_price numeric, option_type text, expiry_date text, execution_price_source text, execution_reference_price numeric,
  nse_contract_date date, charge_config_id uuid, brokerage numeric not null default 0, stamp_duty numeric not null default 0, tax_charges numeric not null default 0,
  total_charges numeric not null default 0, is_exit boolean not null default false, native_price numeric, native_currency text, fx_rate numeric, limit_price numeric,
  constraint orders_pending_limit_has_trigger check (order_type <> 'limit' or status <> 'pending' or limit_price is not null));
create function public.block_fills_on_market_holiday() returns trigger language plpgsql as $$ begin return new; end $$;
create trigger trg_block_fills_on_market_holiday before update on public.orders for each row execute function public.block_fills_on_market_holiday();
create function public.notify_order_executed() returns trigger language plpgsql as $$ begin return new; end $$;
create trigger trg_order_executed after insert or update on public.orders for each row execute function public.notify_order_executed();
create function public.check_rate_limit(p_key text, p_max int, p_window_seconds int) returns boolean language sql as $$ select true $$;
create table public.nse_fo_bhavcopy (symbol text, expiry_date date, strike_price numeric, option_type text, trading_symbol text, open_price numeric, high_price numeric,
  low_price numeric, close_price numeric, last_price numeric, settle_price numeric, lot_size int, prev_close numeric, volume_value numeric, open_interest bigint, trading_date date,
  primary key (trading_symbol, trading_date));
create table public.fo_positions (id uuid primary key default gen_random_uuid(), user_id uuid, symbol text, instrument_type text, option_type text, strike_price numeric, lot_size int,
  expiry_date date, net_qty int, avg_entry_price numeric, margin_blocked numeric default 0, is_settled boolean default false, created_at timestamptz default now());
-- Only records the fill: the money side of the real one is not under test here.
create function public.place_fo_order_transaction(p_user_id uuid, p_wallet_debit numeric, p_wallet_credit numeric, p_margin_blocked numeric, p_margin_released numeric, p_position_data jsonb, p_order_data jsonb)
returns void language sql as $$
  insert into public.orders (user_id, symbol, market, side, quantity, price, total, status, instrument_type)
  values (p_user_id, p_order_data->>'symbol', 'stock', p_order_data->>'side', (p_order_data->>'quantity')::numeric, (p_order_data->>'price')::numeric, (p_order_data->>'total')::numeric, 'executed', 'OPTION') $$;
