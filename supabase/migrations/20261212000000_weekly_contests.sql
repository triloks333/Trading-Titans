-- Weekly Contests ("Titans Cup"): an opt-in paper-trading tournament with its
-- own virtual cash, separate from the main wallet.
--
-- WHY A SECOND BOARD
-- The Weekly League (20261105000000_weekly_league.sql) ranks everyone's main
-- wallet by realised return %. It is always on and needs no sign-up, but every
-- player starts from a different place: different cash, open positions carried
-- in from earlier weeks, purchased demo cash. A contest fixes that: everyone who
-- joins gets the same fresh ₹10,00,000 of contest cash, the same rules and the
-- same clock, and is ranked on total return including open positions.
--
-- RULES (all stored per contest, so a later week can change them)
--   * One contest per ISO week, Monday 00:00 to Monday 00:00 IST, the same
--     clock as the League. Created on demand by contest_ensure_week().
--   * Free to enter. Join until Thursday 23:59 IST. One entry per account.
--   * Starting cash ₹10,00,000 of contest cash. It never touches wallet_balance
--     and cannot be withdrawn, bought or carried over.
--   * Markets: Indian stocks ('stock') and crypto ('crypto'). Cash equity only:
--     buy and sell, no short selling, no F&O, no leverage, market orders only.
--   * Every fill is priced on the server from quotes_cache, which the
--     contest-order edge function refreshes from market-quote first. A quote
--     older than 2 minutes is refused, and Indian stocks only trade 09:15-15:30
--     IST on weekdays that are not in market_holidays.
--   * A 0.10% fee on every fill, so churning has a cost.
--   * No single symbol may be worth more than 25% of the starting cash at the
--     moment you buy it.
--   * At least 3 fills to be ranked. At most 200 fills per contest.
--   * Ranked by total return %: (cash + open positions at last price) divided by
--     starting cash. Ties go to fewer fills, then to whoever joined first.
--   * Prizes are badges and XP only. No real money, no demo cash, and entry is
--     free, so nothing of value is staked or won.
--   * Accounts must have an email (no guest accounts), be at least 24 hours old
--     when they join, and not be an admin or owner account (same exclusion list
--     as league_board; grep 'pawan.2u2@gmail.com' for every copy).
--   * An admin can disqualify an entry (contest_entries.disqualified). A
--     disqualified entry stays visible to its owner but is never ranked.
--
-- WHO WRITES WHAT
-- Clients can only read their own entry, positions and fills, plus everyone's
-- badges. All writes go through security-definer functions: contest_join() for
-- players, contest_execute_order() for the contest-order edge function
-- (service_role only), contest_settle() for the Monday cron.

-- ── Tables ──────────────────────────────────────────────────────────────────

create table if not exists public.contests (
  id               uuid primary key default gen_random_uuid(),
  slug             text not null unique,                 -- '2026-W51'
  title            text not null,
  starts_at        timestamptz not null,
  ends_at          timestamptz not null,
  join_closes_at   timestamptz not null,
  starting_cash    numeric not null default 1000000 check (starting_cash > 0),
  markets          text[] not null default array['stock', 'crypto'],
  fee_bps          integer not null default 10 check (fee_bps between 0 and 500),
  max_position_pct numeric not null default 25 check (max_position_pct > 0 and max_position_pct <= 100),
  min_trades       integer not null default 3 check (min_trades >= 0),
  max_trades       integer not null default 200 check (max_trades > 0),
  status           text not null default 'open' check (status in ('open', 'settling', 'finished')),
  settled_at       timestamptz,
  created_at       timestamptz not null default now(),
  check (ends_at > starts_at),
  check (join_closes_at > starts_at and join_closes_at <= ends_at)
);

comment on table public.contests is
  'Weekly paper-trading contests (Titans Cup). One row per ISO week; rules live on the row.';

