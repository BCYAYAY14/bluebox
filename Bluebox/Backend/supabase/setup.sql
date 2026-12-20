-- Bluebox: everything your Supabase project needs, in one file.
-- Paste it into Dashboard › SQL Editor › New query and click Run.
-- It's the files in migrations/ in order; keep them in sync if you change any.

-- Bluebox library sync: watch progress and watchlist, one row per (user, media key).
--
-- Every row belongs to auth.uid(). Clients never send user_id: the column
-- defaults to auth.uid() and RLS rejects anything else. Writes go through the
-- sync_* functions, which apply the same merge rules as the app
-- (Domain/WatchProgress.swift ProgressMerge, Domain/WatchlistSync.swift
-- WatchlistMerge) so every device converges on the same value.
--
-- server_updated_at is set by the database whenever a row actually changes.
-- Clients pull with a keyset cursor on (server_updated_at, media_key).

create table public.watch_progress (
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  media_key text not null check (char_length(media_key) between 1 and 200),
  position double precision not null check (position >= 0),
  duration double precision check (duration is null or duration > 0),
  is_completed boolean not null default false,
  updated_at timestamptz not null,
  device_id text check (device_id is null or char_length(device_id) <= 100),
  server_updated_at timestamptz not null default clock_timestamp(),
  primary key (user_id, media_key)
);

create table public.watchlist_entries (
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  media_key text not null check (char_length(media_key) between 1 and 200),
  title jsonb not null check (octet_length(title::text) <= 16384),
  added_at timestamptz not null,
  is_removed boolean not null default false,
  updated_at timestamptz not null,
  server_updated_at timestamptz not null default clock_timestamp(),
  primary key (user_id, media_key)
);

create index watch_progress_pull_idx on public.watch_progress (user_id, server_updated_at, media_key);
create index watchlist_entries_pull_idx on public.watchlist_entries (user_id, server_updated_at, media_key);

-- server_updated_at always comes from the database clock, never the client.
create function public.touch_server_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.server_updated_at := clock_timestamp();
  return new;
end;
$$;

create trigger watch_progress_touch before insert or update on public.watch_progress
  for each row execute function public.touch_server_updated_at();
create trigger watchlist_entries_touch before insert or update on public.watchlist_entries
  for each row execute function public.touch_server_updated_at();

-- Row level security: a user sees and changes only their own rows.
alter table public.watch_progress enable row level security;
alter table public.watchlist_entries enable row level security;

create policy "own progress: select" on public.watch_progress
  for select to authenticated using ((select auth.uid()) = user_id);
create policy "own progress: insert" on public.watch_progress
  for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "own progress: update" on public.watch_progress
  for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "own progress: delete" on public.watch_progress
  for delete to authenticated using ((select auth.uid()) = user_id);

create policy "own watchlist: select" on public.watchlist_entries
  for select to authenticated using ((select auth.uid()) = user_id);
create policy "own watchlist: insert" on public.watchlist_entries
  for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "own watchlist: update" on public.watchlist_entries
  for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "own watchlist: delete" on public.watchlist_entries
  for delete to authenticated using ((select auth.uid()) = user_id);

revoke all on public.watch_progress, public.watchlist_entries from anon;
grant select, insert, update, delete on public.watch_progress, public.watchlist_entries to authenticated;

