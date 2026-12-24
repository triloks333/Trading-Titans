-- One-to-one chats, groups, tags and word rules (20261225000010).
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
create function pg_temp.dm(a text, b text) returns uuid language sql security definer as $$
  select id from public.friend_chats where user_lo = least(pg_temp.id(a), pg_temp.id(b)) and user_hi = greatest(pg_temp.id(a), pg_temp.id(b)) $$;
-- What p reads in a chat, newest first.
create function pg_temp.reads(p text, c uuid) returns text language plpgsql as $$
begin perform pg_temp.act(p); return (select string_agg(coalesce(body, '-') || case when is_broadcast then '*' else '' end, ',') from public.friend_chat_feed(c)); end $$;
create function pg_temp.old_app(p text) returns text language plpgsql as $$
begin perform pg_temp.act(p); return (select string_agg(kind || ':' || coalesce(body, '-'), ',') from public.friend_feed()); end $$;
grant execute on all functions in schema pg_temp to authenticated;

-- The seed was made before the migration (pre_chats.sql): Asha–Boss and
-- Chirag–Boss are friends, all three have written to all their friends, and Boss
-- became Dev's friend after that.
do $$
declare a uuid := pg_temp.id('Asha'); b uuid := pg_temp.id('Boss'); c uuid := pg_temp.id('Chirag'); d uuid := pg_temp.id('Dev');
        ab uuid := pg_temp.dm('Asha', 'Boss'); bc uuid := pg_temp.dm('Boss', 'Chirag'); bd uuid := pg_temp.dm('Boss', 'Dev');
        m uuid; r uuid; g uuid; x uuid;
