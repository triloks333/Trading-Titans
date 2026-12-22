-- Friends: requests, accept/decline, remove, block, search, and the friends board.
--
-- One row per pair of people in `friendships`. No client reads or writes these
-- tables directly: everything goes through the functions below, because the row
-- itself says things one side must not see (a declined request looks "sent" to
-- the person who sent it, and nobody is told they were blocked).
--
-- Messages raised for a person to read start with 'friends: ', the same marker
-- idea as 'chat: ' in chat_before_insert.

create table if not exists public.friendships (
    requester_id uuid not null references public.profiles (id) on delete cascade,
    addressee_id uuid not null references public.profiles (id) on delete cascade,
    status       text not null default 'pending' check (status in ('pending', 'accepted', 'declined')),
    created_at   timestamptz not null default now(),
    accepted_at  timestamptz,
    primary key (requester_id, addressee_id),
    check (requester_id <> addressee_id),
    check ((status = 'accepted') = (accepted_at is not null))
);
create unique index if not exists friendships_pair_idx
    on public.friendships (least(requester_id, addressee_id), greatest(requester_id, addressee_id));
create index if not exists friendships_addressee_idx on public.friendships (addressee_id);

create table if not exists public.user_blocks (
    blocker_id uuid not null references public.profiles (id) on delete cascade,
    blocked_id uuid not null references public.profiles (id) on delete cascade,
    created_at timestamptz not null default now(),
    primary key (blocker_id, blocked_id),
    check (blocker_id <> blocked_id)
);
create index if not exists user_blocks_blocked_idx on public.user_blocks (blocked_id);

alter table public.friendships enable row level security;
alter table public.user_blocks enable row level security;
revoke all on public.friendships, public.user_blocks from anon, authenticated;

-- ── Internal helpers (not callable by clients) ─────────────────────────────

-- Accepted friends of a person, with when it was accepted.
create or replace function public.friends_of(p_user uuid)
returns table (friend_id uuid, since timestamptz)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select f.addressee_id, f.accepted_at from public.friendships f
     where f.requester_id = p_user and f.status = 'accepted'
    union all
    select f.requester_id, f.accepted_at from public.friendships f
     where f.addressee_id = p_user and f.status = 'accepted';
$$;

create or replace function public.is_blocked_pair(p_a uuid, p_b uuid)
returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select exists (select 1 from public.user_blocks
                    where (blocker_id = p_a and blocked_id = p_b)
                       or (blocker_id = p_b and blocked_id = p_a));
$$;

create or replace function public.is_guest_user(p_user uuid)
returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select coalesce((select u.is_anonymous from auth.users u where u.id = p_user), true);
$$;

-- The signed-in member, or an error. Guests cannot have friends.
create or replace function public.friends_member()
returns uuid
language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $$
declare v_uid uuid := auth.uid();
begin
    if v_uid is null then
        raise exception 'friends: sign in first' using errcode = 'check_violation';
    end if;
    if public.is_guest_user(v_uid) then
        raise exception 'friends: make your account permanent to add friends' using errcode = 'check_violation';
    end if;
    return v_uid;
end $$;

-- One alert per person per kind per week, so cancel-and-resend cannot nag.
create or replace function public.notify_friend_event(p_to uuid, p_from uuid, p_kind text)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare v_name text;
begin
    if exists (select 1 from public.notifications n
                where n.user_id = p_to and n.action_type = p_kind
                  and n.action_data->>'author_id' = p_from::text
                  and n.created_at > now() - interval '7 days') then
        return;
    end if;
    select coalesce(nullif(btrim(name), ''), 'A Titan') into v_name from public.profiles where id = p_from;
    insert into public.notifications (user_id, title, body, is_read, action_type, action_data)
    values (p_to,
            case p_kind when 'friend_request' then v_name || ' wants to be friends'
                        else v_name || ' accepted your friend request' end,
            case p_kind when 'friend_request' then 'Accept to compare ranks and chat together.'
                        else 'Say hello in Friends chat.' end,
            false, p_kind,
            jsonb_build_object('cta_route', case p_kind when 'friend_request' then 'friends' else 'friends_chat' end,
                               'cta_label', case p_kind when 'friend_request' then 'See request' else 'Open chat' end,
                               'author_id', p_from, 'author_name', v_name));