-- Upserts a batch of progress records and returns the stored row for every key
-- in the batch, so the client learns the winner even when its write lost.
-- Incoming wins when (matching ProgressMerge): newer updated_at; on a tie,
-- completed beats not completed; then larger position; then larger device_id.
create function public.sync_progress(items jsonb)
returns setof public.watch_progress
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if jsonb_typeof(items) <> 'array' or jsonb_array_length(items) > 500 then
    raise exception 'items must be an array of at most 500 records' using errcode = '22023';
  end if;

  insert into public.watch_progress as e (media_key, position, duration, is_completed, updated_at, device_id)
  select distinct on (i.media_key)
         i.media_key, i.position, i.duration, coalesce(i.is_completed, false), i.updated_at, i.device_id
  from jsonb_to_recordset(items) as i (
    media_key text, position double precision, duration double precision,
    is_completed boolean, updated_at timestamptz, device_id text)
  order by i.media_key, i.updated_at desc
  on conflict (user_id, media_key) do update set
    position = excluded.position,
    duration = excluded.duration,
    is_completed = excluded.is_completed,
    updated_at = excluded.updated_at,
    device_id = excluded.device_id
  where excluded.updated_at > e.updated_at
     or (excluded.updated_at = e.updated_at and (
            (excluded.is_completed and not e.is_completed)
         or (excluded.is_completed = e.is_completed and (
                excluded.position > e.position
             or (excluded.position = e.position
                 and coalesce(excluded.device_id, '') > coalesce(e.device_id, ''))))));

  return query
    select p.* from public.watch_progress p
    where p.user_id = auth.uid()
      and p.media_key in (select x ->> 'media_key' from jsonb_array_elements(items) as x);
end;
$$;

-- Same for watchlist entries. Incoming wins when (matching WatchlistMerge):
-- newer updated_at; on a tie, present beats removed.
create function public.sync_watchlist(items jsonb)
returns setof public.watchlist_entries
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if jsonb_typeof(items) <> 'array' or jsonb_array_length(items) > 500 then
    raise exception 'items must be an array of at most 500 records' using errcode = '22023';
  end if;

  insert into public.watchlist_entries as e (media_key, title, added_at, is_removed, updated_at)
  select distinct on (i.media_key)
         i.media_key, i.title, i.added_at, coalesce(i.is_removed, false), i.updated_at
  from jsonb_to_recordset(items) as i (
    media_key text, title jsonb, added_at timestamptz, is_removed boolean, updated_at timestamptz)
  order by i.media_key, i.updated_at desc
  on conflict (user_id, media_key) do update set
    title = excluded.title,
    added_at = excluded.added_at,
    is_removed = excluded.is_removed,
    updated_at = excluded.updated_at
  where excluded.updated_at > e.updated_at
     or (excluded.updated_at = e.updated_at and e.is_removed and not excluded.is_removed);

  return query
    select w.* from public.watchlist_entries w
    where w.user_id = auth.uid()
      and w.media_key in (select x ->> 'media_key' from jsonb_array_elements(items) as x);
end;
$$;

revoke all on function public.sync_progress(jsonb), public.sync_watchlist(jsonb) from public, anon;
grant execute on function public.sync_progress(jsonb), public.sync_watchlist(jsonb) to authenticated;
revoke all on function public.touch_server_updated_at() from public, anon, authenticated;


-- Profiles: several people share one account, each with their own My List and
-- watch progress. Rows from before this migration belong to the 'default'
-- profile, which every account has implicitly.
--
-- The profile list itself syncs like the watchlist: newest updated_at wins,
-- and a removal is kept as a marker so it reaches other devices.

create table public.profiles (
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  id text not null check (char_length(id) between 1 and 64),
  name text not null check (char_length(name) between 1 and 40),
  symbol text not null default 'person.fill' check (char_length(symbol) <= 64),
  color smallint not null default 0 check (color between 0 and 15),
  is_removed boolean not null default false,
  updated_at timestamptz not null,
  server_updated_at timestamptz not null default clock_timestamp(),
  primary key (user_id, id)
);

create index profiles_pull_idx on public.profiles (user_id, server_updated_at, id);
create trigger profiles_touch before insert or update on public.profiles
  for each row execute function public.touch_server_updated_at();

alter table public.profiles enable row level security;
create policy "own profiles: select" on public.profiles
  for select to authenticated using ((select auth.uid()) = user_id);
