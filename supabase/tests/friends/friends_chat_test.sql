create function pg_temp.eq(p_what text, p_got text, p_want text) returns void language plpgsql as $$
begin if p_got is distinct from p_want then raise exception '%: got "%", want "%"', p_what, p_got, p_want; end if; end $$;
create function pg_temp.id(p text) returns uuid language sql security definer as $$ select id from public.profiles where name = p $$;
create function pg_temp.act(p text) returns void language sql as $$ select set_config('t.uid', pg_temp.id(p)::text, false) $$;
create function pg_temp.fails(p_what text, p_sql text, p_like text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then
    if sqlerrm not like p_like then raise exception '%: failed with "%", want "%"', p_what, sqlerrm, p_like; end if; return; end;
  raise exception '%: should have been refused', p_what;
end $$;
create function pg_temp.sees(p text, p_body text) returns text language plpgsql as $$
begin perform pg_temp.act(p); return (select count(*)::text from public.friend_feed() where body = p_body); end $$;
grant execute on all functions in schema pg_temp to authenticated;

-- Asha–Boss, Boss–Chirag are friends. Asha and Chirag are not. Dev is nobody's friend.
delete from public.friendships; delete from public.notifications; delete from public.user_blocks;
insert into public.friendships (requester_id, addressee_id, status, created_at, accepted_at) values
  (pg_temp.id('Asha'), pg_temp.id('Boss'), 'accepted', now() - interval '2 days', now() - interval '2 days'),
  (pg_temp.id('Chirag'), pg_temp.id('Boss'), 'accepted', now() - interval '2 days', now() - interval '2 days');

do $$
declare a uuid := pg_temp.id('Asha'); b uuid := pg_temp.id('Boss'); c uuid := pg_temp.id('Chirag'); d uuid := pg_temp.id('Dev');
        m uuid; r uuid; v uuid;
begin
  perform pg_temp.act('Asha');
  m := public.send_friend_message('text', '  hi all ');
  perform pg_temp.eq('friend sees it', pg_temp.sees('Boss', 'hi all'), '1');
  perform pg_temp.eq('friend of a friend does not', pg_temp.sees('Chirag', 'hi all'), '0');
  perform pg_temp.eq('alerted', (select string_agg(p.name || ':' || n.title || ':' || n.body, ',') from public.notifications n join public.profiles p on p.id = n.user_id where action_type = 'chat'), 'Boss:Asha · Friends:hi all');

  -- A reply reaches the replier's friends, without the stranger's words.
  perform pg_temp.act('Boss');
  r := public.send_friend_message('text', 'hello', null, null, m);
  perform pg_temp.eq('author sees the quote', (select reply_author_name || '|' || reply_body from public.friend_feed(null, 50, r)), 'Asha|hi all');
  perform pg_temp.act('Asha');
  perform pg_temp.eq('other side too', (select reply_body from public.friend_feed(null, 50, r)), 'hi all');
  perform pg_temp.act('Chirag');
  perform pg_temp.eq('quote hidden from a stranger', (select (body = 'hello' and reply_to_id is not null and reply_body is null and reply_author_name is null and reply_user_id is null)::text from public.friend_feed(null, 50, r)), 'true');
  perform pg_temp.fails('reply to unseen', format('select public.send_friend_message(''text'', ''x'', null, null, %L)', m), '%can''t be answered%');
  perform pg_temp.fails('react to unseen', format('select public.react_friend_message(%L, ''👍'')', m), '%gone%');

  -- Read ticks and unread counts.
  perform pg_temp.eq('unread', (select unread::text from public.friend_chat_summary()), '1');
  perform public.mark_friend_chat_read(now() + interval '1 day');
  perform pg_temp.eq('read', (select unread::text from public.friend_chat_summary()), '0');
  perform pg_temp.act('Boss');
  -- Everything here shares one now(), so put Asha's read mark clearly before the reply.
  update public.friend_chat_state set last_read_at = now() - interval '1 minute' where user_id = a;
  perform pg_temp.eq('ticks', (select read_count || '/' || friend_count from public.friend_feed(null, 50, r)), '1/2');
  perform pg_temp.eq('info', (select string_agg(name || has_read, ',') from public.friend_message_reads(r)), 'Chiragtrue,Ashafalse');
  perform pg_temp.act('Asha');
  perform pg_temp.eq('only the author sees reads', (select count(*)::text from public.friend_message_reads(r)), '0');

  -- Reactions: one each, replaceable, removable, from the list only.
  perform public.react_friend_message(r, '👍'); perform public.react_friend_message(r, '🔥');
  perform pg_temp.eq('one reaction each', (select reactions->0->>'emoji' || jsonb_array_length(reactions) from public.friend_feed(null, 50, r)), '🔥1');
  perform public.react_friend_message(r, null);
  perform pg_temp.eq('taken back', (select reactions::text from public.friend_feed(null, 50, r)), '[]');
  perform pg_temp.fails('odd reaction', format('select public.react_friend_message(%L, ''<b>'')', r), '%check%');

  -- Voice and photo rules.
  perform pg_temp.fails('someone else''s file', format('select public.send_friend_message(''image'', null, ''%s/x.jpg'')', b), '%isn''t yours%');
  perform pg_temp.fails('voice without length', format('select public.send_friend_message(''voice'', null, ''%s/x.m4a'')', a), '%check%');
  v := public.send_friend_message('voice', null, a || '/v.m4a', 4000);
  perform pg_temp.eq('friend can play', (pg_temp.sees('Boss', null) is not null and public.can_see_friend_media(a || '/v.m4a'))::text, 'true');
  perform pg_temp.act('Chirag');
  perform pg_temp.eq('stranger cannot', public.can_see_friend_media(a || '/v.m4a')::text, 'false');
  perform pg_temp.eq('inbox keeps one line', (select count(*) || max(body) from public.notifications where user_id = b and action_type = 'chat'), '1🎤 Voice message');

  -- Mute stops alerts, not messages.
  perform pg_temp.act('Boss');
  perform public.mute_friend_chat(8);
  perform pg_temp.act('Asha');
  perform public.send_friend_message('text', 'quiet');
  perform pg_temp.eq('muted', (select count(*)::text from public.notifications where user_id = b and body = 'quiet'), '0');
  perform pg_temp.eq('still delivered', pg_temp.sees('Boss', 'quiet'), '1');
  perform public.mute_friend_chat(null);
  perform pg_temp.eq('unmuted', (select coalesce(muted_until::text, 'on') from public.friend_chat_summary()), 'on');

  -- Edit and delete are for the author.
  perform pg_temp.fails('edit another''s', format('select public.edit_friend_message(%L, ''x'')', m), '%15 minutes%');
  perform pg_temp.fails('admin cannot delete an unreported one', format('select public.delete_friend_message(%L)', m), '%can''t be deleted%');
  perform pg_temp.act('Asha');
  perform public.edit_friend_message(m, 'hi everyone');
  perform pg_temp.act('Boss');
  perform public.report_friend_message(m, 'rude'); perform public.report_friend_message(m, 'again');
  perform pg_temp.eq('admins told', (select count(*)::text from public.notifications where action_type = 'user_report'), '1');
  perform pg_temp.act('Asha');
  perform public.delete_friend_message(m);
  perform pg_temp.eq('deleted leaves a stub', (select is_deleted || coalesce(body, '-') from public.friend_feed(null, 50, m)), 'true-');
  perform pg_temp.eq('report keeps the words', (select body from public.friend_message_reports), 'hi everyone');

  -- New friends do not get old messages; leaving ends access both ways.
  perform pg_temp.fails('no friends', format('do $x$ begin perform set_config(''t.uid'', %L, false); perform public.send_friend_message(''text'', ''x''); end $x$', d), '%add a friend%');
  insert into public.friendships values (d, a, 'accepted', now(), now() + interval '1 second');
  perform pg_temp.eq('no history for a new friend', pg_temp.sees('Dev', 'quiet'), '0');
  perform pg_temp.act('Boss');
  perform public.block_user(a);
  perform pg_temp.eq('blocker', pg_temp.sees('Boss', 'quiet'), '0');
  perform pg_temp.eq('blocked', pg_temp.sees('Asha', 'hello'), '0');

  -- @friends in Titans Room.
  delete from public.notifications;
  insert into public.chat_messages (user_id, body) values (b, 'look @Friends!');
  perform pg_temp.eq('@friends', (select string_agg(p.name || ':' || n.title || ':' || (n.action_data->>'tag'), ',') from public.notifications n join public.profiles p on p.id = n.user_id), 'Chirag:Boss tagged their friends:@friends');
  delete from public.notifications;
  insert into public.chat_messages (user_id, body) values (b, '@chirag @friends'), (a, 'hi @Boss'), (c, 'my @friendship'), (d, 'mail me@friends.com');
  perform pg_temp.eq('mention wins, blocks hold, whole word only', (select string_agg(p.name || ':' || (n.action_data->>'tag'), ',') from public.notifications n join public.profiles p on p.id = n.user_id), 'Chirag:mention');
end $$;

-- As a real client: row security, and no direct writes.
set role authenticated;
do $$ begin
  perform pg_temp.act('Chirag');
  perform pg_temp.eq('rls', (select string_agg(body, ',') from public.friend_messages), 'hello');
  perform pg_temp.fails('insert', 'insert into public.friend_messages (user_id, body) values (auth.uid(), ''x'')', '%permission denied%');
  perform pg_temp.fails('mute is private', 'select muted_until from public.friend_chat_state', '%permission denied%');
  perform pg_temp.eq('reports are for admins', (select count(*)::text from public.friend_message_reports), '0');
  insert into storage.objects (bucket_id, name) values ('friend-media', auth.uid() || '/a.jpg');
  perform pg_temp.fails('upload to another folder', 'insert into storage.objects (bucket_id, name) values (''friend-media'', ''zzz/a.jpg'')', '%row-level security%');
  perform pg_temp.act('Dev');
  perform pg_temp.eq('files hidden', (select count(*)::text from storage.objects), '0');
end $$;
reset role;
