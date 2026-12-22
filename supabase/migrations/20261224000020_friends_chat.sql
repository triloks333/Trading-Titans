-- Friends chat, reports, and @friends in Titans Room.
--
-- ── WHO SEES A MESSAGE ─────────────────────────────────────────────────────
-- Friendships differ per person, so there is no single group. The rule is:
-- you see your own messages and your friends' messages, from the moment you
-- became friends until you stop being friends. A reply that quotes someone you
-- are not friends with shows the reply but not the quoted words.
--
-- Clients can only SELECT friend_messages (for realtime) and friend_chat_state.
-- Every write goes through a function here.

create table if not exists public.friend_messages (
    id          uuid primary key default gen_random_uuid(),
    user_id     uuid not null references public.profiles (id) on delete cascade,
    kind        text not null default 'text' check (kind in ('text', 'image', 'voice')),
    body        text check (length(body) <= 4000),
    media_path  text,
    duration_ms integer check (duration_ms between 1 and 300000),
    reply_to_id uuid references public.friend_messages (id) on delete set null,
    created_at  timestamptz not null default now(),
    edited_at   timestamptz,
    deleted_at  timestamptz,
    -- Moves when a reaction changes, so open chats hear about it.
    touched_at  timestamptz not null default now(),
    check (deleted_at is not null or case kind
        when 'text' then btrim(coalesce(body, '')) <> ''
        when 'image' then media_path is not null
        else media_path is not null and duration_ms is not null end)
);
create index if not exists friend_messages_author_idx on public.friend_messages (user_id, created_at desc);
create index if not exists friend_messages_media_idx on public.friend_messages (media_path) where media_path is not null;
create index if not exists friend_messages_reply_idx on public.friend_messages (reply_to_id) where reply_to_id is not null;

create table if not exists public.friend_message_reactions (
    message_id uuid not null references public.friend_messages (id) on delete cascade,
    user_id    uuid not null references public.profiles (id) on delete cascade,
    emoji      text not null check (emoji in ('👍', '❤️', '😂', '😮', '😢', '🙏', '🔥', '🚀')),
    created_at timestamptz not null default now(),
    primary key (message_id, user_id)
);
create index if not exists friend_message_reactions_user_idx on public.friend_message_reactions (user_id);

-- One row per person: how far they have read, when they last typed, their mute.
create table if not exists public.friend_chat_state (
    user_id      uuid primary key references public.profiles (id) on delete cascade,
    last_read_at timestamptz not null default now(),
    typing_at    timestamptz,
    muted_until  timestamptz
);

-- Keeps a copy of what was reported, so deleting the message cannot hide it.
create table if not exists public.friend_message_reports (
    id          uuid primary key default gen_random_uuid(),
    reporter_id uuid references public.profiles (id) on delete set null,
    reported_id uuid not null references public.profiles (id) on delete cascade,
    message_id  uuid references public.friend_messages (id) on delete set null,
    reason      text,
    body        text,
    media_path  text,
    created_at  timestamptz not null default now(),
    unique (message_id, reporter_id)
);
create index if not exists friend_message_reports_reported_idx on public.friend_message_reports (reported_id, created_at desc);
create index if not exists friend_message_reports_reporter_idx on public.friend_message_reports (reporter_id);

alter table public.friend_messages enable row level security;
alter table public.friend_message_reactions enable row level security;
alter table public.friend_chat_state enable row level security;
alter table public.friend_message_reports enable row level security;
revoke all on public.friend_messages, public.friend_message_reactions, public.friend_chat_state, public.friend_message_reports
    from anon, authenticated;
grant select on public.friend_messages, public.friend_message_reports to authenticated;
-- Not muted_until: whether someone muted the chat is their business.
grant select (user_id, last_read_at, typing_at) on public.friend_chat_state to authenticated;

-- ── Visibility ─────────────────────────────────────────────────────────────

-- Whether the caller may see something p_author posted at p_at.
create or replace function public.can_see_friend_post(p_author uuid, p_at timestamptz)
returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select p_author = auth.uid()
        or exists (select 1 from public.friendships f
                    where f.status = 'accepted' and f.accepted_at <= p_at
                      and ((f.requester_id = auth.uid() and f.addressee_id = p_author)
                        or (f.requester_id = p_author and f.addressee_id = auth.uid())));
$$;

drop policy if exists friend_messages_select on public.friend_messages;
create policy friend_messages_select on public.friend_messages for select to authenticated
    using (public.can_see_friend_post(user_id, created_at));
