-- Lametna: separate super-admin authority from ordinary moderator authority
-- for profile writes.  Keep is_admin() unchanged: existing moderation and
-- room/game authorization intentionally treats moderators as admins.

create or replace function public.is_super_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
      from public.profiles p
     where p.id = auth.uid()
       and p.role = 'admin'
  );
$$;

-- Moderators retain the self-update policy for personal fields, but no longer
-- receive the all-profile write policy intended for administrators.
drop policy if exists profiles_admin_update on public.profiles;
create policy profiles_admin_update on public.profiles for update
  using (public.is_super_admin())
  with check (public.is_super_admin());

-- Only trusted database execution contexts (SECURITY DEFINER RPCs/service
-- role) and an actual admin may write server-owned fields. PostgREST clients
-- run as anon/authenticated; their values for protected fields are restored
-- even when the row policy permits an update to the caller's own profile.
-- This preserves score updates in the existing SECURITY DEFINER game resolver
-- and the dedicated guest-upgrade/account-deletion RPCs.
create or replace function public.tg_protect_profile_stats()
returns trigger
language plpgsql
security invoker
set search_path = public
as $$
begin
  if public.is_super_admin() then
    return new;
  end if;

  -- SECURITY DEFINER RPCs run with their trusted owner as current_user; do not
  -- confuse that server-side context with a direct PostgREST client update.
  if current_user not in ('anon', 'authenticated') then
    return new;
  end if;

  new.id           := old.id;
  new.role         := old.role;
  new.total_points := old.total_points;
  new.games_played := old.games_played;
  new.games_won    := old.games_won;
  new.win_streak   := old.win_streak;
  new.best_streak  := old.best_streak;
  new.is_guest     := old.is_guest;
  new.deleted_at   := old.deleted_at;
  new.created_at   := old.created_at;
  return new;
end;
$$;

drop trigger if exists profiles_protect_stats on public.profiles;
create trigger profiles_protect_stats before update on public.profiles
  for each row execute function public.tg_protect_profile_stats();