exception when others then
    raise warning 'notify_friend_event: %', sqlerrm;   -- never undo the friendship over an alert
end $$;

-- ── What the app calls ─────────────────────────────────────────────────────

-- How the caller stands with p_user:
--   self | none | requested (I asked) | incoming (they asked) | friends | blocked (I blocked them)
create or replace function public.friend_status(p_user uuid)
returns text
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select case
        when auth.uid() is null then 'none'
        when p_user = auth.uid() then 'self'
        when exists (select 1 from public.user_blocks where blocker_id = auth.uid() and blocked_id = p_user) then 'blocked'
        else coalesce((
            select case when f.status = 'accepted' then 'friends'
                        when f.requester_id = auth.uid() then 'requested'
                        when f.status = 'pending' then 'incoming'
                        else 'none' end
              from public.friendships f
             where (f.requester_id = auth.uid() and f.addressee_id = p_user)
                or (f.requester_id = p_user and f.addressee_id = auth.uid())), 'none')
    end;
$$;

-- Asks p_user to be friends. If they had already asked, this accepts.
create or replace function public.send_friend_request(p_user uuid)
returns text
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid uuid := public.friends_member();
    v_row public.friendships;
begin
    if p_user = v_uid then
        raise exception 'friends: you can''t add yourself' using errcode = 'check_violation';
    end if;
    if not exists (select 1 from public.profiles where id = p_user) or public.is_guest_user(p_user)
       or public.is_blocked_pair(v_uid, p_user) then
        raise exception 'friends: this person can''t be added right now' using errcode = 'check_violation';
    end if;

    select * into v_row from public.friendships
     where (requester_id = v_uid and addressee_id = p_user) or (requester_id = p_user and addressee_id = v_uid)
       for update;
    if found then
        if v_row.status = 'accepted' then return 'friends'; end if;
        if v_row.requester_id = v_uid then return 'requested'; end if;
        return public.respond_friend_request(p_user, true);
    end if;

    if (select count(*) from public.friends_of(v_uid)) >= 200 then
        raise exception 'friends: you can have up to 200 friends' using errcode = 'check_violation';
    end if;
    if (select count(*) from public.friendships
         where requester_id = v_uid and status <> 'accepted' and created_at > now() - interval '1 day') >= 30 then
        raise exception 'friends: that''s a lot of requests for one day. Try again tomorrow' using errcode = 'check_violation';
    end if;

    insert into public.friendships (requester_id, addressee_id) values (v_uid, p_user) on conflict do nothing;
    perform public.notify_friend_event(p_user, v_uid, 'friend_request');
    return public.friend_status(p_user);
end $$;

-- Answers a request p_user sent to the caller.
create or replace function public.respond_friend_request(p_user uuid, p_accept boolean)
returns text
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid uuid := public.friends_member();
begin
    if p_accept then
        if (select count(*) from public.friends_of(v_uid)) >= 200
           or (select count(*) from public.friends_of(p_user)) >= 200 then
            raise exception 'friends: one of you already has 200 friends' using errcode = 'check_violation';
        end if;
        update public.friendships set status = 'accepted', accepted_at = now()
         where requester_id = p_user and addressee_id = v_uid and status <> 'accepted';
        if found then
            perform public.notify_friend_event(p_user, v_uid, 'friend_accepted');
        end if;
    else
        update public.friendships set status = 'declined'
         where requester_id = p_user and addressee_id = v_uid and status = 'pending';
    end if;
    return public.friend_status(p_user);
end $$;

