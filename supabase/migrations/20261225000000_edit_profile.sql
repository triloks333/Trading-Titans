-- Edit profile: members change their own name, bio and phone number.
--
-- Name and bio are public (public_profile() gains 'bio'); the phone number is not,
-- and nothing signs in or identifies anyone by it. The sign-in email is changed
-- through Supabase Auth, which only applies it after the link sent to the new
-- address is opened; the trigger below then copies it to profiles.
--
-- Safe for released apps: they ignore the new column and field.

alter table public.profiles add column if not exists bio text;

-- Words the chat rules don't allow in public text. The check itself comes with the
-- chat rules; until it exists, nothing is refused here.
create or replace function public.profile_text_allowed(p_text text)
returns boolean
language plpgsql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_bad boolean := false;
begin
  if to_regprocedure('public.chat_has_blocked_word(text)') is not null then
    execute 'select public.chat_has_blocked_word($1)' into v_bad using p_text;
  end if;
  return not coalesce(v_bad, false);
end;
$$;

-- Saves all three; null or blank clears the bio or phone number. Messages starting
-- 'profile: ' are written for the member to read.
create or replace function public.update_my_profile(p_name text, p_bio text, p_phone text)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_uid   uuid := auth.uid();
  v_old   public.profiles%rowtype;
  -- Characters that show nothing or reverse text, which fake or hide a name.
  v_hidden constant text := '[\u200B\u200E\u200F\u202A-\u202E\u2060-\u2069\uFEFF]';
  v_name  text := trim(regexp_replace(regexp_replace(coalesce(p_name, ''), v_hidden, '', 'g'), '\s+', ' ', 'g'));
  v_bio   text := nullif(trim(regexp_replace(regexp_replace(coalesce(p_bio, ''), v_hidden, '', 'g'), '\s+', ' ', 'g')), '');
  v_phone text := nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g'), '');
begin
  if v_uid is null then
    raise exception 'profile: sign in first' using errcode = 'check_violation';
  end if;
  if coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) then
    raise exception 'profile: create a free account to edit your profile' using errcode = 'check_violation';
  end if;
  select * into v_old from public.profiles where id = v_uid for update;
  if not found then
    raise exception 'profile: sign in first' using errcode = 'check_violation';
  end if;

  -- An unchanged value is never re-checked, so an old name can't block a new phone number.
  if v_name is distinct from trim(v_old.name) then
    if char_length(v_name) < 2 or char_length(v_name) > 40 then
      raise exception 'profile: your name needs 2 to 40 characters' using errcode = 'check_violation';
    end if;
    if v_name ~ '[@/<>\\]' or v_name !~ '[^[:punct:][:space:][:digit:]]' then
      raise exception 'profile: your name can only use letters, numbers and simple punctuation' using errcode = 'check_violation';
    end if;
    -- So nobody can pose as us, or be tagged as everyone.
    if not coalesce(v_old.is_admin, false)
       and (lower(v_name) ~ '(trading *titans?|kashiv *wealth|\m(admin|administrator|moderator|support|official|staff)\M)'
            or lower(v_name) in ('everyone', 'friends')) then
      raise exception 'profile: that name is reserved, please pick another' using errcode = 'check_violation';
    end if;
    if not public.profile_text_allowed(v_name) then
      raise exception 'profile: that name breaks our chat rules, please pick another' using errcode = 'check_violation';
    end if;
    if not public.check_rate_limit('profile_name:' || v_uid, 5, 86400) then
      raise exception 'profile: you have changed your name a lot today, try again tomorrow' using errcode = 'check_violation';
    end if;
  end if;

  if v_bio is distinct from v_old.bio and v_bio is not null then
    if char_length(v_bio) > 120 then
      raise exception 'profile: your bio can have up to 120 characters' using errcode = 'check_violation';
    end if;
    if public.chat_contains_link(v_bio) then
      raise exception 'profile: links aren''t allowed in a bio' using errcode = 'check_violation';
    end if;
    if not public.profile_text_allowed(v_bio) then
      raise exception 'profile: your bio breaks our chat rules, please change it' using errcode = 'check_violation';
    end if;
    if not public.check_rate_limit('profile_bio:' || v_uid, 20, 86400) then
      raise exception 'profile: you have changed your bio a lot today, try again tomorrow' using errcode = 'check_violation';
    end if;
  end if;

  if v_phone is distinct from v_old.phone and v_phone is not null then
    -- Same rules as checkout: a bare Indian mobile number gets +91.
    if v_phone ~ '^[6-9][0-9]{9}$' and coalesce(v_old.country_code, 'IN') = 'IN' then
      v_phone := '+91' || v_phone;
    elsif v_phone ~ '^91[6-9][0-9]{9}$' then
      v_phone := '+' || v_phone;
    end if;
    if v_phone !~ '^\+[1-9][0-9]{7,14}$' then
      raise exception 'profile: enter your phone number with its country code, like +91 98765 43210' using errcode = 'check_violation';
    end if;
  end if;

  update public.profiles
     set name  = case when v_name is distinct from trim(v_old.name) then v_name else name end,
         bio   = v_bio,
         phone = v_phone
   where id = v_uid;
