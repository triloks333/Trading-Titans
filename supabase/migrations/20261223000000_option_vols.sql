-- Volatility per strike, read back from the last NSE close.
--
-- Options were priced at one flat 25% for every strike. That is about right near
-- the share price and far too low away from it: on 21 Dec 2026 a WIPRO 205 call
-- closed at ₹0.23 on NSE while we priced it below the ₹0.05 floor, so it showed
-- ₹0.05, never moved, and was sold at ₹0.05.
--
-- option_vols() returns the volatility that reproduces each strike's last traded
-- close. The app and the order engine both price from it, so the price shown is
-- the price filled. It returns [] while the flag is off, and then both sides keep
-- using their old flat volatility. Turn the flag on only once the order functions
-- are deployed AND the app version that reads this is out.

insert into public.app_flags (key, enabled, description)
values ('option_vols_enabled', false,
        'Price options from the last NSE close instead of a flat 25% volatility. Turn on after place-order, execute-pending-orders, market-quote and market-history are deployed and the app release that reads option_vols() is out.')
on conflict (key) do nothing;

-- The share or index close NSE publishes on every contract's row (UndrlygPric).
alter table public.nse_fo_bhavcopy add column if not exists underlying_price numeric;

create or replace function public.import_fo_bhavcopy_csv(csv_text text)
returns void
language plpgsql
set search_path to 'public', 'pg_temp'
as $function$
DECLARE
  line TEXT;
  parts TEXT[];
  ts TEXT;
  lot INTEGER;
BEGIN
  FOR line IN SELECT regexp_split_to_table(csv_text, '\r?\n') LOOP
    IF line = '' OR line LIKE 'TradDt,%' THEN
      CONTINUE;
    END IF;

    parts := string_to_array(line, ',');

    -- Ensure we have enough columns (the bhavcopy has 34 columns)
    IF array_length(parts, 1) < 29 THEN
      CONTINUE;
    END IF;

    ts := UPPER(TRIM(parts[14])); -- FinInstrmNm
    IF ts IS NULL OR ts = '' THEN
      CONTINUE;
    END IF;

    lot := NULLIF(TRIM(parts[29]), '')::INTEGER;
    IF lot IS NULL THEN
      lot := 1;
    END IF;

    INSERT INTO public.nse_fo_bhavcopy (
      symbol, expiry_date, strike_price, option_type, trading_symbol,
      open_price, high_price, low_price, close_price, last_price, settle_price,
      lot_size, prev_close, volume_value, open_interest, trading_date, underlying_price
    ) VALUES (
      TRIM(parts[8]), -- TckrSymb
      NULLIF(TRIM(parts[10]), '')::DATE, -- XpryDt
      COALESCE(NULLIF(TRIM(parts[12]), '')::NUMERIC, 0), -- StrkPric
      COALESCE(TRIM(parts[13]), 'XX'), -- OptnTp
      ts,
      COALESCE(NULLIF(TRIM(parts[15]), '')::NUMERIC, 0), -- OpnPric
      COALESCE(NULLIF(TRIM(parts[16]), '')::NUMERIC, 0), -- HghPric
      COALESCE(NULLIF(TRIM(parts[17]), '')::NUMERIC, 0), -- LwPric
      COALESCE(NULLIF(TRIM(parts[18]), '')::NUMERIC, 0), -- ClsPric
      COALESCE(NULLIF(TRIM(parts[19]), '')::NUMERIC, 0), -- LastPric
      COALESCE(NULLIF(TRIM(parts[22]), '')::NUMERIC, 0), -- SttlmPric
      lot,
      COALESCE(NULLIF(TRIM(parts[20]), '')::NUMERIC, 0), -- PrvsClsgPric
      COALESCE(NULLIF(TRIM(parts[26]), '')::NUMERIC, 0), -- TtlTrfVal
      COALESCE(NULLIF(TRIM(parts[23]), '')::BIGINT, 0), -- OpnIntrst
      NULLIF(TRIM(parts[1]), '')::DATE, -- TradDt
      NULLIF(TRIM(parts[21]), '')::NUMERIC -- UndrlygPric
    )
    ON CONFLICT (trading_symbol, trading_date)
    DO UPDATE SET
      open_price = EXCLUDED.open_price,
      high_price = EXCLUDED.high_price,
      low_price = EXCLUDED.low_price,
      close_price = EXCLUDED.close_price,
      last_price = EXCLUDED.last_price,
      settle_price = EXCLUDED.settle_price,
      lot_size = EXCLUDED.lot_size,
      prev_close = EXCLUDED.prev_close,
      volume_value = EXCLUDED.volume_value,
      open_interest = EXCLUDED.open_interest,
      underlying_price = EXCLUDED.underlying_price;
  END LOOP;