-- Unfriends, or takes back a request the caller sent.
create or replace function public.remove_friend(p_user uuid)
returns text
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare v_uid uuid := public.friends_member();
begin
    delete from public.friendships
     where (requester_id = v_uid and addressee_id = p_user)
        or (requester_id = p_user and addressee_id = v_uid and status = 'accepted');
    return public.friend_status(p_user);
end $$;

create or replace function public.block_user(p_user uuid)
returns text
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare v_uid uuid := public.friends_member();
begin
    if p_user = v_uid then
        raise exception 'friends: you can''t block yourself' using errcode = 'check_violation';
    end if;
    insert into public.user_blocks (blocker_id, blocked_id) values (v_uid, p_user) on conflict do nothing;
    delete from public.friendships
     where (requester_id = v_uid and addressee_id = p_user) or (requester_id = p_user and addressee_id = v_uid);
    return public.friend_status(p_user);
end $$;

create or replace function public.unblock_user(p_user uuid)
returns text
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
    delete from public.user_blocks where blocker_id = public.friends_member() and blocked_id = p_user;
    return public.friend_status(p_user);
end $$;

-- Everyone on the Friends screen. kind: friend | incoming | outgoing | blocked | suggested.
-- Suggested = people you referred, or who referred you.
create or replace function public.my_friend_lists()
returns table (kind text, user_id uuid, name text, tier text, is_admin boolean, at timestamptz)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    with me as (select auth.uid() as id),
    rows as (
        select 'friend' as kind, f.friend_id as uid, f.since as at from me, public.friends_of(me.id) f
        union all
        select 'incoming', f.requester_id, f.created_at from public.friendships f, me
         where f.addressee_id = me.id and f.status = 'pending'
        union all
        select 'outgoing', f.addressee_id, f.created_at from public.friendships f, me
         where f.requester_id = me.id and f.status <> 'accepted'
        union all
        select 'blocked', b.blocked_id, b.created_at from public.user_blocks b, me where b.blocker_id = me.id
        union all
        select 'suggested', p.id, p.created_at from public.profiles p, me
         where (p.referred_by = me.id or p.id = (select referred_by from public.profiles where id = me.id))
           and p.id <> me.id
           and public.friend_status(p.id) = 'none'
           and not public.is_blocked_pair(me.id, p.id)
           and not public.is_guest_user(p.id)
    )
    select r.kind, p.id, p.name, public.current_tier(p.id), coalesce(p.is_admin, false), r.at
      from rows r join public.profiles p on p.id = r.uid
     order by r.kind, lower(p.name);
$$;

-- Finds people by name, or by exact referral code. Never by email.
create or replace function public.search_people(p_query text)
returns table (user_id uuid, name text, tier text, is_admin boolean, status text)
language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid  uuid := public.friends_member();
    v_q    text := lower(btrim(coalesce(p_query, '')));
begin
    if length(v_q) < 2 then return; end if;
    return query
    select p.id, p.name, public.current_tier(p.id), coalesce(p.is_admin, false), public.friend_status(p.id)
      from public.profiles p
     where p.id <> v_uid
       and (position(v_q in lower(p.name)) > 0 or lower(p.referral_code) = v_q)
       and not public.is_guest_user(p.id)
       and not exists (select 1 from public.user_blocks b where b.blocker_id = p.id and b.blocked_id = v_uid)
     order by (lower(p.referral_code) = v_q) desc nulls last,
              (left(lower(p.name), length(v_q)) = v_q) desc, lower(p.name), p.id
     limit 25;
end $$;

