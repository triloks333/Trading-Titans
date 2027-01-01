-- The winner's prize and the daily "make 3 trades" reminder. Runs after board_test.sql.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(b boolean, label text) returns text language plpgsql as $$
begin
  if b is not true then raise exception 'FAILED: %', label; end if;
  return 'ok  ' || label;
end $$;
-- One running week: p_players is {suffix, cash, trades}. Everyone starts with an ₹11,000 wallet.
create or replace function pg_temp.week(p_slug text, p_prize boolean, p_players numeric[][]) returns uuid language plpgsql as $$
declare v_id uuid; i int;
begin
  delete from contests; delete from notifications; delete from retention_push_log; delete from wallet_transactions;
  insert into contests (slug, title, starts_at, ends_at, join_closes_at, winner_prize)
  values (p_slug, 'Titans Cup · ' || p_slug, now() - interval '2 days', now() + interval '1 hour', now() - interval '1 day', p_prize) returning id into v_id;
  for i in 1 .. array_length(p_players, 1) loop
    insert into profiles (id, name, email) values (('00000000-0000-0000-0000-0000000008' || p_players[i][1])::uuid, 'W' || p_players[i][1], 'w@example.com')
    on conflict (id) do nothing;
    update profiles set wallet_balance = 11000, total_realized_pnl = 0 where name = 'W' || p_players[i][1];
    insert into contest_entries (contest_id, user_id, cash, trades, joined_at)
    values (v_id, ('00000000-0000-0000-0000-0000000008' || p_players[i][1])::uuid, p_players[i][2], p_players[i][3], now() - interval '1 day' + i * interval '1 minute');
  end loop;
  return v_id;
end $$;
create or replace function pg_temp.finish() returns void language plpgsql as $$
begin
  update contests set ends_at = now() - interval '1 minute' where starts_at < now() - interval '1 day' and status = 'open';
  perform contest_settle();
end $$;
create or replace function pg_temp.wallet(p text) returns numeric language sql as $$ select wallet_balance from profiles where name = p $$;
select set_config('request.jwt.sub', '', false);

-- ── the winner is paid their profit, once ──
select pg_temp.week('A', true, array[[10, 1042000.50, 3], [11, 1010000, 5], [12, 1900000, 2]]) as a \gset
select pg_temp.finish();
select pg_temp.ok(pg_temp.wallet('W10') = 11000 + 42000.50, 'the winner gets exactly their Cup profit');
select pg_temp.ok(pg_temp.wallet('W11') = 11000, 'second place is not paid, even in profit');
select pg_temp.ok(pg_temp.wallet('W12') = 11000, 'an unranked player with more profit is not paid');
select pg_temp.ok((select total_realized_pnl = 0 from profiles where name = 'W10'), 'the prize is not trading profit');
select pg_temp.ok((select count(*) = 1 and min(kind) = 'cup_prize' and min(amount) = 42000.50 from wallet_transactions), 'one wallet statement line, labelled as the prize');
select pg_temp.ok((select title = '🏆 You won the Titans Cup · A' and body like '%₹42,000 is now in your wallet as virtual cash%' and action_data->>'cta_route' = 'wallet'
                     from notifications n join profiles p on p.id = n.user_id where p.name = 'W10'), 'the winner is told');
select pg_temp.ok((select title = 'You finished #2 in the Titans Cup · A' and action_data->>'cta_route' = 'league' from notifications n join profiles p on p.id = n.user_id where p.name = 'W11'), 'second place gets the usual message');
select contest_settle();
update contests set status = 'open' where id = :'a';
select contest_settle();
delete from contest_badges; update contests set status = 'open' where id = :'a';
select contest_settle();
select pg_temp.ok(pg_temp.wallet('W10') = 53000.50 and (select count(*) = 1 from contest_prizes), 'settling again never pays twice, even with the badges gone');
update profiles set wallet_balance = wallet_balance + 5 where name = 'W11';
select pg_temp.ok((select count(*) = 1 from wallet_transactions where kind = 'cup_prize'), 'later credits are not labelled as a prize');
update contests set starts_at = starts_at - interval '20 days', join_closes_at = starts_at - interval '15 days', ends_at = ends_at - interval '10 days' where id = :'a';
select pg_temp.ok((contest_current()->'last_finished'->>'prize')::numeric = 42000.50, 'last week''s prize is shown');

