-- Friends chat becomes a list: one chat per friend, plus groups people make.
-- And abusive words are refused in friends chats and in Titans Room.
--
-- ── WHO SEES A MESSAGE ─────────────────────────────────────────────────────
-- A message with a chat_id belongs to that chat. Members of the chat see it: in
-- a one-to-one chat while the two are friends, in a group from when they joined.
--
-- A message WITHOUT a chat_id was sent to all the author's friends. That is how
-- version 2.1.5 sends, and every message from before this migration. The old rule
-- still decides who sees those (can_see_friend_post: from the moment you became
-- friends), so nobody gains access to one. In the new app it appears in the
-- one-to-one chat between its author and each friend who could already see it,
-- marked is_broadcast.
--
-- ── VERSION 2.1.5 ──────────────────────────────────────────────────────────
-- It keeps calling the functions of 20261224000020 and gets the shared chat as
-- before. A message in a chat reaches it as kind 'chat', which it draws as
-- "Update the app to see this message"; replying to that goes into the chat it
-- came from, never to everyone.

-- ── Abusive words ──────────────────────────────────────────────────────────
-- Whole words, lower case. A trailing * also matches longer words. Edit the list
-- in the dashboard; no app update is needed.
create table if not exists public.chat_blocked_words (
    word text primary key check (word = lower(btrim(word)) and length(word) >= 2)
);
alter table public.chat_blocked_words enable row level security;
revoke all on public.chat_blocked_words from anon, authenticated;

insert into public.chat_blocked_words (word) values
    ('fuck*'), ('fuk'), ('fck'), ('fcuk'), ('fuking'), ('phuck'), ('motherfuck*'), ('stfu'), ('gtfo'),
    ('shit'), ('shitty'), ('bullshit'), ('bitch*'), ('biatch'), ('bastard*'), ('asshole*'), ('arsehole*'),
    ('dickhead*'), ('dick'), ('cock'), ('cocksucker*'), ('pussy'), ('cunt*'), ('slut*'), ('whore*'), ('wanker*'),
    ('nigger*'), ('nigga*'), ('faggot*'), ('fag'), ('retard'), ('retarded'), ('paki'), ('kys'), ('porn*'), ('nudes'), ('boobs'),
    ('madarchod*'), ('maderchod*'), ('madarchot'), ('madharchod*'), ('behenchod*'), ('bhenchod*'), ('behnchod*'), ('bahenchod*'), ('banchod*'),
    ('benchod*'), ('bhosdi*'), ('bhosdike*'), ('bhosadi*'), ('bhosad*'), ('bosdike*'), ('bsdk'), ('bkl'), ('chutiya*'),
    ('chutiye*'), ('chutia*'), ('chut'), ('chodu'), ('chudai'), ('lund'), ('lauda'), ('laude'), ('lavda'),
    ('lavde'), ('lawda'), ('lawde'), ('loda'), ('lode'), ('lodu'), ('gaand'), ('gand'), ('gandu*'), ('gaandu*'), ('jhaatu'), ('jhatu'),
    ('jhaat'), ('randi'), ('raand'), ('haramzad*'), ('harami'), ('haramkhor*'), ('kutiya'), ('tatti'), ('hijda'), ('hijde'),
    ('chamar'), ('bhangi'), ('katua'), ('katue'),
    ('मादरचोद*'), ('बहनचोद*'), ('भेनचोद*'), ('भोसड़ी*'), ('भोसडी*'), ('चूतिया*'), ('चुतिया*'), ('चूतिये*'), ('चूत'), ('लंड'), ('लौड़ा'),
    ('लौड़े'), ('गांड'), ('गांडू'), ('गाँड'), ('रंडी'), ('हरामी'), ('हरामजादा'), ('हरामज़ादा'), ('हरामखोर'), ('कुतिया')
on conflict do nothing;

-- True when the text uses a blocked word, including the usual disguises:
-- fuuuuck, f.u.c.k, f u c k, sh1t, a$$hole. Whole words only, so Scunthorpe,
-- Niger and Shitole are fine.
create or replace function public.chat_has_blocked_word(p_text text)
returns boolean
language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_low    text := lower(coalesce(p_text, ''));
    v_all    text;
    v_token  text;
    v_run    text := '';
    v_tokens text[] := '{}';
begin
    if v_low = '' then return false; end if;
    -- As written; with look-alikes read as letters; with marks inside words removed.
    v_all := v_low
          || ' ' || translate(v_low, '@$!013457', 'asioieast')
          || ' ' || regexp_replace(v_low, '([a-z])[-.*_]+(?=[a-z])', '\1', 'g');
    foreach v_token in array regexp_split_to_array(v_all, '[^a-z0-9\u0900-\u097F]+') loop
        if length(v_token) = 1 then
            v_run := v_run || v_token;                       -- f u c k
            continue;
        end if;
        if length(v_run) >= 3 then v_tokens := v_tokens || v_run; end if;
        v_run := '';
        if v_token <> '' then
            -- fuuuuck: three or more of a letter count as one, or as two.
            v_tokens := v_tokens || regexp_replace(v_token, '(.)\1{2,}', '\1', 'g')
                                 || regexp_replace(v_token, '(.)\1{2,}', '\1\1', 'g');
        end if;
    end loop;
    if length(v_run) >= 3 then v_tokens := v_tokens || v_run; end if;

    return exists (select 1 from unnest(v_tokens) t join public.chat_blocked_words w
                       on t = w.word or (right(w.word, 1) = '*' and starts_with(t, rtrim(w.word, '*'))));
end $$;

-- ── Chats and members ──────────────────────────────────────────────────────
create table if not exists public.friend_chats (
    id         uuid primary key default gen_random_uuid(),
    kind       text not null check (kind in ('direct', 'group')),
    name       text check (length(btrim(name)) between 1 and 40),
    -- The two people of a one-to-one chat, smaller id first, so there is only one.
    user_lo    uuid references public.profiles (id) on delete cascade,
    user_hi    uuid references public.profiles (id) on delete cascade,
    created_by uuid references public.profiles (id) on delete set null,
    created_at timestamptz not null default now(),
    unique (user_lo, user_hi),
    check (case kind when 'direct' then user_lo < user_hi and name is null
                     else user_lo is null and user_hi is null and name is not null end)
);
create index if not exists friend_chats_user_hi_idx on public.friend_chats (user_hi);
create index if not exists friend_chats_created_by_idx on public.friend_chats (created_by, created_at);