end;
$$;

-- Admin only: clears a bio that shouldn't be public.
create or replace function public.admin_clear_bio(p_user uuid)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  update public.profiles set bio = null where id = p_user;
end;
$$;

-- ── Email ────────────────────────────────────────────────────────────────────

-- Runs once a changed sign-in email is confirmed. Skips guests, whose profile
-- email is a placeholder until convert_guest_account() replaces it. A problem here
-- must never stop the sign-in email itself from changing.
create or replace function public.sync_profile_email()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
begin
  update public.profiles
     set email = new.email
   where id = new.id
     and coalesce(new.email, '') <> ''
     and lower(email) = lower(old.email);
  return new;
exception when others then
  raise warning 'sync_profile_email: % (%)', sqlerrm, new.id;
  return new;
end;
$$;

create or replace trigger on_auth_user_email_changed
  after update of email on auth.users
  for each row when (old.email is distinct from new.email)
  execute function public.sync_profile_email();

-- ── Public profile ───────────────────────────────────────────────────────────

-- Same as 20261224000000 with 'bio' added.
create or replace function public.public_profile(p_user uuid)
returns jsonb
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  with o as (
    select o.realized_pnl as pnl, o.instrument_type, o.market,
           coalesce(o.executed_at, o.created_at) as at,
           case when o.side = 'sell' then o.total - o.realized_pnl else o.total + o.realized_pnl end as basis
      from public.orders o
     where o.user_id = p_user and o.status = 'executed'
  ),
  closed as (
    select pnl, at from o where pnl <> 0
    union all
    select l.pnl_amount, l."timestamp" from public.realized_pnl_log l
     where l.user_id = p_user and l.pnl_type = 'expiry_settlement' and l.pnl_amount <> 0
  )
  select jsonb_build_object(
    'id', p.id,
    -- A few old accounts have their email address as their name.
    'name', case when coalesce(trim(p.name), '') = '' or p.name like '%@%' then 'Titan' else trim(p.name) end,
    'avatar_path', p.avatar_path,
    'bio', p.bio,
    'tier', public.current_tier(p.id),
    'is_admin', coalesce(p.is_admin, false),
    'is_me', p.id = auth.uid(),
    'member_since', p.created_at,
    'xp', coalesce(p.total_xp, 0),
    'streak', case when p.last_login_date >= (now() at time zone 'Asia/Kolkata')::date - 1 then coalesce(p.login_streak, 0) else 0 end,
    'trades', (select count(*) from o),
    'closed', (select count(*) from closed),
    'won', (select count(*) from closed where pnl > 0),
    'won_30d', (select count(*) from closed where pnl > 0 and at > now() - interval '30 days'),
    'closed_30d', (select count(*) from closed where at > now() - interval '30 days'),
    'best_trade_pct', (select round(max(pnl / basis) * 100, 1) from o where pnl > 0 and basis > 0),
    'fo_trades', (select count(*) from o where instrument_type in ('OPTION', 'FUTURE')),
    'options_trades', (select count(*) from o where instrument_type = 'OPTION'),
    'futures_trades', (select count(*) from o where instrument_type = 'FUTURE'),
    'crypto_trades', (select count(*) from o where market = 'crypto' and instrument_type not in ('OPTION', 'FUTURE')),
    'stock_trades', (select count(*) from o where market <> 'crypto' and instrument_type not in ('OPTION', 'FUTURE')),
    'cup_badges', (select coalesce(jsonb_agg(b.badge order by b.awarded_at desc), '[]'::jsonb)
                     from (select badge, awarded_at from public.contest_badges where user_id = p.id
                            order by awarded_at desc limit 12) b),
    'challenges_done', (select count(*) from public.user_challenges c where c.user_id = p.id),
    'followers', (select count(*) from public.trader_follows f where f.trader_id = p.id),
    'following', exists (select 1 from public.trader_follows f where f.follower_id = auth.uid() and f.trader_id = p.id),
    'shares_trades', coalesce(p.share_trades, false)
  )
    from public.profiles p
   where p.id = p_user and auth.uid() is not null;
$$;

-- ── Who may call what ────────────────────────────────────────────────────────

revoke all on function public.profile_text_allowed(text)          from public, anon, authenticated;
revoke all on function public.sync_profile_email()                from public, anon, authenticated;
revoke all on function public.update_my_profile(text, text, text) from public, anon;
revoke all on function public.admin_clear_bio(uuid)               from public, anon;
revoke all on function public.public_profile(uuid)                from public, anon;
grant execute on function public.update_my_profile(text, text, text) to authenticated, service_role;
grant execute on function public.admin_clear_bio(uuid)               to authenticated, service_role;
grant execute on function public.public_profile(uuid)                to authenticated, service_role;