create policy "own profiles: insert" on public.profiles
  for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "own profiles: update" on public.profiles
  for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "own profiles: delete" on public.profiles
  for delete to authenticated using ((select auth.uid()) = user_id);
revoke all on public.profiles from anon;
grant select, insert, update, delete on public.profiles to authenticated;

-- Scope library rows by profile.
alter table public.watch_progress add column profile_id text not null default 'default'
  check (char_length(profile_id) between 1 and 64);
alter table public.watchlist_entries add column profile_id text not null default 'default'
  check (char_length(profile_id) between 1 and 64);

alter table public.watch_progress drop constraint watch_progress_pkey;
alter table public.watch_progress add primary key (user_id, profile_id, media_key);
alter table public.watchlist_entries drop constraint watchlist_entries_pkey;
alter table public.watchlist_entries add primary key (user_id, profile_id, media_key);

drop index public.watch_progress_pull_idx;
drop index public.watchlist_entries_pull_idx;
create index watch_progress_pull_idx on public.watch_progress (user_id, profile_id, server_updated_at, media_key);
create index watchlist_entries_pull_idx on public.watchlist_entries (user_id, profile_id, server_updated_at, media_key);

-- Profile-aware sync functions. Same merge rules as before.
create function public.sync_progress_for(profile text, items jsonb)
returns setof public.watch_progress
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if profile is null or char_length(profile) not between 1 and 64 then
    raise exception 'invalid profile' using errcode = '22023';
  end if;
  if jsonb_typeof(items) <> 'array' or jsonb_array_length(items) > 500 then
    raise exception 'items must be an array of at most 500 records' using errcode = '22023';
  end if;

  insert into public.watch_progress as e (profile_id, media_key, position, duration, is_completed, updated_at, device_id)
  select distinct on (i.media_key)
         profile, i.media_key, i.position, i.duration, coalesce(i.is_completed, false), i.updated_at, i.device_id
  from jsonb_to_recordset(items) as i (
    media_key text, position double precision, duration double precision,
    is_completed boolean, updated_at timestamptz, device_id text)
  order by i.media_key, i.updated_at desc
  on conflict (user_id, profile_id, media_key) do update set
    position = excluded.position,
    duration = excluded.duration,
    is_completed = excluded.is_completed,
    updated_at = excluded.updated_at,
    device_id = excluded.device_id
  where excluded.updated_at > e.updated_at
     or (excluded.updated_at = e.updated_at and (
            (excluded.is_completed and not e.is_completed)
         or (excluded.is_completed = e.is_completed and (
                excluded.position > e.position
             or (excluded.position = e.position
                 and coalesce(excluded.device_id, '') > coalesce(e.device_id, ''))))));

  return query
    select p.* from public.watch_progress p
    where p.user_id = auth.uid() and p.profile_id = profile
      and p.media_key in (select x ->> 'media_key' from jsonb_array_elements(items) as x);
end;
$$;

create function public.sync_watchlist_for(profile text, items jsonb)
returns setof public.watchlist_entries
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if profile is null or char_length(profile) not between 1 and 64 then
    raise exception 'invalid profile' using errcode = '22023';
  end if;
  if jsonb_typeof(items) <> 'array' or jsonb_array_length(items) > 500 then
    raise exception 'items must be an array of at most 500 records' using errcode = '22023';
  end if;

  insert into public.watchlist_entries as e (profile_id, media_key, title, added_at, is_removed, updated_at)
  select distinct on (i.media_key)
         profile, i.media_key, i.title, i.added_at, coalesce(i.is_removed, false), i.updated_at
  from jsonb_to_recordset(items) as i (
    media_key text, title jsonb, added_at timestamptz, is_removed boolean, updated_at timestamptz)
  order by i.media_key, i.updated_at desc
  on conflict (user_id, profile_id, media_key) do update set
    title = excluded.title,
    added_at = excluded.added_at,
    is_removed = excluded.is_removed,
    updated_at = excluded.updated_at
  where excluded.updated_at > e.updated_at
     or (excluded.updated_at = e.updated_at and e.is_removed and not excluded.is_removed);

  return query
    select w.* from public.watchlist_entries w
    where w.user_id = auth.uid() and w.profile_id = profile
      and w.media_key in (select x ->> 'media_key' from jsonb_array_elements(items) as x);
