-- Keep the team's shared demo account out of every ranking and prize.
--
-- demo@thetradingtitans.com holds a huge practice balance on purpose, so it must
-- not take places or rewards from real users. It joins the owner emails that the
-- league, the website leaderboard, the weekly awards and the Titans Cup already
-- leave out. The "friends" league scope still shows it to its own friends, as it
-- does for owners.
--
-- The functions are patched from their live definitions instead of being pasted
-- here, so nothing else in them can change by accident. Safe to run twice.
--
-- Rollback: remove the demo email from the same five places, and the added line
-- from rp_weekly_rank().

do $$
declare
  v_demo constant text := 'demo@thetradingtitans.com';
  v_old  text;
  v_new  text;
  v_fn   regprocedure;
begin
  foreach v_fn in array array[
    'public.league_board(text, integer)'::regprocedure,
    'public.award_weekly_podium(text)'::regprocedure,
    'public.award_paid_weekly(text)'::regprocedure,
    'public.contest_is_excluded(uuid)'::regprocedure
  ] loop
    v_old := pg_get_functiondef(v_fn);
    continue when position(v_demo in v_old) > 0;
    v_new := replace(v_old, '''manavagg2003@gmail.com'')',
                            '''manavagg2003@gmail.com'', ''' || v_demo || ''')');
    if v_new = v_old then
      raise exception '% has no owner list to extend', v_fn;
    end if;
    execute v_new;
  end loop;

  -- The Monday "you finished #N" push counts everyone who closed a trade.
  v_old := pg_get_functiondef('public.rp_weekly_rank(boolean)'::regprocedure);
  if position(v_demo in v_old) = 0 then
    v_new := replace(v_old, 'where o.status = ''executed'' and o.realized_pnl <> 0',
      'where o.status = ''executed'' and o.realized_pnl <> 0'
      || E'\n         and o.user_id not in (select id from public.profiles where email = ''' || v_demo || ''')');
    if v_new = v_old then
      raise exception 'rp_weekly_rank() has changed; add the demo account by hand';
    end if;
    execute v_new;
  end if;
end $$;

-- security_invoker = false must stay: see 20260913000100_leaderboard_excludes_owners.sql.
create or replace view public.leaderboard
  with (security_invoker = false) as
  select p.id,
         p.name,
         p.plan,
         p.total_realized_pnl,
         p.wallet_balance
    from public.profiles p
   where coalesce(p.is_admin, false) = false
     and coalesce(p.email, '') not in (
           'pawan.2u2@gmail.com',
           'triloks34@gmail.com',
           'mr.engineer5000@gmail.com',
           'manavagg2003@gmail.com',
           'demo@thetradingtitans.com'
         )
   order by p.total_realized_pnl desc;

do $$
begin
  if (select reloptions::text from pg_class where oid = 'public.leaderboard'::regclass)
       is distinct from '{security_invoker=false}'
     or has_table_privilege('authenticated', 'public.leaderboard', 'UPDATE')
     or has_table_privilege('anon', 'public.leaderboard', 'SELECT') then
    raise exception 'leaderboard lost its protections';
  end if;
end $$;
