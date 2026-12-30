-- Every top-up and plan under Rs 100 (asked by Manav, 30 Dec 2026).
--
-- THIS CHANGES LIVE PRICES the moment it runs, in every installed app: the plans
-- screen, the web portal and the checkout all read this table, so what people see
-- and what they are charged change together. Run it only with Manav's go, then call
-- winback-reminders with {"links_only": true} to cancel payment links that were
-- made at the old prices.
--
-- Yearly plans go off sale for now (nobody ever bought one). `pro_week` stays on
-- sale at Rs 29 for app versions up to 2.1.7, whose pop-up offers it by name; the
-- new version no longer shows it.

update public.plan_catalogue c
   set price_paise = v.paise, price_usd_cents = v.cents,
       compare_at_paise = null, compare_at_usd_cents = null, sale_ends_at = null
  from (values
    ('topup_mini',    2900, 49),
    ('topup_boost',   4900, 59),
    ('topup_plus',    7900, 89),
    ('topup_max',     9900, 99),
    ('pro_monthly',   5900, 69),
    ('titan_monthly', 9900, 99)
  ) as v(sku, paise, cents)
 where c.sku = v.sku;

update public.plan_catalogue set is_active = false where sku in ('pro_annual', 'titan_annual');

do $$
begin
  if exists (select 1 from public.plan_catalogue
              where is_active and (price_paise >= 10000 or coalesce(price_usd_cents, 0) >= 100)) then
    raise exception 'something on sale still costs Rs 100 or more';
  end if;
end $$;
