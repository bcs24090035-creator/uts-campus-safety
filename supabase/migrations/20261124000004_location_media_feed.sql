-- =====================================================================
-- Migration 0004 : Location text, multi-media, Campus Feed, comments,
--                  reactions, Report ID and notifications
-- Owner          : Member 4
-- Design doc     : docs/backend/MIGRATION_0004_PROPOSAL.md (D1-D6)
--
-- HOW TO APPLY
--   Supabase Dashboard -> SQL Editor -> paste this whole file -> Run.
--   Migrations 0001-0003 must already be applied.
--   Then run BOTH test files:
--     supabase/tests/rls_security_tests.sql       (original 19 tests)
--     supabase/tests/feed_media_security_tests.sql (new tests)
--
-- SUMMARY
--   Part 1  incident_reports: campus_area, location_detail, location_source,
--           optional coordinates, feed_hidden, report_code (CSR-YYYY-NNNN)
--   Part 2  report_attachments (max 3 photos + 1 video per report)
--   Part 3  Storage: private 'report-videos' bucket + cleanup of unused files
--   Part 4  Campus Feed (anonymised read functions)
--   Part 5  Comments  (read/add/delete through functions only)
--   Part 6  Reactions ("I also noticed", "Helpful")
--   Part 7  Notifications (created automatically by the database)
--
-- Nothing here removes or renames an existing column, so the current
-- Web Admin, repositories and the original 19 RLS tests keep working.
-- =====================================================================


-- =====================================================================
-- PART 1 : incident_reports - location text, optional GPS, Report ID
-- =====================================================================

-- 1a. New columns (all nullable first so the existing rows stay valid).
alter table public.incident_reports
  add column if not exists campus_area     text,
  add column if not exists location_detail text,
  add column if not exists location_source text,
  add column if not exists feed_hidden     boolean not null default false,
  add column if not exists report_code     text;

comment on column public.incident_reports.campus_area     is 'Campus Area chosen in the form, stored as text exactly as sent by the app (D1).';
comment on column public.incident_reports.location_detail is 'Optional "Specific Location" typed by the student, stored as typed (D1).';
comment on column public.incident_reports.location_source is 'gps | map | none - where latitude/longitude came from (D2).';
comment on column public.incident_reports.feed_hidden     is 'Admin can hide a report from the Campus Feed (D3).';
comment on column public.incident_reports.report_code     is 'Human-friendly Report ID shown in the app, e.g. CSR-2026-0001. Set by the database.';

-- 1b. Back-fill existing rows (the 3 sample reports created earlier).
update public.incident_reports
set campus_area = 'Not specified'
where campus_area is null;

update public.incident_reports
set location_source = case when latitude is null then 'none' else 'gps' end
where location_source is null;

-- 1c. Rules for the new columns.
-- (No default for location_source: the BEFORE INSERT trigger in 1e fills it
--  from the coordinates when the app doesn't send it, so older app code that
--  only sends latitude/longitude keeps working.)
alter table public.incident_reports
  alter column campus_area     set not null,
  alter column location_source set not null;

alter table public.incident_reports
  drop constraint if exists incident_reports_campus_area_len,
  drop constraint if exists incident_reports_location_detail_len,
  drop constraint if exists incident_reports_location_source_chk,
  drop constraint if exists incident_reports_coordinates_pair,
  drop constraint if exists incident_reports_source_matches_coords;

alter table public.incident_reports
  add constraint incident_reports_campus_area_len
      check (char_length(btrim(campus_area)) between 1 and 80),
  add constraint incident_reports_location_detail_len
      check (location_detail is null or char_length(location_detail) <= 120),
  add constraint incident_reports_location_source_chk
      check (location_source in ('gps', 'map', 'none'));

-- 1d. Coordinates become OPTIONAL (D2): either both set, or both empty,
--     and location_source must agree with that.
alter table public.incident_reports
  alter column latitude  drop not null,
  alter column longitude drop not null;

alter table public.incident_reports
  add constraint incident_reports_coordinates_pair
      check ((latitude is null) = (longitude is null)),
  add constraint incident_reports_source_matches_coords
      check ((location_source = 'none') = (latitude is null));
-- (The existing -90..90 / -180..180 range checks from 0001 still apply.)

-- 1e. Report ID: CSR-<year>-<running number>, set by a trigger.
create sequence if not exists public.report_code_seq;

