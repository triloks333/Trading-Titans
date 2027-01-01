-- Make waiting orders behave the way the order screen says they do.
--
--   1. A waiting order stays until it fills or the user cancels it. The daily
--      3:40 PM IST sweep cancelled every non-crypto order, which also killed US
--      orders hours before New York opened. It now only clears what can never fill.
--   2. Real stop-losses: trigger_price / triggered_at, read by the engine.
--   3. Buy by amount: order_amount (INR); the engine works out the shares at fill.
--   4. The same order sent several times within seconds is stored once, and cash
--      promised to one waiting order is not promised to the next.
--   5. Two engine runs can no longer work on the same user's wallet at once.
--
-- Safe with the edge functions and app versions already live: every new column is
-- nullable or defaulted. Apply this BEFORE deploying the functions. The
-- `stop_loss_enabled` flag stays off until they are deployed; see the PR.

alter table public.orders
  add column if not exists trigger_price   numeric check (trigger_price > 0),
  add column if not exists triggered_at    timestamptz,
  add column if not exists order_amount    numeric check (order_amount > 0),
  add column if not exists client_order_id text,
  add column if not exists waiting_reason  text,
  add column if not exists reserved_inr    numeric not null default 0;

comment on column public.orders.trigger_price is 'Stop price in the instrument''s own currency. The order sleeps until the price reaches it.';
comment on column public.orders.triggered_at is 'When the engine saw the stop price reached. NULL while the stop is asleep.';
comment on column public.orders.order_amount is 'INR to spend, charges included. When set, quantity is an estimate until the fill.';
comment on column public.orders.client_order_id is 'Made once per order by the app, so a retry cannot place a second order.';
comment on column public.orders.waiting_reason is 'Why the engine could not fill a due order yet, e.g. insufficient_funds.';
comment on column public.orders.reserved_inr is 'INR set aside while this order waits.';

create unique index if not exists orders_user_client_order_id_key
  on public.orders (user_id, client_order_id) where client_order_id is not null;

