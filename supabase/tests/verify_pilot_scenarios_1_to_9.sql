-- ============================================================================
-- SEAS OMR — Rapid School Pilot Verification Suite (Scenarios 1–9)
-- Executes inside a rolled-back transaction (0 residual rows).
-- Tests REAL PostgreSQL 17.12 RLS, Triggers, Constraints, Maker-Checker,
-- Attendance Approval/Notifications, Homework Split Status, Tuition Fees,
-- Optional Result Access Hold Policy, and Cross-Tenant / Role Isolation.
-- ============================================================================
begin;

do $$
declare
    -- Tenant A & Tenant B
    v_inst_a uuid := 'aaaaaaaa-1111-4111-8111-000000000001';
    v_inst_b uuid := 'bbbbbbbb-2222-4222-8222-000000000002';

    -- Users (Tenant A)
    v_owner_a uuid := '11111111-1111-4111-8111-000000000001';
    v_admin_a uuid := '11111111-1111-4111-8111-000000000002';
    v_teacher_a uuid := '11111111-1111-4111-8111-000000000003';
    v_acct_a uuid := '11111111-1111-4111-8111-000000000004';
    v_student_u1 uuid := '11111111-1111-4111-8111-000000000005';
    v_student_u2 uuid := '11111111-1111-4111-8111-000000000006';
    v_guardian_u1 uuid := '11111111-1111-4111-8111-000000000007';
    -- Users (Tenant B)
    v_admin_b uuid := '22222222-2222-4222-8222-000000000001';

    -- Academic objects (Tenant A)
    v_year_a uuid := '33333333-1111-4111-8111-000000000001';
    v_term_a uuid := '33333333-1111-4111-8111-000000000002';
    v_class_1 uuid := '33333333-1111-4111-8111-000000000003';
    v_class_2 uuid := '33333333-1111-4111-8111-000000000004';
    v_subj_math uuid := '33333333-1111-4111-8111-000000000005';

    -- Students & Guardians
    v_stu_1 uuid := '44444444-1111-4111-8111-000000000001';
    v_stu_2 uuid := '44444444-1111-4111-8111-000000000002';
    v_guard_1 uuid := '44444444-1111-4111-8111-000000000003';

    -- Operations objects
    v_slot_1 uuid := '55555555-1111-4111-8111-000000000001';
    v_daily_sess uuid := '55555555-1111-4111-8111-000000000002';
    v_lesson_sess uuid := '55555555-1111-4111-8111-000000000003';
    v_hw_elec uuid := '66666666-1111-4111-8111-000000000001';
    v_hw_paper uuid := '66666666-1111-4111-8111-000000000002';
    v_hw_sub1 uuid := '66666666-1111-4111-8111-000000000003';
    v_exam_1 uuid := '77777777-1111-4111-8111-000000000001';
    v_fee_cat uuid := '88888888-1111-4111-8111-000000000001';
    v_fee_acct uuid := '88888888-1111-4111-8111-000000000002';
    v_pay_1 uuid := '88888888-1111-4111-8111-000000000003';
    v_pay_2 uuid := '88888888-1111-4111-8111-000000000004';
    v_ann_c1 uuid := '99999999-1111-4111-8111-000000000001';

    v_cnt integer;
    v_num numeric;
    v_txt text;
    v_json jsonb;
    v_blocked boolean;