create table if not exists public.friend_chat_members (
    chat_id      uuid not null references public.friend_chats (id) on delete cascade,
    user_id      uuid not null references public.profiles (id) on delete cascade,
    is_admin     boolean not null default false,
    joined_at    timestamptz not null default clock_timestamp(),
    last_read_at timestamptz not null default now(),
    typing_at    timestamptz,
    muted_until  timestamptz,
    primary key (chat_id, user_id)
);
create index if not exists friend_chat_members_user_idx on public.friend_chat_members (user_id);

alter table public.friend_chats enable row level security;
alter table public.friend_chat_members enable row level security;
revoke all on public.friend_chats, public.friend_chat_members from anon, authenticated;
-- Not muted_until: whether someone muted a chat is their business.
grant select (chat_id, user_id, last_read_at, typing_at) on public.friend_chat_members to authenticated;

alter table public.friend_messages add column if not exists chat_id uuid references public.friend_chats (id) on delete cascade;
-- Who was tagged. On a 'system' line: who was added or removed.
alter table public.friend_messages add column if not exists mentions uuid[] not null default '{}';
create index if not exists friend_messages_chat_idx on public.friend_messages (chat_id, created_at desc) where chat_id is not null;

-- 'system' lines say what happened in a group. Their body is a code the app turns
-- into words: created, added, removed, left, admin, or renamed:<new name>.
alter table public.friend_messages drop constraint if exists friend_messages_kind_check;
alter table public.friend_messages add constraint friend_messages_kind_check check (kind in ('text', 'image', 'voice', 'system'));
alter table public.friend_messages drop constraint if exists friend_messages_check;
alter table public.friend_messages add constraint friend_messages_check
    check (deleted_at is not null or case
        when kind in ('text', 'system') then btrim(coalesce(body, '')) <> ''
        when kind = 'image' then media_path is not null
        else media_path is not null and duration_ms is not null end);

-- ── Internal helpers ───────────────────────────────────────────────────────

create or replace function public.in_friend_chat(p_chat uuid, p_user uuid)
returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select exists (
        select 1 from public.friend_chat_members me join public.friend_chats c on c.id = me.chat_id
         where me.chat_id = p_chat and me.user_id = p_user
           and (c.kind = 'group' or exists (
               select 1 from public.friendships f
                where f.status = 'accepted'
                  and ((f.requester_id = c.user_lo and f.addressee_id = c.user_hi)
                    or (f.requester_id = c.user_hi and f.addressee_id = c.user_lo)))));
$$;

-- Everything p_user may see in a chat. Has no "security definer" or "set", so
-- Postgres can fold it into the caller and use the indexes; every caller is a
-- definer function that has checked in_friend_chat() first.
create or replace function public.friend_chat_visible(p_chat uuid, p_user uuid)
returns setof public.friend_messages
language sql stable as $$
    select m.* from public.friend_messages m
      join public.friend_chat_members me on me.chat_id = p_chat and me.user_id = p_user
     where m.chat_id = p_chat and m.created_at >= me.joined_at
       and not exists (select 1 from public.user_blocks b where b.blocker_id = p_user and b.blocked_id = m.user_id)
    union all
    -- Sent to all friends by one of the two people in this one-to-one chat.
    select m.* from public.friend_chats c
      join public.friendships f on f.status = 'accepted'
           and ((f.requester_id = c.user_lo and f.addressee_id = c.user_hi)
             or (f.requester_id = c.user_hi and f.addressee_id = c.user_lo))
      join public.friend_messages m on m.chat_id is null and m.user_id in (c.user_lo, c.user_hi) and m.created_at >= f.accepted_at
     where c.id = p_chat and p_user in (c.user_lo, c.user_hi)
$$;

-- Whether the caller may see a message. Used by row security, so realtime too.
create or replace function public.can_see_friend_message(p_chat uuid, p_author uuid, p_at timestamptz)
returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select case when p_chat is null then public.can_see_friend_post(p_author, p_at)
           else public.in_friend_chat(p_chat, auth.uid())
                and exists (select 1 from public.friend_chat_members me
                             where me.chat_id = p_chat and me.user_id = auth.uid() and me.joined_at <= p_at)
                and not exists (select 1 from public.user_blocks b where b.blocker_id = auth.uid() and b.blocked_id = p_author) end;
$$;

-- Whether p_reader has read something p_author sent to all friends, on 2.1.5 or
-- in their one-to-one chat.
create or replace function public.friend_has_read_post(p_reader uuid, p_author uuid, p_at timestamptz)
returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select exists (select 1 from public.friend_chat_state s where s.user_id = p_reader and s.last_read_at >= p_at)
        or exists (select 1 from public.friend_chats c join public.friend_chat_members x on x.chat_id = c.id and x.user_id = p_reader
                    where c.user_lo = least(p_reader, p_author) and c.user_hi = greatest(p_reader, p_author) and x.last_read_at >= p_at);
$$;

-- The caller's id, or an error when the chat is not theirs.
create or replace function public.friend_chat_caller(p_chat uuid)
returns uuid
language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $$
declare v_uid uuid := public.friends_member();
begin
    if not public.in_friend_chat(p_chat, v_uid) then
        raise exception 'friends: you''re not in this chat any more' using errcode = 'check_violation';
    end if;
    return v_uid;
end $$;

create or replace function public.friends_check_words(p_text text)
returns void
language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $$
begin
    if public.chat_has_blocked_word(p_text) then
        raise exception 'friends: that has a word our chat rules don''t allow. Please change it' using errcode = 'check_violation';
    end if;
end $$;