drop policy if exists friend_chat_state_select on public.friend_chat_state;
create policy friend_chat_state_select on public.friend_chat_state for select to authenticated
    using (public.can_see_friend_post(user_id, now()));
drop policy if exists friend_message_reports_admin on public.friend_message_reports;
create policy friend_message_reports_admin on public.friend_message_reports for select to authenticated using (public.is_admin());

-- Photos and voice messages. Private, unlike chat-media, which any signed-in
-- user can read.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('friend-media', 'friend-media', false, 5242880,
        array['image/jpeg', 'image/png', 'image/webp', 'audio/aac', 'audio/mp4', 'audio/m4a', 'audio/x-m4a'])
on conflict (id) do nothing;

create or replace function public.can_see_friend_media(p_path text)
returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select split_part(p_path, '/', 1) = auth.uid()::text
        or exists (select 1 from public.friend_messages m
                    where m.media_path = p_path and m.deleted_at is null
                      and public.can_see_friend_post(m.user_id, m.created_at))
        or (public.is_admin() and exists (select 1 from public.friend_message_reports r where r.media_path = p_path));
$$;

drop policy if exists friend_media_insert on storage.objects;
create policy friend_media_insert on storage.objects for insert to authenticated
    with check (bucket_id = 'friend-media' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists friend_media_select on storage.objects;
create policy friend_media_select on storage.objects for select to authenticated
    using (bucket_id = 'friend-media' and public.can_see_friend_media(name));

-- ── Reading ────────────────────────────────────────────────────────────────

-- A page of the chat, newest first, or one message when p_id is given.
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
         where (p_id is null or m.id = p_id) and (p_before is null or m.created_at < p_before)
         order by m.created_at desc, m.id
         limit least(greatest(coalesce(p_limit, 50), 1), 100)
    )
    select m.id, m.user_id, m.kind, m.body, m.media_path, m.duration_ms, m.created_at, m.edited_at, m.deleted_at is not null,
           p.name, public.current_tier(m.user_id), coalesce(p.is_admin, false),
           m.reply_to_id, r.user_id, rp.name, left(r.body, 120), r.kind,
           coalesce((select jsonb_agg(jsonb_build_object('user_id', x.user_id, 'name', xp.name, 'emoji', x.emoji) order by x.created_at)
                       from public.friend_message_reactions x join public.profiles xp on xp.id = x.user_id
                      where x.message_id = m.id), '[]'::jsonb),
           -- Only the author sees who has read it.
           case when m.user_id = auth.uid() then (
               select count(*)::integer from circle c join public.friend_chat_state s on s.user_id = c.uid
                where c.uid <> auth.uid() and c.since <= m.created_at and s.last_read_at >= m.created_at) else 0 end,
           case when m.user_id = auth.uid() then (
               select count(*)::integer from circle c where c.uid <> auth.uid() and c.since <= m.created_at) else 0 end
      from page m
      join public.profiles p on p.id = m.user_id
      left join public.friend_messages r
             on r.id = m.reply_to_id and r.deleted_at is null and public.can_see_friend_post(r.user_id, r.created_at)
      left join public.profiles rp on rp.id = r.user_id
     order by m.created_at desc, m.id;
$$;

-- "Message info": who among my friends has read my message.
create or replace function public.friend_message_reads(p_message uuid)
returns table (user_id uuid, name text, has_read boolean)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select p.id, p.name, coalesce(s.last_read_at >= m.created_at, false)
      from public.friend_messages m
      cross join lateral public.friends_of(m.user_id) f
      join public.profiles p on p.id = f.friend_id
      left join public.friend_chat_state s on s.user_id = p.id
     where m.id = p_message and m.user_id = auth.uid() and f.since <= m.created_at
     order by 3 desc, lower(p.name);
$$;

-- What the tab needs before it opens.
create or replace function public.friend_chat_summary()
returns table (friends integer, unread integer, requests integer, muted_until timestamptz)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select (select count(*)::integer from public.friends_of(auth.uid())),
           (select count(*)::integer from public.friends_of(auth.uid()) f
              join public.friend_messages m on m.user_id = f.friend_id and m.created_at >= f.since and m.deleted_at is null
             where m.created_at > coalesce((select s.last_read_at from public.friend_chat_state s where s.user_id = auth.uid()), '-infinity')),
           (select count(*)::integer from public.friendships q where q.addressee_id = auth.uid() and q.status = 'pending'),
           (select s.muted_until from public.friend_chat_state s where s.user_id = auth.uid() and s.muted_until > now());
