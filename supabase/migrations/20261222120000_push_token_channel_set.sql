-- Which Android notification channels the build behind each push token has, so
-- push-notification only names channels that exist on that phone (an unknown one
-- drops the push into "Miscellaneous", with no pop-up).
--
-- 1 = builds up to 2.1.2, which never write this column. 2 = 2.1.3 on.
-- Applied to production on 22 Dec 2026 on Manav's yes.
-- See functions/_shared/push_channels.ts.
alter table public.push_tokens
    add column if not exists channel_set smallint not null default 1;