create table if not exists public.contest_entries (
  id               uuid primary key default gen_random_uuid(),
  contest_id       uuid not null references public.contests(id) on delete cascade,
  user_id          uuid not null references public.profiles(id) on delete cascade,
  cash             numeric not null check (cash >= 0),
  trades           integer not null default 0,
  joined_at        timestamptz not null default now(),
  disqualified     boolean not null default false,
  dq_reason        text,
  final_equity     numeric,
  final_return_pct numeric,
  final_rank       integer,
  unique (contest_id, user_id)
);

create index if not exists contest_entries_user_idx on public.contest_entries (user_id);

create table if not exists public.contest_positions (
  entry_id    uuid not null references public.contest_entries(id) on delete cascade,
  symbol      text not null,
  market      text not null,
  quantity    numeric not null check (quantity > 0),
  avg_price   numeric not null check (avg_price > 0),
  updated_at  timestamptz not null default now(),
  primary key (entry_id, symbol, market)
);

create table if not exists public.contest_orders (
  id           uuid primary key default gen_random_uuid(),
  contest_id   uuid not null references public.contests(id) on delete cascade,
  entry_id     uuid not null references public.contest_entries(id) on delete cascade,
  user_id      uuid not null references public.profiles(id) on delete cascade,
  symbol       text not null,
  market       text not null,
  side         text not null check (side in ('buy', 'sell')),
  quantity     numeric not null check (quantity > 0),
  price        numeric not null check (price > 0),
  total        numeric not null,
  fee          numeric not null default 0,
  realized_pnl numeric not null default 0,
  quote_at     timestamptz,
  created_at   timestamptz not null default now()
);

create index if not exists contest_orders_entry_idx on public.contest_orders (entry_id, created_at desc);
create index if not exists contest_orders_user_idx on public.contest_orders (user_id, created_at desc);

create table if not exists public.contest_badges (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles(id) on delete cascade,
  contest_id  uuid not null references public.contests(id) on delete cascade,
  badge       text not null check (badge in ('champion', 'runner_up', 'third', 'top10', 'top10pct', 'finisher')),
  rank        integer not null,
  return_pct  numeric not null,
  xp          integer not null default 0,
  awarded_at  timestamptz not null default now(),
  unique (user_id, contest_id)
);

create index if not exists contest_badges_user_idx on public.contest_badges (user_id, awarded_at desc);

-- ── Row level security: read-only for clients ───────────────────────────────

alter table public.contests          enable row level security;
alter table public.contest_entries   enable row level security;
alter table public.contest_positions enable row level security;
alter table public.contest_orders    enable row level security;
alter table public.contest_badges    enable row level security;

drop policy if exists contests_read on public.contests;
create policy contests_read on public.contests
  for select to authenticated using (true);

drop policy if exists contest_entries_read_own on public.contest_entries;
create policy contest_entries_read_own on public.contest_entries
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists contest_positions_read_own on public.contest_positions;
create policy contest_positions_read_own on public.contest_positions
  for select to authenticated using (
    exists (select 1 from public.contest_entries e
             where e.id = contest_positions.entry_id and e.user_id = (select auth.uid()))
  );

drop policy if exists contest_orders_read_own on public.contest_orders;
create policy contest_orders_read_own on public.contest_orders
  for select to authenticated using (user_id = (select auth.uid()));

-- Badges are shown on public profiles and the board, so anyone signed in may read them.
drop policy if exists contest_badges_read on public.contest_badges;
create policy contest_badges_read on public.contest_badges
  for select to authenticated using (true);

-- No insert/update/delete policies: with RLS on, clients cannot write. The
-- revokes below make that explicit for anyone reading grants instead of policies.
revoke insert, update, delete, truncate on public.contests, public.contest_entries,
  public.contest_positions, public.contest_orders, public.contest_badges from anon, authenticated;
revoke all on public.contests, public.contest_entries, public.contest_positions,
  public.contest_orders, public.contest_badges from anon;

-- ── Helpers ─────────────────────────────────────────────────────────────────

