-- ChordPlane: live setlist history and comments.
-- Run after 0006. Safe to re-run.

-- ---------------------------------------------------------------------------
-- Items gain a creator and human-readable actor names, so the list can show
-- who added a song and who edited it without joining auth.users on the client.
-- ---------------------------------------------------------------------------
alter table public.shared_setlist_items
  add column if not exists created_at timestamptz;
alter table public.shared_setlist_items
  add column if not exists created_by uuid references auth.users (id) on delete set null;
alter table public.shared_setlist_items
  add column if not exists created_by_name text not null default '';
alter table public.shared_setlist_items
  add column if not exists updated_by_name text not null default '';

update public.shared_setlist_items
set created_at = updated_at
where created_at is null;

alter table public.shared_setlist_items
  alter column created_at set default now();
alter table public.shared_setlist_items
  alter column created_at set not null;

update public.shared_setlist_items
set created_by = updated_by
where created_by is null and updated_by is not null;

create index if not exists shared_setlist_items_created_by_idx
  on public.shared_setlist_items (created_by);

create or replace function public.setlist_actor_name(actor uuid)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
    nullif(trim(p.display_name), ''),
    nullif(trim(p.username), ''),
    'Someone'
  )
  from public.profiles p
  where p.id = actor;
$$;

revoke execute on function public.setlist_actor_name(uuid)
  from public, anon, authenticated;

update public.shared_setlist_items i
set updated_by_name = coalesce(
  (select public.setlist_actor_name(i.updated_by)), 'Someone'
)
where i.updated_by is not null and i.updated_by_name = '';

update public.shared_setlist_items i
set created_by_name = coalesce(
  (select public.setlist_actor_name(i.created_by)), 'Someone'
)
where i.created_by is not null and i.created_by_name = '';

create or replace function public.stamp_shared_setlist_editor()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  actor uuid := auth.uid();
  actor_name text := public.setlist_actor_name(auth.uid());
begin
  if tg_op = 'INSERT' then
    if new.created_by is null then
      new.created_by := actor;
      new.created_by_name := actor_name;
    end if;
    if new.created_at is null then
      new.created_at := now();
    end if;
  end if;

  new.updated_by := actor;
  new.updated_by_name := actor_name;
  new.updated_at := now();
  return new;
end;
$$;

revoke execute on function public.stamp_shared_setlist_editor()
  from public, anon, authenticated;

drop trigger if exists shared_setlist_item_stamp on public.shared_setlist_items;
create trigger shared_setlist_item_stamp
  before insert or update on public.shared_setlist_items
  for each row execute function public.stamp_shared_setlist_editor();

-- ---------------------------------------------------------------------------
-- Activity timeline. The item trigger records adds, content edits, note edits
-- and removals. A reorder is logged once by the API rather than once per row.
-- ---------------------------------------------------------------------------
create table if not exists public.shared_setlist_activity (
  id uuid primary key default gen_random_uuid(),
  setlist_token text not null
    references public.shared_setlists (token) on delete cascade,
  item_id uuid,
  action text not null
    check (action in ('added', 'edited', 'noted', 'removed', 'reordered')),
  actor uuid references auth.users (id) on delete set null,
  actor_name text not null default '',
  detail text not null default '',
  created_at timestamptz not null default now()
);

create index if not exists shared_setlist_activity_token_idx
  on public.shared_setlist_activity (setlist_token, created_at);
create index if not exists shared_setlist_activity_item_idx
  on public.shared_setlist_activity (item_id);

alter table public.shared_setlist_activity enable row level security;

drop policy if exists "live activity read" on public.shared_setlist_activity;
create policy "live activity read" on public.shared_setlist_activity
  for select using (
    (public.shared_setlist_access(setlist_token)->>'visible') = 'true'
  );

grant select on public.shared_setlist_activity to anon, authenticated;

create or replace function public.log_shared_setlist_item()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  actor uuid := auth.uid();
  actor_name text := public.setlist_actor_name(auth.uid());
