-- Titans Cup: a prize for the winner, and a daily reminder to make 3 trades.
-- Asked by Manav on 22 Dec 2026 (points 6 and 7 of the next-update list).
--
-- PRIZE
--   * The Cup's #1 player gets the profit they made in that Cup (final balance
--     minus starting cash, in rupees) added to profiles.wallet_balance. It is
--     virtual cash, like everything else in the wallet.
--   * Ties are already settled by contest_board_rows: fewer trades, then whoever
--     joined first. There is always exactly one #1.
--   * No profit, no prize. #1 has the highest balance, so nobody below them made
--     a profit either.
--   * US holdings are valued in rupees at the contest's fixed dollar rate, so the
--     prize is already in rupees.
--   * Paid once: contest_prizes holds one row per contest and place, written
--     before the wallet is credited, in the same transaction.
--   * It is not trading profit. total_realized_pnl and orders are not touched, so
--     the Weekly League, the leaderboard and profit challenges do not move. The
--     wallet statement shows it as its own line (kind 'cup_prize').
--   * Applies to contests created from now on. A week already running keeps the
--     rules its players joined under (badges and XP only).
--
-- REMINDER
--   * rp_cup_trades: 12:30 PM IST on Mon, Tue, Thu, Fri and Sat, to players in the
--     running Cup with too few trades to be ranked. On Wednesday and Sunday the
--     existing 7 PM Cup pushes already tell the same players how many trades they
--     need, so they are not pushed twice.
--   * Uses rp_eligible / rp_send like every other scheduled push: respects the
--     League switch in Settings and goes out at most once a day. It skips the
--     two-a-day soft cap, because these players opted in to the Cup.

alter table public.contests add column if not exists winner_prize boolean not null default false;
alter table public.contests alter column winner_prize set default true;
comment on column public.contests.winner_prize is
  'The #1 player gets their contest profit added to their main (virtual) wallet at settlement.';

create table if not exists public.contest_prizes (
  contest_id uuid not null references public.contests(id) on delete cascade,
  rank       integer not null check (rank >= 1),
  user_id    uuid not null references public.profiles(id) on delete cascade,
  amount     numeric not null check (amount > 0),
  paid_at    timestamptz not null default now(),
  primary key (contest_id, rank)
);
create index if not exists contest_prizes_user_idx on public.contest_prizes (user_id);
comment on table public.contest_prizes is
  'Virtual cash paid to Cup winners. Written only by contest_settle(); read through contest_current().';
alter table public.contest_prizes enable row level security;
revoke all on public.contest_prizes from anon, authenticated;

-- ── Settlement ──────────────────────────────────────────────────────────────

create or replace function public.contest_settle()
returns integer
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_contest public.contests;
  v_awarded integer := 0;
  v_row     record;
  v_badge   text;
  v_xp      integer;
  v_cut     integer;
  v_prize   numeric;