-- ── Placing: one atomic step per user ──────────────────────────────────────
-- Repeats arrive while the first request is still running, so the duplicate and
-- cash checks have to share a lock with the insert.
create or replace function public.place_pending_order(p_user uuid, p_order jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  o          public.orders;
  v_id       uuid;
  v_wallet   numeric;
  v_reserved numeric;
begin
  perform pg_advisory_xact_lock(hashtextextended('place-order:' || p_user::text, 0));
  o := jsonb_populate_record(null::public.orders, p_order);

  if o.client_order_id is not null then
    select id into v_id from public.orders
     where user_id = p_user and client_order_id = o.client_order_id;
  else
    -- App versions before 2.1.3 send no id: an identical order still waiting
    -- from the last 15 seconds is a repeat tap.
    select id into v_id from public.orders e
     where e.user_id = p_user
       and e.status in ('pending', 'executing')
       and e.created_at > now() - interval '15 seconds'
       and e.symbol = o.symbol and e.market = o.market and e.side = o.side
       and e.quantity = o.quantity and e.order_type = o.order_type
       and e.instrument_type = o.instrument_type and e.is_exit = coalesce(o.is_exit, false)
       and e.limit_price is not distinct from o.limit_price
       and e.trigger_price is not distinct from o.trigger_price
       and e.order_amount is not distinct from o.order_amount
       and e.strike_price is not distinct from o.strike_price
       and e.option_type is not distinct from o.option_type
       and e.expiry_date is not distinct from o.expiry_date
     order by e.created_at limit 1;
  end if;
  if v_id is not null then
    return jsonb_build_object('order_id', v_id, 'duplicate', true);
  end if;

  if coalesce(o.reserved_inr, 0) > 0 then
    select wallet_balance into v_wallet from public.profiles where id = p_user;
    -- An order already stuck for lack of cash must not lock up the rest.
    select coalesce(sum(reserved_inr), 0) into v_reserved from public.orders
     where user_id = p_user and status = 'pending'
       and waiting_reason is distinct from 'insufficient_funds';
    if coalesce(v_wallet, 0) - v_reserved < o.reserved_inr then
      return jsonb_build_object('error', 'insufficient_funds',
        'wallet', coalesce(v_wallet, 0), 'reserved', v_reserved);
    end if;
  end if;

  insert into public.orders (
    user_id, symbol, name, market, side, quantity, price, total, realized_pnl,
    native_price, native_currency, limit_price, status, order_type, instrument_type,
    strike_price, option_type, expiry_date, execution_price_source,
    execution_reference_price, nse_contract_date, is_exit,
    trigger_price, order_amount, client_order_id, reserved_inr)
  values (
    p_user, o.symbol, o.name, o.market, o.side, o.quantity, o.price, o.total, 0,
    o.native_price, o.native_currency, o.limit_price, 'pending', o.order_type, o.instrument_type,
    o.strike_price, o.option_type, o.expiry_date, o.execution_price_source,
    o.execution_reference_price, o.nse_contract_date, coalesce(o.is_exit, false),
    o.trigger_price, o.order_amount, o.client_order_id, coalesce(o.reserved_inr, 0))
  returning id into v_id;
  return jsonb_build_object('order_id', v_id, 'duplicate', false);
end;
$$;

-- ── One engine run per user at a time ──────────────────────────────────────
-- The engine reads the wallet, does the maths, then writes the result back, so
-- two overlapping runs could each overwrite the other's fill.
create table if not exists public.order_engine_leases (
  user_id    uuid primary key references public.profiles(id) on delete cascade,
  token      uuid not null,
  expires_at timestamptz not null
);
alter table public.order_engine_leases enable row level security;
revoke all on public.order_engine_leases from anon, authenticated;

create or replace function public.acquire_order_lease(p_user uuid, p_token uuid, p_seconds integer default 60)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.order_engine_leases as l (user_id, token, expires_at)
  values (p_user, p_token, clock_timestamp() + make_interval(secs => p_seconds))
  on conflict (user_id) do update
     set token = excluded.token, expires_at = excluded.expires_at
   where l.token = excluded.token or l.expires_at < clock_timestamp();
  return found;
end;
$$;

create or replace function public.release_order_leases(p_token uuid)
returns void
language sql
security definer
set search_path = public, pg_temp
as $$ delete from public.order_engine_leases where token = p_token; $$;

revoke all on function public.place_pending_order(uuid, jsonb) from public, anon, authenticated;
revoke all on function public.acquire_order_lease(uuid, uuid, integer) from public, anon, authenticated;
revoke all on function public.release_order_leases(uuid) from public, anon, authenticated;
grant execute on function public.place_pending_order(uuid, jsonb) to service_role;
grant execute on function public.acquire_order_lease(uuid, uuid, integer) to service_role;
grant execute on function public.release_order_leases(uuid) to service_role;

-- ── The daily sweep, now only for orders that can never fill ───────────────
-- Same name and cron slot (3:40 PM IST, Mon-Fri), so nothing else has to change.
create or replace function public.expire_pending_stock_orders()
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_count integer;
begin
  with ended as (
    -- The contract's last session is over.
    update public.orders
       set status = 'cancelled', waiting_reason = 'contract_expired'
     where status = 'pending' and market = 'stock'
       and instrument_type in ('FUTURE', 'OPTION')
       and expiry_date ~ '^\d{4}-\d{2}-\d{2}'
       and left(expiry_date, 10) <= to_char(now() at time zone 'Asia/Kolkata', 'YYYY-MM-DD')
    returning user_id, symbol, side
  ),
  stuck as (
    -- A run that died between claiming and finishing. The Indian market is shut
    -- at this time, so no live run owns these.
    update public.orders
       set status = 'failed'
     where status = 'executing' and market = 'stock'
    returning user_id, symbol, side
  ),
  notif as (
    insert into public.notifications (user_id, title, body, is_read, action_type, action_data)
    select user_id, 'Order cancelled',
           'Your ' || upper(side) || ' order for ' || symbol || ' was cancelled because the contract has expired.',
           false, 'order_pending', jsonb_build_object('symbol', symbol, 'view', 'orders')
      from ended
    union all
    select user_id, 'Order not completed',
           'Something went wrong with your ' || upper(side) || ' order for ' || symbol ||
           '. Check your portfolio before placing it again.',
           false, 'order_pending', jsonb_build_object('symbol', symbol, 'view', 'orders')
      from stuck
    returning 1
  )
  select (select count(*) from ended) + (select count(*) from stuck) into v_count;
  return v_count;
end;
$$;

-- "Expiring soon" is no longer true. The US job repeats what the every-minute
-- engine job already does for every market.
select cron.unschedule(jobname) from cron.job
 where jobname in ('notify-pending-expiring-soon', 'execute-pending-us-orders');
drop function if exists public.notify_pending_orders_expiring_soon();

-- ── Holidays ───────────────────────────────────────────────────────────────
-- US orders now wait overnight, so they must not fill on a US holiday either.
create or replace function public.block_fills_on_market_holiday()
returns trigger
language plpgsql
set search_path to 'public', 'pg_temp'
as $$
begin
    -- Only the engine's claim step; cancelling, failing and the post-fill write pass.
    if OLD.status <> 'pending' or NEW.status <> 'executing' then
        return NEW;
    end if;
    if NEW.market not in ('stock', 'us_stock') then
        return NEW;
    end if;
    if exists (
        select 1 from public.market_holidays h
         where h.market = NEW.market
           and h.holiday_date = (now() at time zone
               case NEW.market when 'us_stock' then 'America/New_York' else 'Asia/Kolkata' end)::date
    ) then
        -- NULL cancels the UPDATE: claim() sees zero rows and no money moves.
        return null;
    end if;
    return NEW;
end;
$$;

-- NYSE's published 2027 closures (ICE press release, 23 Dec 2025). NSE had not
-- published its 2027 list on 21 Dec 2026; add those rows when it does.
insert into public.market_holidays (market, holiday_date, name) values
    ('us_stock', '2027-01-01', 'New Year''s Day'),
    ('us_stock', '2027-01-18', 'Martin Luther King Jr. Day'),
    ('us_stock', '2027-02-15', 'Washington''s Birthday'),
    ('us_stock', '2027-03-26', 'Good Friday'),
    ('us_stock', '2027-05-31', 'Memorial Day'),
    ('us_stock', '2027-06-18', 'Juneteenth (Observed)'),
    ('us_stock', '2027-07-05', 'Independence Day (Observed)'),
    ('us_stock', '2027-09-06', 'Labor Day'),
    ('us_stock', '2027-11-25', 'Thanksgiving Day'),
    ('us_stock', '2027-12-24', 'Christmas Day (Observed)')
on conflict (market, holiday_date) do nothing;

-- ── "Order executed" text: part shares without a tail of digits ────────────
create or replace function public.notify_order_executed()
returns trigger
language plpgsql
set search_path to 'public'
as $$
begin
  if new.status in ('filled', 'executed') and (old.status is null or old.status != new.status) then
    insert into public.notifications (user_id, title, body, action_type, action_data)
    values (
      new.user_id,
      case new.side when 'buy' then 'Buy Order Executed' when 'sell' then 'Sell Order Executed' else 'Order Executed' end,
      'Your ' || new.side || ' order for ' || trim_scale(round(new.quantity, 6))::text || ' ' ||
      coalesce(replace(replace(new.symbol, 'NSE:', ''), '-EQ', ''), 'Unknown') ||
      ' at ₹' || round(new.price, 2)::text || ' has been executed.',
      'order',
      jsonb_build_object('order_id', new.id, 'symbol', new.symbol, 'side', new.side)
    );
  end if;
  return new;
end;
$$;

-- Off until the matching edge functions are live: an older place-order would
-- ignore the trigger and send the stop-loss in as a normal order.
insert into public.app_flags (key, enabled, description)
values ('stop_loss_enabled', false, 'Show SL and SL-M on the order screen. Turn on after place-order, modify-order and execute-pending-orders are deployed.')
on conflict (key) do nothing;
