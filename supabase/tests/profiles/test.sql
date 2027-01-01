\set ON_ERROR_STOP on
create or replace function public.ok(b boolean, label text) returns text language plpgsql as $$
begin
  if b is not true then raise exception 'FAILED: %', label; end if;
  return 'ok  ' || label;
end $$;
-- Runs q and passes when it fails with a message like pat.
create or replace function public.refuses(q text, pat text, label text) returns text language plpgsql as $$
begin
  begin
    execute q;
  exception when others then
    if sqlerrm like pat then return 'ok  ' || label; end if;
    raise exception 'FAILED: % (got: %)', label, sqlerrm;
  end;
  raise exception 'FAILED: % (it was allowed)', label;
end $$;

\set asha '00000000-0000-0000-0000-00000000a001'
\set ravi '00000000-0000-0000-0000-00000000a002'
\set boss '00000000-0000-0000-0000-00000000a003'
\set mail '00000000-0000-0000-0000-00000000a004'
insert into profiles (id, name, email, phone, wallet_balance, is_admin) values
  (:'asha', 'Asha', 'asha@example.com', '999', 5000, false),
  (:'ravi', 'Ravi', 'ravi@example.com', '888', 6000, false),
  (:'boss', 'Boss', 'boss@example.com', '777', 7000, true),
  (:'mail', 'someone@example.com', 'someone@example.com', null, 0, false);
insert into test_tiers values (:'asha', 'pro');
insert into orders (user_id, side, market, instrument_type, status, total, realized_pnl, created_at) values
  (:'asha', 'buy',  'stock',  'EQUITY', 'executed',  1000, 0, now()),
  (:'asha', 'sell', 'stock',  'EQUITY', 'executed',  1200, 200, now()),
  (:'asha', 'sell', 'crypto', 'EQUITY', 'executed',  900, -100, now() - interval '60 days'),
  (:'asha', 'buy',  'stock',  'OPTION', 'executed',  500, 0, now()),
  (:'asha', 'buy',  'stock',  'FUTURE', 'executed',  500, 0, now()),
  (:'asha', 'buy',  'stock',  'EQUITY', 'cancelled', 500, 0, now()),
  (:'ravi', 'sell', 'stock',  'EQUITY', 'executed',  500, 50, now());
insert into realized_pnl_log (user_id, pnl_amount, pnl_type) values (:'asha', 75, 'expiry_settlement');

set role authenticated;
select set_config('request.jwt.sub', :'ravi', false);

-- What others can read
select ok(public_profile(:'asha') @> '{"name":"Asha","tier":"pro","trades":5,"closed":3,"won":2,"closed_30d":2,"won_30d":2,"fo_trades":2,"options_trades":1,"futures_trades":1,"crypto_trades":1,"stock_trades":2,"best_trade_pct":20.0,"is_me":false}', 'counts come from the trade records, including expired contracts');
select ok(not exists (select 1 from jsonb_object_keys(public_profile(:'asha')) k where k ~ '(email|phone|wallet|balance|pnl|subscription|referr|country|location)'), 'no private field names');
select ok(public_profile(:'asha')::text !~ '(example\.com|999|5000)', 'no private values');
select ok(public_profile(:'mail') ->> 'name' = 'Titan', 'an email used as a name is hidden');
select ok((select count(*) = 1 from profiles), 'the profiles table still shows only your own row');
select ok(public_profile(gen_random_uuid()) is null, 'unknown member');

