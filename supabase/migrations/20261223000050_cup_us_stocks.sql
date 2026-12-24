-- US stocks in the Titans Cup, from the next weekly contest on.
--
-- WHAT CHANGES
--   * New contests also trade 'us_stock'. Contests that already exist keep the
--     markets they started with, so nobody's week changes halfway through.
--   * Contest cash is rupees and US quotes are dollars. Each contest has ONE
--     dollar rate, contests.usd_inr, set by the first US order of the week and
--     fixed until it ends. Buying, selling, the leaderboard and settlement all use
--     it, so a US holding only moves when the share does, and no path can mix up
--     dollars and rupees. contest_positions.avg_price and contest_orders.price
--     are always rupees; native_price and fx_rate keep the dollar side.
--   * US stocks trade in whole shares, 09:30-16:00 New York time, except on
--     market_holidays rows for 'us_stock'.
--   * Buying needs a price of at least contests.min_price (₹1, or $1 for US).
--   * Buying on the 'stock' market needs a listed NSE share. Futures and options
--     were never allowed by the rules, but their names were accepted.
--
-- DEPLOY ORDER: this file first, then the contest-order function (which sets the
-- rate). The old function refuses us_stock, so nothing breaks in between.
--
-- UNDO US stocks for later weeks:
--   alter table public.contests alter column markets set default array['stock','crypto'];

alter table public.contests
  add column if not exists usd_inr   numeric check (usd_inr between 50 and 200),
  add column if not exists min_price numeric not null default 0 check (min_price >= 0);
alter table public.contests
  alter column markets   set default array['stock', 'us_stock', 'crypto'],
  alter column min_price set default 1;   -- existing rows keep 0

comment on column public.contests.usd_inr is
  'Rupees per dollar for this contest. Set once, by the first US order, then fixed.';
comment on column public.contests.min_price is
  'Lowest quoted price a symbol can be bought at, in its own currency.';

alter table public.contest_orders
  add column if not exists native_price numeric,
  add column if not exists fx_rate      numeric;
comment on column public.contest_orders.native_price is 'Dollar price of a us_stock fill. Null otherwise; price is always rupees.';

-- ── Helpers ─────────────────────────────────────────────────────────────────

-- Is the US regular session open? New York time, so daylight saving is handled.
create or replace function public.contest_us_market_open(p_at timestamptz default now())
returns boolean
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select extract(isodow from p_at at time zone 'America/New_York') between 1 and 5
     and (p_at at time zone 'America/New_York')::time >= time '09:30'
     and (p_at at time zone 'America/New_York')::time <  time '16:00'
     and not exists (
           select 1 from public.market_holidays h
            where h.market = 'us_stock'
              and h.holiday_date = (p_at at time zone 'America/New_York')::date);
$$;

-- Today's US session in Indian time, e.g. '20:00 to 02:30'.
create or replace function public.contest_us_hours_ist(p_at timestamptz default now())
returns text
language sql
stable
set search_path to 'public', 'pg_temp'
as $$
  select to_char(((d + time '09:30') at time zone 'America/New_York') at time zone 'Asia/Kolkata', 'HH24:MI')
      || ' to ' ||
         to_char(((d + time '16:00') at time zone 'America/New_York') at time zone 'Asia/Kolkata', 'HH24:MI')
    from (select (p_at at time zone 'America/New_York')::date as d) x;
$$;

-- Sets the running contest's dollar rate if it has none, and returns the rate in
-- force. The row lock makes the first caller win; later rates are ignored.
create or replace function public.contest_set_usd_inr(p_rate numeric)
returns numeric
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_id   uuid := public.contest_live_id();
  v_rate numeric;
begin
  update public.contests set usd_inr = round(p_rate, 4) where id = v_id and usd_inr is null;
  select usd_inr into v_rate from public.contests where id = v_id;
  return v_rate;
end;
$$;

-- The latest price in rupees. Null when there is no quote, or no dollar rate for
-- a US stock, so callers fall back to the average price instead of reading
-- dollars as rupees.
create or replace function public.contest_last_price_inr(p_symbol text, p_market text, p_usd_inr numeric)
returns numeric
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select public.contest_last_price(p_symbol, p_market)
       * case when p_market = 'us_stock' then p_usd_inr else 1 end;
$$;

-- ── Valuation ───────────────────────────────────────────────────────────────