-- ── ties, losses, and weeks without a prize ──
select pg_temp.week('B', true, array[[10, 1020000, 5], [11, 1020000, 4], [12, 1020000, 4]]) is not null;
select pg_temp.finish();
select pg_temp.ok(pg_temp.wallet('W10') = 11000 and pg_temp.wallet('W11') = 31000 and pg_temp.wallet('W12') = 11000, 'a tie pays one player: fewer trades, then joined first');
select pg_temp.week('C', true, array[[10, 990000, 3], [11, 980000, 3]]) is not null;
select pg_temp.finish();
select pg_temp.ok(pg_temp.wallet('W10') = 11000 and (select count(*) = 0 from contest_prizes), 'a winner in loss gets nothing and loses nothing');
select pg_temp.ok((select title like 'You finished #1%' from notifications n join profiles p on p.id = n.user_id where p.name = 'W10'), 'and still gets the result');
select pg_temp.week('D', false, array[[10, 1050000, 3]]) is not null;
select pg_temp.finish();
select pg_temp.ok(pg_temp.wallet('W10') = 11000, 'a week that began without the prize does not pay it');
select pg_temp.week('E', true, array[[10, 1050000, 1]]) is not null;
select pg_temp.finish();
select pg_temp.ok(pg_temp.wallet('W10') = 11000, 'nobody ranked, nobody paid');

-- ── what the Cup screen reads ──
delete from contests;
select contest_ensure_week() as f \gset
select pg_temp.ok((select winner_prize from contests where id = :'f'), 'new weeks have the prize');
select pg_temp.ok(contest_current()->'contest'->>'prize_now' is null, 'no prize figure until someone is ranked');
insert into contest_entries (contest_id, user_id, cash, trades) select :'f', id, case name when 'W10' then 1030000 else 990000 end, 3 from profiles where name in ('W10', 'W11');
select set_config('request.jwt.sub', (select id::text from profiles where name = 'W11'), false);
select pg_temp.ok((contest_current()->'contest'->>'prize_now')::numeric = 30000, 'the prize figure is the leader''s profit');
select pg_temp.ok((contest_current()->'entry'->>'rank')::int = 2 and (contest_current()->'entry'->>'ranked_count')::int = 2, 'my own rank is unchanged');
update contest_entries set cash = 990000 where contest_id = :'f';
select pg_temp.ok((contest_current()->'contest'->>'prize_now')::numeric = 0, 'never negative');
set role authenticated;
do $$ begin perform 1 from contest_prizes; raise exception 'readable'; exception when insufficient_privilege then null; end $$;
do $$ begin perform rp_cup_trades(false); raise exception 'callable'; exception when insufficient_privilege then null; end $$;
reset role;
select set_config('request.jwt.sub', '', false);

-- ── the daily reminder ──
select pg_temp.week('G', true, array[[10, 1000000, 0], [11, 1000000, 2], [12, 1000000, 3], [13, 1000000, 1], [14, 1000000, 0]]) is not null;
update contest_entries e set disqualified = true from profiles p where p.id = e.user_id and p.name = 'W13';
update contest_entries e set joined_at = now() from profiles p where p.id = e.user_id and p.name = 'W14';
select pg_temp.ok(rp_cup_trades() = 2 and (select count(*) = 0 from notifications), 'a dry run counts and sends nothing');
select pg_temp.ok(rp_cup_trades(false) = 2, 'only players short of 3 trades, not the disqualified or the just joined');
select pg_temp.ok(rp_cup_trades(false) = 0, 'at most once a day');
select title, body, length(body) from notifications order by title;
select pg_temp.ok((select title = '🏆 1 more trade to get ranked in the Titans Cup' and body like 'You have made 2 of 3 trades.%' from notifications n join profiles p on p.id = n.user_id where p.name = 'W11'), 'it says how many are left');
delete from notifications;
select rp_cup_wednesday(false);
select pg_temp.ok((select bool_and(length(body) < 180) and count(*) filter (where body like '%Cup profit%') = 3 from notifications), 'Wednesday mentions the prize to unranked players, uncut');
select pg_temp.week('H', false, array[[10, 1000000, 0]]) is not null;
select rp_cup_trades(false);
select pg_temp.ok((select body not like '%profit%' and body like '%badge%' from notifications), 'no prize promised in a week without one');
select pg_temp.week('I', true, array[[10, 1000000, 0]]) is not null;
select pg_temp.finish();
delete from notifications;
select pg_temp.ok(rp_cup_trades(false) = 0, 'nothing after the Cup ends') where not exists (select 1 from contest_entries e join contests c on c.id = e.contest_id where c.status = 'open');