end;
$$;

-- Older app builds call these; they now mean the default profile.
create or replace function public.sync_progress(items jsonb)
returns setof public.watch_progress
language sql
security invoker
set search_path = ''
as $$ select * from public.sync_progress_for('default', items) $$;

create or replace function public.sync_watchlist(items jsonb)
returns setof public.watchlist_entries
language sql
security invoker
set search_path = ''
as $$ select * from public.sync_watchlist_for('default', items) $$;

-- Newest updated_at wins; on a tie, present beats removed.
create function public.sync_profiles(items jsonb)
returns setof public.profiles
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if jsonb_typeof(items) <> 'array' or jsonb_array_length(items) > 50 then
    raise exception 'items must be an array of at most 50 profiles' using errcode = '22023';
  end if;

  insert into public.profiles as e (id, name, symbol, color, is_removed, updated_at)
  select distinct on (i.id)
         i.id, i.name, coalesce(i.symbol, 'person.fill'), coalesce(i.color, 0), coalesce(i.is_removed, false), i.updated_at
  from jsonb_to_recordset(items) as i (
    id text, name text, symbol text, color smallint, is_removed boolean, updated_at timestamptz)
  order by i.id, i.updated_at desc
  on conflict (user_id, id) do update set
    name = excluded.name,
    symbol = excluded.symbol,
    color = excluded.color,
    is_removed = excluded.is_removed,
    updated_at = excluded.updated_at
  where excluded.updated_at > e.updated_at
     or (excluded.updated_at = e.updated_at and e.is_removed and not excluded.is_removed);

  return query
    select p.* from public.profiles p
    where p.user_id = auth.uid()
      and p.id in (select x ->> 'id' from jsonb_array_elements(items) as x);
end;
$$;

revoke all on function public.sync_progress_for(text, jsonb), public.sync_watchlist_for(text, jsonb),
  public.sync_profiles(jsonb) from public, anon;
grant execute on function public.sync_progress_for(text, jsonb), public.sync_watchlist_for(text, jsonb),
  public.sync_profiles(jsonb) to authenticated;