$$;

-- ── Writing ────────────────────────────────────────────────────────────────

create or replace function public.send_friend_message(
    p_kind text, p_body text default null, p_media_path text default null,
    p_duration_ms integer default null, p_reply_to uuid default null)
returns uuid
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid     uuid := public.friends_member();
    v_body    text := nullif(btrim(coalesce(p_body, '')), '');
    v_name    text;
    v_preview text;
    v_id      uuid;
begin
    if exists (select 1 from public.chat_mutes where user_id = v_uid and muted_until > now()) then
        raise exception 'friends: an admin has paused your messages for now' using errcode = 'check_violation';
    end if;
    if not exists (select 1 from public.friends_of(v_uid)) then
        raise exception 'friends: add a friend first' using errcode = 'check_violation';
    end if;
    if length(v_body) > 4000 then
        raise exception 'friends: that message is too long' using errcode = 'check_violation';
    end if;
    if p_media_path is not null and split_part(p_media_path, '/', 1) <> v_uid::text then
        raise exception 'friends: that file isn''t yours' using errcode = 'check_violation';
    end if;
    if p_reply_to is not null and not exists (
        select 1 from public.friend_messages m
         where m.id = p_reply_to and m.deleted_at is null and public.can_see_friend_post(m.user_id, m.created_at)) then
        raise exception 'friends: that message is gone, so it can''t be answered' using errcode = 'check_violation';
    end if;
    if (select count(*) from public.friend_messages where user_id = v_uid and created_at > now() - interval '30 seconds') >= 15 then
        raise exception 'friends: you''re sending too quickly, wait a moment' using errcode = 'check_violation';
    end if;

    insert into public.friend_messages (user_id, kind, body, media_path, duration_ms, reply_to_id)
    values (v_uid, p_kind, v_body, case when p_kind <> 'text' then p_media_path end,
            case when p_kind = 'voice' then p_duration_ms end, p_reply_to)
    returning id into v_id;

    -- Sending means you have read what is above.
    insert into public.friend_chat_state (user_id, last_read_at) values (v_uid, now())
    on conflict (user_id) do update set last_read_at = now(), typing_at = null;

    begin
        select coalesce(nullif(btrim(name), ''), 'A friend') into v_name from public.profiles where id = v_uid;
        v_preview := case p_kind when 'image' then '📷 ' || coalesce(v_body, 'Photo')
                                 when 'voice' then '🎤 Voice message'
                                 else left(v_body, 160) end;
        -- Every message alerts every friend, but the in-app list keeps only the
        -- newest line, so a busy chat does not bury order and price alerts.
        delete from public.notifications n
         using public.friends_of(v_uid) f
         where n.user_id = f.friend_id and n.action_type = 'chat' and n.action_data->>'tag' = 'friends_chat';
        -- action_type 'chat' keeps this on the chat sound and outside the daily push cap.
        insert into public.notifications (user_id, title, body, is_read, action_type, action_data)
        select f.friend_id, v_name || ' · Friends', v_preview, false, 'chat',
               jsonb_build_object('cta_route', 'friends_chat', 'cta_label', 'Open chat', 'tag', 'friends_chat',
                                  'message_id', v_id, 'author_id', v_uid, 'author_name', v_name)
          from public.friends_of(v_uid) f
          left join public.friend_chat_state s on s.user_id = f.friend_id
         where s.muted_until is null or s.muted_until < now();
    exception when others then
        raise warning 'send_friend_message alerts: %', sqlerrm;   -- the message itself must still go
    end;
    return v_id;
end $$;

create or replace function public.edit_friend_message(p_message uuid, p_body text)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
    if btrim(coalesce(p_body, '')) = '' then
        raise exception 'friends: message cannot be empty' using errcode = 'check_violation';
    end if;
    update public.friend_messages set body = btrim(p_body), edited_at = now(), touched_at = now()
     where id = p_message and user_id = public.friends_member() and kind = 'text' and deleted_at is null
       and created_at > now() - interval '15 minutes';
    if not found then
        raise exception 'friends: messages can be edited for 15 minutes' using errcode = 'check_violation';
    end if;
end $$;

