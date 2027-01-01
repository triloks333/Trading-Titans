insert into public.profiles (name, is_admin) values
  ('Boss', true), ('Asha', false), ('Asha Rao', false), ('Ravi K.', false), ('Zed (NSE)', false),
  ('Guest Titan', false), ('Guest Titan', false), ('Sam', false), ('sam', false), ('रवि', false);

-- Posts p_body as p_from; returns who was alerted as "name:tag", sorted.
create function pg_temp.post(p_from text, p_body text, p_reply uuid default null, p_kind text default 'text') returns text
language plpgsql as $$
declare v uuid; begin
  insert into public.chat_messages (user_id, body, reply_to_id, kind)
  values ((select id from public.profiles where name = p_from limit 1), p_body, p_reply, p_kind) returning id into v;
  return coalesce((select string_agg(p.name || ':' || (n.action_data->>'tag'), ',' order by p.name collate "C")
    from public.notifications n join public.profiles p on p.id = n.user_id where n.action_data->>'message_id' = v::text), '');
end $$;
create function pg_temp.eq(p_what text, p_got text, p_want text) returns void language plpgsql as $$
begin if p_got is distinct from p_want then raise exception '%: got "%", want "%"', p_what, p_got, p_want; end if; end $$;

do $$
declare v_asha uuid; v_boss uuid; v_n integer;
begin
  perform pg_temp.eq('ordinary message', pg_temp.post('Asha', 'bought nifty today'), '');
  perform pg_temp.eq('null body', pg_temp.post('Asha', null, null, 'voice'), '');
  perform pg_temp.eq('mention', pg_temp.post('Boss', 'hi @asha, nice'), 'Asha:mention');
  perform pg_temp.eq('longest name wins', pg_temp.post('Boss', '@Asha Rao nice'), 'Asha Rao:mention');
  perform pg_temp.eq('two people', pg_temp.post('Boss', '@Asha Rao and @Asha'), 'Asha:mention,Asha Rao:mention');
  perform pg_temp.eq('whole names only', pg_temp.post('Boss', '@Ashamed'), '');
  perform pg_temp.eq('email is not a mention', pg_temp.post('Boss', 'me@asha.com'), '');
  perform pg_temp.eq('symbols in names', pg_temp.post('Boss', '@Ravi K. @Zed (NSE)!'), 'Ravi K.:mention,Zed (NSE):mention');
  perform pg_temp.eq('hindi name', pg_temp.post('Boss', 'hi @रवि'), 'रवि:mention');
  perform pg_temp.eq('self mention', pg_temp.post('Asha', 'I am @Asha'), '');
  perform pg_temp.eq('shared name alerts nobody', pg_temp.post('Boss', '@Guest Titan hi'), '');
  perform pg_temp.eq('shared name, none in room', pg_temp.post('Boss', '@Sam hi'), '');
  perform pg_temp.post('Sam', 'hello all');
  perform pg_temp.eq('shared name, one in room', pg_temp.post('Boss', '@Sam hi'), 'Sam:mention');

  perform pg_temp.eq('member @everyone', pg_temp.post('Asha', '@everyone buy'), '');
  perform pg_temp.post('Boss', '@everyone hello');
  select count(*) into v_n from public.notifications where action_data->>'tag' = '@everyone';
  perform pg_temp.eq('admin @everyone reaches all others', v_n::text, '9');

  select id into v_asha from public.chat_messages where body = 'bought nifty today';
  perform pg_temp.eq('reply', pg_temp.post('Boss', 'why?', v_asha), 'Asha:reply');
  perform pg_temp.eq('reply + mention is one alert', pg_temp.post('Boss', '@Asha why?', v_asha), 'Asha:reply');
  perform pg_temp.eq('image reply', pg_temp.post('Boss', null, v_asha, 'image'), 'Asha:reply');
  perform pg_temp.eq('reply to self', pg_temp.post('Asha', 'also', v_asha), '');
  perform pg_temp.eq('feed carries the original',
    (select reply_author_name || '|' || reply_body from public.chat_feed where body = 'why?'), 'Asha|bought nifty today');

  update public.profiles set chat_muted_until = now() + interval '1 hour' where name = 'Asha';
  perform pg_temp.eq('muted mention', pg_temp.post('Boss', '@Asha hi'), '');
  perform pg_temp.eq('muted reply', pg_temp.post('Boss', 'yo', v_asha), '');
  perform pg_temp.eq('muted still hears @everyone', (pg_temp.post('Boss', '@everyone x') like '%Asha:@everyone%')::text, 'true');
  update public.profiles set chat_muted_until = null;

  update public.chat_messages set deleted_at = now() where id = v_asha;
  perform pg_temp.eq('reply to a removed message', pg_temp.post('Boss', 'late', v_asha), '');
  perform pg_temp.eq('removed text is hidden',
    (select (reply_to_id is not null and reply_body is null and reply_author_name is null)::text from public.chat_feed where body = 'why?'), 'true');

  for i in 1..8 loop insert into public.profiles (name) values ('Bulk' || i || 'x'); end loop;
  perform pg_temp.post('Boss', '@bulk1x @bulk2x @bulk3x @bulk4x @bulk5x @bulk6x @bulk7x @bulk8x');
  select count(*) into v_n from public.notifications where body like '@bulk1x%';
  perform pg_temp.eq('at most five mentions', v_n::text, '5');
end $$;
