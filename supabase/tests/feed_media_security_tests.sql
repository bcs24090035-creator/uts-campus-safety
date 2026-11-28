-- =====================================================================
-- Migration 0004 tests : location, media, Feed, comments, reactions,
--                        Report ID, notifications
-- (Updated for migration 0005: the Feed uses feed_status
--  awaiting_review | published | hidden instead of feed_hidden.)
-- Owner : Member 4
--
-- HOW TO RUN
--   Supabase Dashboard -> SQL Editor -> paste this whole file -> Run.
--   (Run after migration 0004.) The last result is a table: every row
--   should say PASS. Screenshot it for the Pull Request / ITPM evidence.
--
-- SAFE ON THE SHARED PROJECT: creates 3 temporary fake users (different
-- ids from rls_security_tests.sql) and deletes them at the end, which also
-- deletes their reports, comments, reactions and notifications.
--
-- Storage-file rules (upload / view / delete files) can't be tested from SQL
-- on Supabase; test them from the app (see API_CONTRACT.md test checklist).
-- =====================================================================
--   student 1 : 00000000-0000-4000-8000-0000000000b1
--   student 2 : 00000000-0000-4000-8000-0000000000b2
--   admin     : 00000000-0000-4000-8000-0000000000bd
--   student 2 visible report : 00000000-0000-4000-8000-0000000000e1
--   student 2 HIDDEN report  : 00000000-0000-4000-8000-0000000000e2

reset role;
select set_config('request.jwt.claims', '', false);

delete from auth.users where id in (
  '00000000-0000-4000-8000-0000000000b1',
  '00000000-0000-4000-8000-0000000000b2',
  '00000000-0000-4000-8000-0000000000bd'
);

-- ---------- Arrange (as database owner) ------------------------------
insert into auth.users (id, email, aud, role) values
  ('00000000-0000-4000-8000-0000000000b1', 'feed_student1@test.local', 'authenticated', 'authenticated'),
  ('00000000-0000-4000-8000-0000000000b2', 'feed_student2@test.local', 'authenticated', 'authenticated'),
  ('00000000-0000-4000-8000-0000000000bd', 'feed_admin@test.local',    'authenticated', 'authenticated');

update public.profiles set role = 'admin' where id = '00000000-0000-4000-8000-0000000000bd';

insert into public.incident_reports
  (id, reporter_id, category, description, campus_area, location_detail, latitude, longitude, feed_status)
values
  ('00000000-0000-4000-8000-0000000000e1', '00000000-0000-4000-8000-0000000000b2',
   'lighting', 'Dark walkway near the car park', 'Car Park', 'Row C', 2.31, 111.83, 'awaiting_review'),
  ('00000000-0000-4000-8000-0000000000e2', '00000000-0000-4000-8000-0000000000b2',
   'suspicious_activity', 'Sensitive report hidden by staff', 'Hostel', null, 2.32, 111.84, 'hidden');

-- Student 2 attachment on the visible report (owner insert, for read tests).
insert into public.report_attachments (report_id, owner_id, kind, storage_path, mime_type, size_bytes, position)
values ('00000000-0000-4000-8000-0000000000e1', '00000000-0000-4000-8000-0000000000b2',
        'photo', '00000000-0000-4000-8000-0000000000b2/e1_0.jpg', 'image/jpeg', 100000, 0);

-- F00: seeded reports got a Report ID and an automatic location_source.
do $$
declare ok boolean;
begin
  select bool_and(report_code like 'CSR-____-____' and location_source = 'gps') into ok
  from public.incident_reports
  where id in ('00000000-0000-4000-8000-0000000000e1', '00000000-0000-4000-8000-0000000000e2');
  perform set_config('f.t00', case when ok then 'PASS' else 'FAIL' end, false);
end $$;


-- =====================================================================
-- Student 1
-- =====================================================================
set role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000b1","role":"authenticated"}', false);