-- The one-to-one chat of two people, made if it isn't there.
create or replace function public.ensure_direct_chat(p_a uuid, p_b uuid)
returns uuid
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare v_id uuid;
begin
    insert into public.friend_chats (kind, user_lo, user_hi) values ('direct', least(p_a, p_b), greatest(p_a, p_b))
    on conflict (user_lo, user_hi) do nothing;
    select id into v_id from public.friend_chats where user_lo = least(p_a, p_b) and user_hi = greatest(p_a, p_b);
    insert into public.friend_chat_members (chat_id, user_id, joined_at)
    values (v_id, p_a, '-infinity'), (v_id, p_b, '-infinity') on conflict do nothing;
    return v_id;
end $$;

create or replace function public.friendship_makes_chat()
returns trigger
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
    if new.status = 'accepted' then perform public.ensure_direct_chat(new.requester_id, new.addressee_id); end if;
    return new;
end $$;
create or replace trigger trg_friendship_makes_chat after insert or update of status on public.friendships
    for each row execute function public.friendship_makes_chat();

-- A group always has an admin, and goes when its last member does. A trigger, so
-- it also holds when an account is deleted.
create or replace function public.friend_group_after_leave()
returns trigger
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
    if not exists (select 1 from public.friend_chats where id = old.chat_id and kind = 'group') then return old; end if;
    if not exists (select 1 from public.friend_chat_members where chat_id = old.chat_id) then
        delete from public.friend_chats where id = old.chat_id;
    elsif not exists (select 1 from public.friend_chat_members where chat_id = old.chat_id and is_admin) then
        update public.friend_chat_members set is_admin = true
         where chat_id = old.chat_id
           and user_id = (select user_id from public.friend_chat_members where chat_id = old.chat_id order by joined_at, user_id limit 1);
    end if;
    return old;
end $$;
create or replace trigger trg_friend_group_after_leave after delete on public.friend_chat_members
    for each row execute function public.friend_group_after_leave();

-- Chats for the friendships that exist, keeping each person's read mark and mute.
select public.ensure_direct_chat(requester_id, addressee_id) from public.friendships where status = 'accepted';
update public.friend_chat_members m
   set last_read_at = coalesce((select s.last_read_at from public.friend_chat_state s where s.user_id = m.user_id), '-infinity'),
       muted_until  = (select s.muted_until from public.friend_chat_state s where s.user_id = m.user_id)
 where m.chat_id is not null;

-- Alerts the other members. Never fails the message itself.
create or replace function public.notify_friend_chat(p_message uuid)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    m         public.friend_messages;
    v_name    text;
    v_group   text;
    v_preview text;
    v_all     boolean;
    v_reply   uuid;
begin
    select * into m from public.friend_messages where id = p_message;
    select coalesce(nullif(btrim(name), ''), 'A friend') into v_name from public.profiles where id = m.user_id;
    select name into v_group from public.friend_chats where id = m.chat_id and kind = 'group';
    v_all := v_group is not null and coalesce(m.body ~* '(^|[^[:alnum:]_])@everyone\y', false);
    select user_id into v_reply from public.friend_messages where id = m.reply_to_id;
    v_preview := case m.kind when 'image' then '📷 ' || coalesce(left(m.body, 160), 'Photo')
                             when 'voice' then '🎤 Voice message'
                             when 'system' then v_name || ' added you to this group'
                             else left(m.body, 160) end;

    with alert_to as materialized (
        select x.user_id, x.chat_id from (
            select o.user_id, o.chat_id, o.muted_until from public.friend_chat_members o
             where o.chat_id = m.chat_id and o.user_id <> m.user_id and (m.kind <> 'system' or o.user_id = any (m.mentions))
            union all
            -- Sent to all friends: each hears it from their own chat with the author.
            select o.user_id, o.chat_id, o.muted_until from public.friends_of(m.user_id) f
              join public.friend_chats c on c.user_lo = least(f.friend_id, m.user_id) and c.user_hi = greatest(f.friend_id, m.user_id)
              join public.friend_chat_members o on o.chat_id = c.id and o.user_id = f.friend_id
             where m.chat_id is null) x
         where (x.muted_until is null or x.muted_until < now())
           and not exists (select 1 from public.user_blocks b where b.blocker_id = x.user_id and b.blocked_id = m.user_id)
    ),
    -- The in-app list keeps only the newest line of each chat, so a busy chat
    -- does not bury order and price alerts.
    older as (
        delete from public.notifications n using alert_to t
         where n.user_id = t.user_id and n.action_type = 'chat' and n.action_data->>'tag' = 'friends_chat'
           and coalesce(n.action_data->>'chat_id', t.chat_id::text) = t.chat_id::text
    )
    -- action_type 'chat' keeps this on the chat sound and outside the daily push cap.
    insert into public.notifications (user_id, title, body, is_read, action_type, action_data)
    select t.user_id,
           case when v_group is null then v_name
                when m.kind = 'system' then v_group
                when t.user_id = v_reply then v_name || ' replied to you · ' || v_group
                when v_all or t.user_id = any (m.mentions) then v_name || ' tagged you · ' || v_group
                else v_name || ' · ' || v_group end,
           v_preview, false, 'chat',
           jsonb_build_object('cta_route', 'friends_chat', 'cta_label', 'Open chat', 'tag', 'friends_chat',
                              'chat_id', t.chat_id, 'message_id', m.id, 'author_id', m.user_id, 'author_name', v_name)
      from alert_to t;
exception when others then
    raise warning 'notify_friend_chat: %', sqlerrm;
end $$;

-- ── Reading ────────────────────────────────────────────────────────────────

