-- Day 3 of the 100-ideas plan. NOT APPLIED YET: waits for Manav's yes,
-- because the two pushes reach real users.
-- Idea 23: Sunday 7 PM IST Cup push (standings for entrants, next Cup for everyone else).
-- Idea 5: push one hour after a user's first trade (not at night).
-- Idea 67: crypto price alerts were only checked during Indian stock hours on
--          weekdays (evaluate-price-alerts exits when the NSE is closed); check
--          them around the clock from the quote cache.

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
                 || to_char(r.return_pct, 'FMSG9999990.00') || '%. Final standings and badges come out Monday.'
               else
                 'Make ' || greatest(v_c.min_trades - coalesce(r.trades, 0), 1)
                 || ' more trade' || case when v_c.min_trades - coalesce(r.trades, 0) > 1 then 's' else '' end
                 || ' before midnight to get ranked and earn a badge.'
          end,
          'league',
          jsonb_build_object('cta_route', '/compete', 'contest_id', v_c.id));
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
        jsonb_build_object('cta_route', '/compete'));
    end if;
  end loop;
  return n;
end $$;

create or replace function public.rp_first_trade_1h(p_dry_run boolean default true)
returns integer language plpgsql security definer set search_path to 'public','pg_temp' as $$
declare
  n integer := 0;
  r record;
  v_hour integer := extract(hour from now() at time zone 'Asia/Kolkata');
  v_pct numeric;
begin
  -- No pushes at night (10 PM to 8 AM IST).
  if v_hour >= 22 or v_hour < 8 then
    return 0;
  end if;
  for r in
    with firsts as (
      select distinct on (o.user_id) o.user_id, o.symbol, o.name, o.market, o.side, o.price,
             coalesce(o.executed_at, o.created_at) as at
        from (select user_id, symbol, name, market, side, price, executed_at, created_at
                from public.orders where status = 'executed'
              union all
              select user_id, symbol, null, market, side, price, executed_at, created_at
                from public.orders_archive where status = 'executed') o
       order by o.user_id, coalesce(o.executed_at, o.created_at)
    )
    select f.*, q.price as now_price
      from firsts f
      left join public.quotes_cache q
        on q.symbol = f.symbol and q.market = f.market and q.updated_at > now() - interval '3 hours'
     where f.at between now() - interval '75 minutes' and now() - interval '60 minutes'
       and f.side = 'buy'
       and public.rp_eligible(f.user_id, 'first_trade_1h', 'portfolio')
  loop
    n := n + 1;
    if not p_dry_run then
      v_pct := case when r.market in ('stock', 'crypto') and r.price > 0 and r.now_price > 0
                    then round((r.now_price - r.price) / r.price * 100, 2) end;
      perform public.rp_send(r.user_id, 'first_trade_1h',
        '⏱️ Your first trade, one hour later',
        case when v_pct is null then
               'See how ' || coalesce(nullif(r.name, ''), replace(r.symbol, 'NSE:', '')) || ' has moved since you bought it.'
             else
               coalesce(nullif(r.name, ''), replace(r.symbol, 'NSE:', '')) || ' is '
               || case when v_pct >= 0 then 'up ' else 'down ' end
               || to_char(abs(v_pct), 'FM9999990.00') || '% since you bought it. Tap to see your position.'
        end,
        'portfolio',
        jsonb_build_object('cta_route', 'portfolio'));
    end if;
  end loop;
  return n;
end $$;

create or replace function public.evaluate_crypto_price_alerts()
returns integer language plpgsql security definer set search_path to 'public','pg_temp' as $$
declare
  n integer := 0;
  r record;
  v_disp text;
begin
  for r in
    select a.*, q.price as now_price
      from public.price_alerts a
      join public.quotes_cache q on q.symbol = a.symbol and q.market = a.market
     where a.status = 'active' and a.market = 'crypto'
       and q.price > 0 and q.updated_at > now() - interval '10 minutes'
       and ((a.direction = 'above' and q.price >= a.target_price)
         or (a.direction = 'below' and q.price <= a.target_price))
  loop
    update public.price_alerts set status = 'triggered', triggered_at = now()
     where id = r.id and status = 'active';
    continue when not found;
    v_disp := coalesce(nullif(r.name, ''), replace(r.symbol, 'NSE:', ''));
    insert into public.notifications (user_id, title, body, is_read, action_type, action_data)
    values (r.user_id, 'Price Alert: ' || v_disp,
            v_disp || ' is now ₹' || to_char(r.now_price, 'FM999999999990.00') || ' (' || r.direction
              || ' your target of ₹' || to_char(r.target_price, 'FM999999999990.00') || ').',
            false, 'price_alert', jsonb_build_object('symbol', r.symbol, 'market', r.market));
    n := n + 1;
  end loop;
  return n;
end $$;

revoke all on function public.rp_cup_sunday(boolean) from public, anon, authenticated;
revoke all on function public.rp_first_trade_1h(boolean) from public, anon, authenticated;
revoke all on function public.evaluate_crypto_price_alerts() from public, anon, authenticated;

select cron.schedule('rp-cup-sunday', '30 13 * * 0', $c$ select public.rp_cup_sunday(false) $c$);
select cron.schedule('rp-first-trade-1h', '*/15 * * * *', $c$ select public.rp_first_trade_1h(false) $c$);
select cron.schedule('evaluate-crypto-price-alerts', '*/2 * * * *', $c$ select public.evaluate_crypto_price_alerts() $c$);