-- F01 text-only report (Campus Area, no GPS) is accepted
do $$
declare v_id uuid; v_src text; v_code text;
begin
  insert into public.incident_reports (category, description, campus_area, location_detail)
  values ('facility_damage', 'Broken door handle in lecture hall', 'Block B', 'Room B2-05')
  returning id, location_source, report_code into v_id, v_src, v_code;
  perform set_config('f.report_s1', v_id::text, false);
  perform set_config('f.t01', case when v_src = 'none' and v_code like 'CSR-%'
                                   then 'PASS' else 'FAIL (' || v_src || ',' || v_code || ')' end, false);
exception when others then
  perform set_config('f.t01', 'FAIL (' || sqlerrm || ')', false);
end $$;

-- F02 report with GPS but no location_source -> database fills 'gps'
do $$
declare v_src text;
begin
  insert into public.incident_reports (category, description, campus_area, latitude, longitude)
  values ('lighting', 'Flickering light at stairs', 'Block A', 2.30, 111.82)
  returning location_source into v_src;
  perform set_config('f.t02', case when v_src = 'gps' then 'PASS' else 'FAIL (' || v_src || ')' end, false);
exception when others then
  perform set_config('f.t02', 'FAIL (' || sqlerrm || ')', false);
end $$;

-- F03 only latitude without longitude is rejected
do $$
begin
  insert into public.incident_reports (category, description, campus_area, latitude)
  values ('other', 'Half coordinates test', 'Block A', 2.30);
  perform set_config('f.t03', 'FAIL (accepted)', false);
exception when check_violation then
  perform set_config('f.t03', 'PASS', false);
end $$;

-- F04 report without Campus Area is rejected
do $$
begin
  insert into public.incident_reports (category, description, latitude, longitude)
  values ('other', 'No campus area test', 2.30, 111.82);
  perform set_config('f.t04', 'FAIL (accepted)', false);
exception when not_null_violation then
  perform set_config('f.t04', 'PASS', false);
end $$;

-- F05 student cannot choose their own Report ID
do $$
begin
  insert into public.incident_reports (category, description, campus_area, report_code)
  values ('other', 'Report code injection', 'Block A', 'CSR-HACK-0001');
  perform set_config('f.t05', 'FAIL (accepted)', false);
exception when insufficient_privilege then
  perform set_config('f.t05', 'PASS', false);
end $$;

-- F06 student cannot hide their own report from the Feed
do $$
declare n int;
begin
  update public.incident_reports set feed_status = 'hidden'
  where id = current_setting('f.report_s1')::uuid;
  get diagnostics n = row_count;
  perform set_config('f.t06', case when n = 0 then 'PASS' else 'FAIL (' || n || ' rows)' end, false);
exception when insufficient_privilege then
  perform set_config('f.t06', 'PASS', false);
end $$;

-- F07 student can attach 3 photos + 1 video to own report
do $$
declare v_uid text := '00000000-0000-4000-8000-0000000000b1';
        v_rid uuid := current_setting('f.report_s1')::uuid;
begin
  insert into public.report_attachments (report_id, kind, storage_path, mime_type, size_bytes, position) values
    (v_rid, 'photo', v_uid || '/p0.jpg',  'image/jpeg', 200000, 0),
    (v_rid, 'photo', v_uid || '/p1.png',  'image/png',  200000, 1),
    (v_rid, 'photo', v_uid || '/p2.webp', 'image/webp', 200000, 2);
  insert into public.report_attachments (report_id, kind, storage_path, mime_type, size_bytes, duration_seconds, position)
  values (v_rid, 'video', v_uid || '/v0.mp4', 'video/mp4', 10000000, 28.5, 0);
  perform set_config('f.t07', 'PASS', false);
exception when others then
  perform set_config('f.t07', 'FAIL (' || sqlerrm || ')', false);
end $$;