-- The friends chat page: groups on top, then one-to-one chats, newest first.
create or replace function public.my_friend_chats()
returns table (id uuid, kind text, name text, other_user_id uuid, member_count integer, am_admin boolean,
               muted_until timestamptz, unread integer, tagged boolean,
               last_id uuid, last_kind text, last_body text, last_at timestamptz, last_deleted boolean,
               last_user_id uuid, last_author_name text, last_mentions jsonb)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select c.id, c.kind, coalesce(c.name, o.name), o.id,
           (select count(*)::integer from public.friend_chat_members x where x.chat_id = c.id),
           me.is_admin, case when me.muted_until > now() then me.muted_until end,
           u.unread, u.tagged,
           l.id, l.kind, left(l.body, 160), coalesce(l.created_at, case when c.kind = 'group' then me.joined_at end),
           l.deleted_at is not null, l.user_id, lp.name,
           (select coalesce(jsonb_agg(jsonb_build_object('user_id', mp.id, 'name', mp.name)), '[]'::jsonb)
              from public.profiles mp where mp.id = any (l.mentions))
      from public.friend_chat_members me
      join public.friend_chats c on c.id = me.chat_id
      left join public.profiles o on c.kind = 'direct' and o.id = case when c.user_lo = me.user_id then c.user_hi else c.user_lo end
      left join lateral (select v.* from public.friend_chat_visible(c.id, me.user_id) v order by v.created_at desc, v.id limit 1) l on true
      left join public.profiles lp on lp.id = l.user_id
      cross join lateral (
          select count(*)::integer as unread,
                 coalesce(bool_or(c.kind = 'group' and (me.user_id = any (v.mentions) or v.body ~* '(^|[^[:alnum:]_])@everyone\y')), false) as tagged
            from public.friend_chat_visible(c.id, me.user_id) v
           where v.user_id <> me.user_id and v.kind <> 'system' and v.deleted_at is null and v.created_at > me.last_read_at
             -- Already read on 2.1.5.
             and (v.chat_id is not null or v.created_at > coalesce(
                 (select s.last_read_at from public.friend_chat_state s where s.user_id = me.user_id), '-infinity'))) u
     where me.user_id = auth.uid() and public.in_friend_chat(c.id, me.user_id)
     order by c.kind = 'direct', 13 desc nulls last, lower(coalesce(c.name, o.name)), c.id;
$$;

-- For badges: chats with something new, and waiting friend requests.
create or replace function public.friend_chats_badge()
returns table (friends integer, unread_chats integer, requests integer)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select (select count(*)::integer from public.friends_of(auth.uid())),
           (select count(*)::integer from public.my_friend_chats() c where c.unread > 0),
           (select count(*)::integer from public.friendships q where q.addressee_id = auth.uid() and q.status = 'pending');
$$;

-- A page of one chat, newest first, or one message when p_id is given.
create or replace function public.friend_chat_feed(p_chat uuid, p_before timestamptz default null, p_limit integer default 50, p_id uuid default null)
returns table (id uuid, user_id uuid, kind text, body text, media_path text, duration_ms integer,
               created_at timestamptz, edited_at timestamptz, is_deleted boolean, is_broadcast boolean, mentions jsonb,
               author_name text, author_tier text, author_is_admin boolean,
               reply_to_id uuid, reply_user_id uuid, reply_author_name text, reply_body text, reply_kind text,
               reactions jsonb, read_count integer, friend_count integer)
language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $$
#variable_conflict use_column
declare
    v_uid    uuid := public.friend_chat_caller(p_chat);
    v_direct boolean := (select c.kind = 'direct' from public.friend_chats c where c.id = p_chat);
begin
    return query
    with page as (
        select m.* from public.friend_chat_visible(p_chat, v_uid) m
         where (p_id is null or m.id = p_id) and (p_before is null or m.created_at < p_before)
         order by m.created_at desc, m.id
         limit least(greatest(coalesce(p_limit, 50), 1), 100)
    ),
    others as (
        select x.user_id, x.joined_at, x.last_read_at, s.last_read_at as shared_read_at
          from public.friend_chat_members x left join public.friend_chat_state s on s.user_id = x.user_id
         where x.chat_id = p_chat and x.user_id <> v_uid
    )
    select m.id, m.user_id, m.kind, m.body, m.media_path, m.duration_ms, m.created_at, m.edited_at, m.deleted_at is not null,
           m.chat_id is null,
           (select coalesce(jsonb_agg(jsonb_build_object('user_id', mp.id, 'name', mp.name)), '[]'::jsonb)
              from public.profiles mp where mp.id = any (m.mentions)),
           p.name, public.current_tier(m.user_id), coalesce(p.is_admin, false),
           m.reply_to_id, r.user_id, rp.name, left(r.body, 120), r.kind,
           -- A message sent to all friends collects reactions from people outside this chat.
           coalesce((select jsonb_agg(jsonb_build_object('user_id', x.user_id, 'name', xp.name, 'emoji', x.emoji) order by x.created_at)
                       from public.friend_message_reactions x join public.profiles xp on xp.id = x.user_id
                      where x.message_id = m.id
                        and (not v_direct or x.user_id = v_uid or x.user_id in (select o.user_id from others o))), '[]'::jsonb),
           case when m.user_id = v_uid then (select count(*)::integer from others o
                 where o.joined_at <= m.created_at
                   and (o.last_read_at >= m.created_at or (m.chat_id is null and o.shared_read_at >= m.created_at))) else 0 end,
           case when m.user_id = v_uid then (select count(*)::integer from others o where o.joined_at <= m.created_at) else 0 end
      from page m
      join public.profiles p on p.id = m.user_id
      left join public.friend_messages r
             on r.id = m.reply_to_id and r.deleted_at is null and public.can_see_friend_message(r.chat_id, r.user_id, r.created_at)
      left join public.profiles rp on rp.id = r.user_id
     order by m.created_at desc, m.id;
end $$;

create or replace function public.friend_chat_people(p_chat uuid)
returns table (user_id uuid, name text, tier text, is_admin boolean, is_group_admin boolean)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select p.id, p.name, public.current_tier(p.id), coalesce(p.is_admin, false), m.is_admin
      from public.friend_chat_members m join public.profiles p on p.id = m.user_id
     where m.chat_id = p_chat and public.in_friend_chat(p_chat, auth.uid())
     order by p.id <> auth.uid(), m.is_admin desc, lower(p.name);
$$;

-- ── Writing ────────────────────────────────────────────────────────────────

create or replace function public.send_chat_message(
    p_chat uuid, p_kind text, p_body text default null, p_media_path text default null,
    p_duration_ms integer default null, p_reply_to uuid default null, p_mentions uuid[] default null)
returns uuid
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid  uuid := public.friend_chat_caller(p_chat);
    v_body text := nullif(btrim(coalesce(p_body, '')), '');
    v_id   uuid;
