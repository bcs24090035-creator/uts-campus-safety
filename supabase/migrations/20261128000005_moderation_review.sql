-- =====================================================================
-- Migration 0005 : Feed publication review, comment moderation,
--                  staff replies and an audit trail
-- Owner          : Member 4
-- Why            : Member 2's Web Admin v2.3 (feature/m2-admin-v23-integration)
--                  has "Campus Feed Management" (Awaiting review / Published /
--                  Hidden) and "Comments moderation" (Needs review / Visible /
--                  Hidden, Approve / Hide / Restore, Reply as Campus Safety Team).
--                  This migration gives those screens a real backend.
--
-- DECISIONS (Member 4, 28 Nov 2026)
--   D7  "Show immediately, review afterwards":
--       new reports and new comments appear right away ("awaiting review" /
--       "needs review"); admins then Publish/Approve them, or Hide them.
--       Only HIDDEN items disappear for students. The rule lives in two
--       small functions (feed_visible / comment_visible) so it can be
--       switched to "review first" later by changing one line each.
--   D8  Staff replies are comments with a parent_id. Replies under a hidden
--       comment are hidden too.
--   D9  Every admin moderation/status action is written to moderation_log
--       (who, what, from -> to, when). Students can't read or write it.
--
-- HOW TO APPLY: SQL Editor -> paste -> Run (after 0001-0004). Then run:
--   supabase/tests/rls_security_tests.sql         (19)
--   supabase/tests/feed_media_security_tests.sql  (38, updated for 0005)
--   supabase/tests/moderation_security_tests.sql  (new)
-- =====================================================================


-- =====================================================================
-- PART 1 : Feed publication status replaces the feed_hidden flag
-- =====================================================================
alter table public.incident_reports
  add column if not exists feed_status text not null default 'awaiting_review';

alter table public.incident_reports
  drop constraint if exists incident_reports_feed_status_chk;
alter table public.incident_reports
  add constraint incident_reports_feed_status_chk
      check (feed_status in ('awaiting_review', 'published', 'hidden'));

comment on column public.incident_reports.feed_status is
  'Campus Feed review state: awaiting_review | published | hidden (Web Admin v2.3).';

-- Carry over anything hidden with the 0004 flag, then retire the flag.
do $$
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'incident_reports'
               and column_name = 'feed_hidden') then
    update public.incident_reports set feed_status = 'hidden' where feed_hidden;
    alter table public.incident_reports drop column feed_hidden;   -- also drops its index/grant
  end if;
end $$;

create index if not exists incident_reports_feed_status_idx
  on public.incident_reports (feed_status, created_at desc);

-- Admins change it through the normal admin-only UPDATE policy.
grant update (feed_status) on public.incident_reports to authenticated;

-- D7: which Feed states students can see. To switch to "review first",
-- change the body to:  select p_status = 'published'
create or replace function public.feed_visible(p_status text)
returns boolean
language sql
immutable
set search_path = ''
as $$ select p_status <> 'hidden' $$;


-- =====================================================================
-- PART 2 : Comment moderation status + staff replies
-- =====================================================================
alter table public.report_comments
  add column if not exists status    text not null default 'needs_review',
  add column if not exists parent_id uuid references public.report_comments (id) on delete cascade;

alter table public.report_comments
  drop constraint if exists report_comments_status_chk;
alter table public.report_comments
  add constraint report_comments_status_chk
      check (status in ('needs_review', 'visible', 'hidden'));

create index if not exists report_comments_parent_idx on public.report_comments (parent_id);
create index if not exists report_comments_status_idx on public.report_comments (status, created_at desc);

-- D7: which comment states students can see. To switch to "review first",
-- change the body to:  select p_status = 'visible'
create or replace function public.comment_visible(p_status text)
returns boolean
language sql
immutable
set search_path = ''
as $$ select p_status <> 'hidden' $$;

-- A comment is shown to students when it AND its parent (if any) are visible.
create or replace function public.comment_shown(p_comment_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.report_comments c
    left join public.report_comments p on p.id = c.parent_id
    where c.id = p_comment_id
      and public.comment_visible(c.status)
      and (p.id is null or public.comment_visible(p.status))
  );
$$;


-- =====================================================================
-- PART 3 : Audit trail (D9)
-- =====================================================================
create table if not exists public.moderation_log (
  id          uuid primary key default gen_random_uuid(),
  actor_id    uuid references public.profiles (id) on delete set null,
  action      text not null,        -- e.g. report_status, feed_status, comment_status, staff_reply, comment_deleted
  target_type text not null check (target_type in ('report', 'comment')),
  target_id   uuid not null,
  report_id   uuid,                 -- the report concerned (for filtering)
  from_value  text,
  to_value    text,
  created_at  timestamptz not null default now()
);

create index if not exists moderation_log_created_idx on public.moderation_log (created_at desc);
create index if not exists moderation_log_report_idx  on public.moderation_log (report_id);

alter table public.moderation_log enable row level security;
revoke all on public.moderation_log from anon, authenticated;
grant select on public.moderation_log to authenticated;

