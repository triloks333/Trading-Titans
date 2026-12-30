-- The database keeps 30 days of chats. Older ones stay only on people's phones
-- (app/lib/services/chat_archive.dart).
--
-- Applying this deletes nothing: the clean-up starts switched off. To begin:
--   1. select public.chat_purge_preview();     what would go, and who has a saved copy
--   2. deploy the chat-cleanup function; it only counts unless told otherwise
--   3. update public.chat_retention set enabled = true;
-- To stop: update public.chat_retention set enabled = false;
--
-- What goes after keep_days: Titans Room and friends messages, the alerts that
-- quote them, and their photos and voice messages. Reported messages are copied
-- into the report, whose words and photo stay report_days.

create table if not exists public.chat_retention (
    only_row    boolean primary key default true check (only_row),
    enabled     boolean not null default false,
    -- The app tells people 30 days, so it can never be less.
    keep_days   integer not null default 30 check (keep_days >= 30),
    report_days integer not null default 90 check (report_days >= 30),
    -- What the nightly job shows the chat-cleanup function to be let in.
    run_key     uuid not null default gen_random_uuid()
);
insert into public.chat_retention default values on conflict do nothing;

-- Phones hold copies, so they must hear what to erase, even long after the
-- message itself has left the database. Ids only, never words.
create table if not exists public.chat_erasures (
    kind      text not null check (kind in ('message', 'user')),
    id        uuid not null,
    erased_at timestamptz not null default now(),
    primary key (kind, id)
);
create index if not exists chat_erasures_at_idx on public.chat_erasures (erased_at);

-- Who has a full copy on their phone, so the clean-up can wait for enough people.
create table if not exists public.chat_copies (
    user_id  uuid primary key references public.profiles (id) on delete cascade,
    saved_at timestamptz not null default now()
);

alter table public.chat_retention enable row level security;
alter table public.chat_erasures  enable row level security;
alter table public.chat_copies    enable row level security;
revoke all on public.chat_retention, public.chat_erasures, public.chat_copies from anon, authenticated;

-- ── What phones must erase ─────────────────────────────────────────────────

-- Never blocks a deletion: losing a line here is better than a person who cannot
-- delete their message or account.
create or replace function public.record_chat_erasure()
returns trigger
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
    insert into public.chat_erasures (kind, id) values (tg_argv[0], old.id) on conflict do nothing;
    return null;
exception when others then
    raise warning 'record_chat_erasure: %', sqlerrm;
    return null;
end $$;

drop trigger if exists trg_chat_erasure on public.chat_messages;
create trigger trg_chat_erasure after update of deleted_at on public.chat_messages
    for each row when (old.deleted_at is null and new.deleted_at is not null) execute function public.record_chat_erasure('message');
drop trigger if exists trg_chat_erasure on public.friend_messages;
create trigger trg_chat_erasure after update of deleted_at on public.friend_messages
    for each row when (old.deleted_at is null and new.deleted_at is not null) execute function public.record_chat_erasure('message');
drop trigger if exists trg_chat_erasure on public.profiles;
create trigger trg_chat_erasure after delete on public.profiles
    for each row execute function public.record_chat_erasure('user');

insert into public.chat_erasures (kind, id, erased_at)
select 'message', id, deleted_at from public.chat_messages where deleted_at is not null
union all
select 'message', id, deleted_at from public.friend_messages where deleted_at is not null
on conflict do nothing;

-- Everything erased since the phone last asked; all of it the first time.
create or replace function public.chat_erased(p_since timestamptz default null)
returns jsonb
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select jsonb_build_object(
        'now', now(),
        'messages', coalesce(jsonb_agg(id) filter (where kind = 'message'), '[]'),
        'users', coalesce(jsonb_agg(id) filter (where kind = 'user'), '[]'))
      from public.chat_erasures
     -- The overlap covers deletions that were still being saved when it last asked.
     where erased_at > coalesce(p_since - interval '5 minutes', '-infinity');
$$;

create or replace function public.chat_copy_saved()
returns void
language sql security definer set search_path to 'public', 'pg_temp' as $$
    insert into public.chat_copies (user_id)
    select id from public.profiles where id = auth.uid()
    on conflict (user_id) do update set saved_at = now();
$$;

-- ── Room reports outlive the message, as friends reports already do ────────

alter table public.chat_reports add column if not exists reported_id uuid references auth.users (id) on delete cascade;
alter table public.chat_reports add column if not exists body text;
alter table public.chat_reports add column if not exists media_path text;
alter table public.chat_reports alter column message_id drop not null;
alter table public.chat_reports drop constraint if exists chat_reports_message_id_fkey;
alter table public.chat_reports add constraint chat_reports_message_id_fkey
    foreign key (message_id) references public.chat_messages (id) on delete set null;
create index if not exists chat_reports_reported_idx on public.chat_reports (reported_id);
-- The copied words must come from the message, never from whoever reports it.
revoke insert on public.chat_reports from authenticated;
grant insert (message_id, reporter_id, reason) on public.chat_reports to authenticated;

-- ── The clean-up ───────────────────────────────────────────────────────────

create index if not exists notifications_chat_age_idx on public.notifications (created_at) where action_type = 'chat';