-- "Delete for everyone": my own message, or any reported one for an admin.
create or replace function public.delete_friend_message(p_message uuid)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
    update public.friend_messages
       set deleted_at = now(), touched_at = now(), body = null, media_path = null, duration_ms = null
     where id = p_message and deleted_at is null
       and (user_id = auth.uid()
            or (public.is_admin() and exists (select 1 from public.friend_message_reports r where r.message_id = p_message)));
    if not found then
        raise exception 'friends: that message can''t be deleted' using errcode = 'check_violation';
    end if;
    delete from public.friend_message_reactions where message_id = p_message;
    delete from public.notifications where action_type = 'chat' and action_data->>'message_id' = p_message::text
       and action_data->>'tag' = 'friends_chat';
end $$;

-- One reaction per person, as in WhatsApp. Null takes it back.
create or replace function public.react_friend_message(p_message uuid, p_emoji text)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare v_uid uuid := public.friends_member();
begin
    if not exists (select 1 from public.friend_messages m where m.id = p_message and m.deleted_at is null
                      and public.can_see_friend_post(m.user_id, m.created_at)) then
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

-- p_upto: the newest message on screen, so one that lands meanwhile stays unread.
create or replace function public.mark_friend_chat_read(p_upto timestamptz)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare v_uid uuid := public.friends_member();
begin
    insert into public.friend_chat_state (user_id, last_read_at) values (v_uid, least(p_upto, now()))
    on conflict (user_id) do update set last_read_at = excluded.last_read_at
     where friend_chat_state.last_read_at < excluded.last_read_at;
    update public.notifications set is_read = true
     where user_id = v_uid and not is_read and action_type = 'chat' and action_data->>'tag' = 'friends_chat';
end $$;

create or replace function public.friend_chat_typing()
returns void
language sql security definer set search_path to 'public', 'pg_temp' as $$
    insert into public.friend_chat_state (user_id, last_read_at, typing_at) values (public.friends_member(), '-infinity', now())
    on conflict (user_id) do update set typing_at = now();
$$;

-- Null or 0 hours turns alerts back on.
create or replace function public.mute_friend_chat(p_hours integer)
returns timestamptz
language sql security definer set search_path to 'public', 'pg_temp' as $$
    insert into public.friend_chat_state (user_id, last_read_at, muted_until)
    values (public.friends_member(), '-infinity', case when p_hours > 0 then now() + make_interval(hours => least(p_hours, 87600)) end)
    on conflict (user_id) do update set muted_until = excluded.muted_until
    returning muted_until;
$$;

-- Reports a friends chat message. Admins get an alert. Reporting a person is
-- report_profile() in 20261224000000.
create or replace function public.report_friend_message(p_message uuid, p_reason text default null)
returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_uid uuid := public.friends_member();
    v_msg public.friend_messages;
begin
    select * into v_msg from public.friend_messages m
     where m.id = p_message and m.user_id <> v_uid and m.deleted_at is null
       and public.can_see_friend_post(m.user_id, m.created_at);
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

-- ── @friends in Titans Room ────────────────────────────────────────────────
-- notify_on_chat_message() as in 20261222090000, plus: @friends alerts the
-- author's friends, and nobody is alerted by someone they blocked.
create or replace function public.notify_on_chat_message()
returns trigger
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    v_author_name   text;
    v_is_admin      boolean := false;
    v_preview       text;
    v_is_everyone   boolean := false;
    v_action_route  text := null;
    v_reply_to      uuid := null;
    v_mentioned     uuid[] := '{}';
    v_friends       uuid[] := '{}';
