-- Block anonymous Watch Together guests from reading or writing personal
-- sync tables and personal Realtime channels. Supabase anonymous sign-ins
-- receive the `authenticated` role with `auth.jwt() ->> 'is_anonymous' = 'true'`;
-- they should only be able to join Watch Together rooms.
--
-- Safe to run more than once: automatic setup runs it on every set-up.

drop policy if exists "own progress: select" on public.watch_progress;
create policy "own progress: select" on public.watch_progress
  for select to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own progress: insert" on public.watch_progress;
create policy "own progress: insert" on public.watch_progress
  for insert to authenticated
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own progress: update" on public.watch_progress;
create policy "own progress: update" on public.watch_progress
  for update to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false))
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own progress: delete" on public.watch_progress;
create policy "own progress: delete" on public.watch_progress
  for delete to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));

drop policy if exists "own watchlist: select" on public.watchlist_entries;
create policy "own watchlist: select" on public.watchlist_entries
  for select to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own watchlist: insert" on public.watchlist_entries;
create policy "own watchlist: insert" on public.watchlist_entries
  for insert to authenticated
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own watchlist: update" on public.watchlist_entries;
create policy "own watchlist: update" on public.watchlist_entries
  for update to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false))
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own watchlist: delete" on public.watchlist_entries;
create policy "own watchlist: delete" on public.watchlist_entries
  for delete to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));

drop policy if exists "own profiles: select" on public.profiles;
create policy "own profiles: select" on public.profiles
  for select to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own profiles: insert" on public.profiles;
create policy "own profiles: insert" on public.profiles
  for insert to authenticated
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own profiles: update" on public.profiles;
create policy "own profiles: update" on public.profiles
  for update to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false))
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own profiles: delete" on public.profiles;
create policy "own profiles: delete" on public.profiles
  for delete to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));

drop policy if exists "own settings: select" on public.account_settings;
create policy "own settings: select" on public.account_settings
  for select to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own settings: insert" on public.account_settings;
create policy "own settings: insert" on public.account_settings
  for insert to authenticated
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own settings: update" on public.account_settings;
create policy "own settings: update" on public.account_settings
  for update to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false))
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own settings: delete" on public.account_settings;
create policy "own settings: delete" on public.account_settings
  for delete to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));

drop policy if exists "own lists: select" on public.lists;
create policy "own lists: select" on public.lists
  for select to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own lists: insert" on public.lists;
create policy "own lists: insert" on public.lists
  for insert to authenticated
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own lists: update" on public.lists;
create policy "own lists: update" on public.lists
  for update to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false))
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own lists: delete" on public.lists;
create policy "own lists: delete" on public.lists
  for delete to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));

drop policy if exists "own list entries: select" on public.list_entries;
create policy "own list entries: select" on public.list_entries
  for select to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own list entries: insert" on public.list_entries;
create policy "own list entries: insert" on public.list_entries
  for insert to authenticated
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own list entries: update" on public.list_entries;
create policy "own list entries: update" on public.list_entries
  for update to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false))
  with check ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));
drop policy if exists "own list entries: delete" on public.list_entries;
create policy "own list entries: delete" on public.list_entries
  for delete to authenticated
  using ((select auth.uid()) = user_id and not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false));

drop policy if exists "bluebox: read own topics" on realtime.messages;
create policy "bluebox: read own topics" on realtime.messages
  for select to authenticated
  using (not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false)
         and realtime.topic() in ('bluebox-remote:' || (select auth.uid())::text,
                                  'bluebox-sync:' || (select auth.uid())::text));

drop policy if exists "bluebox: broadcast to own remote topic" on realtime.messages;
create policy "bluebox: broadcast to own remote topic" on realtime.messages
  for insert to authenticated
  with check (not coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false)
              and realtime.messages.extension = 'broadcast'
              and realtime.topic() = 'bluebox-remote:' || (select auth.uid())::text);
