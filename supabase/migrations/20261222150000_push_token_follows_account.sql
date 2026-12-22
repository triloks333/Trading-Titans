-- Two reasons Titans Room mentions, replies and @everyone did not reach a phone.
--
-- 1. A phone's push token stayed with the first account used on it. push_tokens
--    is unique on token, and its policy lets a user touch only their own rows, so
--    when a second account signed in on the same phone (a guest who then signs in
--    with Google, for example) the app's upsert was refused with "new row violates
--    row-level security policy (USING expression)". That account got no pushes, and
--    the first account's pushes kept arriving on the phone. The app re-registers on
--    every launch, so affected phones repair themselves the next time it is opened.
-- 2. push_allowed() counted chat alerts in the limit of 3 pushes a day, so news and
--    league pushes could use it up. Chat alerts are now always about the person (or
--    an admin's @everyone), so they are exempt, like orders and price alerts.

create or replace function public.release_push_token()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
begin
    -- The policy still requires new.user_id to be the caller; if it is not, the
    -- insert fails and this delete is undone with it.
    delete from public.push_tokens
     where token = new.token and user_id is distinct from new.user_id;
    return new;
end;
$$;

revoke all on function public.release_push_token() from public, anon, authenticated;

drop trigger if exists trg_release_push_token on public.push_tokens;
create trigger trg_release_push_token
    before insert on public.push_tokens
    for each row execute function public.release_push_token();

create or replace function public.push_allowed(p_user uuid, p_action text)
returns boolean
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_n integer;
begin
  if coalesce(p_action, '') in ('order', 'order_pending', 'risk_alert', 'price_alert', 'wallet', 'expiry', 'payment', 'chat') then
    return true;
  end if;
  insert into public.push_daily_count as c (user_id, sent_on, n)
  values (p_user, (now() at time zone 'Asia/Kolkata')::date, 1)
  on conflict (user_id, sent_on) do update set n = c.n + 1
  returning c.n into v_n;
  return v_n <= 3;
exception when others then
  return true;
end $$;
