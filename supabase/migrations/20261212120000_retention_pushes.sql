-- Retention pushes: the "come back" notifications that sit beside the
-- transactional ones (order fills, price alerts), which stay as they are.
--
-- How a push reaches the phone is unchanged: each function below inserts a row
-- into public.notifications, and trg_push_on_notification sends it through the
-- push-notification edge function. So every rule about WHO gets a push lives
-- here, in one place:
--
--   * only users with an active push token (the inbox is not filled for users
--     who cannot get the push),
--   * only if the matching Settings switch is not off (notification_preferences),
--   * each kind at most once per user per IST day (retention_push_log PK),
--   * at most 2 retention pushes per user per IST day across all kinds; the
--     streak saver is exempt because it is the one push whose silence costs
--     the user something.
--
-- Every function takes p_dry_run, DEFAULT TRUE: a manual call only counts who
-- would get the push and sends nothing. Only the cron jobs in
-- 20261212120200_retention_push_schedule.sql pass false.
--
-- Nothing here is scheduled. Applying this migration sends nothing.

create table if not exists public.retention_push_log (
  user_id    uuid not null references public.profiles(id) on delete cascade,
  kind       text not null,
  sent_on    date not null default (now() at time zone 'Asia/Kolkata')::date,
  created_at timestamptz not null default now(),
  primary key (user_id, kind, sent_on)
);
comment on table public.retention_push_log is
  'One row per retention push sent, keyed by IST day. Enforces once-per-kind-per-day and the daily cap. Server-written only.';
alter table public.retention_push_log enable row level security;
revoke all on table public.retention_push_log from public, anon, authenticated;
grant all on table public.retention_push_log to service_role;
create index if not exists retention_push_log_day_idx on public.retention_push_log (sent_on, user_id);

create or replace function public.rp_today_ist()
returns date language sql stable as $$
  select (now() at time zone 'Asia/Kolkata')::date
$$;

-- True when p_user may get a retention push of p_kind today.
create or replace function public.rp_eligible(
  p_user uuid, p_kind text, p_pref text, p_cap_exempt boolean default false)
returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.push_tokens t where t.user_id = p_user and t.is_active)
     and not exists (
       select 1 from public.notification_preferences np
        where np.user_id = p_user
          and (case p_pref when 'news' then np.news when 'price' then np.price
                           when 'league' then np.league when 'orders' then np.orders
                           else true end) = false)
     and not exists (
       select 1 from public.retention_push_log l
        where l.user_id = p_user and l.kind = p_kind and l.sent_on = public.rp_today_ist())
     and (p_cap_exempt or (
       select count(*) from public.retention_push_log l
        where l.user_id = p_user and l.sent_on = public.rp_today_ist()) < 2)
$$;

-- Logs first so a second concurrent run cannot double-send, then inserts the
-- notification, which the trigger turns into the phone push.
create or replace function public.rp_send(
  p_user uuid, p_kind text, p_title text, p_body text,
  p_action_type text, p_action_data jsonb)
returns boolean
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  insert into public.retention_push_log (user_id, kind) values (p_user, p_kind)
  on conflict do nothing;
  if not found then
    return false;
  end if;
  insert into public.notifications (user_id, title, body, action_type, action_data)
  values (p_user, left(p_title, 80), left(p_body, 180), p_action_type, p_action_data);
  return true;
end $$;

create or replace function public.rp_is_trading_day(p_market text default 'stock')
returns boolean language sql stable as $$
  select extract(isodow from public.rp_today_ist()) < 6
     and not exists (select 1 from public.market_holidays h
                      where h.market = p_market and h.holiday_date = public.rp_today_ist())
$$;

-- Users with no app activity in the last p_hours.
create or replace function public.rp_idle(p_user uuid, p_hours int)
returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select not exists (select 1 from public.intel_events e
                      where e.user_id = p_user and e.created_at > now() - make_interval(hours => p_hours))
$$;

------------------------------------------------------------------------------
-- 1. Morning market brief  (weekdays 08:45 IST, users idle 20h+)
------------------------------------------------------------------------------
create or replace function public.rp_news_brief(p_dry_run boolean default true)
returns integer
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  n integer := 0;
  r record;
