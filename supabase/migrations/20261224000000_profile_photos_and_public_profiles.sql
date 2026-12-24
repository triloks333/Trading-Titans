-- Profile photos and public profiles.
--
-- A member can set a photo, and tapping anyone on a leaderboard or in chat opens
-- their profile. Everything another person can read goes through two functions,
-- user_avatars() and public_profile(), which list their fields one by one. The
-- profiles table itself stays readable only by its owner, so email, phone, wallet
-- balance and payments cannot leak through here.
--
-- Safe for released apps: only new objects, plus one extra column at the end of
-- contest_board(), which they ignore.

-- ── Photo on the profile ─────────────────────────────────────────────────────

alter table public.profiles
  add column if not exists avatar_path text,
  -- Set when an admin removes a photo and stops the member adding another.
  add column if not exists avatar_blocked_at timestamptz;

-- Public so photos load from a plain, cacheable link. There is no policy that
-- lets anyone list the bucket. The app sends a 512px JPEG of about 60 KB.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 1048576, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- Guests and members whose photo was removed by an admin can't set one.
create or replace function public.can_set_avatar()
returns boolean
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select auth.uid() is not null
     and not coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false)
     and exists (select 1 from public.profiles p where p.id = auth.uid() and p.avatar_blocked_at is null);
$$;

drop policy if exists avatars_insert_own on storage.objects;
create policy avatars_insert_own on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars'
              and (storage.foldername(name))[1] = (select auth.uid())::text
              and (select public.can_set_avatar()));

-- Select is needed for delete to work through the storage API.
drop policy if exists avatars_select_own_or_admin on storage.objects;
create policy avatars_select_own_or_admin on storage.objects for select to authenticated
  using (bucket_id = 'avatars'
         and ((storage.foldername(name))[1] = (select auth.uid())::text or (select public.is_admin())));

drop policy if exists avatars_delete_own_or_admin on storage.objects;
create policy avatars_delete_own_or_admin on storage.objects for delete to authenticated
  using (bucket_id = 'avatars'
         and ((storage.foldername(name))[1] = (select auth.uid())::text or (select public.is_admin())));

-- Points the caller's profile at a file they uploaded, or clears it with null.
-- Messages starting 'avatar: ' are written for the member to read.
create or replace function public.set_my_avatar(p_path text)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'avatar: sign in first' using errcode = 'check_violation';
  end if;
  if p_path is not null then
    if coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) then
      raise exception 'avatar: create a free account to add a photo' using errcode = 'check_violation';
    end if;
    if not public.can_set_avatar() then
      raise exception 'avatar: your photo was removed by a moderator, so you can''t add a new one' using errcode = 'check_violation';
    end if;
    if not public.check_rate_limit('avatar:' || v_uid, 10, 3600) then
      raise exception 'avatar: you have changed your photo a lot, try again in an hour' using errcode = 'check_violation';
    end if;
    if p_path !~ ('^' || v_uid || '/[0-9]+\.(jpg|png|webp)$')
       or not exists (select 1 from storage.objects o where o.bucket_id = 'avatars' and o.name = p_path) then
      raise exception 'avatar: that photo did not upload, please try again' using errcode = 'check_violation';
    end if;
  end if;
  update public.profiles set avatar_path = p_path where id = v_uid;
end;
$$;

-- Photos for a set of people, for leaderboards and chat. Only people with one.
create or replace function public.user_avatars(p_ids uuid[])
returns table (user_id uuid, avatar_path text)
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select p.id, p.avatar_path
    from public.profiles p
   where p.id = any (p_ids[1:500])
     and p.avatar_path is not null;
$$;

-- ── Public profile ───────────────────────────────────────────────────────────

-- What anyone signed in may see about a member. A closed trade is an order that
-- realised a profit or loss, or an option or future held until it expired (those
-- are recorded in realized_pnl_log and have no closing order).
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

-- ── Reports ──────────────────────────────────────────────────────────────────

create table if not exists public.profile_reports (
  id          uuid primary key default gen_random_uuid(),
  reported_id uuid not null references public.profiles(id) on delete cascade,
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  reason      text not null check (reason in ('photo', 'name', 'impersonation', 'other')),
  -- The photo at the time, so a report still makes sense after it changes.
  avatar_path text,
  created_at  timestamptz not null default now()
);
create index if not exists profile_reports_reported_idx on public.profile_reports (reported_id, created_at desc);
create index if not exists profile_reports_reporter_idx on public.profile_reports (reporter_id);

alter table public.profile_reports enable row level security;
revoke all on public.profile_reports from anon, authenticated;
grant select on public.profile_reports to authenticated;
drop policy if exists profile_reports_admin_read on public.profile_reports;
create policy profile_reports_admin_read on public.profile_reports for select to authenticated
  using ((select public.is_admin()));