-- F08 a 4th photo is rejected
do $$
begin
  insert into public.report_attachments (report_id, kind, storage_path, mime_type, size_bytes, position)
  values (current_setting('f.report_s1')::uuid, 'photo',
          '00000000-0000-4000-8000-0000000000b1/p3.jpg', 'image/jpeg', 200000, 3);
  perform set_config('f.t08', 'FAIL (4th photo accepted)', false);
exception when check_violation or unique_violation then
  perform set_config('f.t08', 'PASS', false);
end $$;

-- F09 a 2nd video is rejected
do $$
begin
  insert into public.report_attachments (report_id, kind, storage_path, mime_type, size_bytes, position)
  values (current_setting('f.report_s1')::uuid, 'video',
          '00000000-0000-4000-8000-0000000000b1/v1.mp4', 'video/mp4', 1000000, 0);
  perform set_config('f.t09', 'FAIL (2nd video accepted)', false);
exception when unique_violation then
  perform set_config('f.t09', 'PASS', false);
end $$;

-- F10 photo over 5 MB / video over 25 MB / wrong file type are rejected
do $$
declare v_fail int := 0;
        v_rid uuid;
        v_uid text := '00000000-0000-4000-8000-0000000000b1';
begin
  insert into public.incident_reports (category, description, campus_area)
  values ('other', 'Report for size limit tests', 'Library') returning id into v_rid;
  begin
    insert into public.report_attachments (report_id, kind, storage_path, mime_type, size_bytes, position)
    values (v_rid, 'photo', v_uid || '/big.jpg', 'image/jpeg', 6000000, 0);
    v_fail := v_fail + 1;
  exception when check_violation then null; end;
  begin
    insert into public.report_attachments (report_id, kind, storage_path, mime_type, size_bytes, position)
    values (v_rid, 'video', v_uid || '/big.mp4', 'video/mp4', 30000000, 0);
    v_fail := v_fail + 1;
  exception when check_violation then null; end;
  begin
    insert into public.report_attachments (report_id, kind, storage_path, mime_type, size_bytes, position)
    values (v_rid, 'photo', v_uid || '/doc.pdf', 'application/pdf', 1000, 0);
    v_fail := v_fail + 1;
  exception when check_violation then null; end;
  perform set_config('f.t10', case when v_fail = 0 then 'PASS' else 'FAIL (' || v_fail || ' accepted)' end, false);
end $$;

-- F11 cannot attach to another student's report
do $$
begin
  insert into public.report_attachments (report_id, kind, storage_path, mime_type, size_bytes, position)
  values ('00000000-0000-4000-8000-0000000000e1', 'photo',
          '00000000-0000-4000-8000-0000000000b1/x.jpg', 'image/jpeg', 1000, 1);
  perform set_config('f.t11', 'FAIL (accepted)', false);
exception when insufficient_privilege then
  perform set_config('f.t11', 'PASS', false);
end $$;

-- F12 cannot register a file from another user's folder
do $$
begin
  insert into public.report_attachments (report_id, kind, storage_path, mime_type, size_bytes, position)
  values (current_setting('f.report_s1')::uuid, 'photo',
          '00000000-0000-4000-8000-0000000000b2/stolen.jpg', 'image/jpeg', 1000, 0);
  perform set_config('f.t12', 'FAIL (accepted)', false);
exception when insufficient_privilege or unique_violation then
  perform set_config('f.t12', 'PASS', false);
end $$;

-- F13 student 1 cannot see student 2's attachments (media stays private)
do $$
declare n int;
begin
  select count(*) into n from public.report_attachments
  where report_id = '00000000-0000-4000-8000-0000000000e1';
  perform set_config('f.t13', case when n = 0 then 'PASS' else 'FAIL (sees ' || n || ')' end, false);
end $$;