begin
    if NEW.deleted_at is not null then
        return NEW;
    end if;

    select name, coalesce(is_admin, false)
      into v_author_name, v_is_admin
      from public.profiles
     where id = NEW.user_id;

    -- Only admins can alert everyone. \y is a word boundary; \b is a backspace here.
    v_is_everyone := coalesce(v_is_admin and NEW.body ~* '@everyone\y', false);

    if not v_is_everyone then
        if NEW.reply_to_id is not null then
            select user_id into v_reply_to
              from public.chat_messages
             where id = NEW.reply_to_id and deleted_at is null;
        end if;
        if NEW.body ~* '(^|[^[:alnum:]_])@friends\y' then
            select coalesce(array_agg(friend_id), '{}') into v_friends from public.friends_of(NEW.user_id);
        end if;
        v_mentioned := public.chat_mentioned_users(regexp_replace(NEW.body, '@friends\y', ' ', 'gi'));
        if v_reply_to is null and cardinality(v_mentioned) = 0 and cardinality(v_friends) = 0 then
            return NEW;
        end if;
    end if;

    -- Detect action route from explicit column or from message body if admin
    v_action_route := NEW.action_route;
    if v_action_route is null and v_is_admin and NEW.body is not null then
        if NEW.body ~* '/top-up|/topup' then
            v_action_route := '/top-up';
        elsif NEW.body ~* '/mentorship' then
            v_action_route := '/mentorship';
        elsif NEW.body ~* '/trade' then
            v_action_route := '/trade';
        elsif NEW.body ~* '/portfolio' then
            v_action_route := '/portfolio';
        elsif NEW.body ~* '/wallet' then
            v_action_route := '/wallet';
        elsif NEW.body ~* '/glossary' then
            v_action_route := '/glossary';
        elsif NEW.body ~* '/orders' then
            v_action_route := '/orders';
        elsif NEW.body ~* '/whatif' then
            v_action_route := '/whatif';
        elsif NEW.body ~* '/autopsy' then
            v_action_route := '/autopsy';
        elsif NEW.body ~* '/analytics' then
            v_action_route := '/analytics';
        elsif NEW.body ~* '/compete' then
            v_action_route := '/compete';
        end if;
    end if;

    if NEW.kind = 'image' then
        v_preview := '📷 Shared an image' || case when NEW.body is not null and btrim(NEW.body) <> '' then ': ' || NEW.body else '' end;
    elsif NEW.kind = 'voice' then
        v_preview := '🎤 Voice note';
    else
        v_preview := substring(coalesce(NEW.body, '') from 1 for 120);
    end if;

    -- One row per person: a reply that also mentions them is still one alert.
    -- A member who muted the room hears only @everyone.
    insert into public.notifications (user_id, title, body, action_type, action_data)
    select p.id,
           case when v_is_everyone then coalesce(v_author_name, 'Admin') || ' tagged @everyone'
                when p.id = v_reply_to then coalesce(v_author_name, 'Titan') || ' replied to you'
                when p.id = any (v_mentioned) then coalesce(v_author_name, 'Titan') || ' mentioned you'
                else coalesce(v_author_name, 'Titan') || ' tagged their friends' end,
           v_preview,
           'chat',
           jsonb_build_object(
               'cta_route', case when v_is_everyone then coalesce(v_action_route, '/chat') else '/chat' end,
               'action_route', v_action_route,
               'message_id', NEW.id,
               'author_name', v_author_name,
               'author_id', NEW.user_id,
               'is_everyone', v_is_everyone,
               'tag', case when v_is_everyone then '@everyone'
                           when p.id = v_reply_to then 'reply'
                           when p.id = any (v_mentioned) then 'mention'
                           else '@friends' end
           )
      from public.profiles p
     where p.id is distinct from NEW.user_id
       and (v_is_everyone
            or ((p.id = v_reply_to or p.id = any (v_mentioned) or p.id = any (v_friends))
                and (p.chat_muted_until is null or p.chat_muted_until < now())
                and not exists (select 1 from public.user_blocks b
                                 where b.blocker_id = p.id and b.blocked_id = NEW.user_id)));

    return NEW;
exception
    when others then
        -- Chat posting must never fail because a notification couldn't be created
        return NEW;
end;
$$;

-- ── Grants and realtime ────────────────────────────────────────────────────
do $$
declare f text;
begin
    foreach f in array array[
        'can_see_friend_post(uuid, timestamptz)', 'can_see_friend_media(text)',
        'friend_feed(timestamptz, integer, uuid)', 'friend_message_reads(uuid)', 'friend_chat_summary()',
        'send_friend_message(text, text, text, integer, uuid)', 'edit_friend_message(uuid, text)',
        'delete_friend_message(uuid)', 'react_friend_message(uuid, text)', 'mark_friend_chat_read(timestamptz)',
        'friend_chat_typing()', 'mute_friend_chat(integer)', 'report_friend_message(uuid, text)'] loop
        execute format('revoke all on function public.%s from public, anon', f);
        execute format('grant execute on function public.%s to authenticated', f);
    end loop;
end $$;

do $$
begin
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'friend_messages') then
        alter publication supabase_realtime add table public.friend_messages;
    end if;
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'friend_chat_state') then
        -- Realtime leaves out columns the reader has no grant on, so muted_until stays private.
        alter publication supabase_realtime add table public.friend_chat_state;
    end if;
end $$;