begin
  if tg_op = 'INSERT' then
    insert into public.shared_setlist_activity
      (setlist_token, item_id, action, actor, actor_name, detail)
    values
      (new.setlist_token, new.id, 'added', actor, actor_name, new.title);
    return new;
  end if;

  if tg_op = 'DELETE' then
    insert into public.shared_setlist_activity
      (setlist_token, item_id, action, actor, actor_name, detail)
    values
      (old.setlist_token, old.id, 'removed', actor, actor_name, old.title);
    return old;
  end if;

  -- Reordering writes many position-only updates. The API logs one event.
  if new.position is distinct from old.position
     and new.song_id is not distinct from old.song_id
     and new.title is not distinct from old.title
     and new.artist is not distinct from old.artist
     and new.body is not distinct from old.body
     and new.original_key is not distinct from old.original_key
     and new.capo is not distinct from old.capo
     and new.note is not distinct from old.note then
    return new;
  end if;

  if new.note is distinct from old.note
     and new.song_id is not distinct from old.song_id
     and new.title is not distinct from old.title
     and new.artist is not distinct from old.artist
     and new.body is not distinct from old.body
     and new.original_key is not distinct from old.original_key
     and new.capo is not distinct from old.capo then
    insert into public.shared_setlist_activity
      (setlist_token, item_id, action, actor, actor_name, detail)
    values
      (new.setlist_token, new.id, 'noted', actor, actor_name, new.title);
    return new;
  end if;

  insert into public.shared_setlist_activity
    (setlist_token, item_id, action, actor, actor_name, detail)
  values
    (new.setlist_token, new.id, 'edited', actor, actor_name, new.title);
  return new;
end;
$$;

revoke execute on function public.log_shared_setlist_item()
  from public, anon, authenticated;

drop trigger if exists shared_setlist_item_activity on public.shared_setlist_items;
create trigger shared_setlist_item_activity
  after insert or update or delete on public.shared_setlist_items
  for each row execute function public.log_shared_setlist_item();

create or replace function public.log_shared_setlist_reorder(target_token text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if (public.shared_setlist_access(target_token)->>'permission')
       not in ('owner', 'edit') then
    raise exception 'This link does not allow reordering.';
  end if;

  insert into public.shared_setlist_activity
    (setlist_token, action, actor, actor_name, detail)
  values (
    target_token,
    'reordered',
    auth.uid(),
    public.setlist_actor_name(auth.uid()),
    ''
  );
end;
$$;

revoke execute on function public.log_shared_setlist_reorder(text)
  from public, anon;
grant execute on function public.log_shared_setlist_reorder(text)
  to authenticated;

-- ---------------------------------------------------------------------------
-- Comments. item_id null is the setlist discussion; otherwise it is a thread
-- attached to one song.
-- ---------------------------------------------------------------------------
create table if not exists public.shared_setlist_comments (
  id uuid primary key default gen_random_uuid(),
  setlist_token text not null
    references public.shared_setlists (token) on delete cascade,
  item_id uuid references public.shared_setlist_items (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  author_name text not null default '',
  body text not null
    check (char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists shared_setlist_comments_token_idx
  on public.shared_setlist_comments (setlist_token, created_at);
create index if not exists shared_setlist_comments_item_idx
  on public.shared_setlist_comments (item_id, created_at);
create index if not exists shared_setlist_comments_user_idx
  on public.shared_setlist_comments (user_id);

alter table public.shared_setlist_comments enable row level security;

drop policy if exists "live comments read" on public.shared_setlist_comments;
create policy "live comments read" on public.shared_setlist_comments
  for select using (
    (public.shared_setlist_access(setlist_token)->>'visible') = 'true'
  );

drop policy if exists "live comments add" on public.shared_setlist_comments;
create policy "live comments add" on public.shared_setlist_comments
  for insert with check (
    user_id = (select auth.uid())
    and (public.shared_setlist_access(setlist_token)->>'permission')
      in ('owner', 'edit', 'comment')
  );

drop policy if exists "live comments edit own" on public.shared_setlist_comments;
create policy "live comments edit own" on public.shared_setlist_comments
  for update using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

drop policy if exists "live comments delete own" on public.shared_setlist_comments;
create policy "live comments delete own" on public.shared_setlist_comments
  for delete using (user_id = (select auth.uid()));

grant select on public.shared_setlist_comments to anon, authenticated;
grant insert, update, delete on public.shared_setlist_comments
  to authenticated;

create or replace function public.stamp_shared_setlist_comment()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if tg_op = 'INSERT' then
    new.user_id := auth.uid();
    new.author_name := public.setlist_actor_name(auth.uid());
    new.created_at := now();
  end if;
  new.updated_at := now();
  return new;
end;
$$;

revoke execute on function public.stamp_shared_setlist_comment()
  from public, anon, authenticated;

drop trigger if exists shared_setlist_comment_stamp
  on public.shared_setlist_comments;
create trigger shared_setlist_comment_stamp
  before insert or update on public.shared_setlist_comments
  for each row execute function public.stamp_shared_setlist_comment();

-- ---------------------------------------------------------------------------
-- Realtime delivery for open collaborators.
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'shared_setlist_activity'
  ) then
    alter publication supabase_realtime add table public.shared_setlist_activity;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'shared_setlist_comments'
  ) then
    alter publication supabase_realtime add table public.shared_setlist_comments;
  end if;
end;
$$;

notify pgrst, 'reload schema';