begin
    if p_kind not in ('text', 'image', 'voice') then
        raise exception 'friends: that can''t be sent' using errcode = 'check_violation';
    end if;
    if exists (select 1 from public.chat_mutes where user_id = v_uid and muted_until > now()) then
        raise exception 'friends: an admin has paused your messages for now' using errcode = 'check_violation';
    end if;
    if length(v_body) > 4000 then
        raise exception 'friends: that message is too long' using errcode = 'check_violation';
    end if;
    perform public.friends_check_words(v_body);
    if p_media_path is not null and split_part(p_media_path, '/', 1) <> v_uid::text then
        raise exception 'friends: that file isn''t yours' using errcode = 'check_violation';
    end if;
    if p_reply_to is not null and not exists (
        select 1 from public.friend_chat_visible(p_chat, v_uid) m where m.id = p_reply_to and m.deleted_at is null and m.kind <> 'system') then
        raise exception 'friends: that message is gone, so it can''t be answered' using errcode = 'check_violation';
    end if;
    if (select count(*) from public.friend_messages where user_id = v_uid and kind <> 'system' and created_at > now() - interval '30 seconds') >= 15 then
        raise exception 'friends: you''re sending too quickly, wait a moment' using errcode = 'check_violation';
    end if;

    insert into public.friend_messages (chat_id, user_id, kind, body, media_path, duration_ms, reply_to_id, created_at, mentions)
    values (p_chat, v_uid, p_kind, v_body, case when p_kind <> 'text' then p_media_path end,
            case when p_kind = 'voice' then p_duration_ms end, p_reply_to, clock_timestamp(),
            -- Only members of a group can be tagged.
            coalesce((select array_agg(x.user_id) from public.friend_chat_members x join public.friend_chats c on c.id = x.chat_id
                       where x.chat_id = p_chat and c.kind = 'group' and x.user_id <> v_uid and x.user_id = any (p_mentions)), '{}'))
    returning id into v_id;

    -- Sending means you have read what is above.
    update public.friend_chat_members set last_read_at = greatest(last_read_at, clock_timestamp()), typing_at = null
     where chat_id = p_chat and user_id = v_uid;
    perform public.notify_friend_chat(v_id);
    return v_id;
end $$;

-- p_upto: the newest message on screen, so one that lands meanwhile stays unread.
create or replace function public.mark_chat_read(p_chat uuid, p_upto timestamptz)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare v_uid uuid := public.friend_chat_caller(p_chat);
begin
    update public.friend_chat_members set last_read_at = least(p_upto, clock_timestamp())
     where chat_id = p_chat and user_id = v_uid and last_read_at < least(p_upto, clock_timestamp());
    update public.notifications set is_read = true
     where user_id = v_uid and not is_read and action_type = 'chat' and action_data->>'tag' = 'friends_chat'
       and action_data->>'chat_id' = p_chat::text;
end $$;

create or replace function public.chat_typing(p_chat uuid)
returns void
language sql security definer set search_path to 'public', 'pg_temp' as $$
    update public.friend_chat_members set typing_at = now()
     where chat_id = p_chat and user_id = public.friend_chat_caller(p_chat);
$$;

-- Null or 0 hours turns alerts back on.
create or replace function public.set_chat_mute(p_chat uuid, p_hours integer)
returns timestamptz
language sql security definer set search_path to 'public', 'pg_temp' as $$
    update public.friend_chat_members
       set muted_until = case when p_hours > 0 then now() + make_interval(hours => least(p_hours, 87600)) end
     where chat_id = p_chat and user_id = public.friend_chat_caller(p_chat)
    returning muted_until;
$$;

-- ── Groups ─────────────────────────────────────────────────────────────────

-- The caller's id, or an error unless they are an admin of this group. Locks the
-- group, so two changes at once cannot pass the size limit.
create or replace function public.friend_group_admin(p_chat uuid)
returns uuid
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare v_uid uuid := public.friend_chat_caller(p_chat);
begin
    perform 1 from public.friend_chats where id = p_chat and kind = 'group' for update;
    if not found or not exists (select 1 from public.friend_chat_members where chat_id = p_chat and user_id = v_uid and is_admin) then
        raise exception 'friends: only a group admin can do that' using errcode = 'check_violation';
    end if;
    return v_uid;
end $$;

create or replace function public.friend_group_event(p_chat uuid, p_by uuid, p_what text, p_people uuid[] default '{}')
returns uuid
language sql security definer set search_path to 'public', 'pg_temp' as $$
    -- clock_timestamp: never before the join time of someone added in the same call.
    insert into public.friend_messages (chat_id, user_id, kind, body, mentions, created_at)
    values (p_chat, p_by, 'system', p_what, p_people, clock_timestamp()) returning id;
$$;

create or replace function public.add_to_friend_group(p_chat uuid, p_users uuid[])
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid uuid := public.friend_group_admin(p_chat);
    v_new uuid[];
begin
    if exists (select 1 from unnest(p_users) u where u not in (select friend_id from public.friends_of(v_uid))) then
        raise exception 'friends: you can only add your own friends' using errcode = 'check_violation';
    end if;
    with added as (
        insert into public.friend_chat_members (chat_id, user_id) select p_chat, u from (select distinct unnest(p_users) u) d
        on conflict do nothing returning user_id)
    select array_agg(user_id) into v_new from added;
    if (select count(*) from public.friend_chat_members where chat_id = p_chat) > 50 then
        raise exception 'friends: a group can have up to 50 people' using errcode = 'check_violation';
    end if;
    if v_new is not null then
        perform public.notify_friend_chat(public.friend_group_event(p_chat, v_uid, 'added', v_new));
    end if;
end $$;

create or replace function public.create_friend_group(p_name text, p_users uuid[])
returns uuid
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid  uuid := public.friends_member();
    v_name text := btrim(coalesce(p_name, ''));
    v_id   uuid;