-- Account settings: API keys, add-ons and app settings, so a new device signs
-- in and has them. One row per (user, key); the value is whatever the app
-- stores under that key (JSON text, or a key's plain text).
--
-- These are the account's own secrets in its own project: RLS keeps them to
-- the signed-in user, and the anon role can't read the table at all.
--
-- Syncs like the watchlist: newest updated_at wins, and a removal (a key
-- cleared in Settings) is kept as a marker so it reaches other devices.

create table public.account_settings (
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  key text not null check (char_length(key) between 1 and 200),
  value text check (value is null or octet_length(value) <= 262144),
  is_removed boolean not null default false,
  updated_at timestamptz not null,
  server_updated_at timestamptz not null default clock_timestamp(),
  primary key (user_id, key)
);

create index account_settings_pull_idx on public.account_settings (user_id, server_updated_at, key);
create trigger account_settings_touch before insert or update on public.account_settings
  for each row execute function public.touch_server_updated_at();

alter table public.account_settings enable row level security;
create policy "own settings: select" on public.account_settings
  for select to authenticated using ((select auth.uid()) = user_id);
create policy "own settings: insert" on public.account_settings
  for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "own settings: update" on public.account_settings
  for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "own settings: delete" on public.account_settings
  for delete to authenticated using ((select auth.uid()) = user_id);
revoke all on public.account_settings from anon;
grant select, insert, update, delete on public.account_settings to authenticated;

-- Upserts a batch of settings and returns the stored row for every key in the
-- batch. Incoming wins when its updated_at is newer (matching SettingsMerge).
create function public.sync_settings(items jsonb)
returns setof public.account_settings
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if jsonb_typeof(items) <> 'array' or jsonb_array_length(items) > 200 then
    raise exception 'items must be an array of at most 200 settings' using errcode = '22023';
  end if;

  insert into public.account_settings as e (key, value, is_removed, updated_at)
  select distinct on (i.key)
         i.key, case when coalesce(i.is_removed, false) then null else i.value end,
         coalesce(i.is_removed, false), i.updated_at
  from jsonb_to_recordset(items) as i (key text, value text, is_removed boolean, updated_at timestamptz)
  order by i.key, i.updated_at desc
  on conflict (user_id, key) do update set
    value = excluded.value,
    is_removed = excluded.is_removed,
    updated_at = excluded.updated_at
  where excluded.updated_at > e.updated_at;

  return query
    select s.* from public.account_settings s
    where s.user_id = auth.uid()
      and s.key in (select x ->> 'key' from jsonb_array_elements(items) as x);
end;
$$;

revoke all on function public.sync_settings(jsonb) from public, anon;
grant execute on function public.sync_settings(jsonb) to authenticated;

-- Realtime: signed-in devices hear when their rows change, so another
-- device's change shows up in a second or two (RLS still decides who hears
-- what). Skipped where there's no Realtime, like a plain Postgres test database.
do $$
declare
  t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['watch_progress', 'watchlist_entries', 'profiles', 'account_settings'] loop
      if not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;

-- Lists: My List stays the watchlist (so Trakt keeps working), plus each
-- profile's own lists ("Halloween", "Watch with Mia") and the titles on them.
-- Nothing existing is rewritten: My List only gains a nullable manual order.
--
-- Both tables sync like the watchlist: newest updated_at wins; on a tie,
-- present beats removed; a deleted list or entry is kept as a marker so the
-- deletion reaches other devices (Domain/UserLists.swift ListMerge).

create table public.lists (
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  profile_id text not null default 'default' check (char_length(profile_id) between 1 and 64),
  id text not null check (char_length(id) between 1 and 64),
  name text not null check (char_length(name) between 1 and 60),
  symbol text not null default 'list.bullet' check (char_length(symbol) <= 64),
  position double precision not null default 0,
  created_at timestamptz not null,
  is_removed boolean not null default false,
  updated_at timestamptz not null,
  server_updated_at timestamptz not null default clock_timestamp(),
  primary key (user_id, profile_id, id)
);

create table public.list_entries (
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  profile_id text not null default 'default' check (char_length(profile_id) between 1 and 64),
  list_id text not null check (char_length(list_id) between 1 and 64),
  media_key text not null check (char_length(media_key) between 1 and 200),
  -- One text key for the pull cursor, which pages on (server_updated_at, key).
  entry_key text generated always as (list_id || '/' || media_key) stored,
  title jsonb not null check (octet_length(title::text) <= 16384),
  position double precision not null default 0,
  added_at timestamptz not null,
  is_removed boolean not null default false,
  updated_at timestamptz not null,
  server_updated_at timestamptz not null default clock_timestamp(),
  primary key (user_id, profile_id, list_id, media_key)
);

create index lists_pull_idx on public.lists (user_id, profile_id, server_updated_at, id);
create index list_entries_pull_idx on public.list_entries (user_id, profile_id, server_updated_at, entry_key);
create trigger lists_touch before insert or update on public.lists
  for each row execute function public.touch_server_updated_at();
create trigger list_entries_touch before insert or update on public.list_entries
  for each row execute function public.touch_server_updated_at();

alter table public.lists enable row level security;
alter table public.list_entries enable row level security;

create policy "own lists: select" on public.lists
  for select to authenticated using ((select auth.uid()) = user_id);