-- ── The friends board ──────────────────────────────────────────────────────
-- Same function and columns as before (20261122100000), so older apps keep
-- working. Only the 'friends' scope changes: accepted friends join the people
-- linked by a referral, admins and team accounts are no longer left out, and
-- everyone gets a rank even before their second closed trade.
create or replace function public.league_board(p_scope text default 'week', p_limit integer default 50)
returns table (rank integer, user_id uuid, name text, plan text, pnl numeric, pnl_pct numeric,
               trades integer, qualified boolean, is_me boolean)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
  with me as (
    select auth.uid() as id
  ),
  window_bounds as (
    select case when p_scope = 'all' then '-infinity'::timestamptz else public.league_week_start() end as from_at,
           case when p_scope = 'all' then 'infinity'::timestamptz else public.league_week_start() + interval '7 days' end as to_at
  ),
  friends as (
    select f.friend_id as id from me, public.friends_of(me.id) f where p_scope = 'friends'
    union
    select p.id from public.profiles p, me
     where p_scope = 'friends'
       and (p.id = me.id or p.referred_by = me.id
            or p.id = (select referred_by from public.profiles where id = me.id))
       and not public.is_blocked_pair(me.id, p.id)
  ),
  players as (
    select p.id, p.name, p.plan
      from public.profiles p
     where case when p_scope = 'friends' then p.id in (select id from friends)
           else coalesce(p.is_admin, false) = false
                and coalesce(p.email, '') not in ('pawan.2u2@gmail.com', 'triloks34@gmail.com',
                                                  'mr.engineer5000@gmail.com', 'manavagg2003@gmail.com')
                and (p_scope <> 'paid' or public.current_tier(p.id) in ('pro', 'titan'))
           end
  ),
  closes as (
    select o.user_id,
           sum(o.realized_pnl) as pnl,
           sum(case when o.side = 'sell' then o.total - o.realized_pnl else o.total + o.realized_pnl end) as basis,
           count(*) as trades
      from public.orders o, window_bounds w
     where o.status = 'executed'
       and o.realized_pnl <> 0
       and coalesce(o.executed_at, o.created_at) >= w.from_at
       and coalesce(o.executed_at, o.created_at) < w.to_at
     group by o.user_id
  ),
  scored as (
    select pl.id as user_id, pl.name, pl.plan,
           coalesce(c.pnl, 0) as pnl,
           case when coalesce(c.basis, 0) > 0 then round(c.pnl / c.basis * 100, 2) else 0 end as pnl_pct,
           coalesce(c.trades, 0)::integer as trades,
           p_scope = 'friends' or coalesce(c.trades, 0) >= 2 as qualified
      from players pl
      left join closes c on c.user_id = pl.id
     where c.user_id is not null or pl.id = (select id from me) or p_scope = 'friends'
  ),
  ranked as (
    select s.*,
           case when s.qualified
                then (row_number() over (partition by s.qualified
                        -- Friends who have not closed a trade yet go under those who have.
                        order by (p_scope = 'friends' and s.trades = 0), s.pnl_pct desc, s.pnl desc, s.user_id))::integer
           end as rank
      from scored s
  )
  select r.rank, r.user_id, r.name, r.plan, r.pnl, r.pnl_pct, r.trades, r.qualified,
         r.user_id = (select id from me) as is_me
    from ranked r
   where (r.qualified and (r.rank <= greatest(p_limit, 1) or p_scope = 'friends')) or r.user_id = (select id from me)
   order by r.rank nulls last;
$$;

-- ── Who may call what ──────────────────────────────────────────────────────
revoke all on function public.friends_of(uuid), public.is_blocked_pair(uuid, uuid), public.is_guest_user(uuid),
    public.friends_member(), public.notify_friend_event(uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.friend_status(uuid), public.send_friend_request(uuid),
    public.respond_friend_request(uuid, boolean), public.remove_friend(uuid), public.block_user(uuid),
    public.unblock_user(uuid), public.my_friend_lists(), public.search_people(text) from public, anon;
grant execute on function public.friend_status(uuid), public.send_friend_request(uuid),
    public.respond_friend_request(uuid, boolean), public.remove_friend(uuid), public.block_user(uuid),
    public.unblock_user(uuid), public.my_friend_lists(), public.search_people(text) to authenticated;