-- Files whose message has left the database. A reported one stays with its report.
create or replace function public.chat_purge_files(p_limit integer default 100)
returns table (bucket text, path text, bytes bigint)
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    select o.bucket_id, o.name, (o.metadata->>'size')::bigint
      from storage.objects o, public.chat_retention r
     where o.bucket_id in ('chat-media', 'friend-media')
       and o.created_at < now() - make_interval(days => r.keep_days)
       and not exists (select 1 from public.chat_messages m
                        where o.bucket_id = 'chat-media' and m.media_path = o.name
                          and m.created_at >= now() - make_interval(days => r.keep_days))
       and not exists (select 1 from public.friend_messages m
                        where o.bucket_id = 'friend-media' and m.media_path = o.name
                          and m.created_at >= now() - make_interval(days => r.keep_days))
       -- Not yet copied into its report, or copied and still kept.
       and not exists (select 1 from public.chat_reports p left join public.chat_messages m on m.id = p.message_id
                        where o.bucket_id = 'chat-media' and coalesce(p.media_path, m.media_path) = o.name
                          and p.created_at >= now() - make_interval(days => r.report_days))
       and not exists (select 1 from public.friend_message_reports p
                        where o.bucket_id = 'friend-media' and p.media_path = o.name
                          and p.created_at >= now() - make_interval(days => r.report_days))
     order by o.created_at
     limit p_limit;
$$;

-- What the clean-up would delete now. Changes nothing.
create or replace function public.chat_purge_preview()
returns jsonb
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
    with r as (select *, now() - make_interval(days => keep_days) as cutoff from public.chat_retention),
    -- People with chats worth keeping: anyone who wrote lately or has a friends chat.
    people as (
        select user_id from public.chat_messages where created_at > now() - interval '90 days'
        union select user_id from public.friend_chat_members)
    select jsonb_build_object(
        'enabled', r.enabled,
        'cutoff', r.cutoff,
        'room_messages', (select count(*) from public.chat_messages where created_at < r.cutoff),
        'friend_messages', (select count(*) from public.friend_messages where created_at < r.cutoff),
        'alerts', (select count(*) from public.notifications where action_type = 'chat' and created_at < r.cutoff),
        'files', (select count(*) from public.chat_purge_files(1000000)),
        'file_bytes', (select coalesce(sum(bytes), 0) from public.chat_purge_files(1000000)),
        'chat_people', (select count(*) from people),
        'chat_people_with_copy', (select count(*) from people join public.chat_copies using (user_id)))
      from r;
$$;

-- One small batch, so no table is held for long. Call until every count is 0.
create or replace function public.chat_purge_batch(p_limit integer default 500)
returns jsonb
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
    r         public.chat_retention;
    v_cutoff  timestamptz;
    v_reports timestamptz;
    v_ids     uuid[];
    v_room    integer;
    v_friends integer;
    v_alerts  integer;
begin
    select * into strict r from public.chat_retention;
    if not r.enabled then
        return jsonb_build_object('enabled', false);
    end if;
    v_cutoff  := now() - make_interval(days => r.keep_days);
    v_reports := now() - make_interval(days => r.report_days);

    select array_agg(x.id) into v_ids from (
        select id from public.chat_messages where created_at < v_cutoff order by created_at limit p_limit for update skip locked) x;
    update public.chat_reports p set reported_id = m.user_id, body = m.body, media_path = m.media_path
      from public.chat_messages m
     where m.id = p.message_id and m.id = any (v_ids) and p.created_at >= v_reports;
    delete from public.chat_messages where id = any (v_ids);
    get diagnostics v_room = row_count;

    delete from public.friend_messages where id in (
        select id from public.friend_messages where created_at < v_cutoff order by created_at limit p_limit for update skip locked);
    get diagnostics v_friends = row_count;

    delete from public.notifications where id in (
        select id from public.notifications where action_type = 'chat' and created_at < v_cutoff order by created_at limit p_limit * 4);
    get diagnostics v_alerts = row_count;

    -- Few rows, so all at once: old reports lose the words but still count.
    update public.chat_reports set body = null, media_path = null
     where created_at < v_reports and (body is not null or media_path is not null);
    update public.friend_message_reports set body = null, media_path = null
     where created_at < v_reports and (body is not null or media_path is not null);
    delete from public.notifications
     where action_type = 'user_report' and action_data ? 'message_id' and created_at < v_reports;
    -- A phone not opened for over a year keeps what it has.
    delete from public.chat_erasures where erased_at < now() - interval '400 days';

    return jsonb_build_object('enabled', true, 'room_messages', v_room, 'friend_messages', v_friends, 'alerts', v_alerts);
end $$;

revoke all on function public.record_chat_erasure(), public.chat_erased(timestamptz), public.chat_copy_saved(),
    public.chat_purge_files(integer), public.chat_purge_preview(), public.chat_purge_batch(integer) from public, anon, authenticated;
grant execute on function public.chat_erased(timestamptz), public.chat_copy_saved() to authenticated;
grant execute on function public.chat_purge_files(integer), public.chat_purge_preview(), public.chat_purge_batch(integer) to service_role;
grant select on public.chat_retention to service_role;

-- 2:40 AM in India. Does not call anything while the clean-up is off.
do $$
begin
    if exists (select 1 from pg_extension where extname = 'pg_cron') then
        perform cron.schedule('chat-cleanup', '10 21 * * *', $cron$
            select net.http_post(
                url := 'https://bftvimnhpoiuoyryyiff.supabase.co/functions/v1/chat-cleanup',
                headers := jsonb_build_object('Content-Type', 'application/json', 'x-cleanup-key', run_key),
                body := '{"dry_run": false}'::jsonb,
                timeout_milliseconds := 5000)
              from public.chat_retention where enabled
        $cron$);
    end if;
end $$;