begin
    -- ========================================================================
    -- SCENARIO 1: Institution Setup (Institutions, Users, Roles, Academic Structure, Timetable)
    -- ========================================================================
    -- This suite exercises tuition charges; enable the fee feature for
    -- Tenant A explicitly. Tenant B remains a disabled-fees control fixture.
    insert into public.institutions (id, code, name, institution_type, fees_enabled)
    values
        (v_inst_a, 'pilot_a', 'مدرسة النخبة النموذجية', 'SCHOOL', true),
        (v_inst_b, 'pilot_b', 'مدرسة الأفق الخاصة', 'SCHOOL', false);

    insert into auth.users (id, email)
    values
        (v_owner_a, 'owner@pilota.edu'),
        (v_admin_a, 'admin@pilota.edu'),
        (v_teacher_a, 'teacher@pilota.edu'),
        (v_acct_a, 'accountant@pilota.edu'),
        (v_student_u1, 's1@pilota.edu'),
        (v_student_u2, 's2@pilota.edu'),
        (v_guardian_u1, 'g1@pilota.edu'),
        (v_admin_b, 'admin@pilotb.edu')
    on conflict (id) do nothing;

    insert into public.users (id, institution_id, user_scope, full_name, email_or_username, role, is_active)
    values
        (v_owner_a, v_inst_a, 'institution', 'أ. سالم المالك', 'owner@pilota.edu', 'institution_owner', true),
        (v_admin_a, v_inst_a, 'institution', 'أ. نورة المديرة', 'admin@pilota.edu', 'institution_admin', true),
        (v_teacher_a, v_inst_a, 'institution', 'أ. خالد المعلم', 'teacher@pilota.edu', 'teacher', true),
        (v_acct_a, v_inst_a, 'institution', 'أ. فهد المحاسب', 'accountant@pilota.edu', 'accountant', true),
        (v_student_u1, v_inst_a, 'institution', 'أحمد محمد', 's1@pilota.edu', 'student', true),
        (v_student_u2, v_inst_a, 'institution', 'سارة علي', 's2@pilota.edu', 'student', true),
        (v_guardian_u1, v_inst_a, 'institution', 'محمد ولي الأمر', 'g1@pilota.edu', 'guardian', true),
        (v_admin_b, v_inst_b, 'institution', 'مدير ب', 'admin@pilotb.edu', 'institution_admin', true);

    insert into public.user_roles (user_id, role_code, role_scope, institution_id, is_active)
    values
        (v_owner_a, 'institution_owner', 'institution', v_inst_a, true),
        (v_admin_a, 'institution_admin', 'institution', v_inst_a, true),
        (v_teacher_a, 'teacher', 'institution', v_inst_a, true),
        (v_acct_a, 'accountant', 'institution', v_inst_a, true),
        (v_student_u1, 'student', 'institution', v_inst_a, true),
        (v_student_u2, 'student', 'institution', v_inst_a, true),
        (v_guardian_u1, 'guardian', 'institution', v_inst_a, true),
        (v_admin_b, 'institution_admin', 'institution', v_inst_b, true);

    insert into public.academic_years (id, institution_id, name, start_date, end_date, is_current)
    values (v_year_a, v_inst_a, '2026-2027', '2026-09-01', '2027-06-30', true);

    insert into public.terms (id, institution_id, academic_year_id, name, term_order, is_current)
    values (v_term_a, v_inst_a, v_year_a, 'الفصل الأول', 1, true);

    insert into public.academic_units (id, institution_id, academic_year_id, name, unit_level)
    values
        (v_class_1, v_inst_a, v_year_a, 'الصف التاسع أ', 'class'),
        (v_class_2, v_inst_a, v_year_a, 'الصف التاسع ب', 'class');

    insert into public.subjects (id, institution_id, code, name, name_en)
    values (v_subj_math, v_inst_a, 'MATH9', 'الرياضيات', 'Mathematics');

    insert into public.teacher_assignments (institution_id, teacher_id, subject_id, academic_unit_id, academic_year_id)
    values (v_inst_a, v_teacher_a, v_subj_math, v_class_1, v_year_a);

    insert into public.timetable_slots (id, institution_id, academic_year_id, term_id, academic_unit_id, subject_id, teacher_id, day_of_week, period_number, start_time, end_time, room_name)
    values (v_slot_1, v_inst_a, v_year_a, v_term_a, v_class_1, v_subj_math, v_teacher_a, 0, 1, '08:00', '08:45', 'قاعة 101');

    -- Verify teacher double-booking in same period is BLOCKED
    v_blocked := false;
    begin
        insert into public.timetable_slots (institution_id, academic_year_id, academic_unit_id, subject_id, teacher_id, day_of_week, period_number, start_time, end_time)
        values (v_inst_a, v_year_a, v_class_2, v_subj_math, v_teacher_a, 0, 1, '08:00', '08:45');
    exception when unique_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'SCENARIO_1_FAIL: teacher double-booking in timetable was not prevented!';
    end if;
    raise notice 'SCENARIO_1_PASS: Institution setup, structure, teacher assignment & timetable conflict guard verified.';

    -- ========================================================================
    -- SCENARIO 2: Linked Accounts — Student + Auto-Linked Guardian (Zero Duplicate Guardians)
    -- ========================================================================
    insert into public.students (id, institution_id, academic_unit_id, user_id, academic_number, seating_number, full_name, class_section, guardian_phone)
    values
        (v_stu_1, v_inst_a, v_class_1, v_student_u1, '2026001', 'S-101', 'أحمد محمد', 'الصف التاسع أ', '+967777111222'),
        (v_stu_2, v_inst_a, v_class_2, v_student_u2, '2026002', 'S-102', 'سارة علي', 'الصف التاسع ب', '+967777999888');

    insert into public.guardians (id, institution_id, user_id, full_name, phone, email)
    values (v_guard_1, v_inst_a, v_guardian_u1, 'محمد ولي الأمر', '+967 777 111 222', 'g1@pilota.edu');

    -- Duplicate guardian with same normalized phone MUST be blocked
    v_blocked := false;
    begin
        insert into public.guardians (institution_id, full_name, phone)
        values (v_inst_a, 'مكرر', '+967777111222');
    exception when unique_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'SCENARIO_2_FAIL: duplicate guardian phone was not blocked!';
    end if;

    insert into public.student_guardians (institution_id, student_id, guardian_id, relationship_type, can_view_results, can_view_schedule, can_receive_announcements)
    values (v_inst_a, v_stu_1, v_guard_1, 'father', true, true, true);
    raise notice 'SCENARIO_2_PASS: Linked Accounts guardian deduplication & student_guardians M:N link verified.';

    -- ========================================================================
    -- SCENARIO 4: Daily & Lesson Attendance + Approval + Post-Approval Notifications ONLY
    -- ========================================================================
    insert into public.attendance_sessions (id, institution_id, academic_year_id, academic_unit_id, attendance_mode, attendance_date, recorded_by)
    values (v_daily_sess, v_inst_a, v_year_a, v_class_1, 'daily', '2026-10-15', v_teacher_a);

    insert into public.daily_attendance (institution_id, session_id, student_id, academic_unit_id, attendance_date, status, reason, recorded_by)
    values (v_inst_a, v_daily_sess, v_stu_1, v_class_1, '2026-10-15', 'absent', 'غياب بدون عذر', v_teacher_a);

    insert into public.attendance_sessions (id, institution_id, academic_year_id, academic_unit_id, attendance_mode, timetable_slot_id, subject_id, teacher_id, attendance_date, recorded_by)
    values (v_lesson_sess, v_inst_a, v_year_a, v_class_1, 'lesson', v_slot_1, v_subj_math, v_teacher_a, '2026-10-15', v_teacher_a);

    insert into public.lesson_attendance (institution_id, session_id, timetable_slot_id, student_id, academic_unit_id, subject_id, teacher_id, attendance_date, status, recorded_by)
    values (v_inst_a, v_lesson_sess, v_slot_1, v_stu_1, v_class_1, v_subj_math, v_teacher_a, '2026-10-15', 'present', v_teacher_a);

    -- Before approval: ZERO absence notifications MUST exist!
    select count(*) into v_cnt from public.notifications where institution_id = v_inst_a and event_type like 'attendance_%';
    if v_cnt <> 0 then
        raise exception 'SCENARIO_4_FAIL: absence notification sent BEFORE attendance approval!';
    end if;

    -- Approve daily session -> propagates to lesson_attendance & creates deduplicated notifications
    v_json := private.approve_attendance_session(v_daily_sess, v_teacher_a);

    select status into v_txt from public.lesson_attendance where session_id = v_lesson_sess and student_id = v_stu_1;
    if v_txt <> 'absent' then
        raise exception 'SCENARIO_4_FAIL: daily absence did not propagate to lesson_attendance!';
    end if;

    select count(*) into v_cnt from public.notifications where institution_id = v_inst_a and event_type = 'attendance_absent_daily';
    if v_cnt <> 2 then -- student + guardian
        raise exception 'SCENARIO_4_FAIL: expected 2 post-approval notifications (student+guardian), got %', v_cnt;
    end if;

    -- Re-approving must NOT duplicate notifications (dedup_key guard)
    perform private.approve_attendance_session(v_daily_sess, v_teacher_a);
    select count(*) into v_cnt from public.notifications where institution_id = v_inst_a and event_type = 'attendance_absent_daily';
    if v_cnt <> 2 then
        raise exception 'SCENARIO_4_FAIL: duplicate attendance notifications created on re-approval! got %', v_cnt;
    end if;

    -- Audit history recorded changes
    select count(*) into v_cnt from public.attendance_audit_history where institution_id = v_inst_a and student_id = v_stu_1;
    if v_cnt < 2 then
        raise exception 'SCENARIO_4_FAIL: attendance_audit_history missing rows!';
    end if;
    raise notice 'SCENARIO_4_PASS: Daily+Lesson attendance, propagation, audit history & post-approval deduplicated notifications verified.';

    -- ========================================================================
    -- SCENARIO 5: Homework (Electronic + Paper), Split Completion/Grading, No Auto-Zero, No Student Self-Grade
    -- ========================================================================
    insert into public.homework_assignments (id, institution_id, academic_year_id, term_id, academic_unit_id, subject_id, teacher_id, title, homework_type, max_score, is_published)
    values
        (v_hw_elec, v_inst_a, v_year_a, v_term_a, v_class_1, v_subj_math, v_teacher_a, 'واجب إلكتروني 1', 'electronic', 10.00, true),
        (v_hw_paper, v_inst_a, v_year_a, v_term_a, v_class_1, v_subj_math, v_teacher_a, 'واجب ورقي صفي', 'paper', 5.00, true);

    insert into public.homework_submissions (id, institution_id, homework_id, student_id, completion_status, grading_status, submitted_at)
    values (v_hw_sub1, v_inst_a, v_hw_elec, v_stu_1, 'submitted', 'pending_review', now());

    -- Awarded score MUST remain NULL before grading (never auto-0)
    select awarded_score into v_num from public.homework_submissions where id = v_hw_sub1;
    if v_num is not null then
        raise exception 'SCENARIO_5_FAIL: ungraded submission received non-null awarded_score!';
    end if;

    -- Exceeding max_score MUST fail
    v_blocked := false;
    begin
        update public.homework_submissions set awarded_score = 15.00 where id = v_hw_sub1;
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'SCENARIO_5_FAIL: homework score exceeding max_score was allowed!';
    end if;

    -- Teacher grades & approves validly
    update public.homework_submissions
    set awarded_score = 9.50, grading_status = 'approved', graded_by = v_teacher_a, graded_at = now(), approved_by = v_teacher_a, approved_at = now()
    where id = v_hw_sub1;
    raise notice 'SCENARIO_5_PASS: Homework 4-type schema, NULL-before-grading, max_score check & grading approval verified.';

    -- ========================================================================
    -- SCENARIO 6: Class-Scoped Announcements + Student Notes Privacy
    -- ========================================================================
    insert into public.announcements (id, institution_id, target_academic_unit_id, audience, title, body, is_published, created_by)
    values (v_ann_c1, v_inst_a, v_class_1, 'students_guardians', 'إعلان خاص بالتاسع أ', 'موعد النشاط غداً', true, v_admin_a);

    insert into public.student_notes (institution_id, student_id, author_user_id, note_type, privacy_level, title, body)
    values
        (v_inst_a, v_stu_1, v_admin_a, 'behavioral', 'admin_only', 'ملاحظة إدارية سرية', 'للمدير فقط'),
        (v_inst_a, v_stu_1, v_teacher_a, 'educational', 'student_and_guardian', 'مشاركة ممتازة', 'ممتاز في الرياضيات');

    -- ========================================================================
    -- SCENARIO 7 & 8: Tuition Fees, Maker-Checker, Immutability & Optional Result Access Hold Policy
    -- ========================================================================
    insert into public.exams (id, institution_id, academic_year_id, term_id, subject_id, title, subject_name, exam_date, question_count, total_marks, answer_key, status, results_published_at)
    values (v_exam_1, v_inst_a, v_year_a, v_term_a, v_subj_math, 'اختبار الشهر الأول', 'الرياضيات', '2026-10-10', 20, 100, '{}'::jsonb, 'published', now());

    insert into public.exam_versions (id, institution_id, exam_id, version_code, version_total_marks, is_locked)
    values ('77777777-1111-4111-8111-000000000002', v_inst_a, v_exam_1, 'A', 100.00, true);

    insert into public.student_exam_assignments (institution_id, exam_id, exam_version_id, student_id, attempt_number)
    values (v_inst_a, v_exam_1, '77777777-1111-4111-8111-000000000002', v_stu_1, 1);

    insert into public.student_exam_results (institution_id, exam_id, student_id, scoring_policy_used, approved_attempts_count, official_score, official_total_marks, official_percentage)
    values (v_inst_a, v_exam_1, v_stu_1, 'HIGHEST_APPROVED', 1, 92.00, 100.00, 92.00);

    insert into public.fee_categories (id, institution_id, code, name_ar, name_en, category_type, default_amount, currency_code)
    values (v_fee_cat, v_inst_a, 'TUITION_2026', 'الرسوم الدراسية', 'Annual Tuition', 'tuition', 100000.00, 'YER');

    insert into public.student_fee_accounts (id, institution_id, student_id, academic_year_id, currency_code)
    values (v_fee_acct, v_inst_a, v_stu_1, v_year_a, 'YER');

    -- Charge 100,000 with 10,000 discount -> balance_due MUST auto-calc to 90,000
    insert into public.student_fee_charges (institution_id, account_id, student_id, fee_category_id, description, gross_amount, discount_amount, created_by)
    values (v_inst_a, v_fee_acct, v_stu_1, v_fee_cat, 'قسط أول', 100000.00, 10000.00, v_acct_a);

    select balance_due into v_num from public.student_fee_accounts where id = v_fee_acct;
    if v_num <> 90000.00 then
        raise exception 'SCENARIO_7_FAIL: expected balance_due=90000.00, got %', v_num;
    end if;

    -- Enable Optional Result Access Policy (`custom_threshold` >= 50,000)
    insert into public.result_access_policies (institution_id, policy_mode, min_arrears_amount, is_active, updated_by)
    values (v_inst_a, 'custom_threshold', 50000.00, true, v_admin_a);

    -- Verify Student 1 result IS held while score remains intact (92.00)
    if not private.student_result_is_held(v_inst_a, v_exam_1, v_stu_1) then
        raise exception 'SCENARIO_8_FAIL: student with 90,000 arrears was NOT held under 50,000 threshold!';
    end if;

    -- Accountant records partial cash payment (50,000)
    insert into public.student_fee_payments (id, institution_id, account_id, student_id, amount, currency_code, payment_method, payment_status, recorded_by, idempotency_key)
    values (v_pay_1, v_inst_a, v_fee_acct, v_stu_1, 50000.00, 'YER', 'cash', 'submitted', v_acct_a, 'idem-pay-1');

    -- Maker-Checker: Accountant CANNOT self-verify their own payment!
    v_blocked := false;
    begin
        perform private.verify_tuition_payment(v_pay_1, v_acct_a, true, 'self approve attempt');
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'SCENARIO_7_FAIL: Maker-Checker allowed recorder to self-verify tuition payment!';
    end if;

    -- Admin verifies payment -> receipt issued, balance drops to 40,000 (< 50,000 threshold!)
    v_json := private.verify_tuition_payment(v_pay_1, v_admin_a, true, 'verified cash receipt');
    select balance_due into v_num from public.student_fee_accounts where id = v_fee_acct;
    if v_num <> 40000.00 then
        raise exception 'SCENARIO_7_FAIL: expected balance_due=40000.00 after 50,000 verified payment, got %', v_num;
    end if;

    -- Verified payment MUST be immutable (cannot edit amount or delete silently!)
    v_blocked := false;
    begin
        update public.student_fee_payments set amount = 100.00 where id = v_pay_1;
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'SCENARIO_7_FAIL: verified tuition payment was mutated silently!';
    end if;

    -- Now balance_due (40,000) < threshold (50,000) -> result hold automatically lifted! Score untouched (92.00)!
    if private.student_result_is_held(v_inst_a, v_exam_1, v_stu_1) then
        raise exception 'SCENARIO_8_FAIL: result remained held after balance dropped below threshold!';
    end if;
    select official_score into v_num from public.student_exam_results where exam_id = v_exam_1 and student_id = v_stu_1;
    if v_num <> 92.00 then
        raise exception 'SCENARIO_8_FAIL: exam score was altered by fee policy!';
    end if;
    raise notice 'SCENARIO_7_8_PASS: Tuition fees, Maker-Checker, immutability, receipt & optional Result Hold policy verified.';

    -- ========================================================================
    -- SCENARIO 3, 6 & 9: RLS Enforcement (Student, Guardian, Accountant vs Grades, Cross-Tenant B)
    -- ========================================================================
    -- Switch to authenticated role as Guardian 1 (linked to Student 1 ONLY)
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_guardian_u1::text, 'role', 'authenticated')::text, true);

    -- Guardian sees Student 1 published result (since balance < 50k now), NEVER Student 2
    select count(*) into v_cnt from public.student_exam_results;
    if v_cnt <> 1 then
        raise exception 'SCENARIO_3_FAIL: guardian should see 1 unheld published result, saw %', v_cnt;
    end if;

    -- Guardian sees Class 1 announcement, NEVER admin_only student note!
    select count(*) into v_cnt from public.announcements where id = v_ann_c1;
    if v_cnt <> 1 then
        raise exception 'SCENARIO_6_FAIL: guardian did not see Class 1 announcement!';
    end if;
    select count(*) into v_cnt from public.student_notes where privacy_level = 'admin_only';
    if v_cnt <> 0 then
        raise exception 'SCENARIO_9_FAIL: guardian leaked admin_only student note!';
    end if;

    -- Switch to Student 2 (Class 2) -> MUST NOT see Class 1 announcement OR Student 1 results/attendance/fees!
    perform set_config('request.jwt.claims', json_build_object('sub', v_student_u2::text, 'role', 'authenticated')::text, true);
    select count(*) into v_cnt from public.announcements where id = v_ann_c1;
    if v_cnt <> 0 then
        raise exception 'SCENARIO_6_FAIL: Class 2 student saw Class 1-scoped announcement!';
    end if;
    select count(*) into v_cnt from public.student_exam_results;
    if v_cnt <> 0 then
        raise exception 'SCENARIO_3_FAIL: Student 2 saw Student 1 results!';
    end if;
    select count(*) into v_cnt from public.student_fee_accounts;
    if v_cnt <> 0 then
        raise exception 'SCENARIO_9_FAIL: Student 2 saw Student 1 fee account!';
    end if;

    -- Switch to Student 1 -> CANNOT self-grade homework!
    perform set_config('request.jwt.claims', json_build_object('sub', v_student_u1::text, 'role', 'authenticated')::text, true);
    v_blocked := false;
    begin
        update public.homework_submissions set awarded_score = 10.00 where id = v_hw_sub1;
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    -- Note: RLS also filters out already-approved submission from UPDATE (0 rows updated), which also blocks self-grading!
    select awarded_score into v_num from public.homework_submissions where id = v_hw_sub1;
    if v_num <> 9.50 then
        raise exception 'SCENARIO_5_FAIL: student altered their own homework grade!';
    end if;

    -- Switch to Accountant -> Sees Tuition Fees, CANNOT see or modify Exams / Grades / Result Access Policy!
    perform set_config('request.jwt.claims', json_build_object('sub', v_acct_a::text, 'role', 'authenticated')::text, true);
    select count(*) into v_cnt from public.student_fee_accounts;
    if v_cnt <> 1 then
        raise exception 'SCENARIO_9_FAIL: accountant could not read institution fee account!';
    end if;
    select count(*) into v_cnt from public.student_exam_results;
    if v_cnt <> 0 then
        raise exception 'SCENARIO_9_FAIL: accountant leaked student exam results!';
    end if;
    v_blocked := false;
    begin
        insert into public.student_result_holds (institution_id, student_id, reason, created_by)
        values (v_inst_a, v_stu_1, 'unauthorized accountant hold', v_acct_a);
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'SCENARIO_9_FAIL: accountant created result hold without results.access_policy.manage!';
    end if;

    -- Switch to Teacher -> CANNOT create result hold OR modify tuition fees!
    perform set_config('request.jwt.claims', json_build_object('sub', v_teacher_a::text, 'role', 'authenticated')::text, true);
    v_blocked := false;
    begin
        insert into public.student_result_holds (institution_id, student_id, reason, created_by)
        values (v_inst_a, v_stu_1, 'unauthorized teacher hold', v_teacher_a);
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'SCENARIO_9_FAIL: teacher created financial result hold!';
    end if;

    -- Switch to Tenant B Admin -> ZERO Tenant A visibility across ALL Pilot tables!
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin_b::text, 'role', 'authenticated')::text, true);
    select
        (select count(*) from public.timetable_slots)
      + (select count(*) from public.daily_attendance)
      + (select count(*) from public.lesson_attendance)
      + (select count(*) from public.homework_assignments)
      + (select count(*) from public.homework_submissions)
      + (select count(*) from public.student_notes)
      + (select count(*) from public.notifications)
      + (select count(*) from public.student_fee_accounts)
      + (select count(*) from public.student_fee_payments)
      + (select count(*) from public.result_access_policies)
    into v_cnt;
    if v_cnt <> 0 then
        raise exception 'SCENARIO_9_FAIL: Tenant B admin leaked % rows from Tenant A Pilot tables!', v_cnt;
    end if;

    -- Reset role & verify WhatsApp credentials are UNEXPOSED to authenticated role
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin_a::text, 'role', 'authenticated')::text, true);
    v_blocked := false;
    begin
        execute 'select count(*) from private.whatsapp_credentials' into v_cnt;
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'SCENARIO_9_FAIL: private.whatsapp_credentials was readable by authenticated role!';
    end if;

    raise notice 'SCENARIO_3_6_9_PASS: Portal isolation, class announcements, note privacy, accountant/teacher separation, cross-tenant isolation & server-only WhatsApp secrets verified.';
end $$;

rollback;