begin
    if exists (select 1 from public.chat_mutes where user_id = v_uid and muted_until > now()) then
        raise exception 'friends: an admin has paused your messages for now' using errcode = 'check_violation';
    end if;
    if length(v_name) not between 1 and 40 then
        raise exception 'friends: give the group a name of up to 40 letters' using errcode = 'check_violation';
    end if;
    perform public.friends_check_words(v_name);
    if coalesce(cardinality(p_users), 0) = 0 then
        raise exception 'friends: pick at least one friend' using errcode = 'check_violation';
    end if;
    if (select count(*) from public.friend_chats where created_by = v_uid and created_at > now() - interval '1 day') >= 10 then
        raise exception 'friends: that''s a lot of groups for one day. Try again tomorrow' using errcode = 'check_violation';
    end if;
    insert into public.friend_chats (kind, name, created_by) values ('group', v_name, v_uid) returning id into v_id;
    insert into public.friend_chat_members (chat_id, user_id, is_admin) values (v_id, v_uid, true);
    perform public.friend_group_event(v_id, v_uid, 'created');
    perform public.add_to_friend_group(v_id, p_users);
    return v_id;
end $$;

create or replace function public.rename_friend_group(p_chat uuid, p_name text)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid  uuid := public.friend_group_admin(p_chat);
    v_name text := btrim(coalesce(p_name, ''));
begin
    if length(v_name) not between 1 and 40 then
        raise exception 'friends: give the group a name of up to 40 letters' using errcode = 'check_violation';
    end if;
    perform public.friends_check_words(v_name);
    update public.friend_chats set name = v_name where id = p_chat and name <> v_name;
    if found then perform public.friend_group_event(p_chat, v_uid, 'renamed:' || v_name); end if;
end $$;

create or replace function public.make_friend_group_admin(p_chat uuid, p_user uuid)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare v_uid uuid := public.friend_group_admin(p_chat);
begin
    update public.friend_chat_members set is_admin = true where chat_id = p_chat and user_id = p_user and not is_admin;
    if found then perform public.friend_group_event(p_chat, v_uid, 'admin', array[p_user]); end if;
end $$;

-- Takes someone out, or leaves when p_user is the caller.
create or replace function public.leave_friend_group(p_chat uuid, p_user uuid default null)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid uuid := public.friend_chat_caller(p_chat);
    v_out uuid := coalesce(p_user, v_uid);
begin
    if not exists (select 1 from public.friend_chats where id = p_chat and kind = 'group') then
        raise exception 'friends: that isn''t a group' using errcode = 'check_violation';
    end if;
    if v_out <> v_uid then perform public.friend_group_admin(p_chat); end if;
    if not exists (select 1 from public.friend_chat_members where chat_id = p_chat and user_id = v_out) then return; end if;
    perform public.friend_group_event(p_chat, v_uid, case when v_out = v_uid then 'left' else 'removed' end,
                                      case when v_out = v_uid then '{}'::uuid[] else array[v_out] end);
    delete from public.friend_chat_members where chat_id = p_chat and user_id = v_out;
    delete from public.notifications where user_id = v_out and action_type = 'chat' and action_data->>'chat_id' = p_chat::text;
end $$;

-- ── The 20261224000020 functions, now that some messages belong to a chat ──

alter policy friend_messages_select on public.friend_messages
    using (public.can_see_friend_message(chat_id, user_id, created_at));

create policy friend_chat_members_select on public.friend_chat_members for select to authenticated
    using (public.in_friend_chat(chat_id, (select auth.uid())));

create or replace function public.can_see_friend_media(p_path text)
returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select split_part(p_path, '/', 1) = auth.uid()::text
        or exists (select 1 from public.friend_messages m
                    where m.media_path = p_path and m.deleted_at is null
                      and public.can_see_friend_message(m.chat_id, m.user_id, m.created_at))
        or (public.is_admin() and exists (select 1 from public.friend_message_reports r where r.media_path = p_path));
$$;

-- 2.1.5 only. The shared chat, plus one 'chat' line for the newest unread message
-- of each chat, so people there know to update.
create or replace function public.friend_feed(p_before timestamptz default null, p_limit integer default 50, p_id uuid default null)
returns table (id uuid, user_id uuid, kind text, body text, media_path text, duration_ms integer,
               created_at timestamptz, edited_at timestamptz, is_deleted boolean,
               author_name text, author_tier text, author_is_admin boolean,
               reply_to_id uuid, reply_user_id uuid, reply_author_name text, reply_body text, reply_kind text,
               reactions jsonb, read_count integer, friend_count integer)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    with circle as (
        select auth.uid() as uid, '-infinity'::timestamptz as since where auth.uid() is not null
        union all
        select f.friend_id, f.since from public.friends_of(auth.uid()) f
    ),
    page as (
        select m.* from public.friend_messages m join circle c on c.uid = m.user_id and m.created_at >= c.since
         where m.chat_id is null
           and (p_id is null or m.id = p_id) and (p_before is null or m.created_at < p_before)
         order by m.created_at desc, m.id
         limit least(greatest(coalesce(p_limit, 50), 1), 100)
    ),
    newer as (
        select n.* from public.friend_chat_members me
         cross join lateral (
             select v.* from public.friend_messages v
              where v.chat_id = me.chat_id and v.kind <> 'system' and v.deleted_at is null
                and public.can_see_friend_message(v.chat_id, v.user_id, v.created_at)
                and case when p_id is null then v.user_id <> me.user_id and v.created_at > me.last_read_at else v.id = p_id end
              order by v.created_at desc limit 1) n
         where me.user_id = auth.uid() and p_before is null
           -- An older line would make 2.1.5 page back from the wrong place.
           and (p_id is not null or n.created_at > coalesce((select min(x.created_at) from page x), '-infinity'))
    ),
    shown as (
        select * from page
        union all
        select * from newer
    )
    select m.id, m.user_id, case when m.chat_id is null or m.user_id = auth.uid() then m.kind else 'chat' end,
           case when m.chat_id is null or m.user_id = auth.uid() then m.body end,
           case when m.chat_id is null or m.user_id = auth.uid() then m.media_path end,
           case when m.chat_id is null or m.user_id = auth.uid() then m.duration_ms end,
           m.created_at, m.edited_at, m.deleted_at is not null,
           p.name, public.current_tier(m.user_id), coalesce(p.is_admin, false),
           case when m.chat_id is null then m.reply_to_id end, r.user_id, rp.name, left(r.body, 120), r.kind,
           case when m.chat_id is null then
           coalesce((select jsonb_agg(jsonb_build_object('user_id', x.user_id, 'name', xp.name, 'emoji', x.emoji) order by x.created_at)
                       from public.friend_message_reactions x join public.profiles xp on xp.id = x.user_id
                      where x.message_id = m.id), '[]'::jsonb) else '[]'::jsonb end,
           -- Only the author sees who has read it, here or in their one-to-one chat.
           case when m.user_id = auth.uid() and m.chat_id is null then (
               select count(*)::integer from circle c where c.uid <> auth.uid() and c.since <= m.created_at
                  and public.friend_has_read_post(c.uid, m.user_id, m.created_at)) else 0 end,
           case when m.user_id = auth.uid() and m.chat_id is null then (
               select count(*)::integer from circle c where c.uid <> auth.uid() and c.since <= m.created_at) else 0 end
      from shown m
      join public.profiles p on p.id = m.user_id
      left join public.friend_messages r
             on r.id = m.reply_to_id and m.chat_id is null and r.deleted_at is null
            and public.can_see_friend_message(r.chat_id, r.user_id, r.created_at)
      left join public.profiles rp on rp.id = r.user_id
     order by m.created_at desc, m.id;