-- Owner and admin accounts never play (same list as league_board).
create or replace function public.contest_is_excluded(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select coalesce((
    select coalesce(p.is_admin, false)
        or coalesce(p.email, '') in ('pawan.2u2@gmail.com', 'triloks34@gmail.com',
                                     'mr.engineer5000@gmail.com', 'manavagg2003@gmail.com')
      from public.profiles p where p.id = p_user_id), true);
$$;

-- Is the Indian cash market open right now? Weekdays 09:15-15:30 IST, minus
-- market_holidays. market_special_sessions (Muhurat) also opens it.
create or replace function public.contest_stock_market_open(p_at timestamptz default now())
returns boolean
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select exists (
           select 1 from public.market_special_sessions s
            where s.market = 'stock' and p_at >= s.opens_at and p_at < s.closes_at)
      or (
           extract(isodow from p_at at time zone 'Asia/Kolkata') between 1 and 5
       and (p_at at time zone 'Asia/Kolkata')::time >= time '09:15'
       and (p_at at time zone 'Asia/Kolkata')::time <  time '15:30'
       and not exists (
             select 1 from public.market_holidays h
              where h.market = 'stock'
                and h.holiday_date = (p_at at time zone 'Asia/Kolkata')::date)
      );
$$;

-- The latest server price for a symbol, or null.
create or replace function public.contest_last_price(p_symbol text, p_market text)
returns numeric
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select q.price from public.quotes_cache q
   where q.symbol = upper(p_symbol) and q.market = p_market and q.price > 0;
$$;

-- Creates the contest for the ISO week containing p_at if it is missing, and
-- returns its id. Idempotent.
create or replace function public.contest_ensure_week(p_at timestamptz default now())
returns uuid
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_start timestamptz;
  v_slug  text;
  v_id    uuid;
begin
  -- Launch week: the first Titans Cup is Week 52 (Monday 21 Dec 2026, 00:00
  -- IST). Any earlier call returns that week, which has not started yet.
  if p_at < timestamptz '2026-12-20 18:30:00+00' then
    p_at := timestamptz '2026-12-20 18:30:00+00';
  end if;
  v_start := public.league_week_start(p_at);
  v_slug  := to_char(p_at at time zone 'Asia/Kolkata', 'IYYY-"W"IW');
  insert into public.contests (slug, title, starts_at, ends_at, join_closes_at)
  values (v_slug,
          'Titans Cup · Week ' || ltrim(to_char(p_at at time zone 'Asia/Kolkata', 'IW'), '0'),
          v_start,
          v_start + interval '7 days',
          v_start + interval '4 days' - interval '1 second')
  on conflict (slug) do nothing;
  select id into v_id from public.contests where slug = v_slug;
  return v_id;
end;
$$;

-- The contest whose week contains now(), without creating one (safe in STABLE
-- functions). Null before contest_ensure_week() has run for this week.
create or replace function public.contest_live_id()
returns uuid
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select id from public.contests
   where now() >= starts_at and now() < ends_at
   order by starts_at desc limit 1;
$$;

-- Live equity of one entry: cash plus open positions at the last price (falling
-- back to the average price when a quote is missing, so a missing quote never
-- shows as a total loss).
create or replace function public.contest_entry_equity(p_entry_id uuid)
returns numeric
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select e.cash + coalesce((
           select sum(p.quantity * coalesce(public.contest_last_price(p.symbol, p.market), p.avg_price))
             from public.contest_positions p where p.entry_id = e.id), 0)
    from public.contest_entries e where e.id = p_entry_id;
$$;

-- ── Player functions ────────────────────────────────────────────────────────

-- Join this week's contest. Returns the entry id. Safe to call twice.
create or replace function public.contest_join(p_contest_id uuid default null)
returns uuid
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_uid     uuid := auth.uid();
  v_contest public.contests;
  v_profile public.profiles;
  v_entry   uuid;
begin
  if v_uid is null then
    raise exception 'Sign in to join the contest' using errcode = '28000';
  end if;

  -- Two statements on purpose: a row that contest_ensure_week() inserts is not
  -- visible to a query that was already running when it was inserted.
  v_entry := coalesce(p_contest_id, public.contest_ensure_week());
  select * into v_contest from public.contests where id = v_entry;
  v_entry := null;
  if v_contest.id is null then
    raise exception 'That contest does not exist' using errcode = 'P0002';
  end if;

  select id into v_entry from public.contest_entries where contest_id = v_contest.id and user_id = v_uid;
  if v_entry is not null then
    return v_entry;
  end if;

  if now() < v_contest.starts_at then
    raise exception 'This contest has not started yet' using errcode = 'P0001';
  end if;
  if now() > v_contest.join_closes_at or v_contest.status <> 'open' then
    raise exception 'Entries for this contest closed on Thursday night. The next one opens Monday.' using errcode = 'P0001';
  end if;

  select * into v_profile from public.profiles where id = v_uid;
  if v_profile.id is null or coalesce(v_profile.email, '') = '' then
    raise exception 'Create your account with an email to join contests' using errcode = 'P0001';
  end if;
  if public.contest_is_excluded(v_uid) then
    raise exception 'Admin and team accounts cannot join contests' using errcode = 'P0001';
  end if;
  if v_profile.created_at > now() - interval '24 hours' then
    raise exception 'New accounts can join contests 24 hours after sign-up' using errcode = 'P0001';
  end if;

  insert into public.contest_entries (contest_id, user_id, cash)
  values (v_contest.id, v_uid, v_contest.starting_cash)
  on conflict (contest_id, user_id) do nothing
  returning id into v_entry;

  if v_entry is null then
    select id into v_entry from public.contest_entries where contest_id = v_contest.id and user_id = v_uid;
  end if;
  return v_entry;
end;
$$;

-- Everything the Contest screen header needs in one call.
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
    when now() < v_contest.starts_at then 'not_started'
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
      'markets', to_jsonb(v_contest.markets), 'fee_bps', v_contest.fee_bps,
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

-- The ranking, unrestricted. Internal: callers use contest_board(), which trims
-- it to the top N plus the caller and drops user ids.
create or replace function public.contest_board_rows(p_contest_id uuid)
returns table (
  user_id      uuid,
  name         text,
  equity       numeric,
  return_pct   numeric,
  trades       integer,
  qualified    boolean,
  rank         integer,
  ranked_count integer
)
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  with c as (
    select * from public.contests where id = p_contest_id
  ),
  scored as (
    select e.user_id, p.name, e.trades, e.joined_at,
           case when c.status = 'finished' then e.final_equity
                else public.contest_entry_equity(e.id) end as equity,
           e.trades >= c.min_trades and not e.disqualified as qualified,
           c.starting_cash
      from public.contest_entries e
      join c on c.id = e.contest_id
      join public.profiles p on p.id = e.user_id
  ),
  ranked as (
    select s.*,
           round((s.equity / s.starting_cash - 1) * 100, 2) as return_pct,
           case when s.qualified then
             (row_number() over (partition by s.qualified
                                 order by s.equity desc, s.trades asc, s.joined_at asc, s.user_id))::integer
           end as rank
      from scored s
  )
  select r.user_id, r.name, round(r.equity, 2), r.return_pct, r.trades, r.qualified, r.rank,
         (count(*) filter (where r.qualified) over ())::integer
    from ranked r;
$$;

revoke all on function public.contest_board_rows(uuid) from public, anon, authenticated;

-- The leaderboard: top p_limit ranked players, plus the caller's own row.
create or replace function public.contest_board(p_contest_id uuid default null, p_limit integer default 100)
returns table (
  rank         integer,
  name         text,
  equity       numeric,
  return_pct   numeric,
  trades       integer,
  qualified    boolean,
  is_me        boolean,
  badge        text,
  ranked_count integer
)
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select b.rank,
         coalesce(nullif(trim(b.name), ''), 'Titan'),
         b.equity, b.return_pct, b.trades, b.qualified,
         b.user_id = auth.uid(),
         (select cb.badge from public.contest_badges cb
           where cb.user_id = b.user_id and cb.contest_id = coalesce(p_contest_id, public.contest_live_id())),
         b.ranked_count
    from public.contest_board_rows(coalesce(p_contest_id, public.contest_live_id())) b
   where (b.qualified and b.rank <= least(greatest(p_limit, 1), 500)) or b.user_id = auth.uid()
   order by b.rank nulls last;
$$;

-- The caller's contest portfolio: cash, positions at last price, recent fills.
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
  )
  select case when (select id from e) is null then null else jsonb_build_object(
    'cash', (select cash from e),
    'equity', round(public.contest_entry_equity((select id from e)), 2),
    'positions', coalesce((
      select jsonb_agg(jsonb_build_object(
               'symbol', p.symbol, 'market', p.market, 'quantity', p.quantity,
               'avg_price', p.avg_price,
               'last_price', coalesce(public.contest_last_price(p.symbol, p.market), p.avg_price),
               'value', round(p.quantity * coalesce(public.contest_last_price(p.symbol, p.market), p.avg_price), 2),
               'pnl', round(p.quantity * (coalesce(public.contest_last_price(p.symbol, p.market), p.avg_price) - p.avg_price), 2))
             order by p.symbol)
        from public.contest_positions p where p.entry_id = (select id from e)), '[]'::jsonb),
    'orders', coalesce((
      select jsonb_agg(to_jsonb(o) - 'user_id' - 'entry_id' - 'contest_id' order by o.created_at desc)
        from (select * from public.contest_orders where entry_id = (select id from e)
               order by created_at desc limit 50) o), '[]'::jsonb)
  ) end;
