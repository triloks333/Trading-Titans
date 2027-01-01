-- The Cup leaderboard shows everyone who joined.
--
-- It used to return only ranked players plus the caller, so in a week where nobody
-- had made enough trades yet every player saw a board with just themselves on it.
-- Ranked players still come first and ranks, badges and winners are unchanged. The
-- rest follow with a null rank, most active first. Disqualified entries stay hidden
-- from everyone but their owner.
--
-- Released apps skip rows with a null rank unless they are the caller's own, so
-- they look the same as before.

create or replace function public.contest_board(p_contest_id uuid default null, p_limit integer default 100)
returns table (
  rank         integer,
  name         text,
  equity       numeric,
  return_pct   numeric,
  trades       integer,
  qualified    boolean,
  is_me        boolean,
  badge        text,
  ranked_count integer
)
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  with t as (
    select coalesce(p_contest_id, public.contest_live_id()) as id
  ),
  board as (
    select b.*, b.user_id = auth.uid() as mine,
           row_number() over (order by b.rank nulls last, b.trades desc, b.equity desc, e.joined_at, b.user_id) as pos
      from t
      cross join lateral public.contest_board_rows(t.id) b
      join public.contest_entries e on e.contest_id = t.id and e.user_id = b.user_id
     where not e.disqualified or b.user_id = auth.uid()
  )
  select b.rank,
         coalesce(nullif(trim(b.name), ''), 'Titan'),
         b.equity, b.return_pct, b.trades, b.qualified,
         coalesce(b.mine, false),
         (select cb.badge from public.contest_badges cb
           where cb.user_id = b.user_id and cb.contest_id = (select id from t)),
         b.ranked_count
    from board b
   where b.pos <= least(greatest(p_limit, 1), 500) or b.mine
   order by b.pos;
$$;