$$;

create or replace function public.friend_message_reads(p_message uuid)
returns table (user_id uuid, name text, has_read boolean)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select p.id, p.name, w.has_read
      from public.friend_messages m
      cross join lateral (
          select f.friend_id as uid, public.friend_has_read_post(f.friend_id, m.user_id, m.created_at) as has_read
            from public.friends_of(m.user_id) f where m.chat_id is null and f.since <= m.created_at
          union all
          select x.user_id, x.last_read_at >= m.created_at from public.friend_chat_members x
           where x.chat_id = m.chat_id and x.user_id <> m.user_id and x.joined_at <= m.created_at) w
      join public.profiles p on p.id = w.uid
     where m.id = p_message and m.user_id = auth.uid()
     order by 3 desc, lower(p.name);
$$;

-- 2.1.5 only.
create or replace function public.friend_chat_summary()
returns table (friends integer, unread integer, requests integer, muted_until timestamptz)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select (select count(*)::integer from public.friends_of(auth.uid())),
           (select count(*)::integer from public.friends_of(auth.uid()) f
              join public.friend_messages m on m.chat_id is null and m.user_id = f.friend_id and m.created_at >= f.since and m.deleted_at is null
             where m.created_at > coalesce((select s.last_read_at from public.friend_chat_state s where s.user_id = auth.uid()), '-infinity')),
           (select count(*)::integer from public.friendships q where q.addressee_id = auth.uid() and q.status = 'pending'),
           (select s.muted_until from public.friend_chat_state s where s.user_id = auth.uid() and s.muted_until > now());
$$;

-- 2.1.5 only: sends to all friends, unless it answers a message from a chat.
create or replace function public.send_friend_message(
    p_kind text, p_body text default null, p_media_path text default null,
    p_duration_ms integer default null, p_reply_to uuid default null)
returns uuid
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid  uuid := public.friends_member();
    v_body text := nullif(btrim(coalesce(p_body, '')), '');
    v_chat uuid;
    v_id   uuid;
begin
    select chat_id into v_chat from public.friend_messages where id = p_reply_to;
    if v_chat is not null then
        return public.send_chat_message(v_chat, p_kind, p_body, p_media_path, p_duration_ms, p_reply_to);
    end if;
    if p_kind not in ('text', 'image', 'voice') then
        raise exception 'friends: that can''t be sent' using errcode = 'check_violation';
    end if;
    if exists (select 1 from public.chat_mutes where user_id = v_uid and muted_until > now()) then
        raise exception 'friends: an admin has paused your messages for now' using errcode = 'check_violation';
    end if;
    if not exists (select 1 from public.friends_of(v_uid)) then
        raise exception 'friends: add a friend first' using errcode = 'check_violation';
    end if;
    if length(v_body) > 4000 then
        raise exception 'friends: that message is too long' using errcode = 'check_violation';
    end if;
    perform public.friends_check_words(v_body);
    if p_media_path is not null and split_part(p_media_path, '/', 1) <> v_uid::text then
        raise exception 'friends: that file isn''t yours' using errcode = 'check_violation';
    end if;
    if p_reply_to is not null and not exists (
        select 1 from public.friend_messages m
         where m.id = p_reply_to and m.deleted_at is null and public.can_see_friend_post(m.user_id, m.created_at)) then
        raise exception 'friends: that message is gone, so it can''t be answered' using errcode = 'check_violation';
    end if;
    if (select count(*) from public.friend_messages where user_id = v_uid and kind <> 'system' and created_at > now() - interval '30 seconds') >= 15 then
        raise exception 'friends: you''re sending too quickly, wait a moment' using errcode = 'check_violation';
    end if;

    insert into public.friend_messages (user_id, kind, body, media_path, duration_ms, reply_to_id)
    values (v_uid, p_kind, v_body, case when p_kind <> 'text' then p_media_path end,
            case when p_kind = 'voice' then p_duration_ms end, p_reply_to)
    returning id into v_id;

    -- Sending means you have read what is above.
    insert into public.friend_chat_state (user_id, last_read_at) values (v_uid, now())
    on conflict (user_id) do update set last_read_at = now(), typing_at = null;
    perform public.notify_friend_chat(v_id);
    return v_id;
end $$;

create or replace function public.edit_friend_message(p_message uuid, p_body text)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
    if btrim(coalesce(p_body, '')) = '' then
        raise exception 'friends: message cannot be empty' using errcode = 'check_violation';
    end if;
    perform public.friends_check_words(p_body);
    update public.friend_messages set body = btrim(p_body), edited_at = now(), touched_at = now()
     where id = p_message and user_id = public.friends_member() and kind = 'text' and deleted_at is null
       and (chat_id is null or public.in_friend_chat(chat_id, user_id))
       and created_at > now() - interval '15 minutes';
    if not found then
        raise exception 'friends: messages can be edited for 15 minutes' using errcode = 'check_violation';
    end if;
end $$;