$$;

-- The caller's badges, newest first.
create or replace function public.contest_my_badges()
returns table (badge text, rank integer, return_pct numeric, xp integer, contest_title text, awarded_at timestamptz)
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select b.badge, b.rank, b.return_pct, b.xp, c.title, b.awarded_at
    from public.contest_badges b join public.contests c on c.id = b.contest_id
   where b.user_id = auth.uid()
   order by b.awarded_at desc;
$$;

-- ── Order execution (service_role only) ─────────────────────────────────────

-- Fills one market order for p_user_id in the live contest. Called by the
-- contest-order edge function after it has refreshed quotes_cache for the
-- symbol and authenticated the user from their JWT. All contest money math is
-- here, under a row lock on the entry, so two quick taps cannot overspend.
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
  v_price    numeric;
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
    raise exception 'This contest trades % only', array_to_string(v_contest.markets, ' and ') using errcode = 'P0001';
  end if;
  if v_market = 'stock' and p_quantity <> trunc(p_quantity) then
    raise exception 'Stocks trade in whole shares' using errcode = '22023';
  end if;
  if v_market = 'stock' and not public.contest_stock_market_open() then
    raise exception 'The Indian market is closed. Stocks trade 09:15 to 15:30 IST on weekdays.' using errcode = 'P0001';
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

  select q.price, q.updated_at into v_price, v_quote_at
    from public.quotes_cache q where q.symbol = v_symbol and q.market = v_market;
  if v_price is null or v_price <= 0 then
    raise exception 'No price for % right now' , v_symbol using errcode = 'P0001';
  end if;
  if v_quote_at < now() - interval '2 minutes' then
    raise exception 'The price for % is out of date. Try again in a moment.', v_symbol using errcode = 'P0001';
  end if;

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
    (contest_id, entry_id, user_id, symbol, market, side, quantity, price, total, fee, realized_pnl, quote_at)
  values
    (v_contest.id, v_entry.id, p_user_id, v_symbol, v_market, v_side, p_quantity, v_price, v_total, v_fee, v_pnl, v_quote_at)
  returning id into v_order;

  return jsonb_build_object(
    'ok', true, 'order_id', v_order, 'symbol', v_symbol, 'market', v_market, 'side', v_side,
    'quantity', p_quantity, 'price', v_price, 'total', v_total, 'fee', v_fee, 'realized_pnl', v_pnl,
    'cash', (select cash from public.contest_entries where id = v_entry.id),
    'trades', v_entry.trades + 1);
