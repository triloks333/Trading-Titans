-- The same upsert the app sends when it registers a phone.
create function pg_temp.register(p_as uuid, p_user uuid, p_token text, p_set int) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.sub', p_as::text, true);
  set local role authenticated;
  insert into public.push_tokens (user_id, token, platform, is_active, channel_set) values (p_user, p_token, 'android', true, p_set)
  on conflict (token) do update set user_id = excluded.user_id, platform = excluded.platform, is_active = excluded.is_active, channel_set = excluded.channel_set;
  reset role;
end $$;
do $$ begin
  perform pg_temp.register('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000a', 'phone', 1);
  perform pg_temp.register('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000a', 'phone', 2);
  perform pg_temp.register('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000a', 'tablet', 1);
  assert (select count(*) = 2 and max(channel_set) = 2 from public.push_tokens), 'same account re-registers in place';
  perform pg_temp.register('00000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000b', 'phone', 2);
  assert (select user_id = '00000000-0000-0000-0000-00000000000b' from public.push_tokens where token = 'phone'), 'phone follows the new account';
  assert (select count(*) = 1 from public.push_tokens where user_id = '00000000-0000-0000-0000-00000000000a'), 'other devices are kept';
  begin
    perform pg_temp.register('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000c', 'phone', 1);
    raise exception 'registering for someone else was allowed';
  exception when insufficient_privilege then null; end;
  assert (select user_id = '00000000-0000-0000-0000-00000000000b' from public.push_tokens where token = 'phone'), 'a refused attempt changes nothing';
  for i in 1..5 loop perform public.push_allowed('00000000-0000-0000-0000-00000000000a', 'news'); end loop;
  assert not public.push_allowed('00000000-0000-0000-0000-00000000000a', 'news'), 'news is still limited';
  assert public.push_allowed('00000000-0000-0000-0000-00000000000a', 'chat'), 'chat is never limited';
end $$;