create or replace function public.contest_entry_equity(p_entry_id uuid)
returns numeric
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select e.cash + coalesce((
           select sum(p.quantity * coalesce(public.contest_last_price_inr(p.symbol, p.market, c.usd_inr), p.avg_price))
             from public.contest_positions p where p.entry_id = e.id), 0)
    from public.contest_entries e join public.contests c on c.id = e.contest_id
   where e.id = p_entry_id;
$$;

create or replace function public.contest_portfolio(p_contest_id uuid default null)
returns jsonb
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  with e as (
    select * from public.contest_entries
     where contest_id = coalesce(p_contest_id, public.contest_live_id()) and user_id = auth.uid()
  ),
  c as (
    select usd_inr from public.contests where id = (select contest_id from e)
  )
  select case when (select id from e) is null then null else jsonb_build_object(
    'cash', (select cash from e),
    'equity', round(public.contest_entry_equity((select id from e)), 2),
    'positions', coalesce((
      select jsonb_agg(jsonb_build_object(
               'symbol', p.symbol, 'market', p.market, 'quantity', p.quantity,
               'avg_price', p.avg_price,
               'last_price', coalesce(public.contest_last_price_inr(p.symbol, p.market, (select usd_inr from c)), p.avg_price),
               'value', round(p.quantity * coalesce(public.contest_last_price_inr(p.symbol, p.market, (select usd_inr from c)), p.avg_price), 2),
               'pnl', round(p.quantity * (coalesce(public.contest_last_price_inr(p.symbol, p.market, (select usd_inr from c)), p.avg_price) - p.avg_price), 2))
             order by p.symbol)
        from public.contest_positions p where p.entry_id = (select id from e)), '[]'::jsonb),
    'orders', coalesce((
      select jsonb_agg(to_jsonb(o) - 'user_id' - 'entry_id' - 'contest_id' order by o.created_at desc)
        from (select * from public.contest_orders where entry_id = (select id from e)
               order by created_at desc limit 50) o), '[]'::jsonb)
  ) end;
$$;

create or replace function public.contest_current()
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_uid     uuid := auth.uid();
  v_contest public.contests;
  v_entry   public.contest_entries;
  v_prev    public.contests;
  v_equity  numeric;
  v_rank    integer;
  v_ranked  integer;
  v_count   integer;
  v_reason  text;
  v_id      uuid;
begin
  v_id := public.contest_ensure_week();  -- separate statement, see contest_join()
  select * into v_contest from public.contests where id = v_id;
  select * into v_entry from public.contest_entries where contest_id = v_contest.id and user_id = v_uid;
  select count(*) into v_count from public.contest_entries where contest_id = v_contest.id and not disqualified;

  select * into v_prev from public.contests
   where status = 'finished' and ends_at <= v_contest.starts_at
   order by ends_at desc limit 1;

  if v_entry.id is not null then
    v_equity := public.contest_entry_equity(v_entry.id);
    select b.rank, b.ranked_count into v_rank, v_ranked
      from public.contest_board_rows(v_contest.id) b where b.user_id = v_uid;
  end if;

  v_reason := case
    when v_entry.id is not null then null
    when v_uid is null then 'signed_out'
    when now() > v_contest.join_closes_at then 'closed'
    when coalesce((select email from public.profiles where id = v_uid), '') = '' then 'guest'
    when public.contest_is_excluded(v_uid) then 'excluded'
    when (select created_at from public.profiles where id = v_uid) > now() - interval '24 hours' then 'too_new'
    else null end;

  return jsonb_build_object(
    'contest', jsonb_build_object(
      'id', v_contest.id, 'slug', v_contest.slug, 'title', v_contest.title,
      'starts_at', v_contest.starts_at, 'ends_at', v_contest.ends_at,
      'join_closes_at', v_contest.join_closes_at, 'starting_cash', v_contest.starting_cash,
      -- Released apps draw one tab per entry here and show its price as rupees,
      -- so the dollar market is reported separately, to apps that know it.
      'markets', to_jsonb(array_remove(v_contest.markets, 'us_stock')),
      'us_stocks', 'us_stock' = any (v_contest.markets),
      'usd_inr', v_contest.usd_inr, 'min_price', v_contest.min_price,
      'fee_bps', v_contest.fee_bps,
      'max_position_pct', v_contest.max_position_pct, 'min_trades', v_contest.min_trades,
      'max_trades', v_contest.max_trades, 'status', v_contest.status),
    'entrants', v_count,
    'can_join', v_entry.id is null and v_reason is null,
    'join_blocked_reason', v_reason,
    'entry', case when v_entry.id is null then null else jsonb_build_object(
      'id', v_entry.id, 'cash', v_entry.cash, 'equity', round(v_equity, 2),
      'return_pct', round((v_equity / v_contest.starting_cash - 1) * 100, 2),
      'trades', v_entry.trades, 'rank', v_rank, 'ranked_count', v_ranked,
      'qualified', v_entry.trades >= v_contest.min_trades and not v_entry.disqualified,
      'disqualified', v_entry.disqualified, 'joined_at', v_entry.joined_at) end,
    'last_finished', case when v_prev.id is null then null else jsonb_build_object(
      'id', v_prev.id, 'slug', v_prev.slug, 'title', v_prev.title) end
  );
