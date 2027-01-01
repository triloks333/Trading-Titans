-- Plans are bought 30 days at a time and never renew by themselves, so people
-- need to see when theirs ends and be reminded the day before.
--
-- Safe to run at any time: it changes no price and older app versions ignore the
-- new field. Deploy create-payment-order and razorpay-webhook FIRST: the app
-- offers "30 more days" as soon as it sees plan_ends_at.

create or replace function public.my_plan_usage()
returns jsonb
language plpgsql stable security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_user uuid := auth.uid();
  v_tier text;
  v_out  jsonb := '{}'::jsonb;
  f      text;
begin
  if v_user is null then return null; end if;
  v_tier := public.current_tier(v_user);
  foreach f in array array['fo_trades_month','autopsy_month','whatif_day','price_alerts',
                           'watchlists','watchlist_symbols','history_days','chart_days'] loop
    v_out := v_out || jsonb_build_object(f, jsonb_build_object(
      'limit', public.user_limit(v_user, f),
      'used', case f
        when 'price_alerts' then (select count(*) from public.price_alerts where user_id = v_user and status = 'active')
        when 'watchlists' then (select count(*) from public.watchlists where user_id = v_user)
        when 'watchlist_symbols' then (select count(*) from public.watchlist where user_id = v_user)
        when 'history_days' then 0
        when 'chart_days' then 0
        else public.feature_used(v_user, f) end));
  end loop;
  return jsonb_build_object(
    'tier', v_tier,
    'enforced', public.limits_enforced(),
    'trial_eligible', public.pro_trial_eligible(v_user),
    'pass_ends_at', (select max(current_period_end) from public.subscriptions
                      where user_id = v_user and sku in ('pro_trial_week','pro_week')
                        and status = 'active' and current_period_end > now()),
    -- The running Pro or Titan plan, not a 7-day pass.
    'plan_ends_at', (select max(current_period_end) from public.subscriptions
                      where user_id = v_user and tier = v_tier
                        and sku not in ('pro_trial_week','pro_week')
                        and status = 'active' and current_period_end > now()),
    'limits', v_out);
end;
$function$;

revoke all on function public.my_plan_usage() from public, anon;
grant execute on function public.my_plan_usage() to authenticated, service_role;

-- One push, 24 to 48 hours before the last paid day. Runs once a day, so the
-- window is hit exactly once per end date. The price comes from the catalogue.
create or replace function public.rp_plan_ending()
returns integer
language plpgsql security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  r record;
  n integer := 0;
begin
  if not public.limits_enforced() then return 0; end if;
  for r in
    select distinct on (e.user_id) e.user_id, e.tier, e.sku, e.ends_at, c.price_paise
      from (select s.user_id, s.tier, s.sku, s.current_period_end as ends_at,
                   max(s.current_period_end) over (partition by s.user_id) as last_end
              from public.subscriptions s
             where s.status = 'active' and s.current_period_end > now()) e
      join public.plan_catalogue c on c.sku = e.tier || '_monthly' and c.is_active
     where e.ends_at = e.last_end
       and e.ends_at >  now() + interval '1 day'
       and e.ends_at <= now() + interval '2 days'
     order by e.user_id, e.ends_at desc
  loop
    if public.rp_eligible(r.user_id, 'plan_ending', 'reward')
       and public.rp_send(r.user_id, 'plan_ending',
         format('Your %s ends on %s',
                case when r.sku in ('pro_trial_week','pro_week') then '7-day Pro pass' else initcap(r.tier) || ' plan' end,
                to_char(r.ends_at at time zone 'Asia/Kolkata', 'FMDD Mon')),
         format('Get %s for 30 more days%s. Nothing is charged by itself.',
                initcap(r.tier),
                case when (select location from public.profiles where id = r.user_id) = 'outside_india' then ''
                     else ' for ₹' || trim(to_char(r.price_paise / 100.0, 'FM999990.##'), '.') end),
         'reward', jsonb_build_object('cta_route', '/subscribe'))
    then
      n := n + 1;
    end if;
  end loop;
  return n;
end;
$function$;

revoke all on function public.rp_plan_ending() from public, anon, authenticated;
grant execute on function public.rp_plan_ending() to service_role;

do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('rp-plan-ending', '30 6 * * *', 'select public.rp_plan_ending()');  -- noon IST
  end if;
end
$do$;