end;
$$;

-- ── Settlement (cron / admin only) ──────────────────────────────────────────

-- Closes every contest whose week has ended: freezes final equity at the last
-- prices, ranks, awards one badge per ranked player plus XP, and notifies them.
-- Then makes sure this week's contest exists. Returns the number of badges.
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
      select e.user_id, e.final_rank, e.final_return_pct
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
        insert into public.notifications (user_id, title, body, is_read, action_type, action_data)
        values (v_row.user_id,
                case when v_row.final_rank <= 3 then 'You finished #' || v_row.final_rank || ' in the ' || v_contest.title
                     else v_contest.title || ' results are in' end,
                'You ranked #' || v_row.final_rank || ' with '
                  || case when v_row.final_return_pct >= 0 then '+' else '' end
                  || to_char(v_row.final_return_pct, 'FM9999990.00') || '%. +' || v_xp
                  || ' XP. A new contest is open now.',
                false, 'league',
                jsonb_build_object('route', 'contest', 'contest_id', v_contest.id));
      end if;
    end loop;

    update public.contests set status = 'finished', settled_at = now() where id = v_contest.id;
  end loop;

  perform public.contest_ensure_week();
  return v_awarded;
end;
$$;

-- ── Grants ──────────────────────────────────────────────────────────────────