-- Give the existing reports a code, oldest first.
do $$
declare r record;
begin
  for r in
    select id, created_at from public.incident_reports
    where report_code is null
    order by created_at, id
  loop
    update public.incident_reports
    set report_code = 'CSR-' || to_char(r.created_at, 'YYYY') || '-'
                      || lpad(nextval('public.report_code_seq')::text, 4, '0')
    where id = r.id;
  end loop;
end $$;

alter table public.incident_reports
  alter column report_code set not null;

create unique index if not exists incident_reports_report_code_key
  on public.incident_reports (report_code);

-- Runs before every new report is saved:
--   * report_code      : always generated here (anything sent is ignored)
--   * location_source  : if the app didn't send it, 'gps' when coordinates
--                        are present, otherwise 'none'
create or replace function public.prepare_new_report()
returns trigger
language plpgsql
security definer          -- needs the sequence; students have no access to it
set search_path = ''
as $$
begin
  new.report_code := 'CSR-' || to_char(now(), 'YYYY') || '-'
                     || lpad(nextval('public.report_code_seq')::text, 4, '0');
  if new.location_source is null then
    new.location_source := case when new.latitude is null then 'none' else 'gps' end;
  end if;
  return new;
end;
$$;

drop trigger if exists incident_reports_prepare_new on public.incident_reports;
create trigger incident_reports_prepare_new
  before insert on public.incident_reports
  for each row execute function public.prepare_new_report();

-- 1f. Column permissions: students may now also send the location fields.
--     (report_code, feed_hidden, status, id, timestamps are still NOT sendable.)
grant insert (campus_area, location_detail, location_source)
  on public.incident_reports to authenticated;

-- Admins may hide/unhide a report from the Feed. The existing policy
-- "reports: admin updates status" already limits ALL updates to admins,
-- so students still cannot change feed_hidden (or status).
grant update (feed_hidden) on public.incident_reports to authenticated;

create index if not exists incident_reports_feed_idx
  on public.incident_reports (created_at desc) where not feed_hidden;


-- =====================================================================
-- PART 2 : report_attachments - up to 3 photos + 1 video per report
-- =====================================================================
create table if not exists public.report_attachments (
  id               uuid primary key default gen_random_uuid(),
  report_id        uuid not null references public.incident_reports (id) on delete cascade,
  owner_id         uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  kind             text not null check (kind in ('photo', 'video')),
  storage_path     text not null unique,
  mime_type        text not null,
  size_bytes       bigint not null check (size_bytes > 0),
  duration_seconds numeric(6, 2),
  position         smallint not null default 0,
  created_at       timestamptz not null default now(),

  -- D6 limits. Photos: jpg/png/webp, 5 MB, position 0-2.
  --            Video : mp4/mov/webm, 25 MB, <= 30 s, position 0.
  constraint report_attachments_limits check (
       (kind = 'photo'
        and mime_type in ('image/jpeg', 'image/png', 'image/webp')
        and size_bytes <= 5242880
        and position between 0 and 2
        and duration_seconds is null)
    or (kind = 'video'
        and mime_type in ('video/mp4', 'video/quicktime', 'video/webm')
        and size_bytes <= 26214400
        and position = 0
        and (duration_seconds is null or duration_seconds <= 31))
  ),
  -- One row per (report, kind, position) => at most 3 photos and 1 video.
  constraint report_attachments_one_per_slot unique (report_id, kind, position)
);

comment on table public.report_attachments is 'Photos/videos of a report. Files live in the private report-photos / report-videos buckets.';

create index if not exists report_attachments_report_idx
  on public.report_attachments (report_id);

alter table public.report_attachments enable row level security;

revoke all on public.report_attachments from anon, authenticated;
grant select on public.report_attachments to authenticated;
grant insert (report_id, kind, storage_path, mime_type, size_bytes, duration_seconds, position)
  on public.report_attachments to authenticated;
-- No UPDATE / DELETE: attachments are evidence.

drop policy if exists "attachments: read if report readable" on public.report_attachments;
drop policy if exists "attachments: owner adds to own report" on public.report_attachments;

-- READ: the sub-select goes through incident_reports' own RLS, so a student
-- only sees attachments of their own reports; an admin sees all (D4).
create policy "attachments: read if report readable"
  on public.report_attachments for select
  to authenticated
  using ( exists (select 1 from public.incident_reports r
                  where r.id = report_attachments.report_id) );

