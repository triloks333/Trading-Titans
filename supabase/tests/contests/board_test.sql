-- Everyone who joined is on the leaderboard. Runs after us_stocks_test.sql.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(b boolean, label text) returns text language plpgsql as $$
begin
  if b is not true then raise exception 'FAILED: %', label; end if;
  return 'ok  ' || label;
end $$;

delete from contest_orders; delete from contest_positions; delete from contest_entries;
delete from profiles where id::text like '%000000091_';
insert into profiles (id, name, email)
select ('00000000-0000-0000-0000-0000000009' || n)::uuid, 'P' || n, 'p' || n || '@example.com' from generate_series(10, 14) n;
-- P10 and P11 are ranked, P12 made one trade, P13 none, P14 is disqualified.
insert into contest_entries (contest_id, user_id, cash, trades, disqualified)
select c.id, ('00000000-0000-0000-0000-0000000009' || v.n)::uuid, v.cash, v.trades, v.dq
  from contests c, (values (10, 1010000, 3, false), (11, 1020000, 5, false), (12, 999000, 1, false), (13, 1000000, 0, false), (14, 1500000, 9, true)) v(n, cash, trades, dq);

select set_config('request.jwt.sub', '00000000-0000-0000-0000-000000000913', false);
select pg_temp.ok((select array_agg(name order by o) = array['P11','P10','P12','P13'] from contest_board() with ordinality b(rank,name,equity,return_pct,trades,qualified,is_me,badge,ranked_count,o)), 'ranked first, then everyone else by trades');
select pg_temp.ok((select array_agg(coalesce(rank, 0) order by o) = array[1,2,0,0] from contest_board() with ordinality b(rank,name,equity,return_pct,trades,qualified,is_me,badge,ranked_count,o)), 'only qualified players have a rank');
select pg_temp.ok((select count(*) = 1 from contest_board() where is_me and name = 'P13'), 'the caller is marked once');
select pg_temp.ok((select count(*) = 2 from contest_board(null, 1)), 'a short board still includes the caller');
select set_config('request.jwt.sub', '00000000-0000-0000-0000-000000000914', false);
select pg_temp.ok((select count(*) = 5 and count(*) filter (where is_me and rank is null) = 1 from contest_board()), 'a disqualified player sees only their own extra row');