-- F14 Feed shows student 2's visible report but NOT the hidden one
do $$
declare v_visible int; v_hidden int;
begin
  select count(*) filter (where id = '00000000-0000-4000-8000-0000000000e1'),
         count(*) filter (where id = '00000000-0000-4000-8000-0000000000e2')
    into v_visible, v_hidden
  from public.get_campus_feed(null, 50, 0);
  perform set_config('f.t14', case when v_visible = 1 and v_hidden = 0 then 'PASS'
                                   else 'FAIL (visible=' || v_visible || ', hidden=' || v_hidden || ')' end, false);
end $$;

-- F15 Feed item marks ownership correctly and hides hidden reports
do $$
declare v_mine boolean; v_other boolean; n_hidden int;
begin
  select is_mine into v_mine  from public.get_feed_item(current_setting('f.report_s1')::uuid);
  select is_mine into v_other from public.get_feed_item('00000000-0000-4000-8000-0000000000e1');
  select count(*) into n_hidden from public.get_feed_item('00000000-0000-4000-8000-0000000000e2');
  perform set_config('f.t15', case when v_mine and not v_other and n_hidden = 0 then 'PASS' else 'FAIL' end, false);
end $$;

-- F16 Feed does not open the full report: direct select of student 2's row still returns nothing
do $$
declare n int;
begin
  select count(*) into n from public.incident_reports where id = '00000000-0000-4000-8000-0000000000e1';
  perform set_config('f.t16', case when n = 0 then 'PASS' else 'FAIL' end, false);
end $$;

-- F17 student 1 can comment on a visible report; sees own label "You"
do $$
declare v_id uuid; v_label text; v_mine boolean;
begin
  v_id := public.add_report_comment('00000000-0000-4000-8000-0000000000e1', 'I saw this too yesterday.');
  perform set_config('f.comment_s1', v_id::text, false);
  select author_label, is_mine into v_label, v_mine
  from public.get_report_comments('00000000-0000-4000-8000-0000000000e1') where id = v_id;
  perform set_config('f.t17', case when v_label = 'You' and v_mine then 'PASS'
                                   else 'FAIL (' || coalesce(v_label, 'null') || ')' end, false);
exception when others then
  perform set_config('f.t17', 'FAIL (' || sqlerrm || ')', false);
end $$;

-- F18 cannot comment on a hidden report
do $$
begin
  perform public.add_report_comment('00000000-0000-4000-8000-0000000000e2', 'Should fail');
  perform set_config('f.t18', 'FAIL (accepted)', false);
exception when insufficient_privilege then
  perform set_config('f.t18', 'PASS', false);
end $$;

-- F19 empty comment and comment over 500 characters are rejected
do $$
declare v_fail int := 0;
begin
  begin
    perform public.add_report_comment('00000000-0000-4000-8000-0000000000e1', '   ');
    v_fail := v_fail + 1;
  exception when check_violation then null; end;
  begin
    perform public.add_report_comment('00000000-0000-4000-8000-0000000000e1', repeat('x', 501));
    v_fail := v_fail + 1;
  exception when check_violation then null; end;
  perform set_config('f.t19', case when v_fail = 0 then 'PASS' else 'FAIL (' || v_fail || ' accepted)' end, false);
end $$;

-- F20 the comment tables cannot be read directly (author ids stay hidden)
do $$
begin
  perform count(*) from public.report_comments;
  perform set_config('f.t20', 'FAIL (direct read allowed)', false);
exception when insufficient_privilege then
  perform set_config('f.t20', 'PASS', false);
end $$;

-- F21 cannot mark own comment as Helpful
do $$
begin
  perform public.set_comment_helpful(current_setting('f.comment_s1')::uuid, true);
  perform set_config('f.t21', 'FAIL (accepted)', false);
exception when insufficient_privilege then
  perform set_config('f.t21', 'PASS', false);
end $$;