end;
$$;

-- ── Order execution ─────────────────────────────────────────────────────────

create or replace function public.contest_execute_order(
  p_user_id  uuid,
  p_symbol   text,
  p_market   text,
  p_side     text,
  p_quantity numeric
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_symbol   text := upper(trim(coalesce(p_symbol, '')));
  v_market   text := lower(trim(coalesce(p_market, '')));
  v_side     text := lower(trim(coalesce(p_side, '')));
  v_contest  public.contests;
  v_entry    public.contest_entries;
  v_pos      public.contest_positions;
  v_price    numeric;   -- rupees, whatever the market
  v_native   numeric;   -- as quoted: dollars for us_stock
  v_fx       numeric := 1;
  v_quote_at timestamptz;
  v_total    numeric;
  v_fee      numeric;
  v_pnl      numeric := 0;
  v_order    uuid;
begin
  if v_symbol = '' then raise exception 'symbol required' using errcode = '22023'; end if;
  if v_side not in ('buy', 'sell') then raise exception 'side must be buy or sell' using errcode = '22023'; end if;
  if p_quantity is null or p_quantity <= 0 then raise exception 'quantity must be more than 0' using errcode = '22023'; end if;

  select * into v_contest from public.contests
   where now() >= starts_at and now() < ends_at and status = 'open'
   order by starts_at desc limit 1;
  if v_contest.id is null then
    raise exception 'No contest is running right now' using errcode = 'P0001';
  end if;
  if not (v_market = any (v_contest.markets)) then
    raise exception 'This contest trades % only',
      replace(replace(array_to_string(v_contest.markets, ' and '), 'us_stock', 'US stocks'), 'stock and', 'Indian stocks and') using errcode = 'P0001';
  end if;
  if v_market in ('stock', 'us_stock') and p_quantity <> trunc(p_quantity) then
    raise exception 'Stocks trade in whole shares' using errcode = '22023';
  end if;
  if v_market = 'stock' and not public.contest_stock_market_open() then
    raise exception 'The Indian market is closed. Stocks trade 09:15 to 15:30 IST on weekdays.' using errcode = 'P0001';
  end if;
  if v_market = 'us_stock' and not public.contest_us_market_open() then
    raise exception 'The US market is closed. US stocks trade % IST on US trading days.', public.contest_us_hours_ist()
      using errcode = 'P0001';
  end if;
  if v_market = 'us_stock' then
    v_fx := v_contest.usd_inr;
    if v_fx is null then
      raise exception 'The dollar rate is not available right now. Try again in a moment.' using errcode = 'P0001';
    end if;
  end if;
  -- Cash shares only. Futures and options are priced on the 'stock' market too,
  -- so without this check their contract names could be bought here. Selling is
  -- not checked: anyone already holding one can still get out.
  if v_side = 'buy' and v_market = 'stock' and not exists (
       select 1 from public.instruments i
        where i.symbol = any (array['NSE:' || v_symbol || '-EQ', 'NSE:' || v_symbol || '-SM'])
          and i.instrument_type = 'EQUITY' and i.tradeable) then
    raise exception '% is not a share you can buy in the Cup', v_symbol using errcode = 'P0001';
  end if;

  select * into v_entry from public.contest_entries
   where contest_id = v_contest.id and user_id = p_user_id
   for update;
  if v_entry.id is null then
    raise exception 'Join this week''s contest first' using errcode = 'P0001';
  end if;
  if v_entry.disqualified then
    raise exception 'This entry was disqualified' using errcode = 'P0001';
  end if;
  if v_entry.trades >= v_contest.max_trades then
    raise exception 'You have used all % trades for this contest', v_contest.max_trades using errcode = 'P0001';
  end if;

  select q.price, q.updated_at into v_native, v_quote_at
    from public.quotes_cache q where q.symbol = v_symbol and q.market = v_market;
  if v_native is null or v_native <= 0 then
    raise exception 'No price for % right now' , v_symbol using errcode = 'P0001';
  end if;
  if v_quote_at < now() - interval '2 minutes' then
    raise exception 'The price for % is out of date. Try again in a moment.', v_symbol using errcode = 'P0001';
  end if;

  -- Quotes are kept to two decimals, so one tick on a very cheap coin or share is
  -- a huge jump (0.01 to 0.02 is +100%) and would decide the ranking on its own.
  if v_side = 'buy' and v_native < v_contest.min_price then
    raise exception '% is priced too low for the Cup. The lowest price you can buy at is %.', v_symbol,
      case when v_market = 'us_stock' then '$' else '₹' end || trim_scale(v_contest.min_price)
      using errcode = 'P0001';
  end if;
  v_price := round(v_native * v_fx, 4);

  v_total := round(v_price * p_quantity, 2);
  v_fee   := round(v_total * v_contest.fee_bps / 10000.0, 2);

  select * into v_pos from public.contest_positions
   where entry_id = v_entry.id and symbol = v_symbol and market = v_market
   for update;

  if v_side = 'buy' then
    if v_entry.cash < v_total + v_fee then
      raise exception 'Not enough contest cash. Needed ₹%, available ₹%', v_total + v_fee, round(v_entry.cash, 2)
        using errcode = 'P0001';
    end if;
    if (coalesce(v_pos.quantity, 0) + p_quantity) * v_price
         > v_contest.starting_cash * v_contest.max_position_pct / 100.0 then
      raise exception using errcode = 'P0001',
        message = format('One symbol can be at most %s%% of your starting cash', v_contest.max_position_pct::int);
    end if;

    insert into public.contest_positions as cp (entry_id, symbol, market, quantity, avg_price)
    values (v_entry.id, v_symbol, v_market, p_quantity, v_price)
    on conflict (entry_id, symbol, market) do update
      set avg_price  = (cp.quantity * cp.avg_price + excluded.quantity * excluded.avg_price)
                       / (cp.quantity + excluded.quantity),
          quantity   = cp.quantity + excluded.quantity,
          updated_at = now();

    update public.contest_entries set cash = cash - v_total - v_fee, trades = trades + 1
     where id = v_entry.id;
  else
    if v_pos.entry_id is null or v_pos.quantity < p_quantity then
      raise exception 'You hold % % in this contest, so you cannot sell %',
        coalesce(v_pos.quantity, 0), v_symbol, p_quantity using errcode = 'P0001';
    end if;
    v_pnl := round((v_price - v_pos.avg_price) * p_quantity - v_fee, 2);

    if v_pos.quantity = p_quantity then
      delete from public.contest_positions
       where entry_id = v_entry.id and symbol = v_symbol and market = v_market;
    else
      update public.contest_positions set quantity = quantity - p_quantity, updated_at = now()
       where entry_id = v_entry.id and symbol = v_symbol and market = v_market;
    end if;

    update public.contest_entries set cash = cash + v_total - v_fee, trades = trades + 1
     where id = v_entry.id;
  end if;

  insert into public.contest_orders
    (contest_id, entry_id, user_id, symbol, market, side, quantity, price, total, fee, realized_pnl, quote_at,
     native_price, fx_rate)
  values
    (v_contest.id, v_entry.id, p_user_id, v_symbol, v_market, v_side, p_quantity, v_price, v_total, v_fee, v_pnl, v_quote_at,
     case when v_market = 'us_stock' then v_native end, case when v_market = 'us_stock' then v_fx end)
  returning id into v_order;

  return jsonb_build_object(
    'ok', true, 'order_id', v_order, 'symbol', v_symbol, 'market', v_market, 'side', v_side,
    'quantity', p_quantity, 'price', v_price, 'total', v_total, 'fee', v_fee, 'realized_pnl', v_pnl,
    'cash', (select cash from public.contest_entries where id = v_entry.id),
    'trades', v_entry.trades + 1);
end;
$$;

-- ── Grants ──────────────────────────────────────────────────────────────────

revoke all on function public.contest_us_market_open(timestamptz)            from public, anon;
revoke all on function public.contest_us_hours_ist(timestamptz)              from public, anon;
revoke all on function public.contest_set_usd_inr(numeric)                   from public, anon, authenticated;
revoke all on function public.contest_last_price_inr(text, text, numeric)    from public, anon, authenticated;
grant execute on function public.contest_us_market_open(timestamptz) to authenticated;
grant execute on function public.contest_us_hours_ist(timestamptz)   to authenticated;
grant execute on function public.contest_set_usd_inr(numeric)        to service_role;
