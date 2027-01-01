-- Data as version 2.1.5 leaves it, for the chats migration to carry over.
truncate public.friendships, public.user_blocks, public.notifications, public.friend_messages, public.friend_chat_state, public.friend_message_reports, public.chat_messages cascade;
insert into public.friendships (requester_id, addressee_id, status, created_at, accepted_at)
select r.id, b.id, 'accepted', now() - interval '3 days', now() - (case r.name when 'Dev' then interval '1 hour' else interval '2 days' end)
  from public.profiles r, public.profiles b where r.name in ('Asha', 'Chirag', 'Dev') and b.name = 'Boss';
insert into public.friend_messages (user_id, body, created_at)
select p.id, 'from ' || lower(p.name), now() - (case p.name when 'Asha' then interval '9 hours' when 'Chirag' then interval '8 hours' else interval '7 hours' end)
  from public.profiles p where p.name in ('Asha', 'Boss', 'Chirag');
insert into public.friend_chat_state (user_id, last_read_at, muted_until)
select p.id, case p.name when 'Boss' then now() else now() - interval '10 hours' end, case p.name when 'Asha' then now() + interval '8 hours' end
  from public.profiles p where p.name in ('Asha', 'Boss');
