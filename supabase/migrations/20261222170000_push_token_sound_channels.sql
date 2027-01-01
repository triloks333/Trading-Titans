-- Lets people choose the sound of each alert on their own phone.
--
-- Android fixes a channel's sound when the channel is created, so the app makes a
-- new channel for each choice, and a push has to name that channel to be heard with
-- it while the app is closed. This holds alert type -> channel id for one phone,
-- e.g. {"chat": "chat_sound_mb2k1x"}. Which sound or song it is stays on the phone.
--
-- Run before deploying push-notification and before releasing the app version that
-- has Settings > Notification sounds. Safe on its own: older apps never write it.
-- See functions/_shared/push_channels.ts.
alter table public.push_tokens
    add column if not exists sound_channels jsonb not null default '{}'::jsonb;

alter table public.push_tokens
    drop constraint if exists push_tokens_sound_channels_small;
alter table public.push_tokens
    add constraint push_tokens_sound_channels_small
    check (jsonb_typeof(sound_channels) = 'object' and pg_column_size(sound_channels) < 4096);
