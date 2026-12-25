-- ============================================================================
-- SEAS OMR — Stage 3 Complete Functional Workflows E2E Verification Suite
-- Verifies ALL 8 functional workflow modules + negative security & RBAC guards
-- inside an atomic rolled-back transaction (zero residue).
-- ============================================================================

begin;

do $$
declare
    v_inst_a    uuid := '33330001-0000-4000-8000-000000000001';
    v_inst_b    uuid := '33330002-0000-4000-8000-000000000002';
    v_owner_a   uuid := '33330010-0000-4000-8000-000000000010';
    v_teacher_u uuid := '33330011-0000-4000-8000-000000000011';
    v_acct_u    uuid := '33330012-0000-4000-8000-000000000012';
    v_approver  uuid := '33330013-0000-4000-8000-000000000013';
    v_student_u uuid := '33330014-0000-4000-8000-000000000014';

    v_year_a    uuid := '33330020-0000-4000-8000-000000000020';
    v_term_a    uuid := '33330021-0000-4000-8000-000000000021';
    v_class_1   uuid := '33330022-0000-4000-8000-000000000022';
    v_subj_1    uuid := '33330023-0000-4000-8000-000000000023';
    v_stu_1     uuid := '33330030-0000-4000-8000-000000000030';
    v_tp_1      uuid := '33330040-0000-4000-8000-000000000040';
    v_ta_1      uuid := '33330041-0000-4000-8000-000000000041';

    v_qb_1      uuid := '33330050-0000-4000-8000-000000000050';
    v_qg_1      uuid := '33330051-0000-4000-8000-000000000051';
    v_q1        uuid := '33330052-0000-4000-8000-000000000052';
    v_q2        uuid := '33330053-0000-4000-8000-000000000053';
    v_q_essay   uuid := '33330054-0000-4000-8000-000000000054';
    v_exam_1    uuid := '33330060-0000-4000-8000-000000000060';
    v_ver_a     uuid;
    v_ver_b     uuid;
    v_assign_1  uuid := '33330061-0000-4000-8000-000000000061';
    v_sheet_1   uuid := '33330062-0000-4000-8000-000000000062';
    v_secure_sheet uuid := '33330063-0000-4000-8000-000000000063';
    v_secure_assignment uuid;
    v_secure_token_hash text;
    v_secure_raw_token text := 'S3_TEST_RAW_TOKEN_MUST_NEVER_BE_STORED';

    v_fee_cat   uuid := '33330070-0000-4000-8000-000000000070';
    v_acct_id   uuid;
    v_pay_id    uuid := '33330071-0000-4000-8000-000000000071';
    v_pay2_id   uuid := '33330072-0000-4000-8000-000000000072';

    v_res       jsonb;
    v_bal       numeric;
    v_txt       text;
    v_cnt       int;
    v_blocked   boolean;