-- "Delete for everyone": my own message, any in a group I run, or a reported one
-- for an app admin.
create or replace function public.delete_friend_message(p_message uuid)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
    update public.friend_messages
       set deleted_at = now(), touched_at = now(), body = null, media_path = null, duration_ms = null, mentions = '{}'
     where id = p_message and deleted_at is null and kind <> 'system'
       and (user_id = auth.uid()
            or exists (select 1 from public.friend_chat_members g join public.friend_chats c on c.id = g.chat_id and c.kind = 'group'
                        where g.chat_id = friend_messages.chat_id and g.user_id = auth.uid() and g.is_admin)
            or (public.is_admin() and exists (select 1 from public.friend_message_reports r where r.message_id = p_message)));
    if not found then
        raise exception 'friends: that message can''t be deleted' using errcode = 'check_violation';
    end if;
    delete from public.friend_message_reactions where message_id = p_message;
    delete from public.notifications where action_type = 'chat' and action_data->>'message_id' = p_message::text
       and action_data->>'tag' = 'friends_chat';
end $$;

create or replace function public.react_friend_message(p_message uuid, p_emoji text)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare v_uid uuid := public.friends_member();
begin
    if not exists (select 1 from public.friend_messages m where m.id = p_message and m.deleted_at is null and m.kind <> 'system'
                      and public.can_see_friend_message(m.chat_id, m.user_id, m.created_at)) then
        raise exception 'friends: that message is gone' using errcode = 'check_violation';
    end if;
    if p_emoji is null then
        delete from public.friend_message_reactions where message_id = p_message and user_id = v_uid;
    else
        insert into public.friend_message_reactions (message_id, user_id, emoji) values (p_message, v_uid, p_emoji)
        on conflict (message_id, user_id) do update set emoji = excluded.emoji, created_at = now();
    end if;
    update public.friend_messages set touched_at = now() where id = p_message;
end $$;

-- 2.1.5 only: it knows one mute, so it covers every chat.
create or replace function public.mute_friend_chat(p_hours integer)
returns timestamptz
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid   uuid := public.friends_member();
    v_until timestamptz := case when p_hours > 0 then now() + make_interval(hours => least(p_hours, 87600)) end;
begin
    insert into public.friend_chat_state (user_id, last_read_at, muted_until) values (v_uid, '-infinity', v_until)
    on conflict (user_id) do update set muted_until = excluded.muted_until;
    update public.friend_chat_members set muted_until = v_until where user_id = v_uid;
    return v_until;
end $$;

create or replace function public.report_friend_message(p_message uuid, p_reason text default null)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid uuid := public.friends_member();
    v_msg public.friend_messages;
begin
    select * into v_msg from public.friend_messages m
     where m.id = p_message and m.user_id <> v_uid and m.deleted_at is null and m.kind <> 'system'
       and public.can_see_friend_message(m.chat_id, m.user_id, m.created_at);
    if not found then
        raise exception 'friends: that message is gone' using errcode = 'check_violation';
    end if;
    insert into public.friend_message_reports (reporter_id, reported_id, message_id, reason, body, media_path)
    values (v_uid, v_msg.user_id, v_msg.id, left(nullif(btrim(p_reason), ''), 500), v_msg.body, v_msg.media_path)
    on conflict (message_id, reporter_id) do nothing;
    if not found then return; end if;
    insert into public.notifications (user_id, title, body, is_read, action_type, action_data)
    select a.id, 'Friends chat report: ' || coalesce(t.name, 'a user'),
           coalesce(nullif(btrim(p_reason), ''), 'No reason given') || coalesce(' · "' || left(v_msg.body, 100) || '"', ''),
           false, 'user_report', jsonb_build_object('reported_id', v_msg.user_id, 'message_id', v_msg.id)
      from public.profiles a, public.profiles t
     where a.is_admin and t.id = v_msg.user_id;
end $$;

-- ── Abusive words in Titans Room ───────────────────────────────────────────
-- Its own trigger, so chat_before_insert() and edit_chat_message() stay as they
-- are. It covers new messages and edits, for admins too.
create or replace function public.chat_check_words()
returns trigger
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
    if public.chat_has_blocked_word(new.body) then
        raise exception 'chat: that has a word our chat rules don''t allow. Please change it' using errcode = 'check_violation';
    end if;
    return new;
end $$;
create or replace trigger trg_chat_check_words before insert or update of body on public.chat_messages
    for each row execute function public.chat_check_words();

-- ── Grants and realtime ────────────────────────────────────────────────────
revoke all on function public.chat_has_blocked_word(text), public.in_friend_chat(uuid, uuid), public.friend_chat_visible(uuid, uuid),
    public.friend_chat_caller(uuid), public.friends_check_words(text), public.ensure_direct_chat(uuid, uuid),
    public.friendship_makes_chat(), public.friend_group_after_leave(), public.notify_friend_chat(uuid),
    public.friend_group_admin(uuid), public.friend_group_event(uuid, uuid, text, uuid[]), public.friend_has_read_post(uuid, uuid, timestamptz),
    public.chat_check_words() from public, anon, authenticated;
-- Row security runs as the reader.
grant execute on function public.in_friend_chat(uuid, uuid) to authenticated;

do $$
declare f text;
begin
    foreach f in array array[
        'can_see_friend_message(uuid, uuid, timestamptz)', 'my_friend_chats()', 'friend_chats_badge()',
        'friend_chat_feed(uuid, timestamptz, integer, uuid)', 'friend_chat_people(uuid)',
        'send_chat_message(uuid, text, text, text, integer, uuid, uuid[])', 'mark_chat_read(uuid, timestamptz)',
        'chat_typing(uuid)', 'set_chat_mute(uuid, integer)', 'create_friend_group(text, uuid[])',
        'add_to_friend_group(uuid, uuid[])', 'rename_friend_group(uuid, text)', 'make_friend_group_admin(uuid, uuid)',
        'leave_friend_group(uuid, uuid)'] loop
        execute format('revoke all on function public.%s from public, anon', f);
        execute format('grant execute on function public.%s to authenticated', f);
    end loop;
end $$;

do $$
begin
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'friend_chat_members') then
        -- Realtime leaves out columns the reader has no grant on, so muted_until stays private.
        alter publication supabase_realtime add table public.friend_chat_members;
    end if;
end $$;