-- ADD: only to your own report, only files inside your own folder.
create policy "attachments: owner adds to own report"
  on public.report_attachments for insert
  to authenticated
  with check (
        owner_id = (select auth.uid())
    and storage_path like ((select auth.uid())::text || '/%')
    and exists (
          select 1 from public.incident_reports r
          where r.id = report_attachments.report_id
            and r.reporter_id = (select auth.uid())
        )
  );


-- =====================================================================
-- PART 3 : Storage - private videos bucket + cleanup of unused uploads
-- =====================================================================
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'report-videos',
  'report-videos',
  false,                                              -- PRIVATE
  26214400,                                           -- 25 MB
  array['video/mp4', 'video/quicktime', 'video/webm']
)
on conflict (id) do update
  set public             = excluded.public,
      file_size_limit    = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "report-videos: student uploads to own folder" on storage.objects;
drop policy if exists "report-videos: student reads own"             on storage.objects;
drop policy if exists "report-videos: admin reads all"               on storage.objects;
drop policy if exists "report-media: owner deletes unused file"      on storage.objects;

create policy "report-videos: student uploads to own folder"
  on storage.objects for insert
  to authenticated
  with check (
        bucket_id = 'report-videos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

create policy "report-videos: student reads own"
  on storage.objects for select
  to authenticated
  using (
        bucket_id = 'report-videos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

create policy "report-videos: admin reads all"
  on storage.objects for select
  to authenticated
  using (
        bucket_id = 'report-videos'
    and (select public.is_admin())
  );

-- CLEANUP: a student may delete their OWN file only while NO report or
-- attachment points to it (e.g. upload succeeded but saving the report
-- failed). Files that belong to a submitted report can never be deleted.
create policy "report-media: owner deletes unused file"
  on storage.objects for delete
  to authenticated
  using (
        bucket_id in ('report-photos', 'report-videos')
    and (storage.foldername(storage.objects.name))[1] = (select auth.uid())::text
    and not exists (select 1 from public.report_attachments a
                    where a.storage_path = storage.objects.name)
    and not exists (select 1 from public.incident_reports r
                    where r.photo_path = storage.objects.name)
  );


-- =====================================================================
-- PART 3b : Tables for comments and reactions
-- (Created before the Feed functions in Part 4, which count them.)
--
-- All three tables are LOCKED: RLS on, no policies, no grants. The API
-- can only reach them through the functions in Parts 4-6, which apply
-- the rules (and keep author ids hidden from other students).
-- =====================================================================
create table if not exists public.report_comments (
  id         uuid primary key default gen_random_uuid(),
  report_id  uuid not null references public.incident_reports (id) on delete cascade,
  author_id  uuid not null references public.profiles (id) on delete cascade,
  body       text not null check (char_length(btrim(body)) between 1 and 500),
  created_at timestamptz not null default now()
);

create index if not exists report_comments_report_idx
  on public.report_comments (report_id, created_at);

-- "I also noticed": one per student per report (primary key = no duplicates)
create table if not exists public.report_noticed (
  report_id  uuid not null references public.incident_reports (id) on delete cascade,
  user_id    uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (report_id, user_id)
);

-- "Helpful": one per student per comment (primary key = no duplicates)
create table if not exists public.comment_helpful (
  comment_id uuid not null references public.report_comments (id) on delete cascade,
  user_id    uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (comment_id, user_id)
);

alter table public.report_comments enable row level security;
alter table public.report_noticed  enable row level security;
alter table public.comment_helpful enable row level security;
revoke all on public.report_comments from anon, authenticated;
revoke all on public.report_noticed  from anon, authenticated;
revoke all on public.comment_helpful from anon, authenticated;


-- =====================================================================
-- PART 4 : Campus Feed - anonymised reads through functions (D3, D4)
--
-- incident_reports' RLS is NOT relaxed: students still can't select other
-- students' rows directly. The Feed is served by SECURITY DEFINER functions
-- that return only safe columns: never reporter_id, never GPS, never media.
-- =====================================================================

-- Can the current user see this report at all (own, admin, or in the Feed)?
create or replace function public.can_view_report(p_report_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null
     and exists (
           select 1 from public.incident_reports r
           where r.id = p_report_id
             and (   r.reporter_id = auth.uid()
                  or not r.feed_hidden
                  or public.is_admin())
         );
$$;

create or replace function public.get_campus_feed(
  p_category text default null,
  p_limit    int  default 20,
  p_offset   int  default 0
)
returns table (
  id              uuid,
  report_code     text,
  category        text,
  campus_area     text,
  location_detail text,
  description     text,
  status          text,
  created_at      timestamptz,
  noticed_count   bigint,
  noticed_by_me   boolean,
  comment_count   bigint,
  is_mine         boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select r.id, r.report_code, r.category, r.campus_area, r.location_detail,
         r.description, r.status, r.created_at,
         (select count(*) from public.report_noticed n where n.report_id = r.id),
         exists (select 1 from public.report_noticed n
                 where n.report_id = r.id and n.user_id = auth.uid()),
         (select count(*) from public.report_comments c where c.report_id = r.id),
         r.reporter_id = auth.uid()
  from public.incident_reports r
  where auth.uid() is not null
    and (not r.feed_hidden or public.is_admin())
    and (p_category is null or r.category = p_category)
  order by r.created_at desc, r.id
  limit  least(greatest(coalesce(p_limit, 20), 1), 50)
  offset greatest(coalesce(p_offset, 0), 0);
$$;

create or replace function public.get_feed_item(p_report_id uuid)
returns table (
  id              uuid,
  report_code     text,
  category        text,
  campus_area     text,
  location_detail text,
  description     text,
  status          text,
  created_at      timestamptz,
  noticed_count   bigint,
  noticed_by_me   boolean,
  comment_count   bigint,
  is_mine         boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select r.id, r.report_code, r.category, r.campus_area, r.location_detail,
         r.description, r.status, r.created_at,
         (select count(*) from public.report_noticed n where n.report_id = r.id),
         exists (select 1 from public.report_noticed n
                 where n.report_id = r.id and n.user_id = auth.uid()),
         (select count(*) from public.report_comments c where c.report_id = r.id),
         r.reporter_id = auth.uid()
  from public.incident_reports r
  where r.id = p_report_id
    and public.can_view_report(r.id);
$$;


-- =====================================================================
-- PART 5 : Comments (D5) - read/add/delete through functions only
-- =====================================================================
create or replace function public.get_report_comments(p_report_id uuid)
returns table (
  id            uuid,
  body          text,
  created_at    timestamptz,
  author_label  text,      -- 'You' | 'Campus Safety Team' | 'Student'
  is_staff      boolean,
  is_mine       boolean,
  helpful_count bigint,
  helpful_by_me boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, c.body, c.created_at,
         case
           when c.author_id = auth.uid() then 'You'
           when p.role = 'admin'         then 'Campus Safety Team'
           else 'Student'
         end,
         coalesce(p.role = 'admin', false),
         c.author_id = auth.uid(),
         (select count(*) from public.comment_helpful h where h.comment_id = c.id),
         exists (select 1 from public.comment_helpful h
                 where h.comment_id = c.id and h.user_id = auth.uid())
  from public.report_comments c
  left join public.profiles p on p.id = c.author_id
  where c.report_id = p_report_id
    and public.can_view_report(p_report_id)
  order by c.created_at, c.id;
$$;

create or replace function public.add_report_comment(p_report_id uuid, p_body text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare v_id uuid;
begin
  if auth.uid() is null or not public.can_view_report(p_report_id) then
    raise exception 'You cannot comment on this report.' using errcode = '42501';
  end if;
  insert into public.report_comments (report_id, author_id, body)
  values (p_report_id, auth.uid(), btrim(p_body))
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.delete_report_comment(p_comment_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.report_comments c
  where c.id = p_comment_id
    and auth.uid() is not null
    and (c.author_id = auth.uid() or public.is_admin());
  if not found then
    raise exception 'You can only delete your own comments.' using errcode = '42501';
  end if;
end;
$$;


-- =====================================================================
-- PART 6 : Reactions - "I also noticed" (report) and "Helpful" (comment)
-- =====================================================================
create or replace function public.set_report_noticed(p_report_id uuid, p_noticed boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not public.can_view_report(p_report_id) then
    raise exception 'You cannot react to this report.' using errcode = '42501';
  end if;
  if p_noticed then
    insert into public.report_noticed (report_id, user_id)
    values (p_report_id, auth.uid())
    on conflict do nothing;
  else
    delete from public.report_noticed
    where report_id = p_report_id and user_id = auth.uid();
  end if;
end;
$$;

create or replace function public.set_comment_helpful(p_comment_id uuid, p_helpful boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_report uuid; v_author uuid;
begin
  select c.report_id, c.author_id into v_report, v_author
  from public.report_comments c where c.id = p_comment_id;

  if auth.uid() is null or v_report is null or not public.can_view_report(v_report) then
    raise exception 'You cannot react to this comment.' using errcode = '42501';
  end if;
  if v_author = auth.uid() then
    raise exception 'You cannot mark your own comment as Helpful.' using errcode = '42501';
  end if;

  if p_helpful then
    insert into public.comment_helpful (comment_id, user_id)
    values (p_comment_id, auth.uid())
    on conflict do nothing;
  else
    delete from public.comment_helpful
    where comment_id = p_comment_id and user_id = auth.uid();
  end if;
end;
$$;


-- =====================================================================
-- PART 7 : Notifications - created by the database, read by the owner
-- =====================================================================
create table if not exists public.notifications (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles (id) on delete cascade,
  report_id  uuid references public.incident_reports (id) on delete cascade,
  kind       text not null check (kind in ('received', 'in_progress', 'resolved')),
  title      text not null,
  message    text not null,
  is_read    boolean not null default false,
  created_at timestamptz not null default now()
);

create index if not exists notifications_user_idx
  on public.notifications (user_id, created_at desc);

alter table public.notifications enable row level security;
revoke all on public.notifications from anon, authenticated;
grant select on public.notifications to authenticated;
grant update (is_read) on public.notifications to authenticated;   -- only "mark as read"

drop policy if exists "notifications: read own"      on public.notifications;
drop policy if exists "notifications: mark own read" on public.notifications;

create policy "notifications: read own"
  on public.notifications for select
  to authenticated
  using ( user_id = (select auth.uid()) );

create policy "notifications: mark own read"
  on public.notifications for update
  to authenticated
  using      ( user_id = (select auth.uid()) )
  with check ( user_id = (select auth.uid()) );

-- Creates the notification rows. SECURITY DEFINER because students have
-- no INSERT permission on notifications (so they can't fake them).
create or replace function public.notify_report_event()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare v_label text := initcap(replace(new.category, '_', ' '));
begin
  if tg_op = 'INSERT' then
    insert into public.notifications (user_id, report_id, kind, title, message)
    values (new.reporter_id, new.id, 'received', 'Report received',
            'Your ' || v_label || ' report (' || new.report_code || ') has been recorded.');
  elsif tg_op = 'UPDATE'
        and new.status is distinct from old.status
        and new.status in ('in_progress', 'resolved') then
    insert into public.notifications (user_id, report_id, kind, title, message)
    values (new.reporter_id, new.id, new.status,
            case new.status when 'in_progress' then 'Report in progress'
                            else 'Report resolved' end,
            'Your ' || v_label || ' report (' || new.report_code || ') is now marked as '
              || case new.status when 'in_progress' then 'In Progress' else 'Resolved' end
              || '.');
  end if;
  return new;
end;
$$;

drop trigger if exists incident_reports_notify on public.incident_reports;
create trigger incident_reports_notify
  after insert or update of status on public.incident_reports
  for each row execute function public.notify_report_event();

-- Let the app receive new notifications instantly (Supabase Realtime).
-- Realtime still respects RLS, so each student only receives their own.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime'
                       and schemaname = 'public'
                       and tablename = 'notifications') then
    alter publication supabase_realtime add table public.notifications;
  end if;
end $$;


-- =====================================================================
-- FUNCTION PERMISSIONS - logged-in users only, never anonymous visitors
-- =====================================================================
revoke execute on function public.can_view_report(uuid)                from public, anon;
revoke execute on function public.get_campus_feed(text, int, int)      from public, anon;
revoke execute on function public.get_feed_item(uuid)                  from public, anon;
revoke execute on function public.get_report_comments(uuid)            from public, anon;
revoke execute on function public.add_report_comment(uuid, text)       from public, anon;
revoke execute on function public.delete_report_comment(uuid)          from public, anon;
revoke execute on function public.set_report_noticed(uuid, boolean)    from public, anon;
revoke execute on function public.set_comment_helpful(uuid, boolean)   from public, anon;

grant execute on function public.can_view_report(uuid)                to authenticated;
grant execute on function public.get_campus_feed(text, int, int)      to authenticated;
grant execute on function public.get_feed_item(uuid)                  to authenticated;
grant execute on function public.get_report_comments(uuid)            to authenticated;
grant execute on function public.add_report_comment(uuid, text)       to authenticated;
grant execute on function public.delete_report_comment(uuid)          to authenticated;
grant execute on function public.set_report_noticed(uuid, boolean)    to authenticated;
grant execute on function public.set_comment_helpful(uuid, boolean)   to authenticated;