begin
  if auth.uid() is not null and not public.is_admin() then
    raise exception 'contest_settle is admin/service-role only';
  end if;

  for v_contest in
    select * from public.contests where status = 'open' and ends_at <= now()
     order by ends_at for update skip locked
  loop
    update public.contests set status = 'settling' where id = v_contest.id;

    update public.contest_entries e
       set final_equity = round(public.contest_entry_equity(e.id), 2)
     where e.contest_id = v_contest.id;

    -- Status is still 'settling', so contest_board_rows reads live equity;
    -- final_equity was just written from the same prices.
    update public.contest_entries e
       set final_return_pct = b.return_pct, final_rank = b.rank
      from public.contest_board_rows(v_contest.id) b
     where e.contest_id = v_contest.id and e.user_id = b.user_id;

    -- Top 10% cut-off among ranked players, at least 1.
    select greatest(ceil(count(*) * 0.10), 1)::integer into v_cut
      from public.contest_entries where contest_id = v_contest.id and final_rank is not null;

    for v_row in
      select e.user_id, e.final_rank, e.final_return_pct, e.final_equity
        from public.contest_entries e
       where e.contest_id = v_contest.id and e.final_rank is not null
    loop
      v_badge := case
        when v_row.final_rank = 1  then 'champion'
        when v_row.final_rank = 2  then 'runner_up'
        when v_row.final_rank = 3  then 'third'
        when v_row.final_rank <= 10 then 'top10'
        when v_row.final_rank <= v_cut then 'top10pct'
        else 'finisher' end;
      v_xp := case v_badge
        when 'champion' then 500 when 'runner_up' then 350 when 'third' then 250
        when 'top10' then 150 when 'top10pct' then 100 else 50 end;

      insert into public.contest_badges (user_id, contest_id, badge, rank, return_pct, xp)
      values (v_row.user_id, v_contest.id, v_badge, v_row.final_rank, v_row.final_return_pct, v_xp)
      on conflict (user_id, contest_id) do nothing;

      if found then
        v_awarded := v_awarded + 1;
        update public.profiles set total_xp = coalesce(total_xp, 0) + v_xp where id = v_row.user_id;

        -- The winner's prize: their Cup profit, into the main wallet. The
        -- contest_prizes row is written first and can exist only once per place,
        -- so a second settlement can never pay again.
        v_prize := 0;
        if v_contest.winner_prize and v_row.final_rank = 1 then
          v_prize := greatest(round(v_row.final_equity - v_contest.starting_cash, 2), 0);
          if v_prize > 0 then
            insert into public.contest_prizes (contest_id, rank, user_id, amount)
            values (v_contest.id, 1, v_row.user_id, v_prize)
            on conflict (contest_id, rank) do nothing;
            if found then
              -- Labels the wallet statement line; cleared so nothing later in
              -- this transaction is labelled as a prize.
              perform set_config('app.wallet_reason', 'cup_prize', true);
              update public.profiles set wallet_balance = coalesce(wallet_balance, 0) + v_prize where id = v_row.user_id;
              perform set_config('app.wallet_reason', '', true);
            else
              v_prize := 0;
            end if;
          end if;
        end if;

        insert into public.notifications (user_id, title, body, is_read, action_type, action_data)
        values (v_row.user_id,
                case when v_prize > 0 then '🏆 You won the ' || v_contest.title
                     when v_row.final_rank <= 3 then 'You finished #' || v_row.final_rank || ' in the ' || v_contest.title
                     else v_contest.title || ' results are in' end,
                case when v_prize > 0 then
                  'You finished #1 with +' || to_char(v_row.final_return_pct, 'FM9999990.00') || '%. Your Cup profit of ₹'
                    || to_char(trunc(v_prize), 'FM99,99,99,99,990') || ' is now in your wallet as virtual cash. +' || v_xp || ' XP.'
                else
                  'You ranked #' || v_row.final_rank || ' with '
                    || case when v_row.final_return_pct >= 0 then '+' else '' end
                    || to_char(v_row.final_return_pct, 'FM9999990.00') || '%. +' || v_xp
                    || ' XP. A new contest is open now.'
                end,
                false, 'league',
                jsonb_build_object('route', 'contest', 'contest_id', v_contest.id)
                  || case when v_prize > 0 then jsonb_build_object('cta_route', 'wallet', 'cta_label', 'See my wallet')
                          else jsonb_build_object('cta_route', 'league') end);
      end if;
    end loop;

    update public.contests set status = 'finished', settled_at = now() where id = v_contest.id;
  end loop;

  perform public.contest_ensure_week();
  return v_awarded;
end;
$$;

-- ── What the Cup screen reads ───────────────────────────────────────────────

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
  v_top     numeric;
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
  end if;
  select max(b.rank) filter (where b.user_id = v_uid), max(b.ranked_count), max(b.equity) filter (where b.rank = 1)
    into v_rank, v_ranked, v_top
    from public.contest_board_rows(v_contest.id) b;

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
      'max_trades', v_contest.max_trades, 'status', v_contest.status,
      -- prize_now is what the current leader would win; null until someone is ranked.
      'winner_prize', v_contest.winner_prize,
      'prize_now', case when v_contest.winner_prize and v_top is not null
                        then greatest(round(v_top - v_contest.starting_cash, 2), 0) end),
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
      'id', v_prev.id, 'slug', v_prev.slug, 'title', v_prev.title,
      'prize', (select z.amount from public.contest_prizes z where z.contest_id = v_prev.id and z.rank = 1)) end
  );
end;
$$;

-- ── Reminders ───────────────────────────────────────────────────────────────

create or replace function public.rp_cup_trades(p_dry_run boolean default true)
returns integer language plpgsql security definer set search_path to 'public','pg_temp' as $$
declare
  n integer := 0;
  r record;
  v_c public.contests;
  v_need integer;
begin
  select * into v_c from public.contests
   where status = 'open' and now() between starts_at and ends_at
   order by ends_at limit 1;
  if v_c.id is null then
    return 0;
  end if;

  for r in
    select e.user_id, e.trades
      from public.contest_entries e
     where e.contest_id = v_c.id and not e.disqualified
       and e.trades < v_c.min_trades
       and e.joined_at < now() - interval '2 hours'
       and public.rp_eligible(e.user_id, 'cup_trades', 'league', true)
  loop
    n := n + 1;
    if not p_dry_run then
      v_need := v_c.min_trades - r.trades;
      perform public.rp_send(r.user_id, 'cup_trades',
        '🏆 ' || case when r.trades > 0 then v_need || ' more' else 'Make ' || v_need end
          || ' trade' || case when v_need > 1 then 's' else '' end || ' to get ranked in the Titans Cup',
        'You have made ' || r.trades || ' of ' || v_c.min_trades || ' trades. '
          || case when v_c.winner_prize
                  then 'Get ranked to compete for the prize: the winner''s Cup profit is added to their wallet as virtual cash.'
                  else 'Get ranked to earn a badge and XP. The Cup ends Sunday at midnight.' end,
        'league',
        jsonb_build_object('cta_route', 'league', 'contest_id', v_c.id));
    end if;
  end loop;
  return n;
end $$;