begin
  if not public.rp_is_trading_day('stock') then
    return 0;
  end if;

  for r in
    with posts as (
      select distinct on (coalesce(substring(b.excerpt from '^\[market:([a-z_]+)\]'), 'all'))
             coalesce(substring(b.excerpt from '^\[market:([a-z_]+)\]'), 'all') as tag,
             b.title, b.slug,
             btrim(regexp_replace(coalesce(b.excerpt, ''), '^\[market:[a-z_]+\]\s*', '')) as summary
        from public.blog_posts b
       where b.published_at <= now()
         and b.published_at > now() - interval '18 hours'
         and not coalesce(b.hidden_in_app, false)
       order by coalesce(substring(b.excerpt from '^\[market:([a-z_]+)\]'), 'all'), b.published_at desc
    )
    select p.id as user_id, post.*
      from public.profiles p
      cross join lateral (
        select po.* from posts po
         where po.tag = any(coalesce(p.preferred_markets, array['stock']))
            or po.tag = 'all'
         order by (po.tag = coalesce(p.preferred_markets[1], 'stock')) desc,
                  (po.tag = 'all') asc
         limit 1) post
     where public.rp_idle(p.id, 20)
       and public.rp_eligible(p.id, 'news_brief', 'news')
  loop
    n := n + 1;
    if not p_dry_run then
      perform public.rp_send(r.user_id, 'news_brief',
        '☕ ' || r.title,
        coalesce(nullif(left(r.summary, 140), ''), 'Today''s market brief is ready. Tap to read it.'),
        'news',
        jsonb_build_object('cta_url', 'https://thetradingtitans.com/blog/' || r.slug));
    end if;
  end loop;
  return n;
end $$;

------------------------------------------------------------------------------
-- 2. Portfolio close recap  (weekdays 15:45 IST, Indian stock holders)
------------------------------------------------------------------------------
create or replace function public.rp_portfolio_close(p_dry_run boolean default true)
returns integer
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  n integer := 0;
  r record;
  v_amt text;
begin
  if not public.rp_is_trading_day('stock') then
    return 0;
  end if;

  for r in
    select h.user_id,
           sum(h.quantity * q.change) as chg,
           sum(h.quantity * q.previous_close) as base,
           (array_agg(h.symbol order by abs(q.change_pct) desc))[1] as top_sym,
           (array_agg(q.change_pct order by abs(q.change_pct) desc))[1] as top_pct
      from public.holdings h
      join public.quotes_cache q on q.symbol = h.symbol and q.market = h.market
     where h.market = 'stock' and h.quantity > 0
       and q.previous_close > 0
       and q.updated_at > now() - interval '3 hours'
     group by h.user_id
    having abs(sum(h.quantity * q.change)) / nullif(sum(h.quantity * q.previous_close), 0) >= 0.005
  loop
    -- Someone who opened the app in the last 2 hours has already seen it.
    continue when not public.rp_idle(r.user_id, 2);
    continue when not public.rp_eligible(r.user_id, 'portfolio_close', 'price');
    n := n + 1;
    if not p_dry_run then
      v_amt := '₹' || to_char(abs(round(r.chg)), 'FM99,99,99,999');
      perform public.rp_send(r.user_id, 'portfolio_close',
        case when r.chg >= 0 then '📈 Your portfolio is up ' || v_amt || ' today'
             else '📉 Your portfolio is down ' || v_amt || ' today' end,
        to_char(r.chg / r.base * 100, 'FMSG990.0') || '% today. Biggest mover: '
          || r.top_sym || ' ' || to_char(r.top_pct, 'FMSG990.0') || '%. Tap to see your positions.',
        'portfolio',
        jsonb_build_object('cta_route', 'portfolio'));
    end if;
  end loop;
  return n;
end $$;

------------------------------------------------------------------------------
-- 3. Streak saver  (daily 19:30 IST, streak >= 2 and not opened today)
------------------------------------------------------------------------------
create or replace function public.rp_streak_saver(p_dry_run boolean default true)
returns integer
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  n integer := 0;
  r record;
begin
  for r in
    select p.id as user_id, p.login_streak, coalesce(p.longest_login_streak, p.login_streak) as best
      from public.profiles p
     where p.login_streak >= 2
       and p.last_login_date = public.rp_today_ist() - 1
       and public.rp_eligible(p.id, 'streak_saver', 'league', true)
  loop
    n := n + 1;
    if not p_dry_run then
      perform public.rp_send(r.user_id, 'streak_saver',
        '🔥 Your ' || r.login_streak || '-day streak ends at midnight',
        case when r.login_streak + 1 > r.best
             then 'Open Trading Titans before 12 AM to make it ' || (r.login_streak + 1) || ' days, your best ever.'
             else 'Open Trading Titans before 12 AM to keep it going.' end,
        'streak',
        jsonb_build_object('cta_route', 'trade'));
    end if;
  end loop;
  return n;
