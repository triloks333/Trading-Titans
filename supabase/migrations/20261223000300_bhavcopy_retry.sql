-- NSE's daily derivatives file, retried until it is in.
--
-- The job ran once, at 7:00 PM IST, and the function takes the newest file NSE has.
-- When NSE published later than that, the job loaded the previous day again and the
-- day was never fetched: 5 of the 21 trading days from 23 Nov to 22 Dec 2026 are
-- missing. Option prices (nse_option_vols) then stay on an older close.
--
-- Now it runs every 30 minutes from 6:30 to 11:00 PM IST and asks for one date: the
-- newest weekday of the last 7 days that is not in the table. So today comes first,
-- then a day missed earlier in the week. With nothing missing it makes no request.
-- An exchange holiday has no file, so it is asked for until it is a week old; each
-- of those requests is a quick 502 that changes nothing.
--
-- The job's own command is edited rather than rewritten, because it holds a key.
do $$
declare
  j record;
  cmd text;
begin
  select jobid, command into strict j from cron.job where jobname = 'sync_nse_bhavcopy_daily';
  if j.command like '%sync-nse-bhavcopy?date=%' then return; end if;

  cmd := replace(j.command, 'sync-nse-bhavcopy''', 'sync-nse-bhavcopy?date='' || m.d');
  cmd := regexp_replace(cmd, ';\s*$', '') || $q$
  from (
    select to_char(g, 'YYYYMMDD') as d
    from generate_series((now() at time zone 'Asia/Kolkata')::date - 6, (now() at time zone 'Asia/Kolkata')::date, interval '1 day') g
    where extract(isodow from g) < 6
      and not exists (select 1 from public.nse_fo_bhavcopy b where b.trading_date = g::date)
    order by g desc
    limit 1
  ) m;$q$;
  if cmd not like '%?date='' || m.d%' then raise exception 'unexpected job command'; end if;

  perform cron.alter_job(j.jobid, schedule := '*/30 13-17 * * 1-5', command := cmd);
end $$;
