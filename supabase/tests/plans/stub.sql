-- The parts of the live database that paid plans touch, cut down for tests.
create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('t.uid', true), '')::uuid $$;
create table public.profiles (id uuid primary key, name text, email text, phone text, location text, wallet_balance numeric default 0);
create table public.plan_catalogue (sku text primary key, tier text, kind text, title text, price_paise integer check (price_paise > 0),
  billing_interval text, cash_grant numeric default 0, monthly_stipend numeric default 0, razorpay_plan_id text, is_active boolean default true,
  sort_order integer, price_usd_cents integer, razorpay_plan_id_usd text, compare_at_paise integer, compare_at_usd_cents integer, sale_ends_at timestamptz,
  constraint usd_price_and_plan_together check (kind <> 'subscription' or (price_usd_cents is null) = (razorpay_plan_id_usd is null)));
insert into public.plan_catalogue (sku, tier, kind, title, price_paise, billing_interval, cash_grant, monthly_stipend, price_usd_cents, razorpay_plan_id_usd) values
  ('pro_trial_week','pro','subscription','Pro 7-day trial',100,'weekly',0,0,null,null),
  ('pro_week','pro','subscription','Pro 7-day pass',2900,'weekly',0,0,null,null),
  ('topup_mini','topup','one_time','Mini Boost',2900,null,11000,0,49,null),
  ('topup_boost','topup','one_time','Boost',19900,null,100000,0,249,null),
  ('topup_plus','topup','one_time','Plus',59900,null,500000,0,699,null),
  ('topup_max','topup','one_time','Max',99900,null,1000000,0,1199,null),
  ('pro_monthly','pro','subscription','Pro Monthly',14900,'monthly',0,50000,200,'x'),
  ('pro_annual','pro','subscription','Pro Annual',119900,'annual',0,50000,1300,'x'),
  ('titan_monthly','titan','subscription','Titan Monthly',79900,'monthly',0,500000,900,'x'),
  ('titan_annual','titan','subscription','Titan Annual',599900,'annual',0,500000,6400,'x');
create table public.subscriptions (id uuid primary key default gen_random_uuid(), user_id uuid, sku text, tier text, provider_subscription_id text unique,
  status text, current_period_start timestamptz, current_period_end timestamptz, last_charged_at timestamptz, stipend_last_paid_period date,
  created_at timestamptz default now(), updated_at timestamptz default now());
create table public.payment_orders (id uuid primary key default gen_random_uuid(), user_id uuid, sku text, kind text, provider_order_id text, provider_subscription_id text,
  provider_payment_link_id text, amount_paise integer, currency text, status text, customer_phone text, intel_offer_grant_id uuid,
  paid_at timestamptz, credited_at timestamptz, created_at timestamptz default now());
create table public.payment_events (id uuid primary key default gen_random_uuid(), provider_event_id text unique, event_type text, payload jsonb,
  order_id uuid, handled_at timestamptz, handler_error text, received_at timestamptz default now());
create table public.winback_reminder_log (user_id uuid primary key, email text, name text, phone text, sku text, payment_link_id text, short_url text,
  excluded boolean default false, reminder_count integer default 0, last_sent_at timestamptz, completed_at timestamptz, updated_at timestamptz);
create table public.notifications (id uuid primary key default gen_random_uuid(), user_id uuid, title text, body text, action_type text, action_data jsonb);
create table public.price_alerts (user_id uuid, status text); create table public.watchlists (user_id uuid); create table public.watchlist (user_id uuid);
create function public.check_rate_limit(p_key text, p_max integer, p_window_seconds integer) returns boolean language sql as $$ select true $$;
create function public.intel_offer_for_checkout(p_user uuid, p_sku text) returns jsonb language sql as $$ select null::jsonb $$;
create function public.limits_enforced() returns boolean language sql as $$ select true $$;
create function public.user_limit(u uuid, f text) returns integer language sql as $$ select 3 $$;
create function public.feature_used(u uuid, f text) returns integer language sql as $$ select 1 $$;
create function public.pro_trial_eligible(p_user uuid default auth.uid()) returns boolean language sql as $$
  select not exists (select 1 from public.subscriptions where user_id = p_user and status <> 'created') $$;
create function public.current_tier(p_user_id uuid default auth.uid()) returns text language sql as $$
  select coalesce((select tier from public.subscriptions where user_id = p_user_id and status in ('active','pending')
     and (current_period_end is null or current_period_end > now()) order by case tier when 'titan' then 2 else 1 end desc limit 1), 'free') $$;
create function public.rp_eligible(p_user uuid, p_kind text, p_pref text, p_cap_exempt boolean default false) returns boolean language sql as $$ select true $$;
create function public.rp_send(p_user uuid, p_kind text, p_title text, p_body text, p_action_type text, p_action_data jsonb) returns boolean language plpgsql as $$
begin insert into public.notifications (user_id, title, body, action_type, action_data) values (p_user, p_title, p_body, p_action_type, p_action_data); return true; end $$;
-- Same as the live function.
create function public.apply_subscription_charge(p_provider_subscription_id text, p_period_start timestamptz, p_period_end timestamptz) returns text language plpgsql as $$
declare v_sub public.subscriptions; v_stipend numeric; v_period date := date_trunc('month', coalesce(p_period_start, now()))::date;
begin
  select * into v_sub from public.subscriptions where provider_subscription_id = p_provider_subscription_id for update;
  if not found then raise exception 'no subscription for %', p_provider_subscription_id; end if;
  update public.subscriptions set status = 'active', current_period_start = coalesce(p_period_start, current_period_start),
    current_period_end = coalesce(p_period_end, current_period_end), last_charged_at = now() where id = v_sub.id;
  if v_sub.stipend_last_paid_period is distinct from v_period then
    select monthly_stipend into v_stipend from public.plan_catalogue where sku = v_sub.sku;
    if coalesce(v_stipend,0) > 0 then
      update public.profiles set wallet_balance = wallet_balance + v_stipend where id = v_sub.user_id;
      update public.subscriptions set stipend_last_paid_period = v_period where id = v_sub.id;
    end if;
  end if;
  update public.payment_orders set status = 'paid', paid_at = now(), credited_at = now()
   where provider_subscription_id = p_provider_subscription_id and status <> 'paid';
  return 'active';
end $$;
