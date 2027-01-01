create function pg_temp.eq(p_what text, p_got text, p_want text) returns void language plpgsql as $$
begin if p_got is distinct from p_want then raise exception '%: got "%", want "%"', p_what, p_got, p_want; end if; end $$;
create function pg_temp.id(p text) returns uuid language sql as $$ select id from public.profiles where name = p $$;
create function pg_temp.act(p text) returns void language sql as $$ select set_config('t.uid', pg_temp.id(p)::text, false) $$;
create function pg_temp.fails(p_what text, p_sql text, p_like text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then
    if sqlerrm not like p_like then raise exception '%: failed with "%", want "%"', p_what, sqlerrm, p_like; end if; return; end;
  raise exception '%: should have been refused', p_what;
end $$;

insert into auth.users (id, is_anonymous) select ('00000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid, i = 9 from generate_series(1, 9) i;
insert into public.profiles (id, name, email, is_admin, referral_code)
select ('00000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid, n, case when n = 'Boss' then 'manavagg2003@gmail.com' else lower(n) || '@x.in' end, n = 'Boss', 'REF' || i
  from unnest(array['Asha', 'Boss', 'Chirag', 'Dev', 'Esha', 'Farah', 'Gopal', 'Hari', 'Guest Titan']) with ordinality u(n, i);
update public.profiles set referred_by = pg_temp.id('Asha') where name = 'Hari';

do $$
declare a uuid := pg_temp.id('Asha'); b uuid := pg_temp.id('Boss'); c uuid := pg_temp.id('Chirag'); d uuid := pg_temp.id('Dev');
        g uuid := pg_temp.id('Guest Titan');
begin
  perform pg_temp.act('Asha');
  perform pg_temp.eq('strangers', public.friend_status(b), 'none');
  perform pg_temp.eq('self', public.friend_status(a), 'self');
  perform pg_temp.eq('send', public.send_friend_request(b), 'requested');
  perform pg_temp.eq('send twice', public.send_friend_request(b), 'requested');
  perform pg_temp.eq('one alert', (select count(*) || max(title) from public.notifications where user_id = b), '1Asha wants to be friends');
  perform pg_temp.fails('self add', format('select public.send_friend_request(%L)', a), '%yourself%');
  perform pg_temp.fails('guest target', format('select public.send_friend_request(%L)', g), '%can''t be added%');
  perform pg_temp.act('Boss');
  perform pg_temp.eq('incoming', public.friend_status(a), 'incoming');
  perform pg_temp.eq('accept', public.respond_friend_request(a, true), 'friends');
  perform pg_temp.eq('told', (select title from public.notifications where user_id = a), 'Boss accepted your friend request');
  perform pg_temp.act('Asha');
  perform pg_temp.eq('both ways', public.friend_status(b), 'friends');

  -- Nobody can accept their own request.
  perform public.send_friend_request(c);
  perform pg_temp.eq('self accept', public.respond_friend_request(c, true), 'requested');
  -- Declining is silent, and only they can revive it.
  perform pg_temp.act('Chirag');
  perform pg_temp.eq('decline', public.respond_friend_request(a, false), 'none');
  perform pg_temp.act('Asha');
  perform pg_temp.eq('decline is silent', public.friend_status(c), 'requested');
  perform public.remove_friend(c); perform public.send_friend_request(c);
  perform pg_temp.eq('no second alert', (select count(*)::text from public.notifications where user_id = c), '1');
  perform pg_temp.act('Chirag');
  perform public.respond_friend_request(a, false);
  perform pg_temp.eq('asking back accepts', public.send_friend_request(a), 'friends');

  -- Blocking ends it, hides the blocker, and says nothing.
  perform pg_temp.eq('block', public.block_user(a), 'blocked');
  perform pg_temp.act('Asha');
  perform pg_temp.eq('blocked side sees none', public.friend_status(c), 'none');
  perform pg_temp.fails('blocked request', format('select public.send_friend_request(%L)', c), '%can''t be added%');
  perform pg_temp.eq('hidden in search', (select count(*)::text from public.search_people('chirag')), '0');
  perform pg_temp.act('Chirag');
  perform pg_temp.eq('unblock', public.unblock_user(a), 'none');

  perform pg_temp.act('Asha');
  perform pg_temp.eq('search by name', (select string_agg(name || ':' || status, ',') from public.search_people('bos')), 'Boss:friends');
  perform pg_temp.eq('search by code', (select string_agg(name, ',') from public.search_people('ref4')), 'Dev');
  perform pg_temp.eq('no email search', (select count(*)::text from public.search_people('x.in')), '0');
  perform pg_temp.eq('no guests', (select count(*)::text from public.search_people('guest')), '0');
  perform pg_temp.eq('one letter', (select count(*)::text from public.search_people('a')), '0');
  perform pg_temp.eq('lists', (select string_agg(kind || ':' || name, ',') from public.my_friend_lists()), 'friend:Boss,suggested:Hari');

  -- The board: the admin friend ranks, and so does a friend with no trades.
  insert into public.orders (user_id, side, status, total, realized_pnl) values
    (b, 'sell', 'executed', 110, 10), (a, 'sell', 'executed', 105, 5), (d, 'sell', 'executed', 200, 100), (d, 'sell', 'executed', 200, 100);
  perform pg_temp.eq('friends board', (select string_agg(rank || name, ',' order by rank) from public.league_board('friends')), '1Boss,2Asha,3Hari');
  perform pg_temp.eq('week board unchanged', (select string_agg(coalesce(rank::text, '-') || name, ',' order by rank) from public.league_board('week')), '1Dev,-Asha');

  perform set_config('t.uid', g::text, false);
  perform pg_temp.fails('guest', format('select public.send_friend_request(%L)', a), '%permanent%');
end $$;

set role authenticated;
do $$ begin
  begin perform 1 from public.friendships; raise exception 'friendships readable'; exception when insufficient_privilege then null; end;
  begin perform public.friends_of(auth.uid()); raise exception 'friends_of callable'; exception when insufficient_privilege then null; end;
  perform public.my_friend_lists();
end $$;
reset role;
