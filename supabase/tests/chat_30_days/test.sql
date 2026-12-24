create function public.be(n int) returns void language sql as $$ select set_config('t.uid', u(n)::text, false) $$;
create function public.refused(q text) returns boolean language plpgsql as $$
begin execute q; return false; exception when insufficient_privilege then return true; end $$;
grant execute on function public.u(int), public.msg(int), public.be(int), public.refused(text) to authenticated, anon;

do $$
declare p jsonb; r jsonb; begin
    -- Preview counts, and changes nothing.
    p := public.chat_purge_preview();
    assert (p->>'enabled')::boolean = false, 'starts switched off';
    assert (p->>'room_messages')::int = 4 and (p->>'friend_messages')::int = 2 and (p->>'alerts')::int = 1, p::text;
    assert (p->>'files')::int = 2 and (p->>'file_bytes')::int = 100, p::text;
    assert (p->>'chat_people')::int = 2 and (p->>'chat_people_with_copy')::int = 0, p::text;

    -- Switched off, the clean-up does nothing at all.
    r := public.chat_purge_batch();
    assert r = '{"enabled": false}', r::text;
    assert (select count(*) from public.chat_messages) = 6 and (select count(*) from public.friend_messages) = 3, 'off means off';
end $$;

-- People can reach only the two functions the app needs.
set role authenticated;
do $$ begin
    perform be(1);
    perform public.chat_copy_saved();
    perform public.chat_copy_saved();
    assert public.chat_erased() -> 'messages' ? msg(6)::text, 'a message removed before this is known';
    assert refused('select public.chat_purge_batch()'), 'purge is private';
    assert refused('select public.chat_purge_preview()'), 'preview is private';
    assert refused('select * from public.chat_purge_files()'), 'files are private';
    assert refused('select * from public.chat_retention'), 'the key is private';
    assert refused('select * from public.chat_erasures'), 'erasures are private';
    assert refused('update public.chat_retention set enabled = true'), 'only we can switch it on';
    assert refused(format('insert into public.chat_reports (message_id, reporter_id, body) values (%L, %L, ''made up'')', msg(4), u(1))),
        'nobody can put words in a report';
    insert into public.chat_reports (message_id, reporter_id, reason) values (msg(4), u(1), 'spam');
end $$;
reset role;
set role anon;
do $$ begin assert refused('select public.chat_erased()'), 'signed-in only'; end $$;
reset role;

-- Never less than 30 days.
do $$ begin
    update public.chat_retention set keep_days = 7;
    assert false, 'must refuse';
exception when check_violation then null; end $$;

update public.chat_retention set enabled = true;
do $$
declare r jsonb; n int := 0; begin
    assert (public.chat_purge_preview()->>'chat_people_with_copy')::int = 1, 'one person has a copy';
    loop
        r := public.chat_purge_batch(1);
        n := n + 1;
        exit when (r->>'room_messages')::int + (r->>'friend_messages')::int + (r->>'alerts')::int = 0;
        assert (r->>'room_messages')::int <= 1 and (r->>'friend_messages')::int <= 1, 'small batches';
        assert n < 20, 'must end';
    end loop;
    assert (select array_agg(id order by id) from public.chat_messages) = array[msg(4), msg(5)], 'only old Room messages go';
    assert (select reply_to_id is null and body = 'new words' from public.chat_messages where id = msg(5)), 'a reply stays';
    assert (select array_agg(id) from public.friend_messages) = array[msg(9)], 'only old friends messages go';
    assert (select array_agg(body order by body) from public.notifications) = array['new words', 'order filled', 'profile report'], 'only chat alerts go';
    assert (select body = 'bad photo' and media_path = 'a/reported.jpg' and reported_id = u(1) and message_id is null
              from public.chat_reports where reason = 'rude'), 'the report keeps what was said';
    assert (select array_agg(path order by path) from public.chat_purge_files()) = array['a/old.jpg', 'b/old.m4a'], 'the reported photo waits';
    -- The clean-up is not a deletion people must be told about: phones keep these.
    assert not exists (select 1 from public.chat_erasures where id in (msg(1), msg(7))), 'phones keep old messages';

    update public.chat_reports set created_at = now() - interval '91 days' where reason = 'rude';
    perform public.chat_purge_batch();
    assert (select body is null and media_path is null from public.chat_reports where reason = 'rude'), 'words leave the report after 90 days';
    assert (select count(*) from public.chat_purge_files()) = 3, 'and then its photo goes';
end $$;

-- Phones hear about messages deleted for everyone and accounts that are gone.
do $$
declare v_at timestamptz := now() + interval '10 minutes'; begin
    update public.friend_messages set deleted_at = now(), body = null, media_path = null where id = msg(9);
    delete from auth.users where id = u(3);
    assert public.chat_erased() -> 'messages' ? msg(9)::text, 'deleted for everyone';
    assert public.chat_erased() -> 'users' ? u(3)::text, 'account deleted';
    assert public.chat_erased(v_at) -> 'messages' = '[]', 'nothing new since';
end $$;