revoke all on function public.contest_is_excluded(uuid)                       from public, anon, authenticated;
revoke all on function public.contest_stock_market_open(timestamptz)          from public, anon;
revoke all on function public.contest_last_price(text, text)                  from public, anon, authenticated;
revoke all on function public.contest_ensure_week(timestamptz)                from public, anon, authenticated;
revoke all on function public.contest_entry_equity(uuid)                      from public, anon, authenticated;
revoke all on function public.contest_live_id()                               from public, anon;
revoke all on function public.contest_join(uuid)                              from public, anon;
revoke all on function public.contest_current()                               from public, anon;
revoke all on function public.contest_board(uuid, integer)                    from public, anon;
revoke all on function public.contest_portfolio(uuid)                         from public, anon;
revoke all on function public.contest_my_badges()                             from public, anon;
revoke all on function public.contest_execute_order(uuid, text, text, text, numeric) from public, anon, authenticated;
revoke all on function public.contest_settle()                                from public, anon, authenticated;

grant execute on function public.contest_stock_market_open(timestamptz) to authenticated;
grant execute on function public.contest_live_id()                      to authenticated;
grant execute on function public.contest_join(uuid)                     to authenticated;
grant execute on function public.contest_current()                      to authenticated;
grant execute on function public.contest_board(uuid, integer)           to authenticated;
grant execute on function public.contest_portfolio(uuid)                to authenticated;
grant execute on function public.contest_my_badges()                    to authenticated;
grant execute on function public.contest_execute_order(uuid, text, text, text, numeric) to service_role;
grant execute on function public.contest_settle()                       to service_role;

-- ── Schedule ────────────────────────────────────────────────────────────────

-- Monday 00:15 IST (Sunday 18:45 UTC), after award-weekly-podium (18:35) and
-- award-paid-weekly (18:40). Skipped where pg_cron is not installed (local tests).
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'contest-settle';
    perform cron.schedule('contest-settle', '45 18 * * 0', 'select public.contest_settle();');
  end if;
end;
$$;

-- Open the current week's contest straight away (before launch this is the
-- launch week, Week 52). On a Sunday (IST) open the week that starts at
-- midnight instead, so no contest exists that has already closed for joining.
select public.contest_ensure_week(
  now() + case when extract(isodow from now() at time zone 'Asia/Kolkata') = 7
               then interval '1 day' else interval '0' end);
