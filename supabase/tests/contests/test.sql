\set ON_ERROR_STOP 1
-- helpers
create or replace function pg_temp.expect_error(p_sql text, p_like text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then
    if sqlerrm not ilike p_like then raise exception 'wrong error for [%]: % (wanted %)', p_sql, sqlerrm, p_like; end if;
    raise notice 'OK refused: %', sqlerrm; return; end;
  raise exception 'expected an error for: %', p_sql;
end $$;
grant execute on function pg_temp.expect_error(text,text) to public;

delete from contests;
insert into contests (id, slug, title, starts_at, ends_at, join_closes_at, markets, min_price)
values ('00000000-0000-0000-0000-0000000000c1', 'TEST', 'Titans Cup · Test', now() - interval '1 hour', now() + interval '5 days', now() + interval '1 day', array['stock','crypto'], 0);
insert into instruments values ('NSE:RELIANCE-EQ','Reliance','stock','EQUITY',true);

insert into profiles (id, email, name, created_at, is_admin) values
 ('00000000-0000-0000-0000-000000000001','a@x.com','Asha', now()-interval '3 days', false),
 ('00000000-0000-0000-0000-000000000002','b@x.com','Bilal', now()-interval '3 days', false),
 ('00000000-0000-0000-0000-000000000003','c@x.com','  ', now()-interval '3 days', false),
 ('00000000-0000-0000-0000-000000000004','d@x.com','Dev', now()-interval '3 days', false),
 ('00000000-0000-0000-0000-000000000005',null,'Guest', now()-interval '3 days', false),
 ('00000000-0000-0000-0000-000000000006','n@x.com','Newbie', now()-interval '1 hour', false),
 ('00000000-0000-0000-0000-000000000007','admin@x.com','Admin', now()-interval '30 days', true),
 ('00000000-0000-0000-0000-000000000008','manavagg2003@gmail.com','Owner', now()-interval '30 days', false);

insert into quotes_cache (symbol, market, price, updated_at) values
 ('BTC','crypto',5000000, now()), ('ETH','crypto',200000, now()), ('SOL','crypto',10000, now()),
 ('STALE','crypto',100, now()-interval '10 minutes'), ('RELIANCE','stock',1000, now());

-- ── joining ──
set role authenticated;
select set_config('request.jwt.sub','00000000-0000-0000-0000-000000000001',false);
select contest_join('00000000-0000-0000-0000-0000000000c1') = contest_join('00000000-0000-0000-0000-0000000000c1') as join_is_idempotent;
select pg_temp.expect_error($q$select contest_join()$q$, '%') where false; -- placeholder
do $$ begin perform set_config('request.jwt.sub','00000000-0000-0000-0000-000000000005',false); end $$;
select pg_temp.expect_error($q$select contest_join('00000000-0000-0000-0000-0000000000c1')$q$, '%with an email%');
do $$ begin perform set_config('request.jwt.sub','00000000-0000-0000-0000-000000000006',false); end $$;
select pg_temp.expect_error($q$select contest_join('00000000-0000-0000-0000-0000000000c1')$q$, '%24 hours%');
do $$ begin perform set_config('request.jwt.sub','00000000-0000-0000-0000-000000000007',false); end $$;
select pg_temp.expect_error($q$select contest_join('00000000-0000-0000-0000-0000000000c1')$q$, '%cannot join%');
do $$ begin perform set_config('request.jwt.sub','00000000-0000-0000-0000-000000000008',false); end $$;
select pg_temp.expect_error($q$select contest_join('00000000-0000-0000-0000-0000000000c1')$q$, '%cannot join%');
do $$ begin perform set_config('request.jwt.sub','00000000-0000-0000-0000-000000000002',false); end $$; select contest_join('00000000-0000-0000-0000-0000000000c1') is not null as b_joined;
do $$ begin perform set_config('request.jwt.sub','00000000-0000-0000-0000-000000000003',false); end $$; select contest_join('00000000-0000-0000-0000-0000000000c1') is not null as c_joined;
do $$ begin perform set_config('request.jwt.sub','00000000-0000-0000-0000-000000000004',false); end $$; select contest_join('00000000-0000-0000-0000-0000000000c1') is not null as d_joined;

-- clients cannot write or trade
select pg_temp.expect_error($q$insert into contest_entries (contest_id,user_id,cash) values ('00000000-0000-0000-0000-0000000000c1','00000000-0000-0000-0000-000000000006',99999999)$q$, '%permission denied%');
select pg_temp.expect_error($q$update contest_entries set cash = 99999999$q$, '%permission denied%');
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000004','BTC','crypto','buy',1)$q$, '%permission denied%');
select pg_temp.expect_error($q$select contest_settle()$q$, '%permission denied%');
select pg_temp.expect_error($q$select * from contest_board_rows('00000000-0000-0000-0000-0000000000c1')$q$, '%permission denied%');
select count(*) = 1 as d_sees_only_own_entry from contest_entries;
reset role;

-- ── trading (service role, as the edge function) ──
set role service_role;
select (contest_execute_order('00000000-0000-0000-0000-000000000001','btc','crypto','buy',0.04)->>'total')::numeric = 200000 as a_buy_btc;
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','BTC','crypto','buy',0.02)$q$, '%at most 25%% of your starting cash%');
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','BTC','crypto','sell',0.05)$q$, '%cannot sell%');
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','STALE','crypto','buy',1)$q$, '%out of date%');
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','NOPE','crypto','buy',1)$q$, '%No price%');
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','AAPL','us_stock','buy',1)$q$, '%trades Indian stocks and crypto only%');
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','RELIANCE','stock','buy',1.5)$q$, '%whole shares%');
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000006','BTC','crypto','buy',0.01)$q$, '%Join this week%');
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','BTC','crypto','short',1)$q$, '%buy or sell%');
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','BTC','crypto','buy',0)$q$, '%more than 0%');
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','ETH','crypto','buy',100)$q$, '%Not enough contest cash%');
-- A: 3 fills. B: 3 fills. C: 4 fills. D: 1 fill (unranked).
select contest_execute_order('00000000-0000-0000-0000-000000000001','ETH','crypto','buy',1) is not null;
select contest_execute_order('00000000-0000-0000-0000-000000000001','ETH','crypto','sell',0.5) is not null;
select contest_execute_order('00000000-0000-0000-0000-000000000002','SOL','crypto','buy',20) is not null;
select contest_execute_order('00000000-0000-0000-0000-000000000002','SOL','crypto','sell',20) is not null;
select contest_execute_order('00000000-0000-0000-0000-000000000002','ETH','crypto','buy',1) is not null;
select contest_execute_order('00000000-0000-0000-0000-000000000003','SOL','crypto','buy',10) is not null;
select contest_execute_order('00000000-0000-0000-0000-000000000003','SOL','crypto','buy',10) is not null;
select contest_execute_order('00000000-0000-0000-0000-000000000003','SOL','crypto','sell',5) is not null;
select contest_execute_order('00000000-0000-0000-0000-000000000003','BTC','crypto','buy',0.01) is not null;
select contest_execute_order('00000000-0000-0000-0000-000000000004','ETH','crypto','buy',1) is not null;
reset role;
-- money check for A: 1,000,000 - 200,000 - 200 (btc) - 200,000 - 200 (eth buy) + 100,000 - 100 (eth sell half)
select cash = 1000000 - 200000 - 200 - 200000 - 200 + 100000 - 100 as a_cash_ok, trades from contest_entries where user_id='00000000-0000-0000-0000-000000000001';
select quantity, avg_price from contest_positions p join contest_entries e on e.id=p.entry_id where e.user_id='00000000-0000-0000-0000-000000000003' and symbol='SOL';

-- prices move: ETH +10%, BTC -5%
update quotes_cache set price = 220000 where symbol='ETH';
update quotes_cache set price = 4750000 where symbol='BTC';

set role authenticated;
do $$ begin perform set_config('request.jwt.sub','00000000-0000-0000-0000-000000000004',false); end $$;
\echo == board as D (unranked, own row last)
select rank, name, equity, return_pct, trades, qualified, is_me, ranked_count from contest_board();
\echo == current as D
select jsonb_pretty(contest_current()->'entry');
select jsonb_array_length(contest_portfolio()->'positions') as d_positions;
reset role;

-- stock market clock
select contest_stock_market_open('2026-12-14 04:00+00') as mon_0930_open,
       contest_stock_market_open('2026-12-14 03:30+00') as mon_0900_closed,
       contest_stock_market_open('2026-12-14 10:05+00') as mon_1535_closed,
       contest_stock_market_open('2026-12-12 05:00+00') as sat_closed;
insert into market_holidays values ('stock','2026-12-14','Test holiday');
select contest_stock_market_open('2026-12-14 05:00+00') as holiday_closed;

-- ── settlement ──
update contests set ends_at = now() - interval '1 minute', join_closes_at = now() - interval '2 minutes';
select set_config('request.jwt.sub','',false);
set role service_role;
select contest_settle() as badges_awarded;
select contest_settle() as second_run_awards_nothing;
reset role;
select c.slug, c.status from contests c order by starts_at;
select p.name, b.badge, b.rank, b.return_pct, b.xp, p.total_xp from contest_badges b join profiles p on p.id=b.user_id order by b.rank;
select title, body, action_type from notifications order by title;
set role authenticated;
do $$ begin perform set_config('request.jwt.sub','00000000-0000-0000-0000-000000000001',false); end $$;
\echo == final board for the finished contest
select rank, name, return_pct, badge, is_me from contest_board('00000000-0000-0000-0000-0000000000c1');
select jsonb_pretty(contest_current()->'last_finished');
select * from contest_my_badges();
reset role;
set role service_role;
select pg_temp.expect_error($q$select contest_execute_order('00000000-0000-0000-0000-000000000001','ETH','crypto','sell',0.5)$q$, '%No contest is running%');