begin
  -- Old shared messages: only for people who could already see them.
  perform pg_temp.eq('Asha reads', pg_temp.reads('Asha', ab), 'from boss*,from asha*');
  perform pg_temp.eq('Boss reads Asha', pg_temp.reads('Boss', ab), 'from boss*,from asha*');
  perform pg_temp.eq('Boss reads Chirag', pg_temp.reads('Boss', bc), 'from boss*,from chirag*');
  perform pg_temp.eq('Chirag never sees Asha', pg_temp.reads('Chirag', bc), 'from boss*,from chirag*');
  perform pg_temp.eq('Dev, a later friend, sees none', pg_temp.reads('Dev', bd), null);
  perform pg_temp.fails('not my chat', format('select * from public.friend_chat_feed(%L)', ab), '%not in this chat%');
  perform pg_temp.act('Boss');
  perform pg_temp.eq('each friend listed', (select string_agg(name || unread, ',' order by name) from public.my_friend_chats()), 'Asha0,Chirag0,Dev0');
  perform pg_temp.act('Asha');
  perform pg_temp.eq('read mark kept', (select string_agg(name || unread, ',') from public.my_friend_chats()), 'Boss1');
  perform pg_temp.eq('old mute kept', (select string_agg((muted_until is not null)::text, ',') from public.my_friend_chats()), 'true');
  perform public.set_chat_mute(ab, null);
  delete from public.notifications;

  -- One-to-one stays between two.
  m := public.send_chat_message(ab, 'text', 'just us');
  perform pg_temp.eq('Boss has it', split_part(pg_temp.reads('Boss', ab), ',', 1), 'just us');
  perform pg_temp.eq('not in the other chat', pg_temp.reads('Boss', bc), 'from boss*,from chirag*');
  perform pg_temp.eq('alert', (select string_agg(p.name || ':' || n.title || ':' || n.body || ':' || (n.action_data->>'chat_id' = ab::text), ',') from public.notifications n join public.profiles p on p.id = n.user_id), 'Boss:Asha:just us:true');
  perform pg_temp.eq('badge counts chats', (select unread_chats::text from public.friend_chats_badge()), '1');
  perform pg_temp.act('Boss');
  perform public.mark_chat_read(ab, clock_timestamp());
  perform pg_temp.eq('read', (select unread_chats::text from public.friend_chats_badge()), '0');
  perform pg_temp.act('Asha');
  perform pg_temp.eq('ticks', (select read_count || '/' || friend_count from public.friend_chat_feed(ab, null, 50, m)), '1/1');
  perform pg_temp.act('Chirag');
  perform pg_temp.fails('react', format('select public.react_friend_message(%L, ''👍'')', m), '%gone%');
  perform pg_temp.fails('report', format('select public.report_friend_message(%L)', m), '%gone%');
  perform pg_temp.fails('send into it', format('select public.send_chat_message(%L, ''text'', ''x'')', ab), '%not in this chat%');
  perform pg_temp.fails('quote it elsewhere', format('select public.send_chat_message(%L, ''text'', ''x'', null, null, %L)', bc, m), '%can''t be answered%');
  perform pg_temp.fails('quote it from 2.1.5', format('select public.send_friend_message(''text'', ''x'', null, null, %L)', m), '%not in this chat%');
  perform pg_temp.act('Asha');
  r := public.send_chat_message(ab, 'voice', null, a || '/v.m4a', 4000);
  perform pg_temp.act('Boss');   perform pg_temp.eq('friend plays it', public.can_see_friend_media(a || '/v.m4a')::text, 'true');
  perform pg_temp.act('Chirag'); perform pg_temp.eq('others can''t', public.can_see_friend_media(a || '/v.m4a')::text, 'false');

  -- 2.1.5: a chat message shows as something newer, and its answer stays private.
  perform pg_temp.eq('told to update', pg_temp.old_app('Boss'), 'chat:-,text:from boss,text:from chirag,text:from asha');
  perform pg_temp.eq('nothing for others', pg_temp.old_app('Chirag'), 'text:from boss,text:from chirag');
  perform pg_temp.eq('own chat messages not mixed in', pg_temp.old_app('Asha'), 'text:from boss,text:from asha');
  perform pg_temp.eq('old unread counts the shared chat only', (select unread::text from public.friend_chat_summary()), '1');
  perform pg_temp.act('Boss');
  x := public.send_friend_message('text', 'private answer', null, null, r);
  perform pg_temp.eq('answer goes to that chat', split_part(pg_temp.reads('Asha', ab), ',', 1), 'private answer');
  perform pg_temp.eq('and to nobody else', coalesce(position('private answer' in pg_temp.old_app('Chirag') || pg_temp.reads('Chirag', bc)), 0)::text, '0');
  -- 2.1.5 sending to everyone lands in each one-to-one chat.
  perform pg_temp.act('Boss');
  update public.friend_messages set created_at = created_at - interval '1 hour' where chat_id is not null;
  x := public.send_friend_message('text', 'to all');
  perform pg_temp.eq('Asha gets it', split_part(pg_temp.reads('Asha', ab), ',', 1), 'to all*');
  perform pg_temp.eq('Dev gets it', pg_temp.reads('Dev', bd), 'to all*');
  perform pg_temp.eq('alert opens the right chat', (select (action_data->>'chat_id' = bd::text)::text from public.notifications where user_id = d), 'true');
  perform public.react_friend_message(x, '👍');
  perform pg_temp.act('Asha'); perform public.react_friend_message(x, '🔥');
  perform pg_temp.eq('no strangers among reactions', (select jsonb_array_length(reactions)::text from public.friend_chat_feed(ab, null, 50, x)), '1');

  -- Groups.
  perform pg_temp.act('Boss');
  delete from public.notifications;
  g := public.create_friend_group('  Nifty Gang ', array[a, c]);
  perform pg_temp.eq('added people are told', (select string_agg(p.name || ':' || n.title || ':' || n.body, ',' order by p.name) from public.notifications n join public.profiles p on p.id = n.user_id), 'Asha:Nifty Gang:Boss added you to this group,Chirag:Nifty Gang:Boss added you to this group');
  perform pg_temp.eq('groups on top', (select name || kind || member_count || am_admin from public.my_friend_chats() limit 1), 'Nifty Ganggroup3true');
  delete from public.notifications;
  m := public.send_chat_message(g, 'text', 'hi @Asha', null, null, null, array[a, d]);
  perform pg_temp.eq('tag', (select string_agg(p.name || ':' || n.title, ',' order by p.name) from public.notifications n join public.profiles p on p.id = n.user_id), 'Asha:Boss tagged you · Nifty Gang,Chirag:Boss · Nifty Gang');
  perform pg_temp.act('Asha');
  perform pg_temp.eq('tagged in the list', (select tagged || ':' || unread from public.my_friend_chats() limit 1), 'true:1');
  perform pg_temp.eq('only members are tagged', (select string_agg(tg->>'name', ',') from public.friend_chat_feed(g, null, 50, m), jsonb_array_elements(mentions) tg), 'Asha');
  -- Members who are not friends do talk here.
  delete from public.notifications;
  r := public.send_chat_message(g, 'text', '@everyone look', null, null, m);
  perform pg_temp.eq('@everyone and reply', (select string_agg(p.name || ':' || n.title, ',' order by p.name) from public.notifications n join public.profiles p on p.id = n.user_id), 'Boss:Asha replied to you · Nifty Gang,Chirag:Asha tagged you · Nifty Gang');
  perform pg_temp.eq('Chirag reads both', pg_temp.reads('Chirag', g), '@everyone look,hi @Asha,added');
  perform pg_temp.fails('a member can''t add', format('select public.add_to_friend_group(%L, array[%L]::uuid[])', g, b), '%only a group admin%');
  perform pg_temp.fails('or remove', format('select public.leave_friend_group(%L, %L)', g, a), '%only a group admin%');
  perform pg_temp.fails('or delete another''s message', format('select public.delete_friend_message(%L)', m), '%can''t be deleted%');
  perform pg_temp.fails('only friends', format('select public.create_friend_group(''x'', array[%L]::uuid[])', d), '%your own friends%');
  -- A new member sees nothing from before.
  perform pg_temp.act('Boss');
  perform public.add_to_friend_group(g, array[d, a]);
  perform pg_temp.eq('no history', pg_temp.reads('Dev', g), 'added');
  perform pg_temp.fails('nor a quote of it', format('select public.send_chat_message(%L, ''text'', ''x'', null, null, %L)', g, m), '%can''t be answered%');
  perform pg_temp.act('Boss');
  perform public.delete_friend_message(r);
  perform pg_temp.fails('system lines stay', format('select public.delete_friend_message(%L)', (select id from public.friend_messages where body = 'created')), '%can''t be deleted%');
  perform public.rename_friend_group(g, 'Bank Nifty Gang');
  -- Removed means out.
  perform public.leave_friend_group(g, c);
  perform pg_temp.act('Chirag');
  perform pg_temp.fails('removed', format('select * from public.friend_chat_feed(%L)', g), '%not in this chat%');
  -- The last admin leaving hands it on; the last member leaving ends it.
  perform pg_temp.act('Boss'); perform public.leave_friend_group(g);
  perform pg_temp.act('Asha');
  perform pg_temp.eq('Asha runs it now', (select string_agg(name || is_group_admin, ',') from public.friend_chat_people(g)), 'Ashatrue,Devfalse');
  -- Blocking hides the person in a shared group.
  perform pg_temp.act('Dev'); perform public.send_chat_message(g, 'text', 'dev here');
  perform pg_temp.act('Asha'); perform public.block_user(d);
  perform pg_temp.eq('blocked in the group', (position('dev here' in pg_temp.reads('Asha', g)) = 0)::text, 'true');
  perform public.leave_friend_group(g);
  perform pg_temp.act('Dev'); perform public.leave_friend_group(g);
  perform pg_temp.eq('group gone', (select count(*)::text from public.friend_chats where kind = 'group'), '0');

  -- Unfriending closes the chat, both ways.
  perform pg_temp.act('Boss'); perform public.remove_friend(a);
  perform pg_temp.eq('gone from the list', (select string_agg(name, ',' order by name) from public.my_friend_chats()), 'Chirag,Dev');
  perform pg_temp.fails('closed', format('select public.send_chat_message(%L, ''text'', ''x'')', ab), '%not in this chat%');
  -- A new friendship opens one.
  insert into public.friendships (requester_id, addressee_id) values (c, d);
  update public.friendships set status = 'accepted', accepted_at = now() where requester_id = c and addressee_id = d;
  perform pg_temp.act('Dev');
  perform pg_temp.eq('new chat', (select string_agg(name, ',' order by name) from public.my_friend_chats()), 'Boss,Chirag');
