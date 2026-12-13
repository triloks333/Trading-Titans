-- Fixes in-app "Delete account" (Apple Guideline 5.1.1(v)) on Android and iOS.
--
-- 1. 20261019000000_delete_user_account_rpc.sql was never applied to production,
--    so the app's rpc('delete_user_account') call got a 404 and showed
--    "Could not delete your account".
-- 2. Even with the function present, a handful of foreign keys to auth.users /
--    profiles are NO ACTION rather than CASCADE, so the delete failed for any
--    user with F&O positions, realized P&L rows, referrals, or moderation
--    actions. Those rows are cleared here before the auth user is deleted;
--    everything else cascades.

create or replace function public.delete_user_account()
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  -- Rows owned by the user whose FKs do not cascade.
  delete from public.fo_positions     where user_id = v_uid;
  delete from public.realized_pnl_log where user_id = v_uid;

  -- References to the user from other people's rows: keep the rows, drop the link.
  update public.profiles      set referred_by = null where referred_by = v_uid;
  update public.chat_messages set deleted_by  = null where deleted_by  = v_uid;
  delete from public.chat_mutes where muted_by = v_uid;  -- muted_by is NOT NULL

  -- Cascades to profiles, orders, holdings, wallet, chat, etc.
  delete from auth.users where id = v_uid;
end;
$$;

revoke all on function public.delete_user_account() from public, anon;
grant execute on function public.delete_user_account() to authenticated;

notify pgrst, 'reload schema';