-- F22 "I also noticed": pressing twice still counts once; un-noticing removes it
do $$
declare c1 bigint; me1 boolean; c2 bigint;
begin
  perform public.set_report_noticed('00000000-0000-4000-8000-0000000000e1', true);
  perform public.set_report_noticed('00000000-0000-4000-8000-0000000000e1', true);
  select noticed_count, noticed_by_me into c1, me1
  from public.get_feed_item('00000000-0000-4000-8000-0000000000e1');
  perform public.set_report_noticed('00000000-0000-4000-8000-0000000000e1', false);
  select noticed_count into c2 from public.get_feed_item('00000000-0000-4000-8000-0000000000e1');
  perform public.set_report_noticed('00000000-0000-4000-8000-0000000000e1', true);   -- leave 1 for later
  perform set_config('f.t22', case when c1 = 1 and me1 and c2 = 0 then 'PASS'
                                   else 'FAIL (' || c1 || ',' || me1 || ',' || c2 || ')' end, false);
end $$;

-- F23 student 1 got a "received" notification for their own new report
do $$
declare n int;
begin
  select count(*) into n from public.notifications
  where report_id = current_setting('f.report_s1')::uuid and kind = 'received';
  perform set_config('f.t23', case when n = 1 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;

-- F24 student cannot create notifications
do $$
begin
  insert into public.notifications (user_id, kind, title, message)
  values ('00000000-0000-4000-8000-0000000000b1', 'resolved', 'Fake', 'Fake');
  perform set_config('f.t24', 'FAIL (accepted)', false);
exception when insufficient_privilege then
  perform set_config('f.t24', 'PASS', false);
end $$;

-- F25 student can mark own notification read, but cannot edit its text
do $$
declare n int; v_text_blocked boolean := false;
begin
  update public.notifications set is_read = true where user_id = '00000000-0000-4000-8000-0000000000b1';
  get diagnostics n = row_count;
  begin
    update public.notifications set title = 'Edited' where user_id = '00000000-0000-4000-8000-0000000000b1';
  exception when insufficient_privilege then v_text_blocked := true; end;
  perform set_config('f.t25', case when n >= 1 and v_text_blocked then 'PASS'
                                   else 'FAIL (' || n || ',' || v_text_blocked || ')' end, false);
end $$;


-- =====================================================================
-- Student 2
-- =====================================================================
reset role;
set role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000b2","role":"authenticated"}', false);

-- F26 student 2 sees student 1's comment as "Student" (anonymous)
do $$
declare v_label text; v_mine boolean; v_staff boolean;
begin
  select author_label, is_mine, is_staff into v_label, v_mine, v_staff
  from public.get_report_comments('00000000-0000-4000-8000-0000000000e1')
  where id = current_setting('f.comment_s1')::uuid;
  perform set_config('f.t26', case when v_label = 'Student' and not v_mine and not v_staff then 'PASS'
                                   else 'FAIL (' || coalesce(v_label, 'null') || ')' end, false);
end $$;

-- F27 student 2 cannot delete student 1's comment
do $$
begin
  perform public.delete_report_comment(current_setting('f.comment_s1')::uuid);
  perform set_config('f.t27', 'FAIL (deleted)', false);
exception when insufficient_privilege then
  perform set_config('f.t27', 'PASS', false);
end $$;

-- F28 Helpful from another student counts once even if pressed twice
do $$
declare c bigint;
begin
  perform public.set_comment_helpful(current_setting('f.comment_s1')::uuid, true);
  perform public.set_comment_helpful(current_setting('f.comment_s1')::uuid, true);
  select helpful_count into c from public.get_report_comments('00000000-0000-4000-8000-0000000000e1')
  where id = current_setting('f.comment_s1')::uuid;
  perform set_config('f.t28', case when c = 1 then 'PASS' else 'FAIL (' || c || ')' end, false);
end $$;

-- F29 student 2 cannot read student 1's notifications
do $$
declare n int;
begin
  select count(*) into n from public.notifications where user_id = '00000000-0000-4000-8000-0000000000b1';
  perform set_config('f.t29', case when n = 0 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;

-- F30 owner still sees their own HIDDEN report through get_feed_item
do $$
declare n int;
begin
  select count(*) into n from public.get_feed_item('00000000-0000-4000-8000-0000000000e2');
  perform set_config('f.t30', case when n = 1 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;


-- =====================================================================
-- Admin
-- =====================================================================
reset role;
set role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000bd","role":"authenticated"}', false);

-- F31 admin sees all attachments (including student 2's)
do $$
declare n int;
begin
  select count(*) into n from public.report_attachments
  where report_id in ('00000000-0000-4000-8000-0000000000e1', current_setting('f.report_s1')::uuid);
  perform set_config('f.t31', case when n = 5 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;

-- F32 admin can hide a report from the Feed
do $$
declare n int;
begin
  update public.incident_reports set feed_status = 'hidden' where id = current_setting('f.report_s1')::uuid;
  get diagnostics n = row_count;
  update public.incident_reports set feed_status = 'published' where id = current_setting('f.report_s1')::uuid;
  perform set_config('f.t32', case when n = 1 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;

-- F33 admin comment shows as "Campus Safety Team" with the staff badge
do $$
declare v_id uuid;
begin
  v_id := public.add_report_comment('00000000-0000-4000-8000-0000000000e1', 'Maintenance has been informed.');
  perform set_config('f.comment_admin', v_id::text, false);
  perform set_config('f.t33', 'pending', false);
end $$;

-- F34 admin can delete a student's comment (moderation)
do $$
begin
  perform public.delete_report_comment(current_setting('f.comment_s1')::uuid);
  perform set_config('f.t34', 'PASS', false);
exception when others then
  perform set_config('f.t34', 'FAIL (' || sqlerrm || ')', false);
end $$;

-- F35 admin status change creates an "in_progress" notification for the owner
do $$
begin
  update public.incident_reports set status = 'in_progress' where id = '00000000-0000-4000-8000-0000000000e1';
end $$;

-- Back to student 1 to check how the admin comment looks
reset role;
set role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000b1","role":"authenticated"}', false);

do $$
declare v_label text; v_staff boolean;
begin
  select author_label, is_staff into v_label, v_staff
  from public.get_report_comments('00000000-0000-4000-8000-0000000000e1')
  where id = current_setting('f.comment_admin')::uuid;
  perform set_config('f.t33', case when v_label = 'Campus Safety Team' and v_staff then 'PASS'
                                   else 'FAIL (' || coalesce(v_label, 'null') || ')' end, false);
end $$;


-- =====================================================================
-- Logged-out visitor
-- =====================================================================
reset role;
set role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', false);

-- F36 anonymous visitors cannot read the Feed
do $$
begin
  perform count(*) from public.get_campus_feed(null, 20, 0);
  perform set_config('f.t36', 'FAIL (anon read feed)', false);
exception when insufficient_privilege then
  perform set_config('f.t36', 'PASS', false);
end $$;


-- =====================================================================
-- Owner checks + clean up
-- =====================================================================
reset role;
select set_config('request.jwt.claims', '', false);

-- F35 (check) owner of e1 has an in_progress notification with the Report ID in it
do $$
declare n int;
begin
  select count(*) into n from public.notifications nt
  join public.incident_reports r on r.id = nt.report_id
  where nt.report_id = '00000000-0000-4000-8000-0000000000e1'
    and nt.user_id = '00000000-0000-4000-8000-0000000000b2'
    and nt.kind = 'in_progress'
    and position(r.report_code in nt.message) > 0;
  perform set_config('f.t35', case when n = 1 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;

-- F37 Feed functions never return reporter identity, GPS or media columns
do $$
declare n int;
begin
  select count(*) into n
  from pg_proc p, unnest(p.proargnames) a
  where p.pronamespace = 'public'::regnamespace
    and p.proname in ('get_campus_feed', 'get_feed_item', 'get_report_comments')
    and a in ('reporter_id', 'author_id', 'latitude', 'longitude', 'photo_path', 'storage_path');
  perform set_config('f.t37', case when n = 0 then 'PASS' else 'FAIL (' || n || ' sensitive columns)' end, false);
end $$;

-- Remove audit-log rows written by this test's admin (table exists from 0005).
do $$
begin
  if to_regclass('public.moderation_log') is not null then
    execute $q$delete from public.moderation_log
               where actor_id = '00000000-0000-4000-8000-0000000000bd'
                  or report_id in (select id from public.incident_reports
                                   where reporter_id in ('00000000-0000-4000-8000-0000000000b1',
                                                         '00000000-0000-4000-8000-0000000000b2'))$q$;
  end if;
end $$;

delete from auth.users where id in (
  '00000000-0000-4000-8000-0000000000b1',
  '00000000-0000-4000-8000-0000000000b2',
  '00000000-0000-4000-8000-0000000000bd'
);

-- ---------- Results ---------------------------------------------------
select test_id, who, expectation,
       coalesce(current_setting('f.' || lower(replace(test_id, 'F', 't')), true), 'NOT RUN') as result
from (values
  ('F00', 'system',    'New reports get a Report ID (CSR-YYYY-NNNN) and location source'),
  ('F01', 'student 1', 'Text-only report (Campus Area, no GPS) is accepted'),
  ('F02', 'student 1', 'GPS report without source gets location_source = gps'),
  ('F03', 'student 1', 'Latitude without longitude is rejected'),
  ('F04', 'student 1', 'Report without Campus Area is rejected'),
  ('F05', 'student 1', 'Cannot choose own Report ID'),
  ('F06', 'student 1', 'Cannot hide own report from the Feed'),
  ('F07', 'student 1', 'Can attach 3 photos + 1 video to own report'),
  ('F08', 'student 1', '4th photo is rejected'),
  ('F09', 'student 1', '2nd video is rejected'),
  ('F10', 'student 1', 'Oversize photo/video and wrong file type rejected'),
  ('F11', 'student 1', 'Cannot attach to another student''s report'),
  ('F12', 'student 1', 'Cannot use a file from another user''s folder'),
  ('F13', 'student 1', 'Cannot see another student''s photos/videos'),
  ('F14', 'student 1', 'Feed shows visible reports, not hidden ones'),
  ('F15', 'student 1', 'Feed item: ownership flag correct, hidden report unavailable'),
  ('F16', 'student 1', 'Feed does not open the full report of others'),
  ('F17', 'student 1', 'Can comment; own comment labelled "You"'),
  ('F18', 'student 1', 'Cannot comment on a hidden report'),
  ('F19', 'student 1', 'Empty and >500-character comments rejected'),
  ('F20', 'student 1', 'Comment table cannot be read directly'),
  ('F21', 'student 1', 'Cannot mark own comment as Helpful'),
  ('F22', 'student 1', '"I also noticed" counts once per student, can be undone'),
  ('F23', 'student 1', '"Report received" notification created automatically'),
  ('F24', 'student 1', 'Cannot create notifications'),
  ('F25', 'student 1', 'Can mark own notification read, cannot edit its text'),
  ('F26', 'student 2', 'Other students'' comments are labelled "Student"'),
  ('F27', 'student 2', 'Cannot delete another student''s comment'),
  ('F28', 'student 2', 'Helpful counts once per student'),
  ('F29', 'student 2', 'Cannot read another student''s notifications'),
  ('F30', 'student 2', 'Owner can still open own hidden report'),
  ('F31', 'admin',     'Admin sees all photos/videos'),
  ('F32', 'admin',     'Admin can hide/unhide a report from the Feed'),
  ('F33', 'admin',     'Admin comment shows as "Campus Safety Team" (staff)'),
  ('F34', 'admin',     'Admin can delete any comment'),
  ('F35', 'system',    'Status change creates an "In Progress" notification'),
  ('F36', 'anon',      'Logged-out visitors cannot read the Feed'),
  ('F37', 'system',    'Feed/comment functions never return identity, GPS or media')
) as t(test_id, who, expectation)
order by test_id;