end $$;

-- Abusive words, and ordinary ones that look close.
do $words$
declare t text; d uuid := pg_temp.id('Dev'); m uuid;
begin
  foreach t in array array['FUCK this', 'fuuuuck', 'f.u.c.k', 'f u c k you', 'sh1t', 'a$$hole', 'you bitches', 'madarchod', 'chutiye log', 'b-h-e-n-c-h-o-d',
                           'तू चूतिया है', 'fucking!', 'bsdk.', 'what the fuck?!'] loop
    if not public.chat_has_blocked_word(t) then raise exception 'should be blocked: %', t; end if;
  end loop;
  foreach t in array array['Bought 5 RELIANCE @ 1500!', 'Shitole and Scunthorpe', 'Niger and Nigeria', 'chutney', 'class assets pass', 'cockpit', 'Dickson Tech up 5%',
                           'BANKNIFTY 48000 CE, SL 120-150', 'a b c d e', 'good morning, नमस्ते दोस्तों', 'stop-loss hit', 'push it', 'Randhir', 'Grand', 'analysis', '', null,
                           'https://thetradingtitans.com/blog/post_1', 'S.B.I. and L&T', 'Lodha up', 'gandhi', 'chod do yaar', 'choot 10%', 'landed'] loop
    if public.chat_has_blocked_word(t) then raise exception 'should be allowed: %', t; end if;
  end loop;
  perform pg_temp.act('Dev');
  perform pg_temp.fails('friends chat', format('select public.send_chat_message(%L, ''text'', ''fuck off'')', pg_temp.dm('Boss', 'Dev')), 'friends: %chat rules%');
  perform pg_temp.fails('2.1.5', 'select public.send_friend_message(''text'', ''fuck off'')', 'friends: %chat rules%');
  perform pg_temp.fails('group name', format('select public.create_friend_group(''fuckers'', array[%L]::uuid[])', pg_temp.id('Boss')), '%chat rules%');
  m := public.send_chat_message(pg_temp.dm('Boss', 'Dev'), 'text', 'fine');
  perform pg_temp.fails('edit', format('select public.edit_friend_message(%L, ''shit'')', m), '%chat rules%');
  perform pg_temp.fails('room', format('insert into public.chat_messages (user_id, body) values (%L, ''fuck off'')', d), 'chat: %chat rules%');
  insert into public.chat_messages (user_id, body) values (d, 'fine') returning id into m;
  perform pg_temp.fails('room edit', format('update public.chat_messages set body = ''shit'' where id = %L', m), '%chat rules%');
end $words$;

-- As a real client: row security, and nothing else to touch.
set role authenticated;
do $$ begin
  perform pg_temp.act('Asha');
  perform pg_temp.eq('rls: own shared posts only, now friendless', (select string_agg(body, ',') from public.friend_messages), 'from asha');
  perform pg_temp.act('Chirag');
  perform pg_temp.eq('rls: no foreign chats', (select count(*)::text from public.friend_messages where body in ('just us', 'private answer', 'fine', 'from asha')), '0');
  perform pg_temp.eq('rls: members of my chats', (select count(distinct chat_id)::text from public.friend_chat_members), '2');
  perform pg_temp.fails('mute is private', 'select muted_until from public.friend_chat_members', '%permission denied%');
  perform pg_temp.fails('no direct join', 'insert into public.friend_chat_members (chat_id, user_id) select chat_id, auth.uid() from public.friend_messages', '%permission denied%');
  perform pg_temp.fails('chats table', 'select * from public.friend_chats', '%permission denied%');
  perform pg_temp.fails('word list', 'select * from public.chat_blocked_words', '%permission denied%');
  perform pg_temp.fails('inner function', 'select * from public.friend_chat_visible(gen_random_uuid(), gen_random_uuid())', '%permission denied%');
end $$;
reset role;