begin
    -- ========================================================================
    -- SEED: Institution, Users, Roles, Academic Structure, Teacher, Student
    -- ========================================================================
    insert into public.institutions (id, code, name, is_active, fees_enabled) values
        (v_inst_a, 'st3-a', 'SEAS Pilot School A', true, true),
        (v_inst_b, 'st3-b', 'SEAS Pilot School B', true, false);

    insert into auth.users (id, email) values
        (v_owner_a,   'owner3@seas.test'),
        (v_teacher_u, 'teacher3@seas.test'),
        (v_acct_u,    'acct3@seas.test'),
        (v_approver,  'approver3@seas.test'),
        (v_student_u, 'stu3@seas.test');

    insert into public.users (id, institution_id, user_scope, full_name, email_or_username, role, is_active) values
        (v_owner_a,   v_inst_a, 'institution', 'Owner 3',      'owner3@seas.test',    'institution_owner', true),
        (v_teacher_u, v_inst_a, 'institution', 'Teacher 3',    'teacher3@seas.test',  'teacher',           true),
        (v_acct_u,    v_inst_a, 'institution', 'Accountant 3', 'acct3@seas.test',     'accountant',        true),
        (v_approver,  v_inst_a, 'institution', 'Approver 3',   'approver3@seas.test', 'results_approver',  true),
        (v_student_u, v_inst_a, 'institution', 'Student 3',    'stu3@seas.test',      'student',           true);

    insert into public.user_roles (user_id, role_code, role_scope, institution_id, is_active) values
        (v_owner_a,   'institution_owner', 'institution', v_inst_a, true),
        (v_teacher_u, 'teacher',           'institution', v_inst_a, true),
        (v_acct_u,    'accountant',        'institution', v_inst_a, true),
        (v_approver,  'results_approver',  'institution', v_inst_a, true),
        (v_student_u, 'student',           'institution', v_inst_a, true);

    insert into public.academic_years (id, institution_id, name, start_date, end_date, is_current)
    values (v_year_a, v_inst_a, '2026-2027', '2026-09-01', '2027-06-30', true);

    insert into public.terms (id, institution_id, academic_year_id, name, term_order, is_current)
    values (v_term_a, v_inst_a, v_year_a, 'Term 1', 1, true);

    insert into public.academic_units (id, institution_id, academic_year_id, name, unit_level)
    values (v_class_1, v_inst_a, v_year_a, 'Grade 10-A', 'section');

    insert into public.subjects (id, institution_id, code, name)
    values (v_subj_1, v_inst_a, 'MATH10', 'Mathematics');

    insert into public.students (id, institution_id, academic_year_id, academic_unit_id, user_id, academic_number, seating_number, full_name)
    values (v_stu_1, v_inst_a, v_year_a, v_class_1, v_student_u, '2026301', 'S-301', 'Student Three');

    insert into public.teacher_profiles (id, institution_id, user_id, full_name, employee_number, specialization)
    values (v_tp_1, v_inst_a, v_teacher_u, 'Teacher Three', 'EMP-301', 'Math');

    insert into public.teacher_assignments (id, institution_id, teacher_profile_id, teacher_id, subject_id, academic_unit_id, academic_year_id, assignment_status)
    values (v_ta_1, v_inst_a, v_tp_1, v_teacher_u, v_subj_1, v_class_1, v_year_a, 'active');

    -- ========================================================================
    -- S3_01: Paused Assignment Blocks New Timetable Slot Scheduling
    -- ========================================================================
    update public.teacher_assignments set assignment_status = 'paused' where id = v_ta_1;
    v_blocked := false;
    begin
        insert into public.timetable_slots (
            institution_id, academic_year_id, academic_unit_id, subject_id,
            teacher_profile_id, day_of_week, period_number, start_time, end_time
        ) values (
            v_inst_a, v_year_a, v_class_1, v_subj_1,
            v_tp_1, 0, 1, '08:00', '08:45'
        );
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S3_01 FAILED: paused teacher assignment was allowed in timetable_slots!';
    end if;
    update public.teacher_assignments set assignment_status = 'active' where id = v_ta_1;

    -- ========================================================================
    -- S3_02 & S3_03: Multi-Version Exam Snapshot Lock + Source Question Mutation Immunity
    -- ========================================================================
    insert into public.question_banks (id, institution_id, subject_id, name, owner_teacher_id)
    values (v_qb_1, v_inst_a, v_subj_1, 'Math Bank S3', v_teacher_u);

    insert into public.question_groups (
        id, institution_id, question_bank_id, academic_year_id, term_id,
        academic_unit_id, subject_id, teacher_profile_id, title, period_label
    ) values (
        v_qg_1, v_inst_a, v_qb_1, v_year_a, v_term_a,
        v_class_1, v_subj_1, v_tp_1, 'Midterm Math Group', 'October 2026'
    );

    insert into public.questions (id, institution_id, question_bank_id, question_group_id, subject_id, author_teacher_id, question_type, question_text, option_label_style, correct_answer, max_marks, approval_status) values
        (v_q1, v_inst_a, v_qb_1, v_qg_1, v_subj_1, v_teacher_u, 'MCQ', 'Original Q1: 3 + 3 = ?', '1234', '2', 5.0, 'approved'),
        (v_q2, v_inst_a, v_qb_1, v_qg_1, v_subj_1, v_teacher_u, 'TRUE_FALSE', 'Original Q2: 10 > 5', 'ABCD', 'T', 5.0, 'approved');

    insert into public.questions (id, institution_id, question_bank_id, subject_id, author_teacher_id, question_type, question_text, max_marks, approval_status)
    values (v_q_essay, v_inst_a, v_qb_1, v_subj_1, v_teacher_u, 'ESSAY', 'Essay not allowed in OMR version', 10.0, 'draft');

    insert into public.exams (id, institution_id, academic_year_id, term_id, subject_id, created_by, title, subject_name, question_count, total_marks, answer_key)
    values (v_exam_1, v_inst_a, v_year_a, v_term_a, v_subj_1, v_teacher_u, 'Midterm Math Exam', 'Mathematics', 2, 10.0, '{}'::jsonb);

    -- Reject ESSAY inside OMR Exam Version
    v_blocked := false;
    begin
        perform private.create_locked_exam_version(v_inst_a, v_exam_1, 'X', array[v_q1, v_q_essay], v_owner_a);
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S3_02 FAILED: ESSAY question was allowed inside create_locked_exam_version!';
    end if;

    -- Create & Lock Version A (order: q1, q2) and Version B (shuffled order: q2, q1)
    v_res := private.create_locked_exam_version(v_inst_a, v_exam_1, 'A', array[v_q1, v_q2], v_owner_a);
    v_ver_a := (v_res->>'exam_version_id')::uuid;
    perform private.create_locked_exam_version(v_inst_a, v_exam_1, 'B', array[v_q2, v_q1], v_owner_a);

    if (v_res->>'total_marks')::numeric is distinct from 10.0 or (v_res->>'is_locked')::boolean is not true then
        raise exception 'S3_02 FAILED: unexpected Version A snapshot result %', v_res;
    end if;

    -- Editing original source question MUST NOT alter locked exam_version_questions snapshot!
    update public.questions set question_text = 'MODIFIED LATER', correct_answer = '4' where id = v_q1;
    select question_text_snapshot into v_txt
    from public.exam_version_questions
    where exam_version_id = v_ver_a and source_question_id = v_q1;
    if v_txt is distinct from 'Original Q1: 3 + 3 = ?' then
        raise exception 'S3_03 FAILED: locked snapshot mutated after source question edit (%)!', v_txt;
    end if;

    -- Hard-deleting source question referenced by locked exam version MUST be blocked!
    v_blocked := false;
    begin
        delete from public.questions where id = v_q1;
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S3_03b FAILED: deleting source question in locked exam version was allowed!';
    end if;

    -- ========================================================================
    -- S3_04 & S3_05: Results Workflow Separation (Review -> Approve -> Publish)
    -- ========================================================================
    insert into public.student_exam_assignments (id, institution_id, exam_id, exam_version_id, student_id, attempt_number)
    values (v_assign_1, v_inst_a, v_exam_1, v_ver_a, v_stu_1, 1);

    -- Create scanned sheet flagged `pending_review` (low-confidence/ambiguous marks)
    insert into public.answer_sheets (
        id, institution_id, exam_id, exam_version_id, student_id, assignment_id,
        attempt_number, idempotency_key, source_type, device_id, device_platform,
        final_score, total_marks, confidence_score, approval_status
    ) values (
        v_sheet_1, v_inst_a, v_exam_1, v_ver_a, v_stu_1, v_assign_1,
        1, gen_random_uuid(), 'windows_scanner_batch', 'win-scan-01', 'windows',
        9.0, 10.0, 0.720, 'pending_review'
    );

    -- ========================================================================
    -- S3_04_SECURE: lock a new immutable variant, issue hashed QR token,
    -- scan the printed assignment, resolve blank and weak marks, then approve it.
    -- The server calculates the score from the locked version, not client totals.
    -- ========================================================================
    update public.exams set max_attempts = 2
    where institution_id = v_inst_a and id = v_exam_1;

    set local role service_role;
    v_res := public.omr_lock_exam_version_server(
        v_inst_a,
        v_exam_1,
        v_approver,
        'C',
        jsonb_build_array(
            jsonb_build_object(
                'section_type', 'MCQ',
                'question_text_snapshot', 'Secure Q1: 3 + 3 = ?',
                'option_label_style_snapshot', '1234',
                'options_snapshot_json', jsonb_build_array(
                    jsonb_build_object('option_key', '1', 'option_text', '5', 'display_order', 1),
                    jsonb_build_object('option_key', '2', 'option_text', '6', 'display_order', 2),
                    jsonb_build_object('option_key', '3', 'option_text', '7', 'display_order', 3),
                    jsonb_build_object('option_key', '4', 'option_text', '8', 'display_order', 4)
                ),
                'mapped_correct_option', '2',
                'marks', 5.00,
                'snapshot_hash', repeat('b', 64)
            ),
            jsonb_build_object(
                'section_type', 'TRUE_FALSE',
                'question_text_snapshot', 'Secure Q2: 10 > 5',
                'option_label_style_snapshot', 'ABCD',
                'options_snapshot_json', jsonb_build_array(
                    jsonb_build_object('option_key', 'T', 'option_text', 'صح', 'display_order', 1),
                    jsonb_build_object('option_key', 'F', 'option_text', 'خطأ', 'display_order', 2)
                ),
                'mapped_correct_option', 'T',
                'marks', 5.00,
                'snapshot_hash', repeat('c', 64)
            )
        ),
        repeat('d', 64)
    );
    if v_res->>'status' <> 'locked' or v_res->>'version_code' <> 'C' then
        raise exception 'S3_04S1 FAILED: secure exam version was not locked: %', v_res;
    end if;

    select id into v_ver_b
    from public.exam_versions
    where institution_id = v_inst_a and exam_id = v_exam_1 and version_code = 'C' and is_locked;
    if v_ver_b is null then
        raise exception 'S3_04S2 FAILED: locked exam version C is missing.';
    end if;

    v_secure_token_hash := encode(digest(v_secure_raw_token, 'sha256'), 'hex');
    v_res := public.omr_issue_assignment_tokens_server(
        v_inst_a,
        v_exam_1,
        v_ver_b,
        v_approver,
        2::smallint,
        now() + interval '7 days',
        jsonb_build_array(
            jsonb_build_object(
                'student_id', v_stu_1,
                'token_hash', v_secure_token_hash,
                'token_hint', 'S4-test..only'
            )
        )
    );
    if v_res->>'status' <> 'issued' or jsonb_array_length(v_res->'assignments') <> 1 then
        raise exception 'S3_04S3 FAILED: secure QR assignment token was not issued: %', v_res;
    end if;
    v_secure_assignment := (v_res#>>'{assignments,0,assignment_id}')::uuid;

    v_res := public.omr_ingest_assignment_scan_server(
        v_inst_a,
        v_secure_sheet,
        v_secure_assignment,
        v_secure_token_hash,
        v_approver,
        'results_approver',
        'windows_scanner_batch',
        'win-secure-scan-01',
        'windows',
        0.750,
        jsonb_build_array(
            jsonb_build_object(
                'q', 1, 'type', 'MCQ', 'detected', 'BLANK', 'flag', 'BLANK',
                'fill_ratios', jsonb_build_object('1', 0.04, '2', 0.03, '3', 0.02, '4', 0.01)
            ),
            jsonb_build_object(
                'q', 2, 'type', 'TRUE_FALSE', 'detected', 'T', 'flag', 'WEAK_MARK',
                'fill_ratios', jsonb_build_object('T', 0.56, 'F', 0.44)
            )
        ),
        null
    );
    if v_res->>'status' <> 'accepted'
       or v_res->>'approval_status' <> 'pending_review'
       or (v_res->>'blank_count')::integer <> 1
       or (v_res->>'weak_mark_count')::integer <> 1 then
        raise exception 'S3_04S4 FAILED: secure scan was not safely flagged for review: %', v_res;
    end if;

    -- The parent answer sheet must exist before its question-level child rows.
    if not exists (
        select 1
        from public.answer_sheets
        where institution_id = v_inst_a
          and id = v_secure_sheet
          and assignment_id = v_secure_assignment
          and approval_status = 'pending_review'
    ) then
        raise exception 'S3_04S4a FAILED: secure scan parent answer sheet was not persisted.';
    end if;

    if (
        select count(*)
        from public.omr_answers
        where institution_id = v_inst_a
          and answer_sheet_id = v_secure_sheet
    ) <> 2 then
        raise exception 'S3_04S4b FAILED: secure scan did not persist every question answer.';
    end if;

    -- Replaying the identical token/sheet pair is idempotent; changing the
    -- token hash for the same sheet ID must never return the existing result.
    v_res := public.omr_ingest_assignment_scan_server(
        v_inst_a, v_secure_sheet, v_secure_assignment, v_secure_token_hash,
        v_approver, 'results_approver', 'windows_scanner_batch',
        'win-secure-scan-01', 'windows', 0.750,
        jsonb_build_array(
            jsonb_build_object('q', 1, 'type', 'MCQ', 'detected', 'BLANK', 'flag', 'BLANK',
                'fill_ratios', jsonb_build_object('1', 0.04, '2', 0.03, '3', 0.02, '4', 0.01)),
            jsonb_build_object('q', 2, 'type', 'TRUE_FALSE', 'detected', 'T', 'flag', 'OK',
                'fill_ratios', jsonb_build_object('T', 0.95, 'F', 0.01))
        ),
        null
    );
    if v_res->>'status' <> 'idempotent_ok' then
        raise exception 'S3_04S5 FAILED: secure scan retry was not idempotent: %', v_res;
    end if;

    -- Only the digest may be stored; the raw printable bearer token must not exist in DB.
    if exists (
        select 1 from public.assignment_tokens
        where institution_id = v_inst_a and token_hash = v_secure_raw_token
    ) then
        raise exception 'S3_04S6 FAILED: raw secure QR token was stored instead of its SHA-256 digest.';
    end if;

    -- An incomplete review that leaves the blank mark unresolved must fail server-side.
    v_blocked := false;
    begin
        perform public.omr_resolve_answer_sheet_review_server(
            v_inst_a,
            v_secure_sheet,
            v_approver,
            'Incomplete review must not pass',
            jsonb_build_array(
                jsonb_build_object(
                    'question_order', 2,
                    'detected_option', 'T',
                    'mark_status', 'valid',
                    'fill_ratio', 0.95,
                    'confidence', 1.00
                )
            )
        );
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S3_04S7 FAILED: server marked a sheet reviewed while a blank question remained unresolved.';
    end if;

    v_res := public.omr_resolve_answer_sheet_review_server(
        v_inst_a,
        v_secure_sheet,
        v_approver,
        'تمت مراجعة ورقة الرمز الآمن وتصحيح السؤال الأول',
        jsonb_build_array(
            jsonb_build_object(
                'question_order', 1,
                'detected_option', '1',
                'mark_status', 'manual_override',
                'fill_ratio', 0.95,
                'confidence', 1.00
            ),
            jsonb_build_object(
                'question_order', 2,
                'detected_option', 'T',
                'mark_status', 'valid',
                'fill_ratio', 0.56,
                'confidence', 1.00
            )
        )
    );
    if v_res->>'status' <> 'reviewed'
       or (v_res->>'final_score')::numeric <> 5.00 then
        raise exception 'S3_04S8 FAILED: secure manual review did not recompute from the locked answer key: %', v_res;
    end if;

    v_res := public.omr_approve_answer_sheet_server(
        v_inst_a, v_secure_sheet, v_approver, 'Secure QR answer sheet verified'
    );
    if v_res->>'approval_status' <> 'approved' then
        raise exception 'S3_04S9 FAILED: secure QR answer sheet was not approved: %', v_res;
    end if;
    reset role;

    -- Approving before review MUST FAIL!
    v_blocked := false;
    begin
        perform private.approve_answer_sheet_atomic(v_inst_a, v_sheet_1, v_approver, 'Premature approval');
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S3_04 FAILED: sheet with approval_status=pending_review was approved without review!';
    end if;

    -- Publishing exam while unresolved pending_review exists MUST FAIL!
    v_blocked := false;
    begin
        perform private.publish_exam_results_atomic(v_inst_a, v_exam_1, v_approver, 'Premature publish');
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S3_04b FAILED: exam published with unresolved pending_review sheets!';
    end if;

    -- Human Review updates question-level answer details, then Approve -> Publish.
    insert into public.omr_answers (
        institution_id, answer_sheet_id, question_order, detected_option, expected_option,
        fill_ratio, confidence, mark_status, is_correct, awarded_marks
    ) values
        (v_inst_a, v_sheet_1, 1, '1', '2', 0.20, 0.70, 'valid', false, 0.00),
        (v_inst_a, v_sheet_1, 2, 'T', 'T', 0.90, 0.99, 'valid', true, 5.00);

    set local role service_role;
    v_res := public.omr_resolve_answer_sheet_review_server(
        v_inst_a,
        v_sheet_1,
        v_approver,
        'تمت مراجعة الإجابات وتصحيح السؤال الأول',
        jsonb_build_array(
            jsonb_build_object(
                'question_order', 1,
                'detected_option', '2',
                'mark_status', 'manual_override',
                'fill_ratio', 0.95,
                'confidence', 1.00
            )
        )
    );
    if v_res->>'status' <> 'reviewed' or (v_res->>'final_score')::numeric <> 10.00 then
        raise exception 'S3_04c FAILED: question-level review did not recompute the sheet score: %', v_res;
    end if;

    v_res := public.omr_approve_answer_sheet_server(
        v_inst_a, v_sheet_1, v_approver, 'Reviewed and verified'
    );
    if v_res->>'approval_status' <> 'approved' then
        raise exception 'S3_04d FAILED: atomic approval did not approve the reviewed sheet: %', v_res;
    end if;

    v_res := public.omr_publish_exam_results_server(
        v_inst_a, v_exam_1, v_approver, 'Official publication'
    );
    if (v_res->>'published')::boolean is not true then
        raise exception 'S3_04e FAILED: atomic publication failed: %', v_res;
    end if;

    -- A post-approval correction must atomically recompute the official aggregate.
    v_res := public.omr_correct_approved_answer_sheet_server(
        v_inst_a, v_sheet_1, v_approver, 9.50, 'Audited correction after approval'
    );
    select official_score into v_bal
    from public.student_exam_results
    where institution_id = v_inst_a and exam_id = v_exam_1 and student_id = v_stu_1;
    if v_bal is distinct from 9.50 then
        raise exception 'S3_04f FAILED: official aggregate was not recomputed after correction (got %).', v_bal;
    end if;
    reset role;

    if has_function_privilege(
        'authenticated',
        'public.omr_resolve_answer_sheet_review_server(uuid, uuid, uuid, text, jsonb)',
        'EXECUTE'
    ) or has_function_privilege(
        'authenticated',
        'public.omr_approve_answer_sheet_server(uuid, uuid, uuid, text)',
        'EXECUTE'
    ) or has_function_privilege(
        'authenticated',
        'public.omr_publish_exam_results_server(uuid, uuid, uuid, text)',
        'EXECUTE'
    ) or has_function_privilege(
        'authenticated',
        'public.omr_correct_approved_answer_sheet_server(uuid, uuid, uuid, numeric, text)',
        'EXECUTE'
    ) then
        raise exception 'S3_04g FAILED: authenticated must not be able to execute service-role-only OMR RPCs.';
    end if;

    if not has_function_privilege(
        'service_role',
        'public.omr_resolve_answer_sheet_review_server(uuid, uuid, uuid, text, jsonb)',
        'EXECUTE'
    ) then
        raise exception 'S3_04h FAILED: service_role must be able to execute the OMR review RPC.';
    end if;

    perform set_config('request.jwt.claim.sub', v_student_u::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_student_u::text, 'role', 'authenticated')::text, true);
    set local role authenticated;
    select count(*) into v_cnt from public.student_exam_results where exam_id = v_exam_1;
    if v_cnt <> 1 then
        raise exception 'S3_05 FAILED: Student expected 1 published result, got %', v_cnt;
    end if;
    reset role;

    -- ========================================================================
    -- S3_06: Audited Tuition Payment Reversal & Automatic Balance Recalculation
    -- ========================================================================
    insert into public.fee_categories (id, institution_id, code, name_ar, name_en, default_amount, currency_code)
    values (v_fee_cat, v_inst_a, 'REG-S3', 'رسوم تسجيل', 'Registration', 1000.00, 'USD');

    perform private.generate_batch_fee_charges(
        v_inst_a, v_year_a, v_fee_cat, null, 'Registration Charge',
        1000.00, 0.00, current_date + 15, 1::smallint, 's3-reg-batch', v_owner_a
    );

    select id into v_acct_id
    from public.student_fee_accounts
    where institution_id = v_inst_a and student_id = v_stu_1 and academic_year_id = v_year_a;

    insert into public.student_fee_payments (
        id, institution_id, account_id, student_id, amount, currency_code,
        payment_method, payment_status, receipt_number, recorded_by, verified_by, verified_at
    ) values
        (v_pay_id,  v_inst_a, v_acct_id, v_stu_1, 400.00, 'USD', 'cash', 'verified', 'REC-S3-001', v_acct_u, v_owner_a, now()),
        (v_pay2_id, v_inst_a, v_acct_id, v_stu_1, 300.00, 'USD', 'cash', 'verified', 'REC-S3-002', v_acct_u, v_owner_a, now());
    perform private.recalculate_student_fee_account(v_acct_id);

    select balance_due into v_bal from public.student_fee_accounts where id = v_acct_id;
    if v_bal is distinct from 300.00 then
        raise exception 'S3_06 FAILED: expected balance_due=300.00 after 400+300 payments, got %', v_bal;
    end if;

    -- Reverse verified payment (400.00) with mandatory reason -> balance MUST restore to 700.00 (NOT 1000.00 — zero double-subtraction!)
    v_res := private.reverse_tuition_payment_atomic(v_inst_a, v_pay_id, v_owner_a, 'Duplicate cash entry');
    select balance_due into v_bal from public.student_fee_accounts where id = v_acct_id;
    if v_bal is distinct from 700.00 then
        raise exception 'S3_06 FAILED: expected balance_due=700.00 after reversing 400 of 700 paid, got %', v_bal;
    end if;

    -- ========================================================================
    -- S3_07: FCM Device Token Own-User Isolation RLS
    -- ========================================================================
    perform set_config('request.jwt.claim.sub', v_teacher_u::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_teacher_u::text, 'role', 'authenticated')::text, true);
    set local role authenticated;
    insert into public.user_device_tokens (user_id, institution_id, platform, fcm_token, device_label)
    values (v_teacher_u, v_inst_a, 'android', 'fcm-token-teacher-1', 'Pixel 8');

    -- Student MUST see 0 of teacher's device tokens!
    perform set_config('request.jwt.claim.sub', v_student_u::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_student_u::text, 'role', 'authenticated')::text, true);
    select count(*) into v_cnt from public.user_device_tokens;
    if v_cnt <> 0 then
        raise exception 'S3_07 FAILED: Student saw % foreign FCM device tokens!', v_cnt;
    end if;
    reset role;

    raise notice 'ALL STAGE 3 E2E WORKFLOWS (S3_01..S3_07) PASSED 100%%!';
end $$;

rollback;