create policy "own lists: insert" on public.lists
  for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "own lists: update" on public.lists
  for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "own lists: delete" on public.lists
  for delete to authenticated using ((select auth.uid()) = user_id);

create policy "own list entries: select" on public.list_entries
  for select to authenticated using ((select auth.uid()) = user_id);
create policy "own list entries: insert" on public.list_entries
  for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "own list entries: update" on public.list_entries
  for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "own list entries: delete" on public.list_entries
  for delete to authenticated using ((select auth.uid()) = user_id);

revoke all on public.lists, public.list_entries from anon;
grant select, insert, update, delete on public.lists, public.list_entries to authenticated;

-- Upserts a batch of lists and returns the stored row for every id in the batch.
create function public.sync_lists_for(profile text, items jsonb)
returns setof public.lists
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if profile is null or char_length(profile) not between 1 and 64 then
    raise exception 'invalid profile' using errcode = '22023';
  end if;
  if jsonb_typeof(items) <> 'array' or jsonb_array_length(items) > 500 then
    raise exception 'items must be an array of at most 500 records' using errcode = '22023';
  end if;

  insert into public.lists as e (profile_id, id, name, symbol, position, created_at, is_removed, updated_at)
  select distinct on (i.id)
         profile, i.id, i.name, coalesce(i.symbol, 'list.bullet'), coalesce(i.position, 0), i.created_at,
         coalesce(i.is_removed, false), i.updated_at
  from jsonb_to_recordset(items) as i (
    id text, name text, symbol text, position double precision, created_at timestamptz,
    is_removed boolean, updated_at timestamptz)
  order by i.id, i.updated_at desc
  on conflict (user_id, profile_id, id) do update set
    name = excluded.name,
    symbol = excluded.symbol,
    position = excluded.position,
    created_at = excluded.created_at,
    is_removed = excluded.is_removed,
    updated_at = excluded.updated_at
  where excluded.updated_at > e.updated_at
     or (excluded.updated_at = e.updated_at and e.is_removed and not excluded.is_removed);

  return query
    select l.* from public.lists l
    where l.user_id = auth.uid() and l.profile_id = profile
      and l.id in (select x ->> 'id' from jsonb_array_elements(items) as x);
end;
$$;

-- Same for the titles on them, keyed by (list_id, media_key).
create function public.sync_list_entries_for(profile text, items jsonb)
returns setof public.list_entries
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if profile is null or char_length(profile) not between 1 and 64 then
    raise exception 'invalid profile' using errcode = '22023';
  end if;
  if jsonb_typeof(items) <> 'array' or jsonb_array_length(items) > 500 then
    raise exception 'items must be an array of at most 500 records' using errcode = '22023';
  end if;

  insert into public.list_entries as e (profile_id, list_id, media_key, title, position, added_at, is_removed, updated_at)
  select distinct on (i.list_id, i.media_key)
         profile, i.list_id, i.media_key, i.title, coalesce(i.position, 0), i.added_at, coalesce(i.is_removed, false), i.updated_at
  from jsonb_to_recordset(items) as i (
    list_id text, media_key text, title jsonb, position double precision, added_at timestamptz,
    is_removed boolean, updated_at timestamptz)
  order by i.list_id, i.media_key, i.updated_at desc
  on conflict (user_id, profile_id, list_id, media_key) do update set
    title = excluded.title,
    position = excluded.position,
    added_at = excluded.added_at,
    is_removed = excluded.is_removed,
    updated_at = excluded.updated_at
  where excluded.updated_at > e.updated_at
     or (excluded.updated_at = e.updated_at and e.is_removed and not excluded.is_removed);

  return query
    select l.* from public.list_entries l
    where l.user_id = auth.uid() and l.profile_id = profile
      and l.entry_key in (select (x ->> 'list_id') || '/' || (x ->> 'media_key') from jsonb_array_elements(items) as x);
end;
$$;

