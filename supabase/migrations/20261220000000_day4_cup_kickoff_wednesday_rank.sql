-- Day 4 of the 100-ideas plan. NOT APPLIED YET: waits for Manav's yes,
-- because both pushes reach real users.
-- Idea 21: Monday 9 AM IST kickoff push for the new Titans Cup week.
-- Idea 25: Wednesday 7 PM IST rank push for players in this week's Cup.

create or replace function public.rp_cup_kickoff(p_dry_run boolean default true)
returns integer language plpgsql security definer set search_path to 'public','pg_temp' as $$
declare
  n integer := 0;
  r record;
  v_c public.contests;
  v_cash text;
begin
  -- Settling at Mon 00:15 IST opens the week; make sure it exists either way.
  perform public.contest_ensure_week();
  select * into v_c from public.contests
   where status = 'open' and now() between starts_at and join_closes_at
     and now() - starts_at < interval '24 hours'
   order by starts_at desc limit 1;
  if v_c.id is null then
    return 0;
  end if;
  v_cash := '₹' || to_char(v_c.starting_cash, 'FM99,99,99,999');

  for r in
    select p.id as user_id
      from public.profiles p
     where coalesce(p.email, '') <> ''
       and p.created_at < now() - interval '24 hours'
       and not public.contest_is_excluded(p.id)
       and not exists (select 1 from public.contest_entries e where e.contest_id = v_c.id and e.user_id = p.id)
       and public.rp_eligible(p.id, 'cup_kickoff', 'league')
  loop
    n := n + 1;
    if not p_dry_run then
      perform public.rp_send(r.user_id, 'cup_kickoff',
        '🏁 ' || v_c.title || ' is open',
        'Everyone starts with the same ' || v_cash || ' of contest cash. Join free in one tap; entries close Thursday at 11:59 PM.',
        'league',
        jsonb_build_object('cta_route', '/compete', 'contest_id', v_c.id));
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
               || ' to get on the board. The Cup ends Sunday at midnight.'
        end,
        'league',
        jsonb_build_object('cta_route', '/compete', 'contest_id', v_c.id));
    end if;
  end loop;
  return n;
end $$;

revoke all on function public.rp_cup_kickoff(boolean) from public, anon, authenticated;
revoke all on function public.rp_cup_wednesday(boolean) from public, anon, authenticated;

select cron.schedule('rp-cup-kickoff', '30 3 * * 1', $c$ select public.rp_cup_kickoff(false) $c$);
select cron.schedule('rp-cup-wednesday', '30 13 * * 3', $c$ select public.rp_cup_wednesday(false) $c$);