end $$;

------------------------------------------------------------------------------
-- 4. Personal win-back  (daily 18:00 IST, idle 3 or 7 days)
--    Replaces the generic text of intel_send_winback with what changed in the
--    user's own demo portfolio. Users with no holdings get the old wording.
------------------------------------------------------------------------------
create or replace function public.rp_winback(p_dry_run boolean default true)
returns integer
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  n integer := 0;
  r record;
  v_title text;
  v_body text;
begin
  for r in
    with last_seen as (
      select user_id, max(created_at) as at from public.intel_events group by user_id
    )
    select l.user_id, l.at,
           case when l.at < now() - interval '7 days' then 'winback_7d' else 'winback_3d' end as tier,
           mv.symbol, mv.pct
      from last_seen l
      left join lateral (
        select h.symbol,
               (q.price - h.avg_price) / nullif(h.avg_price, 0) * 100 as pct
          from public.holdings h
          join public.quotes_cache q on q.symbol = h.symbol and q.market = h.market
         where h.user_id = l.user_id and h.quantity > 0 and h.avg_price > 0
         order by abs(q.price - h.avg_price) * h.quantity desc
         limit 1) mv on true
     where l.at < now() - interval '3 days'
       and l.at > now() - interval '30 days'
  loop
    -- Same once-per-absence rule as intel_send_winback.
    continue when exists (select 1 from public.intel_reaction_firings f
                           where f.user_id = r.user_id and f.reaction = r.tier and f.created_at > r.at);
    continue when not public.rp_eligible(r.user_id, r.tier, null);
    n := n + 1;
    if p_dry_run then
      continue;
    end if;

    if r.symbol is not null and abs(r.pct) >= 1 then
      v_title := r.symbol || ' is ' || case when r.pct >= 0 then 'up ' else 'down ' end
                 || to_char(abs(r.pct), 'FM990.0') || '% from your buy price';
      v_body  := case when r.pct >= 0
                      then 'Your demo position is in profit. Book it or let it run?'
                      else 'Your demo position is in the red. Hold, average down or exit?' end;
    elsif r.tier = 'winback_7d' then
      v_title := 'Your demo account is still here';
      v_body  := 'It''s been a week. Your demo cash, holdings and trade history are where you left them.';
    else
      v_title := 'It''s been 3 days';
      v_body  := 'Markets have moved since you last opened Trading Titans. Your demo account is where you left it.';
    end if;

    if public.rp_send(r.user_id, r.tier, v_title, v_body, 'general',
                      jsonb_build_object('cta_route', case when r.symbol is not null then 'portfolio' else 'trade' end)) then
      insert into public.intel_reaction_firings (user_id, reaction, delivered, reason, props)
      values (r.user_id, r.tier, true, 'inactive',
              jsonb_build_object('last_seen', r.at, 'symbol', r.symbol, 'pct', r.pct));
    end if;
  end loop;
  return n;
end $$;

------------------------------------------------------------------------------
-- 5. Weekly league result  (Monday 09:00 IST, anyone who closed a trade last week)
--    The top 10 already get a "Challenge complete" reward push, so they are skipped.
------------------------------------------------------------------------------
create or replace function public.rp_weekly_rank(p_dry_run boolean default true)
returns integer
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  n integer := 0;
  r record;
  v_from timestamptz := public.league_week_start(now() - interval '1 day');