-- Setting a photo
insert into storage.objects (bucket_id, name) values ('avatars', :'ravi' || '/1.jpg');
select refuses(format('insert into storage.objects (bucket_id, name) values (''avatars'', %L)', :'asha' || '/1.jpg'), '%row-level security%', 'no uploading into someone else''s folder');
select set_my_avatar(:'ravi' || '/1.jpg');
select ok(public_profile(:'ravi') ->> 'avatar_path' = :'ravi' || '/1.jpg', 'photo set');
select ok((select count(*) = 1 and min(avatar_path) = :'ravi' || '/1.jpg' from user_avatars(array[:'ravi', :'asha']::uuid[])), 'photo lookup skips people without one');
select refuses(format('select set_my_avatar(%L)', :'asha' || '/1.jpg'), 'avatar: %', 'someone else''s file refused');
select refuses(format('select set_my_avatar(%L)', :'ravi' || '/2.jpg'), 'avatar: %', 'a file that isn''t there refused');
select refuses('select set_my_avatar(''https://evil.example/x.jpg'')', 'avatar: %', 'an outside link refused');
select refuses('update profiles set avatar_path = ''x''', '%permission denied%', 'no direct write');
select set_config('request.jwt.claims', '{"is_anonymous":true}', false);
select refuses(format('select set_my_avatar(%L)', :'ravi' || '/1.jpg'), 'avatar: create a free account%', 'guests can''t set a photo');
select refuses(format('insert into storage.objects (bucket_id, name) values (''avatars'', %L)', :'ravi' || '/3.jpg'), '%row-level security%', 'guests can''t upload');
select set_config('request.jwt.claims', '', false);

-- Reporting
select set_config('request.jwt.sub', :'asha', false);
select ok((select count(*) = 0 from storage.objects), 'nobody can list other people''s photos');
select report_profile(:'ravi', 'photo');
select report_profile(:'ravi', 'name');
select refuses(format('select report_profile(%L, ''photo'')', :'asha'), '%report yourself%', 'no self report');
select ok((select count(*) = 0 from profile_reports), 'members can''t read reports');
select refuses(format('select admin_remove_avatar(%L, true)', :'ravi'), 'admin only', 'only admins remove photos');

select set_config('request.jwt.sub', :'boss', false);
select ok((select count(*) = 2 from profile_reports), 'admins read reports');
select ok(admin_remove_avatar(:'ravi', true) = :'ravi' || '/1.jpg', 'an admin takes the photo down');
select ok(public_profile(:'ravi') -> 'avatar_path' = 'null'::jsonb, 'photo gone');
select set_config('request.jwt.sub', :'ravi', false);
select refuses(format('select set_my_avatar(%L)', :'ravi' || '/1.jpg'), 'avatar: your photo was removed%', 'a blocked member can''t put it back');
select refuses(format('insert into storage.objects (bucket_id, name) values (''avatars'', %L)', :'ravi' || '/4.jpg'), '%row-level security%', 'a blocked member can''t upload');
select set_my_avatar(null);
reset role;
select ok((select count(*) = 1 from notifications where user_id = :'boss' and action_type = 'profile'), 'admins are alerted once a day per member');

-- Cup leaderboard
insert into contests (slug, title, starts_at, ends_at, join_closes_at)
values ('test-week', 'Test', now() - interval '1 day', now() + interval '1 day', now() + interval '1 hour');
insert into contest_entries (contest_id, user_id, cash, trades) select id, :'asha', 1010000, 3 from contests where slug = 'test-week';
set role authenticated;
select ok((select user_id = :'asha' and rank = 1 from contest_board((select id from contests where slug = 'test-week'))), 'a Cup row says whose it is');
reset role;

-- Signed-out visitors
set role anon;
select refuses(format('select public_profile(%L)', :'asha'), '%permission denied%', 'signed-out visitors can''t read profiles');
select refuses(format('select * from user_avatars(array[%L]::uuid[])', :'asha'), '%permission denied%', 'or photos');
select refuses('select * from contest_board()', '%permission denied%', 'or the Cup board');
reset role;

