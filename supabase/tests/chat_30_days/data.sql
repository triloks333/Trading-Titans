-- u1 and u2 are friends with a chat; u3 only reads the Room.
create function public.u(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-00000000000' || n)::uuid $$;
create function public.msg(n int) returns uuid language sql immutable as $$ select ('10000000-0000-0000-0000-00000000000' || n)::uuid $$;
insert into auth.users (id) select u(n) from generate_series(1, 3) n;
insert into public.profiles (id, name) select u(n), 'User' || n from generate_series(1, 3) n on conflict (id) do nothing;
insert into public.friendships (requester_id, addressee_id, status, created_at, accepted_at)
values (u(1), u(2), 'accepted', now() - interval '200 days', now() - interval '200 days');
insert into public.friend_chats (id, kind, user_lo, user_hi) values (msg(0), 'direct', u(1), u(2)) on conflict do nothing;
insert into public.friend_chat_members (chat_id, user_id, joined_at)
select c.id, x, now() - interval '200 days' from public.friend_chats c, unnest(array[u(1), u(2)]) x on conflict do nothing;

-- Room: 1 old, 2 old photo that was reported, 3 old photo, 4 at 29 days, 5 new reply to 1, 6 old and already deleted.
insert into public.chat_messages (id, user_id, kind, body, media_path, created_at, deleted_at) values
  (msg(1), u(1), 'text', 'old words', null, now() - interval '31 days', null),
  (msg(2), u(1), 'image', 'bad photo', 'a/reported.jpg', now() - interval '40 days', null),
  (msg(3), u(1), 'image', null, 'a/old.jpg', now() - interval '40 days', null),
  (msg(4), u(2), 'image', null, 'a/kept.jpg', now() - interval '29 days', null),
  (msg(5), u(2), 'text', 'new words', null, now(), null),
  (msg(6), u(2), 'text', 'removed', null, now() - interval '50 days', now() - interval '49 days');
update public.chat_messages set reply_to_id = msg(1) where id = msg(5);
insert into public.chat_reports (message_id, reporter_id, reason, created_at) values (msg(2), u(3), 'rude', now() - interval '35 days');
insert into public.friend_messages (id, chat_id, user_id, kind, body, media_path, duration_ms, created_at)
select x.id, c.id, u(1), x.kind, x.body, x.media, x.ms, x.at from (select id from public.friend_chats limit 1) c, (values
  (msg(7), 'text', 'old secret', null, null::int, now() - interval '31 days'),
  (msg(8), 'voice', null, 'b/old.m4a', 900, now() - interval '31 days'),
  (msg(9), 'voice', null, 'b/new.m4a', 900, now() - interval '3 days')) x (id, kind, body, media, ms, at);
delete from public.notifications;
insert into public.notifications (user_id, action_type, body, action_data, created_at) values
  (u(1), 'chat', 'old words', '{}', now() - interval '31 days'),
  (u(1), 'chat', 'new words', '{}', now()),
  (u(1), 'order', 'order filled', '{}', now() - interval '300 days'),
  (u(1), 'user_report', 'report "words"', jsonb_build_object('message_id', msg(2)), now() - interval '91 days'),
  (u(1), 'user_report', 'profile report', '{}', now() - interval '91 days');
insert into storage.objects (bucket_id, name, created_at, metadata) values
  ('chat-media', 'a/reported.jpg', now() - interval '40 days', '{"size": 10}'),
  ('chat-media', 'a/old.jpg', now() - interval '40 days', '{"size": 20}'),
  ('chat-media', 'a/kept.jpg', now() - interval '31 days', '{"size": 40}'),
  ('friend-media', 'b/old.m4a', now() - interval '31 days', '{"size": 80}'),
  ('friend-media', 'b/new.m4a', now() - interval '3 days', '{"size": 160}'),
  -- Same path in another bucket is not a chat file.
  ('avatars', 'a/old.jpg', now() - interval '400 days', '{"size": 320}');