revoke all on function public.sync_lists_for(text, jsonb), public.sync_list_entries_for(text, jsonb) from public, anon;
grant execute on function public.sync_lists_for(text, jsonb), public.sync_list_entries_for(text, jsonb) to authenticated;

-- My List's manual order. Null from older builds, which sort by added_at; an
-- older build's write keeps the order a newer one stored.
alter table public.watchlist_entries add column position double precision;

create or replace function public.sync_watchlist_for(profile text, items jsonb)
returns setof public.watchlist_entries
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if profile is null or char_length(profile) not between 1 and 64 then
    raise exception 'invalid profile' using errcode = '22023';
  end if;
  if jsonb_typeof(items) <> 'array' or jsonb_array_length(items) > 500 then
    raise exception 'items must be an array of at most 500 records' using errcode = '22023';
  end if;

  insert into public.watchlist_entries as e (profile_id, media_key, title, added_at, is_removed, updated_at, position)
  select distinct on (i.media_key)
         profile, i.media_key, i.title, i.added_at, coalesce(i.is_removed, false), i.updated_at, i.position
  from jsonb_to_recordset(items) as i (
    media_key text, title jsonb, added_at timestamptz, is_removed boolean, updated_at timestamptz, position double precision)
  order by i.media_key, i.updated_at desc
  on conflict (user_id, profile_id, media_key) do update set
    title = excluded.title,
    added_at = excluded.added_at,
    is_removed = excluded.is_removed,
    updated_at = excluded.updated_at,
    position = coalesce(excluded.position, e.position)
  where excluded.updated_at > e.updated_at
     or (excluded.updated_at = e.updated_at and e.is_removed and not excluded.is_removed);

  return query
    select w.* from public.watchlist_entries w
    where w.user_id = auth.uid() and w.profile_id = profile
      and w.media_key in (select x ->> 'media_key' from jsonb_array_elements(items) as x);
end;
$$;

-- Realtime for the new tables, as for the others.
do $$
declare
  t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['lists', 'list_entries'] loop
      if not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;

-- Realtime: private channels only. Remote control (bluebox-remote:<user id>)
-- and the sync change signal (bluebox-sync:<user id>) are joined with
-- config.private = true, so Realtime checks these policies on realtime.messages:
-- a signed-in user may listen on, and broadcast to, their own topics and no
-- others. Turn off public channel access (Realtime › Settings › "Allow public
-- access") so nobody can join without them.
--
-- Safe to run more than once: automatic setup runs it on every set-up.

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

-- Lets Settings › Account › Check Setup see this file has run (it can't read policies).
create or replace function public.bluebox_realtime_private() returns boolean
language sql stable as $$ select true $$;
grant execute on function public.bluebox_realtime_private() to anon, authenticated;

-- Watch Together rooms (bluebox-together:<join code>): a private broadcast
-- topic per room, named by its eight-character code. Unlike the remote and
-- sync topics, a room isn't one account's: anyone signed in to this project
-- may listen and broadcast on a room's topic, including guests from another
-- person's Bluebox, who sign in anonymously (Authentication › Sign In /
-- Providers › "Allow anonymous sign-ins"). The code is the key, so it is long
-- enough not to be guessed, and nothing sent in a room is stored.
--
-- Safe to run more than once: automatic setup runs it on every set-up.

drop policy if exists "bluebox: read watch together rooms" on realtime.messages;
create policy "bluebox: read watch together rooms" on realtime.messages
  for select to authenticated
  using (realtime.messages.extension = 'broadcast'
         and realtime.topic() ~ '^bluebox-together:[a-z0-9]{8}$');

drop policy if exists "bluebox: broadcast to watch together rooms" on realtime.messages;
create policy "bluebox: broadcast to watch together rooms" on realtime.messages
  for insert to authenticated
  with check (realtime.messages.extension = 'broadcast'
              and realtime.topic() ~ '^bluebox-together:[a-z0-9]{8}$');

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
