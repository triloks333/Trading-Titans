-- Titans Room: stop pushing every message to every user.
--
-- Until now notify_on_chat_message inserted one notifications row per message
-- per unmuted profile, and each row became a phone push. Measured on
-- 2026-12-12 over 30 days: 77,365 chat pushes from 99 messages by 24 authors,
-- 57 pushes per user on 2026-11-25 alone, and only 1% of idle users opened the
-- app within 48 hours of one.
--
-- After this migration a message is pushed only when an admin tags @everyone.
-- Everyone else hears about the room through the once-a-day rp_chat_digest()
-- (20261212120000_retention_pushes.sql). The in-app chat screen is unaffected:
-- it reads chat_messages directly.
--
-- Body copied from the live function on 2026-12-12. Two changes, both marked
-- CHANGED: the early return, and the @everyone pattern. The live pattern used
-- \b, which Postgres regex reads as a backspace rather than a word boundary,
-- so an admin's @everyone has never matched (all 77,365 rows carry
-- is_everyone = false). \y is the Postgres word boundary.

create or replace function public.notify_on_chat_message()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
    v_author_name   text;
    v_is_admin      boolean := false;
    v_preview       text;
    v_is_everyone   boolean := false;
    v_action_route  text := null;
    v_title         text;
begin
    if NEW.deleted_at is not null then
        return NEW;
    end if;

    select name, coalesce(is_admin, false)
      into v_author_name, v_is_admin
      from public.profiles
     where id = NEW.user_id;

    -- Only admins can trigger @everyone mass notification
    if v_is_admin and NEW.body is not null and NEW.body ~* '@everyone\y' then  -- CHANGED: \y is a word boundary; \b is a backspace in Postgres regex, so @everyone never matched
        v_is_everyone := true;
    end if;

    -- CHANGED: ordinary messages no longer fan out a push to every user.
    if not v_is_everyone then
        return NEW;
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

    v_title := coalesce(v_author_name, 'Admin') || ' tagged @everyone';

    insert into public.notifications (user_id, title, body, action_type, action_data)
    select p.id,
           v_title,
           v_preview,
           'chat',
           jsonb_build_object(
               'cta_route', coalesce(v_action_route, '/chat'),
               'action_route', v_action_route,
               'message_id', NEW.id,
               'author_name', v_author_name,
               'author_id', NEW.user_id,
               'is_everyone', true,
               'tag', '@everyone'
           )
      from public.profiles p
     where p.id is distinct from NEW.user_id;

    return NEW;
exception
    when others then
        -- Chat posting must never fail because a notification couldn't be created
        return NEW;
end;
$function$;
