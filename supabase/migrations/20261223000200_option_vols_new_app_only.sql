-- Option prices from NSE's close, only for people whose app shows them.
--
-- App updates are optional, so 2.1.3 and older stay in use after 2.1.4 is out.
-- Those versions show the flat-volatility price, and the order engine must fill
-- their orders at that price. Only 2.1.4 and newer call option_vols() as the
-- signed-in person, so that call itself says which price their screen shows.
-- option_vols() notes the person, and the order functions ask option_vols_for().

create table if not exists public.option_vol_users (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  first_seen timestamptz not null default now()
);
alter table public.option_vol_users enable row level security;
revoke all on public.option_vol_users from anon, authenticated;

-- The calculation, unchanged. Only the two functions below call it.
alter function public.option_vols(text) rename to nse_option_vols;
revoke all on function public.nse_option_vols(text) from public, anon, authenticated;

-- For the app, and for market-quote and market-history, which have no signed-in person.
create function public.option_vols(p_underlying text)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v jsonb := public.nse_option_vols(p_underlying);
begin
  -- Only once they were given numbers: with [] the app keeps showing the flat price.
  if v <> '[]'::jsonb and auth.uid() is not null then
    insert into public.option_vol_users (user_id)
    select id from public.profiles where id = auth.uid()
    on conflict do nothing;
  end if;
  return v;
end;
$$;
revoke all on function public.option_vols(text) from public;
grant execute on function public.option_vols(text) to anon, authenticated, service_role;

-- For the order functions: [] (the flat price) unless this person's app shows the new one.
create function public.option_vols_for(p_user uuid, p_underlying text)
returns jsonb
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $$
  select case when exists (select 1 from public.option_vol_users where user_id = p_user)
    then public.nse_option_vols(p_underlying) else '[]'::jsonb end;
$$;
revoke all on function public.option_vols_for(uuid, text) from public, anon, authenticated;
grant execute on function public.option_vols_for(uuid, text) to service_role;
