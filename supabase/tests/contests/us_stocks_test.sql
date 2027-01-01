-- US stocks in the Cup: one fixed dollar rate, rupees everywhere, and the guards.
-- Runs after test.sql in the same database. Market clocks are replaced with
-- "always open" at the end of the clock checks, so the file passes at any hour.
\set ON_ERROR_STOP 1
create or replace function pg_temp.ok(p_ok boolean, p_what text) returns void language plpgsql as $$
begin if p_ok is not true then raise exception 'FAILED: %', p_what; end if; raise notice 'ok: %', p_what; end $$;
create or replace function pg_temp.refused(p_sql text, p_like text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then
    if sqlerrm not ilike p_like then raise exception 'wrong error for [%]: % (wanted %)', p_sql, sqlerrm, p_like; end if;
    raise notice 'ok, refused: %', sqlerrm; return; end;
  raise exception 'expected an error for: %', p_sql;
end $$;

-- Clocks: winter 20:00-02:30 IST, summer 19:00-01:30 IST, weekends, holidays.
select pg_temp.ok(contest_us_market_open('2026-12-21 14:30+00') and not contest_us_market_open('2026-12-21 14:29+00'), 'winter open is 14:30 UTC');
select pg_temp.ok(contest_us_market_open('2026-12-21 20:59+00') and not contest_us_market_open('2026-12-21 21:00+00'), 'winter close is 21:00 UTC');
select pg_temp.ok(contest_us_market_open('2026-07-06 13:30+00'), 'summer open is 13:30 UTC');
select pg_temp.ok(not contest_us_market_open('2026-12-19 16:00+00'), 'closed on Saturday');
insert into market_holidays values ('us_stock', '2026-12-25', 'Christmas Day');
select pg_temp.ok(not contest_us_market_open('2026-12-25 16:00+00'), 'closed on a US holiday');
select pg_temp.ok(contest_us_hours_ist('2026-12-21 12:00+00') = '20:00 to 02:30', 'winter hours in IST');
select pg_temp.ok(contest_us_hours_ist('2026-07-06 12:00+00') = '19:00 to 01:30', 'summer hours in IST');

-- New weeks include US stocks, and old apps are not told about the tab.
delete from contests;
select contest_ensure_week() is not null as week_created;
select pg_temp.ok((select markets = array['stock','us_stock','crypto'] and min_price = 1 and usd_inr is null from contests), 'new contest trades US stocks');
select pg_temp.ok(contest_current()->'contest'->'markets' = '["stock", "crypto"]' and (contest_current()->'contest'->>'us_stocks')::boolean, 'US stocks are reported separately');
update contests set join_closes_at = ends_at;

create or replace function contest_us_market_open(p_at timestamptz default now()) returns boolean language sql stable as 'select true';
create or replace function contest_stock_market_open(p_at timestamptz default now()) returns boolean language sql stable as 'select true';
insert into contest_entries (contest_id, user_id, cash) select id, '00000000-0000-0000-0000-000000000001', 1000000 from contests;
delete from quotes_cache;
insert into quotes_cache (symbol, market, price) values
  ('AAPL','us_stock',300), ('PENNY','us_stock',0.02), ('TINY','crypto',0.02), ('BTC','crypto',5000000),
  ('RELIANCE','stock',1000), ('RELIANCE26DECFUT','stock',1005), ('NIFTY','stock',25000);

\set me '''00000000-0000-0000-0000-000000000001'''
select pg_temp.refused($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','AAPL','us_stock','buy',1)$q$, '%dollar rate is not available%');
select pg_temp.ok(contest_set_usd_inr(90) = 90 and contest_set_usd_inr(95) = 90, 'the first rate is kept for the week');
select pg_temp.refused($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','AAPL','us_stock','buy',1.5)$q$, '%whole shares%');
select pg_temp.refused($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','AAPL','us_stock','buy',10)$q$, '%at most 25%%%');
select pg_temp.refused($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','PENNY','us_stock','buy',1)$q$, '%lowest price you can buy at is $1.%');
select pg_temp.refused($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','TINY','crypto','buy',1)$q$, '%lowest price you can buy at is ₹1.%');
select pg_temp.refused($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','RELIANCE26DECFUT','stock','buy',1)$q$, '%not a share%');
select pg_temp.refused($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','NIFTY','stock','buy',1)$q$, '%not a share%');

-- 5 x $300 x 90 = ₹1,35,000, fee ₹135.
select contest_execute_order(:me,'AAPL','us_stock','buy',5) is not null as bought;
select pg_temp.ok((select price = 27000 and total = 135000 and fee = 135 and native_price = 300 and fx_rate = 90 from contest_orders where symbol = 'AAPL'), 'the fill is in rupees and keeps the dollar side');
select pg_temp.ok((select cash = 1000000 - 135135 from contest_entries where user_id = :me), 'cash is charged in rupees');
select pg_temp.ok((select contest_entry_equity(id) = 999865 from contest_entries where user_id = :me), 'a fresh US buy costs only the fee');

-- +10% in dollars is +10% in rupees, on the board and in the portfolio.
update quotes_cache set price = 330 where symbol = 'AAPL';
select set_config('request.jwt.sub', :me, false);
select pg_temp.ok((contest_portfolio()->'positions'->0->>'pnl')::numeric = 13500 and (contest_portfolio()->'positions'->0->>'last_price')::numeric = 29700, 'portfolio values it in rupees');
select pg_temp.ok((select equity = 1013365 and return_pct = 1.34 from contest_board()), 'the board values it in rupees');

-- Part of a holding can be sold, then the rest.
select contest_execute_order(:me,'AAPL','us_stock','sell',2) is not null as sold_part;
select pg_temp.ok((select quantity = 3 from contest_positions where symbol = 'AAPL'), 'three shares left');
select contest_execute_order(:me,'AAPL','us_stock','sell',3) is not null as sold_rest;
select pg_temp.ok((select count(*) = 0 from contest_positions where symbol = 'AAPL'), 'the holding is closed');
select pg_temp.ok((select cash = 1000000 - 135135 + 148500 - 148.5 from contest_entries where user_id = :me), 'cash after the round trip');

-- A future bought before the check existed can still be sold.
insert into contest_positions select id, 'RELIANCE26DECFUT', 'stock', 1, 1000 from contest_entries where user_id = :me;
select contest_execute_order(:me,'RELIANCE26DECFUT','stock','sell',1) is not null as future_closed;
select contest_execute_order(:me,'RELIANCE','stock','buy',1) is not null as share_bought;