END;
$function$;

-- The volatility at which Black-Scholes gives p_price. Same model and 6.5% rate as
-- _shared/fo_pricing.ts and the app's option_pricing.dart. Null when no volatility
-- between 3% and 300% does.
create or replace function public.implied_vol(p_type text, p_spot float8, p_strike float8, p_years float8, p_price float8)
returns float8
language plpgsql
immutable
set search_path to 'public', 'pg_temp'
as $$
declare
  r constant float8 := 0.065;
  lo float8 := 0.03;
  hi float8 := 3;
  mid float8;
  d1 float8;
  d2 float8;
  px float8;
  disc float8;
begin
  if p_spot <= 0 or p_strike <= 0 or p_years <= 0 or p_price <= 0 then return null; end if;
  disc := p_strike * exp(-r * p_years);
  for i in 1..30 loop
    mid := (lo + hi) / 2;
    d1 := (ln(p_spot / p_strike) + (r + mid * mid / 2) * p_years) / (mid * sqrt(p_years));
    d2 := d1 - mid * sqrt(p_years);
    px := p_spot * (1 + erf(d1 / sqrt(2::float8))) / 2 - disc * (1 + erf(d2 / sqrt(2::float8))) / 2;
    if p_type = 'PE' then px := px - p_spot + disc; end if;
    if px < p_price then lo := mid; else hi := mid; end if;
  end loop;
  if mid < 0.031 or mid > 2.99 then return null; end if;
  return mid;
end;
$$;

-- [{"e": "2026-12-29", "k": 205, "v": 0.3621}, ...] for one share or index.
--
-- One volatility per strike, taken from the side that is out of the money: that is
-- the side that trades, while a deep in-the-money close can be days old. Strikes
-- that did not trade are left out; callers use the nearest strike of that expiry.
create or replace function public.option_vols(p_underlying text)
returns jsonb
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  with und as (
    select case upper(btrim(p_underlying))
      when '^NSEI' then 'NIFTY' when 'NSEI' then 'NIFTY' when 'NIFTY50' then 'NIFTY'
      when '^NSEBANK' then 'BANKNIFTY' when 'NSEBANK' then 'BANKNIFTY'
      else upper(btrim(p_underlying)) end as u
    where exists (select 1 from public.app_flags where key = 'option_vols_enabled' and enabled)
  ),
  day as (
    -- A file older than a week says nothing about today's volatility.
    select max(b.trading_date) as d
    from public.nse_fo_bhavcopy b join und on b.symbol = und.u
    where b.trading_date > current_date - 8
  ),
  rows as (
    select b.* from public.nse_fo_bhavcopy b join und on b.symbol = und.u join day on b.trading_date = day.d
    where b.expiry_date > day.d
  ),
  spot as (
    -- NSE's own close of the share, or the nearest future without its carry for
    -- files imported before that column existed.
    select coalesce(
      (select max(underlying_price) from rows where underlying_price > 0),
      (select close_price / (1 + 0.065 * (expiry_date - trading_date) / 365.0)
         from rows where option_type not in ('CE', 'PE') and close_price > 0 order by expiry_date limit 1)
    )::float8 as s
  ),
  vols as (
    select r.expiry_date as e, r.strike_price as k,
           public.implied_vol(r.option_type, spot.s, r.strike_price::float8, (r.expiry_date - r.trading_date) / 365.0::float8, r.close_price::float8) as v
    from rows r cross join spot
    where r.option_type = case when r.strike_price >= spot.s then 'CE' else 'PE' end
      and r.volume_value > 0 and r.close_price > 0
  )
  select coalesce(jsonb_agg(jsonb_build_object('e', e, 'k', k, 'v', round(v::numeric, 4)) order by e, k), '[]'::jsonb)
  from vols where v is not null;
$$;

revoke all on function public.option_vols(text) from public;
grant execute on function public.option_vols(text) to anon, authenticated, service_role;
revoke all on function public.implied_vol(text, float8, float8, float8, float8) from public, anon, authenticated;
