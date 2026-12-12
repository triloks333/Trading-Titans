-- Schedules for the retention pushes in 20261212120000_retention_pushes.sql.
-- APPLYING THIS FILE STARTS REAL PUSHES TO USERS. Apply it only after the
-- dry-run counts look right (select public.rp_news_brief(); and so on).
--
-- Times are IST; pg_cron runs in UTC (IST = UTC + 5:30).
-- No push is scheduled between 22:00 and 08:00 IST.

do $$
declare j text;
begin
  foreach j in array array['rp-news-brief','rp-portfolio-close','rp-streak-saver',
                           'rp-winback','rp-weekly-rank','rp-big-mover','rp-chat-digest',
                           'intel-winback-daily'] loop
    perform cron.unschedule(j) where exists (select 1 from cron.job where jobname = j);
  end loop;
end $$;

-- 08:45 IST Mon-Fri. Holidays are skipped inside the function.
select cron.schedule('rp-news-brief',      '15 3 * * 1-5',      $$ select public.rp_news_brief(false) $$);
-- 15:45 IST Mon-Fri, after the 15:30 close.
select cron.schedule('rp-portfolio-close', '15 10 * * 1-5',     $$ select public.rp_portfolio_close(false) $$);
-- 19:30 IST daily.
select cron.schedule('rp-streak-saver',    '0 14 * * *',        $$ select public.rp_streak_saver(false) $$);
-- 18:00 IST daily. Replaces intel-winback-daily (unscheduled above; its
-- function is left in place so it can be put back with one cron.schedule).
select cron.schedule('rp-winback',         '30 12 * * *',       $$ select public.rp_winback(false) $$);
-- 09:00 IST Monday.
select cron.schedule('rp-weekly-rank',     '30 3 * * 1',        $$ select public.rp_weekly_rank(false) $$);
-- Every 15 minutes, 09:30-15:15 IST Mon-Fri.
select cron.schedule('rp-big-mover',       '0,15,30,45 4-9 * * 1-5', $$ select public.rp_big_mover(false) $$);
-- 20:00 IST daily.
select cron.schedule('rp-chat-digest',     '30 14 * * *',       $$ select public.rp_chat_digest(false) $$);