drop policy if exists "moderation_log: admins read" on public.moderation_log;
create policy "moderation_log: admins read"
  on public.moderation_log for select
  to authenticated
  using ( (select public.is_admin()) );
-- No insert/update/delete for anyone through the API: rows come only from
-- the triggers/functions below (SECURITY DEFINER), so the log can't be faked.

-- Report status / Feed status changes by admins.
create or replace function public.log_report_moderation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status is distinct from old.status then
    insert into public.moderation_log (actor_id, action, target_type, target_id, report_id, from_value, to_value)
    values (auth.uid(), 'report_status', 'report', new.id, new.id, old.status, new.status);
  end if;
  if new.feed_status is distinct from old.feed_status then
    insert into public.moderation_log (actor_id, action, target_type, target_id, report_id, from_value, to_value)
    values (auth.uid(), 'feed_status', 'report', new.id, new.id, old.feed_status, new.feed_status);
  end if;
  return new;
end;
$$;

drop trigger if exists incident_reports_log_moderation on public.incident_reports;
create trigger incident_reports_log_moderation
  after update of status, feed_status on public.incident_reports
  for each row execute function public.log_report_moderation();


-- =====================================================================
-- PART 4 : Student-facing functions, updated for the new rules
-- (Return types of get_report_comments change, so it is dropped first.)
-- =====================================================================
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
                  or public.feed_visible(r.feed_status)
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
         (select count(*) from public.report_comments c
          where c.report_id = r.id and public.comment_shown(c.id)),
         r.reporter_id = auth.uid()
  from public.incident_reports r
  where auth.uid() is not null
    and (public.feed_visible(r.feed_status) or public.is_admin())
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
         (select count(*) from public.report_comments c
          where c.report_id = r.id and public.comment_shown(c.id)),
         r.reporter_id = auth.uid()
  from public.incident_reports r
  where r.id = p_report_id
    and public.can_view_report(r.id);
$$;

drop function if exists public.get_report_comments(uuid);
create function public.get_report_comments(p_report_id uuid)
returns table (
  id            uuid,
  body          text,
  created_at    timestamptz,
  author_label  text,      -- 'You' | 'Campus Safety Team' | 'Student'
  is_staff      boolean,
  is_mine       boolean,
  helpful_count bigint,
  helpful_by_me boolean,
  parent_id     uuid,      -- set for replies
  reply_to      text,      -- author label of the parent, e.g. 'Student'
  status        text       -- needs_review | visible (hidden ones are not returned)
)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, c.body, c.created_at,
         case
           when c.author_id = auth.uid() then 'You'
           when ap.role = 'admin'        then 'Campus Safety Team'
           else 'Student'
         end,
         coalesce(ap.role = 'admin', false),
         c.author_id = auth.uid(),
         (select count(*) from public.comment_helpful h where h.comment_id = c.id),
         exists (select 1 from public.comment_helpful h
                 where h.comment_id = c.id and h.user_id = auth.uid()),
         c.parent_id,
         case
           when pc.id is null              then null
           when pc.author_id = auth.uid()  then 'You'
           when pp.role = 'admin'          then 'Campus Safety Team'
           else 'Student'
         end,
         c.status
  from public.report_comments c
  left join public.profiles ap        on ap.id = c.author_id
  left join public.report_comments pc on pc.id = c.parent_id
  left join public.profiles pp        on pp.id = pc.author_id
  where c.report_id = p_report_id
    and public.can_view_report(p_report_id)
    and (public.comment_shown(c.id) or public.is_admin())
  order by c.created_at, c.id;
$$;