-- Editing your own profile
insert into auth.users (id, email) values (:'asha', 'asha@example.com'), (:'ravi', 'login@example.com') on conflict (id) do update set email = excluded.email;
set role authenticated;
select set_config('request.jwt.sub', :'asha', false);
select update_my_profile('  Asha   Patel ', ' Learning  options ', '98765 43210');
select ok((select name = 'Asha Patel' and bio = 'Learning options' and phone = '+919876543210' from profiles where id = :'asha'), 'name, bio and number saved and tidied');
select ok(public_profile(:'asha') ->> 'bio' = 'Learning options' and public_profile(:'asha')::text !~ '9876543210', 'the bio is public, the number is not');
select update_my_profile('Asha Patel', '', '');
select ok((select bio is null and phone is null from profiles where id = :'asha'), 'blank clears the bio and number');
select update_my_profile('Asha Patel', null, '+44 7911 123456');
select ok((select phone = '+447911123456' from profiles where id = :'asha'), 'a number from another country');
select refuses('select update_my_profile(''Asha Patel'', null, ''12345'')', 'profile: enter your phone number%', 'a number without its country code');
select refuses(format('select update_my_profile(%L, null, null)', n), 'profile: %', 'name refused: ' || l)
  from (values ('A', 'too short'), (repeat('a', 41), 'too long'), ('me@example.com', 'an email'), ('12345', 'only digits'), (E'\u200B\u200B\u200B', 'invisible'),
               ('Trading Titans', 'our name'), ('TradingTitan Help', 'our name'), ('Titan Support', 'support'), ('ADMIN', 'admin'), ('everyone', 'everyone')) v(n, l);
select refuses('select update_my_profile(''Asha Patel'', repeat(''a'', 121), null)', 'profile: your bio can have%', 'bio too long');
select refuses('select update_my_profile(''Asha Patel'', ''join www.example.com'', null)', 'profile: links%', 'no links in a bio');
select refuses('update profiles set name = ''x''', '%permission denied%', 'no direct write to the name');
select refuses('select profile_text_allowed(''x'')', '%permission denied%', 'the word check is internal');
select refuses(format('select admin_clear_bio(%L)', :'asha'), 'admin only', 'only admins clear bios');
select update_my_profile(U&'\0906\0936\093E \0930\093E\091C', null, null);
select ok((select name = U&'\0906\0936\093E \0930\093E\091C' from profiles where id = :'asha'), 'a Hindi name');
select update_my_profile('Badminton Asha', null, null);
select ok((select name = 'Badminton Asha' from profiles where id = :'asha'), 'reserved words only count as whole words');
select update_my_profile('Asha 4', null, null);
select update_my_profile('Asha 5', null, null);
select refuses('select update_my_profile(''Asha 6'', null, null)', 'profile: you have changed your name a lot%', 'five name changes a day');
select update_my_profile('Asha 5', 'Still fine', null);
select ok((select bio = 'Still fine' from profiles where id = :'asha'), 'the bio still saves after that');
select set_config('request.jwt.sub', :'mail', false);
select update_my_profile('someone@example.com', null, '9876543211');
select ok((select phone = '+919876543211' from profiles where id = :'mail'), 'an old name that breaks the rules doesn''t block other changes');
select set_config('request.jwt.claims', '{"is_anonymous":true}', false);
select refuses('select update_my_profile(''Guest'', null, null)', 'profile: create a free account%', 'guests can''t edit');
select set_config('request.jwt.claims', '', false);
select set_config('request.jwt.sub', :'boss', false);
select update_my_profile('Titans Support', null, null);
select ok((select name = 'Titans Support' from profiles where id = :'boss'), 'admins may use reserved names');
select admin_clear_bio(:'asha');
reset role;
select ok((select bio is null from profiles where id = :'asha'), 'an admin clears a bio');

-- The chat rules' word check, once it exists
create function public.chat_has_blocked_word(p_text text) returns boolean language sql immutable as $$ select p_text ~* 'badword' $$;
set role authenticated;
select set_config('request.jwt.sub', :'ravi', false);
select refuses('select update_my_profile(''Badword Ravi'', null, null)', 'profile: that name breaks%', 'abusive names refused');
select refuses('select update_my_profile(''Ravi'', ''badword'', null)', 'profile: your bio breaks%', 'abusive bios refused');
reset role;

-- A confirmed email change
update auth.users set email = 'new@example.com' where id = :'asha';
select ok((select email = 'new@example.com' from profiles where id = :'asha'), 'a confirmed email reaches the profile');
update auth.users set email = 'other@example.com' where id = :'ravi';
select ok((select email = 'ravi@example.com' from profiles where id = :'ravi'), 'a profile email that differed is left alone');
set role anon;
select refuses('select update_my_profile(''x'', null, null)', '%permission denied%', 'signed-out visitors can''t edit');
reset role;
