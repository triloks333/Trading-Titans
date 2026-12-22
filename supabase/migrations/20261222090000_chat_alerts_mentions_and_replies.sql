-- Titans Room alerts: only the person who was @mentioned or replied to, plus an
-- admin's @everyone.
--
-- The blast to every member was already stopped on the server on 13 Dec 2026
-- (chat_push_everyone_only), but that also stopped personal @mentions, and the
-- room had no replies. This adds both.
--
-- NOT YET APPLIED to production. Apply it BEFORE releasing an app build that
-- reads the new chat_feed columns, or that build cannot load the room.
-- Safe for older builds: every column is added, none is changed.

-- 1. Replies ------------------------------------------------------------------
alter table public.chat_messages
    add column if not exists reply_to_id uuid references public.chat_messages (id) on delete set null;

create index if not exists chat_messages_reply_to_idx
    on public.chat_messages (reply_to_id) where reply_to_id is not null;

-- A removed original keeps reply_to_id but has no author or text, so the app can
-- say it was removed without showing what it said.
create or replace view public.chat_feed
  with (security_invoker = false) as
  select m.id,
         m.user_id,
         m.kind,
         m.body,
         m.media_path,
         m.duration_ms,
         m.created_at,
         p.name                          as author_name,
         public.current_tier(m.user_id)  as author_tier,
         coalesce(p.is_admin, false)     as author_is_admin,
         m.edited_at,
         m.action_route,
         m.reply_to_id,
         rp.name                         as reply_author_name,
         left(r.body, 120)               as reply_body,
         r.kind                          as reply_kind
    from public.chat_messages m
    join public.profiles p on p.id = m.user_id
    left join public.chat_messages r on r.id = m.reply_to_id and r.deleted_at is null
    left join public.profiles rp on rp.id = r.user_id
   where m.deleted_at is null;

revoke insert, update, delete on public.chat_feed from anon, authenticated;
revoke select on public.chat_feed from anon;
grant select on public.chat_feed to authenticated;

-- 2. Who a message mentions ---------------------------------------------------
-- Names contain spaces and are not unique (about 200 members are "Guest Titan"),
-- so: longest name first, whole names only, and a name shared by several people
-- counts only when exactly one of them has posted in the room. At most 5 people.
create or replace function public.chat_mentioned_users(p_body text)
returns uuid[]
language plpgsql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
    v_text text := lower(coalesce(p_body, ''));
    v_ids  uuid[] := '{}';
    v_id   uuid;
    v_re   text;
    r      record;
begin
    if position('@' in v_text) = 0 then
        return v_ids;
    end if;

    for r in
        select lower(btrim(p.name)) as nm, array_agg(p.id) as ids
          from public.profiles p
         where length(btrim(p.name)) >= 2
           and lower(btrim(p.name)) <> 'everyone'
           and position('@' || lower(btrim(p.name)) in v_text) > 0
         group by 1
         order by length(lower(btrim(p.name))) desc
    loop
        v_re := '(^|[^[:alnum:]_])@'
             || regexp_replace(r.nm, '([^[:alnum:][:space:]])', '\\\1', 'g')
             || '(?![[:alnum:]_])';
        if v_text !~ v_re then
            continue;
        end if;
        -- Used up, so "@Asha Rao" does not also mention someone called "Asha".
        v_text := regexp_replace(v_text, v_re, '\1 ', 'g');

        v_id := null;
        if cardinality(r.ids) = 1 then
            v_id := r.ids[1];
        else
            select case when count(*) = 1 then (array_agg(u.id))[1] end
              into v_id
              from unnest(r.ids) as u(id)
             where exists (select 1 from public.chat_messages m where m.user_id = u.id);
        end if;

        if v_id is not null then
            v_ids := v_ids || v_id;
            exit when cardinality(v_ids) >= 5;
        end if;
    end loop;

    return v_ids;
end;
$$;

revoke all on function public.chat_mentioned_users(text) from public, anon, authenticated;

-- 3. The alert ----------------------------------------------------------------
create or replace function public.notify_on_chat_message()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
    v_author_name   text;
    v_is_admin      boolean := false;
    v_preview       text;
    v_is_everyone   boolean := false;
    v_action_route  text := null;
    v_reply_to      uuid := null;
    v_mentioned     uuid[] := '{}';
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
        v_mentioned := public.chat_mentioned_users(NEW.body);
        if v_reply_to is null and cardinality(v_mentioned) = 0 then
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
                else coalesce(v_author_name, 'Titan') || ' mentioned you' end,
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
                           else 'mention' end
           )
      from public.profiles p
     where p.id is distinct from NEW.user_id
       and (v_is_everyone
            or ((p.id = v_reply_to or p.id = any (v_mentioned))
                and (p.chat_muted_until is null or p.chat_muted_until < now())));

    return NEW;
exception
    when others then
        -- Chat posting must never fail because a notification couldn't be created
        return NEW;
end;
$$;