create or replace function public.rp_cup_wednesday(p_dry_run boolean default true)
returns integer language plpgsql security definer set search_path to 'public','pg_temp' as $$
declare
  n integer := 0;
  r record;
  v_c public.contests;
  v_need integer;
begin
  select * into v_c from public.contests
   where status = 'open' and now() between starts_at and ends_at
   order by ends_at limit 1;
  if v_c.id is null then
    return 0;
  end if;

  for r in
    with b as (select * from public.contest_board_rows(v_c.id))
    select e.user_id, b.rank, b.return_pct, b.trades, b.ranked_count
      from public.contest_entries e
      left join b on b.user_id = e.user_id
     where e.contest_id = v_c.id and not e.disqualified
       and public.rp_eligible(e.user_id, 'cup_wed_rank', 'league')
  loop
    n := n + 1;
    if not p_dry_run then
      v_need := greatest(v_c.min_trades - coalesce(r.trades, 0), 1);
      perform public.rp_send(r.user_id, 'cup_wed_rank',
        case when r.rank is not null then '📊 You are #' || r.rank || ' in the Titans Cup'
             else '📊 You are not ranked in the Titans Cup yet' end,
        case when r.rank is not null then
               to_char(r.return_pct, 'FMSG9999990.00') || '% so far, out of ' || r.ranked_count
               || ' ranked players. The Cup ends Sunday at midnight.'
             else
               'Make ' || v_need || ' more trade' || case when v_need > 1 then 's' else '' end
               || ' to get on the board. '
               || case when v_c.winner_prize then 'The winner gets their Cup profit added to their wallet. ' else '' end
               || 'The Cup ends Sunday at midnight.'
        end,
        'league',
        jsonb_build_object('cta_route', 'league', 'contest_id', v_c.id));
    end if;
  end loop;
  return n;
end $$;

create or replace function public.rp_cup_sunday(p_dry_run boolean default true)
returns integer language plpgsql security definer set search_path to 'public','pg_temp' as $$
declare
  n integer := 0;
  r record;
  v_c public.contests;
  v_cash text;
begin
  if extract(isodow from now() at time zone 'Asia/Kolkata') <> 7 then
    return 0;
  end if;
  select * into v_c from public.contests
   where status = 'open' and now() between starts_at and ends_at
   order by ends_at limit 1;

  -- Entrants: where they stand before the final bell.
  if v_c.id is not null then
    for r in
      with b as (select * from public.contest_board_rows(v_c.id))
      select e.user_id, b.rank, b.return_pct, b.trades, b.ranked_count
        from public.contest_entries e
        left join b on b.user_id = e.user_id
       where e.contest_id = v_c.id and not e.disqualified
         and public.rp_eligible(e.user_id, 'cup_sunday', 'league')
    loop
      n := n + 1;
      if not p_dry_run then
        perform public.rp_send(r.user_id, 'cup_sunday',
          '🏁 The Titans Cup ends at midnight',
          case when r.rank is not null then
                 'You are #' || r.rank || ' of ' || r.ranked_count || ' with '
                 || to_char(r.return_pct, 'FMSG9999990.00') || '%. '
                 || case when v_c.winner_prize then 'The winner gets their Cup profit added to their wallet. Results come out Monday.'
                         else 'Final standings and badges come out Monday.' end
               else
                 'Make ' || greatest(v_c.min_trades - coalesce(r.trades, 0), 1)
                 || ' more trade' || case when v_c.min_trades - coalesce(r.trades, 0) > 1 then 's' else '' end
                 || ' before midnight to get ranked'
                 || case when v_c.winner_prize then '. The winner gets their Cup profit added to their wallet as virtual cash.'
                         else ' and earn a badge.' end
          end,
          'league',
          jsonb_build_object('cta_route', 'league', 'contest_id', v_c.id));
      end if;
    end loop;
  end if;

  -- Everyone else who can join: the next Cup opens Monday.
  v_cash := '₹' || to_char(coalesce(v_c.starting_cash, 1000000), 'FM99,99,99,999');
  for r in
    select p.id as user_id
      from public.profiles p
     where coalesce(p.email, '') <> ''
       and p.created_at < now() - interval '24 hours'
       and not public.contest_is_excluded(p.id)
       and (v_c.id is null or not exists (
             select 1 from public.contest_entries e where e.contest_id = v_c.id and e.user_id = p.id))
       and public.rp_eligible(p.id, 'cup_sunday', 'league')
  loop
    n := n + 1;
    if not p_dry_run then
      perform public.rp_send(r.user_id, 'cup_sunday',
        '🏆 A new Titans Cup starts Monday',
        'Everyone gets the same ' || v_cash || ' of contest cash. Join free from Monday; entries close Thursday night.',
        'league',
        jsonb_build_object('cta_route', 'league'));
    end if;
  end loop;
  return n;
end $$;

revoke all on function public.rp_cup_trades(boolean) from public, anon, authenticated;

-- 07:00 UTC = 12:30 PM IST, while the Indian market is open on weekdays.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('rp-cup-trades', '0 7 * * 1,2,4,5,6', 'select public.rp_cup_trades(false)');
  end if;
end;
$$;
