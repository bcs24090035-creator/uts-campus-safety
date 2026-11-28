-- =====================================================================
-- Migration 0005 tests : Feed review, comment moderation, staff replies,
--                        audit trail (Web Admin v2.3 backend)
-- Owner : Member 4
--
-- HOW TO RUN: SQL Editor -> paste -> Run (after migration 0005).
-- The last result is a table: every row should say PASS.
-- SAFE ON THE SHARED PROJECT: 3 temporary users, deleted at the end.
-- =====================================================================
--   student 1 : 00000000-0000-4000-8000-0000000000d1
--   student 2 : 00000000-0000-4000-8000-0000000000d2
--   admin     : 00000000-0000-4000-8000-0000000000dd
--   report A (student 2, awaiting review) : 00000000-0000-4000-8000-0000000000da
--   report B (student 2, awaiting review) : 00000000-0000-4000-8000-0000000000db

reset role;
select set_config('request.jwt.claims', '', false);

delete from auth.users where id in (
  '00000000-0000-4000-8000-0000000000d1',
  '00000000-0000-4000-8000-0000000000d2',
  '00000000-0000-4000-8000-0000000000dd'
);

insert into auth.users (id, email, aud, role) values
  ('00000000-0000-4000-8000-0000000000d1', 'mod_student1@test.local', 'authenticated', 'authenticated'),
  ('00000000-0000-4000-8000-0000000000d2', 'mod_student2@test.local', 'authenticated', 'authenticated'),
  ('00000000-0000-4000-8000-0000000000dd', 'mod_admin@test.local',    'authenticated', 'authenticated');

update public.profiles set role = 'admin' where id = '00000000-0000-4000-8000-0000000000dd';

insert into public.incident_reports (id, reporter_id, category, description, campus_area)
values
  ('00000000-0000-4000-8000-0000000000da', '00000000-0000-4000-8000-0000000000d2',
   'facility_damage', 'Broken chair in lecture hall', 'Block B'),
  ('00000000-0000-4000-8000-0000000000db', '00000000-0000-4000-8000-0000000000d2',
   'other', 'Second report for cross-report reply test', 'Library');

-- M00 new reports start as "awaiting_review" in the Feed
do $$
declare v text;
begin
  select feed_status into v from public.incident_reports where id = '00000000-0000-4000-8000-0000000000da';
  perform set_config('m.t00', case when v = 'awaiting_review' then 'PASS' else 'FAIL (' || v || ')' end, false);
end $$;


-- =====================================================================
-- Student 1
-- =====================================================================
set role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000d1","role":"authenticated"}', false);

