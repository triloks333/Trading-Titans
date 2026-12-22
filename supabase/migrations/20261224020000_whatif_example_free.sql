-- The What-If screen opens on an example (Reliance, 5 years) and, in app 2.1.4
-- and older, counted that as the free simulation of the day. Free accounts were
-- locked out before they could pick a stock of their own. The example no longer
-- counts; every other pick still does.
--
-- Undo: run the use_feature() part of 20261122090000_plan_limits_and_week_pass.sql.
create or replace function public.use_feature(p_feature text, p_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if p_feature not in ('whatif_day') then raise exception 'feature % is not client-metered', p_feature; end if;
  if p_ref like '____-__-__:stock:RELIANCE:5' then
    return jsonb_build_object(
      'allowed', true,
      'used', public.feature_used(auth.uid(), p_feature),
      'limit', public.user_limit(auth.uid(), p_feature),
      'tier', public.current_tier(auth.uid()),
      'usage_id', null);
  end if;
  return public.consume_feature(auth.uid(), p_feature, p_ref);
end;
$$;
revoke execute on function public.use_feature(text, text) from public, anon;
grant execute on function public.use_feature(text, text) to authenticated;