create or replace function public.report_profile(p_user uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_uid  uuid := auth.uid();
  v_name text;
  v_path text;
  v_told boolean;
begin
  if v_uid is null then raise exception 'not signed in'; end if;
  if p_user = v_uid then raise exception 'you can''t report yourself'; end if;
  if not public.check_rate_limit('profile_report:' || v_uid, 10, 86400) then
    raise exception 'too many reports today';
  end if;
  select name, avatar_path into v_name, v_path from public.profiles where id = p_user;
  if not found then raise exception 'no such member'; end if;

  -- One alert per member per day, however many people report them.
  select exists (select 1 from public.profile_reports
                  where reported_id = p_user and created_at > now() - interval '1 day') into v_told;
  insert into public.profile_reports (reported_id, reporter_id, reason, avatar_path)
  values (p_user, v_uid, p_reason, v_path);

  if not v_told then
    insert into public.notifications (user_id, title, body, action_type, action_data)
    select a.id, 'Profile reported',
           coalesce(nullif(trim(v_name), ''), 'A member') || case p_reason
             when 'photo' then ' was reported for their photo.'
             when 'name' then ' was reported for their name.'
             when 'impersonation' then ' was reported for pretending to be someone.'
             else ' was reported.' end || ' Tap to review.',
           'profile', jsonb_build_object('cta_route', '/member', 'member_id', p_user)
      from public.profiles a
     where a.is_admin and a.id <> p_user;
  end if;
end;
$$;

-- Admin only: takes a photo down. p_block also stops the member adding another;
-- calling it again with false lets them back in.
create or replace function public.admin_remove_avatar(p_user uuid, p_block boolean default false)
returns text
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_path text;
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  select avatar_path into v_path from public.profiles where id = p_user;
  update public.profiles
     set avatar_path = null,
         avatar_blocked_at = case when p_block then coalesce(avatar_blocked_at, now()) end
   where id = p_user;
  -- The app deletes this file through the storage API.
  return v_path;
end;
$$;

-- ── Cup leaderboard: who each row is ─────────────────────────────────────────

-- Same as 20261223000100 with user_id added at the end, so a row can show a photo
-- and open a profile. A new return column needs a drop first.
drop function if exists public.contest_board(uuid, integer);
create function public.contest_board(p_contest_id uuid default null, p_limit integer default 100)
returns table (
  rank         integer,
  name         text,
  equity       numeric,
  return_pct   numeric,
  trades       integer,
  qualified    boolean,
  is_me        boolean,
  badge        text,
  ranked_count integer,
  user_id      uuid
)
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  with t as (
    select coalesce(p_contest_id, public.contest_live_id()) as id
  ),
  board as (
    select b.*, b.user_id = auth.uid() as mine,
           row_number() over (order by b.rank nulls last, b.trades desc, b.equity desc, e.joined_at, b.user_id) as pos
      from t
      cross join lateral public.contest_board_rows(t.id) b
      join public.contest_entries e on e.contest_id = t.id and e.user_id = b.user_id
     where not e.disqualified or b.user_id = auth.uid()
  )
  select b.rank,
         coalesce(nullif(trim(b.name), ''), 'Titan'),
         b.equity, b.return_pct, b.trades, b.qualified,
         coalesce(b.mine, false),
         (select cb.badge from public.contest_badges cb
           where cb.user_id = b.user_id and cb.contest_id = (select id from t)),
         b.ranked_count,
         b.user_id
    from board b
   where b.pos <= least(greatest(p_limit, 1), 500) or b.mine
   order by b.pos;
$$;

-- ── Who may call what ────────────────────────────────────────────────────────

revoke all on function public.can_set_avatar()                   from public, anon;
revoke all on function public.set_my_avatar(text)                from public, anon;
revoke all on function public.user_avatars(uuid[])               from public, anon;
revoke all on function public.public_profile(uuid)               from public, anon;
revoke all on function public.report_profile(uuid, text)         from public, anon;
revoke all on function public.admin_remove_avatar(uuid, boolean) from public, anon;
revoke all on function public.contest_board(uuid, integer)       from public, anon;
grant execute on function public.can_set_avatar()                   to authenticated, service_role;
grant execute on function public.set_my_avatar(text)                to authenticated, service_role;
grant execute on function public.user_avatars(uuid[])               to authenticated, service_role;
grant execute on function public.public_profile(uuid)               to authenticated, service_role;
grant execute on function public.report_profile(uuid, text)         to authenticated, service_role;
grant execute on function public.admin_remove_avatar(uuid, boolean) to authenticated, service_role;
grant execute on function public.contest_board(uuid, integer)       to authenticated, service_role;