-- M01 awaiting-review report is already in the Feed (show immediately, D7)
do $$
declare n int;
begin
  select count(*) into n from public.get_campus_feed(null, 50, 0)
  where id = '00000000-0000-4000-8000-0000000000da';
  perform set_config('m.t01', case when n = 1 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;

-- M02 a new student comment is saved as "needs_review"
do $$
declare v_id uuid; v_status text;
begin
  v_id := public.add_report_comment('00000000-0000-4000-8000-0000000000da', 'Chair leg is cracked.');
  perform set_config('m.c1', v_id::text, false);
  select status into v_status from public.get_report_comments('00000000-0000-4000-8000-0000000000da')
  where id = v_id;
  perform set_config('m.t02', case when v_status = 'needs_review' then 'PASS' else 'FAIL (' || coalesce(v_status, 'null') || ')' end, false);
end $$;

-- M03 students cannot use the admin moderation functions
do $$
declare v_fail int := 0;
begin
  begin perform public.admin_set_comment_status(current_setting('m.c1')::uuid, 'visible'); v_fail := v_fail + 1;
  exception when insufficient_privilege then null; end;
  begin perform count(*) from public.admin_list_comments(null, 50, 0); v_fail := v_fail + 1;
  exception when insufficient_privilege then null; end;
  begin perform count(*) from public.admin_moderation_counts(); v_fail := v_fail + 1;
  exception when insufficient_privilege then null; end;
  perform set_config('m.t03', case when v_fail = 0 then 'PASS' else 'FAIL (' || v_fail || ' allowed)' end, false);
end $$;

-- M04 students cannot read the audit log, and cannot write to it
do $$
declare n int; v_insert_blocked boolean := false;
begin
  select count(*) into n from public.moderation_log;
  begin
    insert into public.moderation_log (action, target_type, target_id) values ('fake', 'report', gen_random_uuid());
  exception when insufficient_privilege then v_insert_blocked := true; end;
  perform set_config('m.t04', case when n = 0 and v_insert_blocked then 'PASS'
                                   else 'FAIL (' || n || ',' || v_insert_blocked || ')' end, false);
end $$;


-- =====================================================================
-- Student 2 (owner of reports A and B)
-- =====================================================================
reset role;
set role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000d2","role":"authenticated"}', false);

-- M05 owner cannot publish/hide their own report
do $$
declare n int;
begin
  update public.incident_reports set feed_status = 'published' where id = '00000000-0000-4000-8000-0000000000da';
  get diagnostics n = row_count;
  perform set_config('m.t05', case when n = 0 then 'PASS' else 'FAIL (' || n || ' rows)' end, false);
exception when insufficient_privilege then
  perform set_config('m.t05', 'PASS', false);
end $$;

-- M06 other students see a needs_review comment immediately (D7)
do $$
declare n int;
begin
  select count(*) into n from public.get_report_comments('00000000-0000-4000-8000-0000000000da')
  where id = current_setting('m.c1')::uuid;
  perform set_config('m.t06', case when n = 1 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;

-- M07 a student can reply; the reply shows who it answers
do $$
declare v_id uuid; v_parent uuid; v_to text;
begin
  v_id := public.add_report_comment('00000000-0000-4000-8000-0000000000da', 'Thanks, I reported it.',
                                    current_setting('m.c1')::uuid);
  perform set_config('m.c2', v_id::text, false);
  select parent_id, reply_to into v_parent, v_to
  from public.get_report_comments('00000000-0000-4000-8000-0000000000da') where id = v_id;
  perform set_config('m.t07', case when v_parent = current_setting('m.c1')::uuid and v_to = 'Student'
                                   then 'PASS' else 'FAIL (' || coalesce(v_to, 'null') || ')' end, false);
end $$;

-- M08 cannot reply across reports (parent must be on the same report)
do $$
begin
  perform public.add_report_comment('00000000-0000-4000-8000-0000000000db', 'Wrong thread',
                                    current_setting('m.c1')::uuid);
  perform set_config('m.t08', 'FAIL (accepted)', false);
exception when insufficient_privilege then
  perform set_config('m.t08', 'PASS', false);
end $$;


-- =====================================================================
-- Admin
-- =====================================================================
reset role;
set role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000dd","role":"authenticated"}', false);

-- M09 admin moderation list shows the comment, its status and author email
do $$
declare v_status text; v_email text;
begin
  select status, author_email into v_status, v_email
  from public.admin_list_comments('needs_review', 200, 0) where id = current_setting('m.c1')::uuid;
  perform set_config('m.t09', case when v_status = 'needs_review' and v_email = 'mod_student1@test.local'
                                   then 'PASS' else 'FAIL (' || coalesce(v_status, 'null') || ')' end, false);
end $$;

-- M10 Approve -> visible, and it is logged
do $$
declare v_status text; n int;
begin
  perform public.admin_set_comment_status(current_setting('m.c1')::uuid, 'visible');
  select status into v_status from public.admin_list_comments(null, 200, 0) where id = current_setting('m.c1')::uuid;
  select count(*) into n from public.moderation_log
  where target_id = current_setting('m.c1')::uuid and action = 'comment_status'
    and from_value = 'needs_review' and to_value = 'visible'
    and actor_id = '00000000-0000-4000-8000-0000000000dd';
  perform set_config('m.t10', case when v_status = 'visible' and n = 1 then 'PASS'
                                   else 'FAIL (' || coalesce(v_status, 'null') || ',' || n || ')' end, false);
end $$;

-- M11 Hide comment 1 (its reply is hidden from students too; checked below)
do $$
begin
  perform public.admin_set_comment_status(current_setting('m.c1')::uuid, 'hidden');
  perform set_config('m.t11', 'pending', false);
end $$;

-- M12 invalid moderation status is rejected
do $$
begin
  perform public.admin_set_comment_status(current_setting('m.c1')::uuid, 'deleted');
  perform set_config('m.t12', 'FAIL (accepted)', false);
exception when check_violation then
  perform set_config('m.t12', 'PASS', false);
end $$;


-- Student 2 view after the hide
reset role;
set role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000d2","role":"authenticated"}', false);

-- M11 (check) hidden comment AND its reply disappear for students; count drops to 0
do $$
declare n int; v_count bigint;
begin
  select count(*) into n from public.get_report_comments('00000000-0000-4000-8000-0000000000da');
  select comment_count into v_count from public.get_feed_item('00000000-0000-4000-8000-0000000000da');
  perform set_config('m.t11', case when n = 0 and v_count = 0 then 'PASS'
                                   else 'FAIL (' || n || ',' || v_count || ')' end, false);
end $$;

-- M13 students can't "Helpful" a hidden comment
do $$
begin
  perform public.set_comment_helpful(current_setting('m.c1')::uuid, true);
  perform set_config('m.t13', 'FAIL (accepted)', false);
exception when insufficient_privilege then
  perform set_config('m.t13', 'PASS', false);
end $$;


-- Admin again
reset role;
set role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000dd","role":"authenticated"}', false);

-- M14 Restore -> comment and its reply are back for students (checked below)
do $$
begin
  perform public.admin_set_comment_status(current_setting('m.c1')::uuid, 'visible');
  perform set_config('m.t14', 'pending', false);
end $$;

-- M15 Staff reply: visible at once, staff badge, logged as staff_reply
do $$
declare v_id uuid; v_status text; v_staff boolean; n int;
begin
  v_id := public.add_report_comment('00000000-0000-4000-8000-0000000000da',
                                    'Maintenance will replace it today.', current_setting('m.c1')::uuid);
  perform set_config('m.c3', v_id::text, false);
  select status, is_staff into v_status, v_staff from public.admin_list_comments(null, 200, 0) where id = v_id;
  select count(*) into n from public.moderation_log where target_id = v_id and action = 'staff_reply';
  perform set_config('m.t15', case when v_status = 'visible' and v_staff and n = 1 then 'PASS'
                                   else 'FAIL (' || coalesce(v_status, 'null') || ',' || n || ')' end, false);
end $$;

-- M16 Publish report A -> stays in Feed, logged
do $$
declare n int;
begin
  update public.incident_reports set feed_status = 'published' where id = '00000000-0000-4000-8000-0000000000da';
  select count(*) into n from public.moderation_log
  where target_id = '00000000-0000-4000-8000-0000000000da' and action = 'feed_status'
    and from_value = 'awaiting_review' and to_value = 'published';
  perform set_config('m.t16', case when n = 1 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;

-- M17 Hide report B from the Feed + change report A's status: both logged
do $$
declare n int;
begin
  update public.incident_reports set feed_status = 'hidden'      where id = '00000000-0000-4000-8000-0000000000db';
  update public.incident_reports set status      = 'in_progress' where id = '00000000-0000-4000-8000-0000000000da';
  select count(*) into n from public.moderation_log
  where (target_id = '00000000-0000-4000-8000-0000000000db' and action = 'feed_status' and to_value = 'hidden')
     or (target_id = '00000000-0000-4000-8000-0000000000da' and action = 'report_status' and to_value = 'in_progress');
  perform set_config('m.t17', case when n = 2 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;

-- M18 summary counts work for admins
do $$
declare v_pub bigint; v_hid bigint;
begin
  select total into v_pub from public.admin_moderation_counts() where kind = 'feed' and state = 'published';
  select total into v_hid from public.admin_moderation_counts() where kind = 'feed' and state = 'hidden';
  perform set_config('m.t18', case when v_pub >= 1 and v_hid >= 1 then 'PASS' else 'FAIL' end, false);
end $$;

-- M19 admin deleting a student's comment is logged
do $$
declare n int;
begin
  perform public.delete_report_comment(current_setting('m.c2')::uuid);
  select count(*) into n from public.moderation_log
  where target_id = current_setting('m.c2')::uuid and action = 'comment_deleted';
  perform set_config('m.t19', case when n = 1 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;


-- Student 1 view
reset role;
set role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000d1","role":"authenticated"}', false);

-- M14 (check) restored comment is visible again; staff reply shows "Campus Safety Team" replying to "You"
do $$
declare n_c1 int; v_label text; v_to text;
begin
  select count(*) into n_c1 from public.get_report_comments('00000000-0000-4000-8000-0000000000da')
  where id = current_setting('m.c1')::uuid;
  select author_label, reply_to into v_label, v_to
  from public.get_report_comments('00000000-0000-4000-8000-0000000000da') where id = current_setting('m.c3')::uuid;
  perform set_config('m.t14', case when n_c1 = 1 and v_label = 'Campus Safety Team' and v_to = 'You'
                                   then 'PASS' else 'FAIL (' || n_c1 || ',' || coalesce(v_label, 'null') || ',' || coalesce(v_to, 'null') || ')' end, false);
end $$;

-- M20 report hidden from the Feed: gone for other students, comments blocked
do $$
declare n int; v_blocked boolean := false;
begin
  select count(*) into n from public.get_campus_feed(null, 50, 0) where id = '00000000-0000-4000-8000-0000000000db';
  begin
    perform public.add_report_comment('00000000-0000-4000-8000-0000000000db', 'Should be blocked');
  exception when insufficient_privilege then v_blocked := true; end;
  perform set_config('m.t20', case when n = 0 and v_blocked then 'PASS'
                                   else 'FAIL (' || n || ',' || v_blocked || ')' end, false);
end $$;

-- M21 published report is still in the Feed
do $$
declare n int;
begin
  select count(*) into n from public.get_campus_feed(null, 50, 0) where id = '00000000-0000-4000-8000-0000000000da';
  perform set_config('m.t21', case when n = 1 then 'PASS' else 'FAIL (' || n || ')' end, false);
end $$;


-- =====================================================================
-- Clean up + results
-- =====================================================================
reset role;
select set_config('request.jwt.claims', '', false);

delete from public.moderation_log where report_id in (
  '00000000-0000-4000-8000-0000000000da', '00000000-0000-4000-8000-0000000000db');
delete from auth.users where id in (
  '00000000-0000-4000-8000-0000000000d1',
  '00000000-0000-4000-8000-0000000000d2',
  '00000000-0000-4000-8000-0000000000dd'
);

select test_id, who, expectation,
       coalesce(current_setting('m.' || lower(replace(test_id, 'M', 't')), true), 'NOT RUN') as result
from (values
  ('M00', 'system',    'New reports start as "awaiting review" in the Feed'),
  ('M01', 'student 1', 'Awaiting-review reports already appear in the Feed'),
  ('M02', 'student 1', 'New student comment is saved as "needs review"'),
  ('M03', 'student 1', 'Cannot use admin moderation functions'),
  ('M04', 'student 1', 'Cannot read or write the audit log'),
  ('M05', 'student 2', 'Cannot publish/hide own report'),
  ('M06', 'student 2', 'Needs-review comments are visible immediately'),
  ('M07', 'student 2', 'Can reply; reply shows who it answers'),
  ('M08', 'student 2', 'Cannot reply to a comment on another report'),
  ('M09', 'admin',     'Moderation list shows status and author email'),
  ('M10', 'admin',     'Approve -> visible, and logged'),
  ('M11', 'admin',     'Hide -> comment and its replies disappear for students'),
  ('M12', 'admin',     'Invalid moderation status is rejected'),
  ('M13', 'student 2', 'Cannot "Helpful" a hidden comment'),
  ('M14', 'admin',     'Restore brings it back; staff reply labelled correctly'),
  ('M15', 'admin',     'Staff reply is visible at once, staff badge, logged'),
  ('M16', 'admin',     'Publish report -> logged'),
  ('M17', 'admin',     'Hide report + status change -> both logged'),
  ('M18', 'admin',     'Moderation summary counts work'),
  ('M19', 'admin',     'Deleting a student''s comment is logged'),
  ('M20', 'student 1', 'Hidden report: gone from Feed, comments blocked'),
  ('M21', 'student 1', 'Published report stays in the Feed')
) as t(test_id, who, expectation)
order by test_id;