-- add_report_comment gains an optional parent (reply). Old 2-argument
-- version is replaced so there is only one function to call.
drop function if exists public.add_report_comment(uuid, text);
create or replace function public.add_report_comment(
  p_report_id uuid,
  p_body      text,
  p_parent_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id       uuid;
  v_is_admin boolean := public.is_admin();
begin
  if auth.uid() is null or not public.can_view_report(p_report_id) then
    raise exception 'You cannot comment on this report.' using errcode = '42501';
  end if;

  if p_parent_id is not null and not exists (
       select 1 from public.report_comments p
       where p.id = p_parent_id
         and p.report_id = p_report_id
         and (v_is_admin or public.comment_shown(p.id))
     ) then
    raise exception 'You can only reply to a visible comment on the same report.' using errcode = '42501';
  end if;

  insert into public.report_comments (report_id, author_id, body, parent_id, status)
  values (p_report_id, auth.uid(), btrim(p_body), p_parent_id,
          case when v_is_admin then 'visible' else 'needs_review' end)  -- staff comments need no review
  returning id into v_id;

  if v_is_admin then
    insert into public.moderation_log (actor_id, action, target_type, target_id, report_id, to_value)
    values (auth.uid(), case when p_parent_id is null then 'staff_comment' else 'staff_reply' end,
            'comment', v_id, p_report_id, left(btrim(p_body), 120));
  end if;
  return v_id;
end;
$$;

create or replace function public.delete_report_comment(p_comment_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_report uuid; v_author uuid;
begin
  select c.report_id, c.author_id into v_report, v_author
  from public.report_comments c where c.id = p_comment_id;

  if auth.uid() is null or v_report is null
     or not (v_author = auth.uid() or public.is_admin()) then
    raise exception 'You can only delete your own comments.' using errcode = '42501';
  end if;

  delete from public.report_comments where id = p_comment_id;

  if v_author is distinct from auth.uid() then   -- an admin removed someone else's comment
    insert into public.moderation_log (actor_id, action, target_type, target_id, report_id)
    values (auth.uid(), 'comment_deleted', 'comment', p_comment_id, v_report);
  end if;
end;
$$;

-- Helpful / I also noticed: only on things the student can actually see.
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

  if auth.uid() is null or v_report is null or not public.can_view_report(v_report)
     or not (public.comment_shown(p_comment_id) or public.is_admin()) then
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
-- PART 5 : Admin-only moderation functions (Web Admin v2.3)
-- Each one checks is_admin() and raises 42501 for anyone else.
-- =====================================================================

-- Comments moderation list (all reports), newest first.
-- Admins see the author's email for accountability; students never do.
create or replace function public.admin_list_comments(
  p_status text default null,     -- needs_review | visible | hidden | null = all
  p_limit  int  default 50,
  p_offset int  default 0
)
returns table (
  id            uuid,
  report_id     uuid,
  report_code   text,
  category      text,
  body          text,
  created_at    timestamptz,
  status        text,
  is_staff      boolean,
  author_label  text,
  author_email  text,
  helpful_count bigint,
  parent_id     uuid,
  reply_to      text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Admins only.' using errcode = '42501';
  end if;
  return query
  select c.id, c.report_id, r.report_code, r.category, c.body, c.created_at, c.status,
         coalesce(ap.role = 'admin', false),
         case when ap.role = 'admin' then 'Campus Safety Team' else 'Student' end,
         au.email::text,
         (select count(*) from public.comment_helpful h where h.comment_id = c.id),
         c.parent_id,
         case when pc.id is null then null
              when pp.role = 'admin' then 'Campus Safety Team'
              else 'Student' end
  from public.report_comments c
  join public.incident_reports r     on r.id = c.report_id
  left join public.profiles ap       on ap.id = c.author_id
  left join auth.users au            on au.id = c.author_id
  left join public.report_comments pc on pc.id = c.parent_id
  left join public.profiles pp       on pp.id = pc.author_id
  where p_status is null or c.status = p_status
  order by c.created_at desc, c.id
  limit  least(greatest(coalesce(p_limit, 50), 1), 200)
  offset greatest(coalesce(p_offset, 0), 0);
end;
$$;

-- Approve (visible) / Hide (hidden) / Restore (visible) a comment.
create or replace function public.admin_set_comment_status(p_comment_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_old text; v_report uuid;
begin
  if not public.is_admin() then
    raise exception 'Admins only.' using errcode = '42501';
  end if;
  select status, report_id into v_old, v_report
  from public.report_comments where id = p_comment_id;
  if v_old is null then
    raise exception 'Comment not found.' using errcode = 'P0002';
  end if;

  update public.report_comments set status = p_status where id = p_comment_id;  -- check constraint validates p_status

  if v_old is distinct from p_status then
    insert into public.moderation_log (actor_id, action, target_type, target_id, report_id, from_value, to_value)
    values (auth.uid(), 'comment_status', 'comment', p_comment_id, v_report, v_old, p_status);
  end if;
end;
$$;

-- Counts for the moderation / Feed management summary cards.
create or replace function public.admin_moderation_counts()
returns table (kind text, state text, total bigint)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Admins only.' using errcode = '42501';
  end if;
  return query
    select 'feed'::text, r.feed_status, count(*) from public.incident_reports r group by r.feed_status
    union all
    select 'comment'::text, c.status, count(*) from public.report_comments c group by c.status;
end;
$$;


-- =====================================================================
-- FUNCTION PERMISSIONS
-- =====================================================================
revoke execute on function public.feed_visible(text)                       from public, anon;
revoke execute on function public.comment_visible(text)                    from public, anon;
revoke execute on function public.comment_shown(uuid)                      from public, anon;
revoke execute on function public.get_report_comments(uuid)                from public, anon;
revoke execute on function public.add_report_comment(uuid, text, uuid)     from public, anon;
revoke execute on function public.admin_list_comments(text, int, int)      from public, anon;
revoke execute on function public.admin_set_comment_status(uuid, text)     from public, anon;
revoke execute on function public.admin_moderation_counts()                from public, anon;

grant execute on function public.feed_visible(text)                        to authenticated;
grant execute on function public.comment_visible(text)                     to authenticated;
grant execute on function public.comment_shown(uuid)                       to authenticated;
grant execute on function public.get_report_comments(uuid)                 to authenticated;
grant execute on function public.add_report_comment(uuid, text, uuid)      to authenticated;
grant execute on function public.admin_list_comments(text, int, int)       to authenticated;
grant execute on function public.admin_set_comment_status(uuid, text)      to authenticated;
grant execute on function public.admin_moderation_counts()                 to authenticated;
