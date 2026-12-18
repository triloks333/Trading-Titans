-- Installed apps note a browsed gold/silver future or coin as market 'stock'
-- (SI=F, BTC). price-feed then asks for SI=F.NS / BTC.NS and gets a 404.
-- File those under the market they really belong to.
CREATE OR REPLACE FUNCTION public.note_hot_symbol(p_symbol text, p_market text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with v as (
    select upper(trim(p_symbol)) as sym, lower(trim(p_market)) as mkt
    where char_length(trim(coalesce(p_symbol, ''))) between 1 and 40
      and lower(trim(coalesce(p_market, ''))) in
          ('stock', 'crypto', 'us_stock', 'commodity', 'pakistan_stock', 'italy_stock')
  ), fixed as (
    select sym,
      case
        when mkt = 'stock' and sym like '%=F' then 'commodity'
        when mkt = 'stock'
             and exists (select 1 from public.quotes_cache q where q.symbol = sym and q.market = 'crypto')
             and not exists (select 1 from public.instruments i where i.symbol = sym)
          then 'crypto'
        else mkt
      end as mkt
    from v
  )
  insert into public.hot_symbols (symbol, market, seen_at)
  select sym, mkt, now() from fixed
  on conflict (symbol, market) do update set seen_at = excluded.seen_at;
$function$;

revoke execute on function public.note_hot_symbol(text, text) from public, anon;
grant execute on function public.note_hot_symbol(text, text) to authenticated;
