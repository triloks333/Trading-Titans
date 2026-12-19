-- Pro gets unlimited F&O trades (was 25 a month). Free stays at 3, Titan stays unlimited.
-- plan_limit() is the one table of numbers (see 20261122090000_plan_limits_and_week_pass.sql);
-- null means unlimited, so user_limit()/consume_feature() stop metering Pro F&O orders.
create or replace function public.plan_limit(p_tier text, p_feature text)
returns integer
language sql
immutable
set search_path = public, pg_temp
as $$
  select case p_feature
    when 'fo_trades_month'   then case p_tier when 'free' then 3  else null end
    when 'autopsy_month'     then case p_tier when 'free' then 3  else null end
    when 'whatif_day'        then case p_tier when 'free' then 1  else null end
    when 'price_alerts'      then case p_tier when 'free' then 3  else null end
    when 'watchlists'        then case p_tier when 'free' then 1  else null end
    when 'watchlist_symbols' then case p_tier when 'free' then 10 else null end
    when 'history_days'      then case p_tier when 'free' then 7  else null end
    when 'chart_days'        then case p_tier when 'free' then 31 else null end
    else null
  end;
$$;