begin
  for r in
    with closes as (
      select o.user_id,
             sum(o.realized_pnl) as pnl,
             sum(case when o.side = 'sell' then o.total - o.realized_pnl else o.total + o.realized_pnl end) as basis
        from public.orders o
       where o.status = 'executed' and o.realized_pnl <> 0
         and coalesce(o.executed_at, o.created_at) >= v_from
         and coalesce(o.executed_at, o.created_at) < v_from + interval '7 days'
       group by o.user_id
    ), ranked as (
      select user_id, pnl,
             row_number() over (order by pnl / nullif(basis, 0) desc nulls last, pnl desc, user_id) as rank,
             count(*) over () as total
        from closes
    )
    select * from ranked where rank > 10
  loop
    continue when not public.rp_eligible(r.user_id, 'weekly_rank', 'league');
    n := n + 1;
    if not p_dry_run then
      perform public.rp_send(r.user_id, 'weekly_rank',
        '🏁 You finished #' || r.rank || ' of ' || r.total || ' last week',
        case when r.rank <= 20
             then (r.rank - 10) || ' places from the top 10, which earns a reward. The new week starts today.'
             else 'The new week starts today. Top 10 earn a reward.' end,
        'league',
        jsonb_build_object('cta_route', 'leaderboard'));
    end if;
  end loop;
  return n;
end $$;

------------------------------------------------------------------------------
-- 6. Big mover in your holdings or watchlist  (every 15 min, market hours)
------------------------------------------------------------------------------
create or replace function public.rp_big_mover(p_dry_run boolean default true)
returns integer
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  n integer := 0;
  r record;
begin
  if not public.rp_is_trading_day('stock') then
    return 0;
  end if;

  for r in
    select distinct on (x.user_id) x.user_id, x.symbol, x.change_pct, x.held
      from (
        select h.user_id, h.symbol, q.change_pct, true as held
          from public.holdings h
          join public.quotes_cache q on q.symbol = h.symbol and q.market = h.market
         where h.market = 'stock' and h.quantity > 0
           and abs(q.change_pct) >= 4 and q.updated_at > now() - interval '20 minutes'
        union all
        select w.user_id, w.symbol, q.change_pct, false
          from public.watchlist w
          join public.quotes_cache q on q.symbol = w.symbol and q.market = w.market
         where w.market = 'stock'
           and abs(q.change_pct) >= 4 and q.updated_at > now() - interval '20 minutes'
      ) x
     order by x.user_id, x.held desc, abs(x.change_pct) desc
  loop
    continue when not public.rp_eligible(r.user_id, 'big_mover', 'price');
    n := n + 1;
    if not p_dry_run then
      perform public.rp_send(r.user_id, 'big_mover',
        r.symbol || ' is ' || case when r.change_pct >= 0 then 'up ' else 'down ' end
          || to_char(abs(r.change_pct), 'FM990.0') || '% today',
        case when r.held then 'It''s in your demo portfolio. Tap to check your position.'
             else 'It''s on your watchlist. Tap to trade it before the close.' end,
        'big_mover',
        jsonb_build_object('cta_route', case when r.held then 'portfolio' else 'trade' end,
                           'symbol', r.symbol, 'market', 'stock'));
    end if;
  end loop;
  return n;
end $$;

------------------------------------------------------------------------------
-- 7. Titans Room daily digest  (daily 20:00 IST)
--    Pairs with 20261212120100_chat_push_everyone_only.sql, which stops the
--    one-push-per-message fan-out.
------------------------------------------------------------------------------
create or replace function public.rp_chat_digest(p_dry_run boolean default true)
returns integer
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  n integer := 0;
  r record;
  v_count integer;
begin
  select count(*) into v_count
    from public.chat_messages
   where deleted_at is null and created_at > now() - interval '24 hours';
  if v_count < 5 then
    return 0;
  end if;

  for r in
    select p.id as user_id
      from public.profiles p
     where (p.chat_muted_until is null or p.chat_muted_until < now())
       and public.rp_idle(p.id, 24)
       and public.rp_eligible(p.id, 'chat_digest', null)
  loop
    n := n + 1;
    if not p_dry_run then
      perform public.rp_send(r.user_id, 'chat_digest',
        '💬 ' || v_count || ' new messages in Titans Room today',
        'See what other traders are buying and selling.',
        'chat_digest',
        jsonb_build_object('cta_route', 'chat'));
    end if;
  end loop;
  return n;
end $$;

revoke all on function
  public.rp_eligible(uuid, text, text, boolean),
  public.rp_send(uuid, text, text, text, text, jsonb),
  public.rp_idle(uuid, int),
  public.rp_news_brief(boolean),
  public.rp_portfolio_close(boolean),
  public.rp_streak_saver(boolean),
  public.rp_winback(boolean),
  public.rp_weekly_rank(boolean),
  public.rp_big_mover(boolean),
  public.rp_chat_digest(boolean)
from public, anon, authenticated;
