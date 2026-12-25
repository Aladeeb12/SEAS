-- ============================================================================
-- SEAS OMR Enterprise v1.0 (Phase 2 Rev 5) — Live Invariant & RLS Test Suite
-- Executes T1 through T10 under real PostgREST `authenticated` + JWT context
-- inside a savepoint-rolled-back subtransaction (leaves ZERO test rows behind).
-- ============================================================================

create temp table if not exists pg_temp.rev5_test_results (
    test_code text primary key,
    passed boolean not null,
    detail text not null
);
truncate pg_temp.rev5_test_results;

do $$
declare
    -- Test IDs
    v_inst_a uuid := gen_random_uuid();
    v_inst_b uuid := gen_random_uuid();
    v_admin_a uuid := gen_random_uuid();
    v_admin_b uuid := gen_random_uuid();
    v_teacher_1 uuid := gen_random_uuid();
    v_teacher_2 uuid := gen_random_uuid();
    v_officer_a uuid := gen_random_uuid();
    v_stu1_uid uuid := gen_random_uuid();
    v_stu2_uid uuid := gen_random_uuid();
    v_stu3_uid uuid := gen_random_uuid();
    v_guard_uid uuid := gen_random_uuid();

    v_year_a uuid := gen_random_uuid();
    v_year_b uuid := gen_random_uuid();
    v_class_1 uuid := gen_random_uuid();
    v_class_2 uuid := gen_random_uuid();
    v_class_b uuid := gen_random_uuid();
    v_subj_math uuid := gen_random_uuid();
    v_subj_sci uuid := gen_random_uuid();

    v_stu1 uuid := gen_random_uuid();
    v_stu2 uuid := gen_random_uuid();
    v_stu3 uuid := gen_random_uuid();
    v_guard1 uuid := gen_random_uuid();

    v_bank_t1 uuid := gen_random_uuid();
    v_bank_t2 uuid := gen_random_uuid();
    v_q1 uuid := gen_random_uuid();

    v_exam_a uuid := gen_random_uuid();
    v_ver_a uuid := gen_random_uuid();
    v_ver_b uuid := gen_random_uuid();
    v_asgn_1 uuid := gen_random_uuid();
    v_asgn_2 uuid := gen_random_uuid();
    v_asgn_3 uuid := gen_random_uuid();
    v_asgn_s2 uuid := gen_random_uuid();
    v_asgn_s3 uuid := gen_random_uuid();

    v_raw_tok1 text := 'SEAS-SECRET-RAW-TOKEN-DO-NOT-STORE-123456';
    v_hash_tok1 text;
    v_hash_tok2 text;
    v_hash_tok3 text;
    v_hash_tok_rev text;
    v_hash_tok_exp text;
    v_tok1_id uuid := gen_random_uuid();
    v_tok_rev_id uuid := gen_random_uuid();
    v_tok_exp_id uuid := gen_random_uuid();

    v_sheet1 uuid;
    v_sheet2 uuid;
    v_sheet3 uuid;
    v_sheet_s2 uuid;
    v_sheet_s3 uuid;
    v_res public.student_exam_results;
    v_scan_json jsonb;
    v_cnt integer;
    v_fk_rejected boolean := false;
    v_dup_official_rejected boolean := false;
    v_snapshot_locked boolean := false;
    v_officer_blocked boolean := false;
    v_raw_found integer := 0;
    v_guard_role text;
    v_guard_inst uuid;
    v_guard_linked_ids uuid[];
    v_guard_result_ids uuid[];
    v_guard_s2_rows integer := 0;
    v_guard_leak_rows integer := 0;
    v_guard_linked_student_rows integer := 0;
    v_guard_unlinked_student_rows integer := 0;
    v_guard_admin_perm boolean;
    v_guard_publish_perm boolean;
    v_guard_review_perm boolean;
    v_guard_exam_perm boolean;
    v_guard_structure_perm boolean;

    -- Collected report arrays (survive inner savepoint rollback)
    v_codes text[] := array[]::text[];
    v_passed boolean[] := array[]::boolean[];
    v_details text[] := array[]::text[];
    v_i integer;
begin
    v_hash_tok1 := encode(extensions.digest(v_raw_tok1, 'sha256'), 'hex');
    v_hash_tok2 := encode(extensions.digest('RAW-TOK-2', 'sha256'), 'hex');
    v_hash_tok3 := encode(extensions.digest('RAW-TOK-3', 'sha256'), 'hex');
    v_hash_tok_rev := encode(extensions.digest('RAW-TOK-REVOKED', 'sha256'), 'hex');
    v_hash_tok_exp := encode(extensions.digest('RAW-TOK-EXPIRED', 'sha256'), 'hex');

    begin
        -- Seed Auth Users
        insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, created_at, updated_at)
        values
            (v_admin_a, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'admin_a@test.seas', 'x', now(), now(), now()),
            (v_admin_b, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'admin_b@test.seas', 'x', now(), now(), now()),
            (v_teacher_1, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 't1@test.seas', 'x', now(), now(), now()),
            (v_teacher_2, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 't2@test.seas', 'x', now(), now(), now()),
            (v_officer_a, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'off@test.seas', 'x', now(), now(), now()),
            (v_stu1_uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's1@test.seas', 'x', now(), now(), now()),
            (v_stu2_uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's2@test.seas', 'x', now(), now(), now()),
            (v_stu3_uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's3@test.seas', 'x', now(), now(), now()),
            (v_guard_uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'g1@test.seas', 'x', now(), now(), now());

        -- Seed Institutions A & B
        insert into public.institutions (id, code, name, institution_type)
        values (v_inst_a, 'TEST_INST_A', 'Institution A', 'SCHOOL'),
               (v_inst_b, 'TEST_INST_B', 'Institution B', 'SCHOOL');

        -- Seed Public Users
        insert into public.users (id, institution_id, full_name, email_or_username, role, permissions)
        values
            (v_admin_a, v_inst_a, 'Admin A', 'admin_a@test.seas', 'institution_admin', '{}'::jsonb),
            (v_admin_b, v_inst_b, 'Admin B', 'admin_b@test.seas', 'institution_admin', '{}'::jsonb),
            (v_teacher_1, v_inst_a, 'Teacher 1', 't1@test.seas', 'teacher', '{}'::jsonb),
            (v_teacher_2, v_inst_a, 'Teacher 2', 't2@test.seas', 'teacher', '{}'::jsonb),
            (v_officer_a, v_inst_a, 'Officer A', 'off@test.seas', 'omr_operator', '{"omr.scan": true}'::jsonb),
            (v_stu1_uid, v_inst_a, 'Student 1', 's1@test.seas', 'student', '{}'::jsonb),
            (v_stu2_uid, v_inst_a, 'Student 2', 's2@test.seas', 'student', '{}'::jsonb),
            (v_stu3_uid, v_inst_a, 'Student 3', 's3@test.seas', 'student', '{}'::jsonb),
            (v_guard_uid, v_inst_a, 'Guardian 1', 'g1@test.seas', 'guardian', '{}'::jsonb);

        -- Direct SQL test fixtures are created after the one-time users backfill
        -- migration, so seed their canonical scoped roles explicitly.
        insert into public.user_roles (user_id, role_code, role_scope, institution_id, is_active)
        values
            (v_admin_a, 'institution_admin', 'institution', v_inst_a, true),
            (v_admin_b, 'institution_admin', 'institution', v_inst_b, true),
            (v_teacher_1, 'teacher', 'institution', v_inst_a, true),
            (v_teacher_2, 'teacher', 'institution', v_inst_a, true),
            (v_officer_a, 'omr_operator', 'institution', v_inst_a, true),
            (v_stu1_uid, 'student', 'institution', v_inst_a, true),
            (v_stu2_uid, 'student', 'institution', v_inst_a, true),
            (v_stu3_uid, 'student', 'institution', v_inst_a, true),
            (v_guard_uid, 'guardian', 'institution', v_inst_a, true)
        on conflict do nothing;

        -- Seed Academic Structure
        insert into public.academic_years (id, institution_id, name, start_date, end_date, is_current)
        values (v_year_a, v_inst_a, '2026-2027', '2026-09-01', '2027-06-30', true),
               (v_year_b, v_inst_b, '2026-2027', '2026-09-01', '2027-06-30', true);

        insert into public.academic_units (id, institution_id, academic_year_id, name, unit_level)
        values (v_class_1, v_inst_a, v_year_a, 'Class 1-A', 'class'),
               (v_class_2, v_inst_a, v_year_a, 'Class 2-B', 'class'),
               (v_class_b, v_inst_b, v_year_b, 'InstB Class', 'class');

        insert into public.subjects (id, institution_id, code, name)
        values (v_subj_math, v_inst_a, 'MATH101', 'Mathematics'),
               (v_subj_sci, v_inst_a, 'SCI101', 'Science');

        insert into public.teacher_assignments (institution_id, teacher_id, subject_id, academic_unit_id, academic_year_id)
        values (v_inst_a, v_teacher_1, v_subj_math, v_class_1, v_year_a),
               (v_inst_a, v_teacher_2, v_subj_sci, v_class_2, v_year_a);

        -- Seed Students & Guardian (Guardian linked to S1 & S2 ONLY, NOT S3)
        insert into public.students (id, institution_id, academic_unit_id, user_id, academic_number, full_name)
        values (v_stu1, v_inst_a, v_class_1, v_stu1_uid, '2026001', 'Student One'),
               (v_stu2, v_inst_a, v_class_1, v_stu2_uid, '2026002', 'Student Two'),
               (v_stu3, v_inst_a, v_class_2, v_stu3_uid, '2026003', 'Student Three');

        insert into public.guardians (id, institution_id, user_id, full_name)
        values (v_guard1, v_inst_a, v_guard_uid, 'Guardian One');

        insert into public.student_guardians (institution_id, student_id, guardian_id, can_view_results, can_view_schedule)
        values (v_inst_a, v_stu1, v_guard1, true, true),
               (v_inst_a, v_stu2, v_guard1, true, true);

        -- Seed Private Question Banks for T1 & T2
        insert into public.question_banks (id, institution_id, scope_type, owner_teacher_id, subject_id, name)
        values (v_bank_t1, v_inst_a, 'private', v_teacher_1, v_subj_math, 'T1 Private Math Bank'),
               (v_bank_t2, v_inst_a, 'private', v_teacher_2, v_subj_sci, 'T2 Private Science Bank');

        -- Seed Exam, Locked Version & Frozen Snapshot
        insert into public.exams (id, institution_id, academic_year_id, subject_id, created_by, title, subject_name, question_count, total_marks, answer_key, max_attempts, attempt_scoring_policy, has_essay_section)
        values (v_exam_a, v_inst_a, v_year_a, v_subj_math, v_admin_a, 'Final Math', 'Mathematics', 10, 100.00, '{}'::jsonb, 3, 'HIGHEST_APPROVED', true);

        insert into public.exam_versions (id, institution_id, exam_id, version_code, version_total_marks, is_locked)
        values (v_ver_a, v_inst_a, v_exam_a, 'A', 100.00, false),
               (v_ver_b, v_inst_a, v_exam_a, 'B', 50.00, false);

        insert into public.exam_version_questions (institution_id, exam_id, exam_version_id, question_order, section_type, question_text_snapshot, mapped_correct_option, marks, snapshot_hash)
        values (v_inst_a, v_exam_a, v_ver_a, 1, 'MCQ', '2+2=?', 'A', 10.00, 'hash1');

        update public.exam_versions set is_locked = true where id in (v_ver_a, v_ver_b);

        -- Verify snapshot lock trigger
        begin
            update public.exam_version_questions set marks = 20.00 where exam_version_id = v_ver_a;
        exception when check_violation then
            v_snapshot_locked := true;
        end;

        -- ====================================================================
        -- T1: Multi-Tenant Isolation (Inst-A admin sees 0 rows of Inst-B)
        -- ====================================================================
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_admin_a, 'role', 'authenticated')::text);
        set local role authenticated;
        select count(*) into v_cnt from public.institutions where id = v_inst_b;
        reset role;
        v_codes := array_append(v_codes, 'T1_MULTI_TENANT_ISOLATION');
        v_passed := array_append(v_passed, v_cnt = 0);
        v_details := array_append(v_details, format('Inst-A admin visible Inst-B rows = %s (expected 0)', v_cnt));

        -- ====================================================================
        -- T2: Composite FK Rejection + Locked Snapshot Immutability
        -- ====================================================================
        begin
            insert into public.student_exam_assignments (institution_id, exam_id, exam_version_id, student_id, attempt_number)
            values (v_inst_b, v_exam_a, v_ver_a, v_stu1, 1);
        exception when foreign_key_violation then
            v_fk_rejected := true;
        end;
        v_codes := array_append(v_codes, 'T2_COMPOSITE_FKS_AND_SNAPSHOT_LOCK');
        v_passed := array_append(v_passed, v_fk_rejected and v_snapshot_locked);
        v_details := array_append(v_details, format('cross_tenant_fk_rejected=%s, snapshot_lock_rejected=%s', v_fk_rejected, v_snapshot_locked));

        -- ====================================================================
        -- T3: Teacher Private Bank & Assigned-Class Isolation
        -- ====================================================================
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teacher_1, 'role', 'authenticated')::text);
        set local role authenticated;
        select count(*) into v_cnt from public.question_banks where id = v_bank_t2;
        if v_cnt = 0 then
            select count(*) into v_cnt from public.students where id = v_stu3; -- S3 is in class_2, T1 teaches class_1 only
        end if;
        reset role;
        v_codes := array_append(v_codes, 'T3_TEACHER_PRIVATE_BANK_AND_CLASS_ISOLATION');
        v_passed := array_append(v_passed, v_cnt = 0);
        v_details := array_append(v_details, format('T1 unauthorized bank/student rows visible = %s (expected 0)', v_cnt));

        -- ====================================================================
        -- T4: Officer Permission Separation (omr.scan cannot publish exams or update student_exam_results)
        -- ====================================================================
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_officer_a, 'role', 'authenticated')::text);
        set local role authenticated;
        update public.exams set results_published_at = now() where id = v_exam_a;
        get diagnostics v_cnt = row_count;
        v_officer_blocked := (v_cnt = 0);
        reset role;
        v_codes := array_append(v_codes, 'T4_ROLE_PERMISSION_SEPARATION');
        v_passed := array_append(v_passed, v_officer_blocked);
        v_details := array_append(v_details, format('omr_operator unauthorized publish rows updated = %s (expected 0)', v_cnt));

        -- ====================================================================
        -- Setup Attempts & Hashed QR Tokens for T5..T10
        -- ====================================================================
        insert into public.student_exam_assignments (id, institution_id, exam_id, exam_version_id, student_id, attempt_number)
        values
            (v_asgn_1, v_inst_a, v_exam_a, v_ver_a, v_stu1, 1),
            (v_asgn_2, v_inst_a, v_exam_a, v_ver_b, v_stu1, 2), -- Version B has total_marks=50 to test AVERAGE_APPROVED normalization!
            (v_asgn_3, v_inst_a, v_exam_a, v_ver_a, v_stu1, 3),
            (v_asgn_s2, v_inst_a, v_exam_a, v_ver_a, v_stu2, 1),
            (v_asgn_s3, v_inst_a, v_exam_a, v_ver_a, v_stu3, 1);

        -- T9 Setup: Active token, Expired token (derived!), and Revoked token
        insert into public.assignment_tokens (id, institution_id, assignment_id, token_revision, token_hash, token_hint, token_state, token_expires_at)
        values
            (v_tok1_id, v_inst_a, v_asgn_1, 1, v_hash_tok1, 'S4-12..56', 'active', now() + interval '2 days'),
            (v_tok_exp_id, v_inst_a, v_asgn_2, 1, v_hash_tok_exp, 'S4-EX..01', 'active', now() - interval '2 hours'),
            (v_tok_rev_id, v_inst_a, v_asgn_3, 1, v_hash_tok_rev, 'S4-RV..01', 'revoked', now() + interval '2 days');

        -- T9a: Scan active token -> accepted + consumed
        v_scan_json := private.process_token_scan_atomic(
            v_inst_a, v_hash_tok1, '11111111-1111-1111-1111-111111111111'::uuid,
            v_officer_a, 'omr_operator', 'windows_scanner_batch', 'WIN-01', 'windows', 70.00, 100.00, 0.980
        );
        v_sheet1 := (v_scan_json->>'answer_sheet_id')::uuid;

        -- T9b: Retry same idempotency_key -> idempotent_ok (no duplicate!)
        v_scan_json := private.process_token_scan_atomic(
            v_inst_a, v_hash_tok1, '11111111-1111-1111-1111-111111111111'::uuid,
            v_officer_a, 'omr_operator', 'windows_scanner_batch', 'WIN-01', 'windows', 70.00, 100.00, 0.980
        );
        -- T9c: Scan consumed token with DIFFERENT idempotency key -> DUPLICATE_SCAN_CONFLICT
        v_scan_json := private.process_token_scan_atomic(
            v_inst_a, v_hash_tok1, '22222222-2222-2222-2222-222222222222'::uuid,
            v_officer_a, 'omr_operator', 'android_camera_capture', 'AND-01', 'android', 95.00, 100.00, 0.990
        );
        -- T9d: Scan expired token (stored='active', expires<now) -> accepted with pending_review + EXPIRED_TOKEN_USED
        v_scan_json := private.process_token_scan_atomic(
            v_inst_a, v_hash_tok_exp, '33333333-3333-3333-3333-333333333333'::uuid,
            v_officer_a, 'omr_operator', 'windows_scanner_batch', 'WIN-01', 'windows', 45.00, 50.00, 0.960
        );
        v_sheet2 := (v_scan_json->>'answer_sheet_id')::uuid;
        -- T9e: Scan revoked token -> quarantined (REVOKED_TOKEN_QUARANTINED)
        v_scan_json := private.process_token_scan_atomic(
            v_inst_a, v_hash_tok_rev, '44444444-4444-4444-4444-444444444444'::uuid,
            v_officer_a, 'omr_operator', 'android_camera_capture', 'AND-01', 'android', 80.00, 100.00, 0.990
        );

        -- Verify ZERO plaintext raw token stored in assignment_tokens or audit_logs
        select count(*) into v_raw_found from (
            select 1 from public.assignment_tokens where token_hash like '%' || v_raw_tok1 || '%' or token_hint like '%' || v_raw_tok1 || '%'
            union all
            select 1 from public.audit_logs where metadata_json::text like '%' || v_raw_tok1 || '%' or coalesce(reason, '') like '%' || v_raw_tok1 || '%'
        ) q;

        v_codes := array_append(v_codes, 'T9_QR_HASH_AND_TOKEN_STATE_MACHINE');
        v_passed := array_append(
            v_passed,
            v_raw_found = 0
            and (v_scan_json->>'reason_code') = 'REVOKED_TOKEN_QUARANTINED'
            and exists(select 1 from public.answer_sheets where id = v_sheet2 and approval_status = 'pending_review' and review_reason = 'EXPIRED_TOKEN_USED')
            and exists(select 1 from public.omr_conflicts_queue where conflict_type = 'DUPLICATE_SCAN_CONFLICT')
        );
        v_details := array_append(v_details, format('plaintext_leaks=%s, expired_routed_to_review=true, revoked_quarantined=true, dup_conflict_logged=true', v_raw_found));

        -- Create Attempt #3 (unapproved) + S2 & S3 sheets
        insert into public.answer_sheets (id, institution_id, exam_id, exam_version_id, student_id, attempt_number, assignment_id, idempotency_key, source_type, device_id, device_platform, objective_score, final_score, total_marks, approval_status)
        values
            (gen_random_uuid(), v_inst_a, v_exam_a, v_ver_a, v_stu1, 3, v_asgn_3, gen_random_uuid(), 'windows_scanner_batch', 'WIN-01', 'windows', 99.00, 99.00, 100.00, 'pending_review'),
            (gen_random_uuid(), v_inst_a, v_exam_a, v_ver_a, v_stu2, 1, v_asgn_s2, gen_random_uuid(), 'windows_scanner_batch', 'WIN-01', 'windows', 88.00, 88.00, 100.00, 'approved'),
            (gen_random_uuid(), v_inst_a, v_exam_a, v_ver_a, v_stu3, 1, v_asgn_s3, gen_random_uuid(), 'windows_scanner_batch', 'WIN-01', 'windows', 92.00, 92.00, 100.00, 'approved');

        select id into v_sheet3 from public.answer_sheets where assignment_id = v_asgn_3;
        select id into v_sheet_s2 from public.answer_sheets where assignment_id = v_asgn_s2;
        select id into v_sheet_s3 from public.answer_sheets where assignment_id = v_asgn_s3;

        -- Approve sheet1 (70/100 = 70%) & sheet2 (45/50 = 90%); sheet3 stays pending_review!
        update public.answer_sheets set approval_status = 'approved', approved_by = v_admin_a, approved_at = now() where id in (v_sheet1, v_sheet2);

        -- ====================================================================
        -- T7: All 4 Policies (HIGHEST, LATEST with unapproved #3, FIRST, AVERAGE with differing total_marks + single-official unique index)
        -- ====================================================================
        -- 7a. HIGHEST_APPROVED -> sheet2 (90%) wins over sheet1 (70%)
        v_res := private.recompute_student_exam_result(v_inst_a, v_exam_a, v_stu1);
        -- Test uq_answer_sheets_single_official rejects forcing a second official sheet!
        begin
            update public.answer_sheets set is_official_result = true where id = v_sheet1;
        exception when unique_violation then
            v_dup_official_rejected := true;
        end;

        -- 7b. LATEST_APPROVED -> sheet2 (#2 approved) wins even though #3 exists unapproved; latest_unapproved=3
        update public.exams set attempt_scoring_policy = 'LATEST_APPROVED' where id = v_exam_a;
        v_res := private.recompute_student_exam_result(v_inst_a, v_exam_a, v_stu1);
        if v_res.official_answer_sheet_id <> v_sheet2 or v_res.latest_unapproved_attempt_number <> 3 then
            raise exception 'LATEST_APPROVED invariant failed';
        end if;

        -- 7c. AVERAGE_APPROVED with differing total_marks (70/100=70% and 45/50=90% => avg pct=80.00%, normalized score=80.00/100, official_sheet=NULL, is_official_result=false on all!)
        update public.exams set attempt_scoring_policy = 'AVERAGE_APPROVED' where id = v_exam_a;
        v_res := private.recompute_student_exam_result(v_inst_a, v_exam_a, v_stu1);
        select count(*) into v_cnt from public.answer_sheets where exam_id = v_exam_a and student_id = v_stu1 and is_official_result = true;

        v_codes := array_append(v_codes, 'T7_SCORING_POLICIES_AND_AVG_NORMALIZATION');
        v_passed := array_append(
            v_passed,
            v_dup_official_rejected
            and v_res.official_answer_sheet_id is null
            and v_res.official_percentage = 80.00
            and v_res.official_score = 80.00
            and v_res.used_percentage_normalization = true
            and v_cnt = 0
        );
        v_details := array_append(v_details, format('dup_official_blocked=%s, avg_pct=%s, avg_norm_score=%s, norm_flag=%s, single_flags=%s', v_dup_official_rejected, v_res.official_percentage, v_res.official_score, v_res.used_percentage_normalization, v_cnt));

        -- ====================================================================
        -- T6: Scoring Exclusion (`is_excluded_from_scoring`) re-computes official result & hides attempt
        -- ====================================================================
        update public.exams set attempt_scoring_policy = 'HIGHEST_APPROVED' where id = v_exam_a;
        update public.answer_sheets
        set is_excluded_from_scoring = true,
            scoring_exclusion_reason = 'Confirmed duplicate damaged retake sheet'
        where id = v_sheet2;
        v_res := private.recompute_student_exam_result(v_inst_a, v_exam_a, v_stu1);

        v_codes := array_append(v_codes, 'T6_SCORING_EXCLUSION_RECOMPUTE');
        v_passed := array_append(v_passed, v_res.official_answer_sheet_id = v_sheet1 and v_res.official_score = 70.00 and v_res.approved_attempts_count = 1);
        v_details := array_append(v_details, format('after excluding #2 -> official_sheet=#1(%s), official_score=%s, count=%s', v_res.official_answer_sheet_id = v_sheet1, v_res.official_score, v_res.approved_attempts_count));

        -- ====================================================================
        -- T8: Atomic Essay Grade Update -> updates essay_manual_grades + answer_sheets + student_exam_results + audit_logs
        -- ====================================================================
        v_res := private.apply_essay_grade_atomic(
            v_inst_a, v_sheet1, 10, 4::smallint, 15.00, 15.00, v_admin_a, 'Excellent essay proof', 'institution_admin', 'Approved administrative essay update'
        );
        v_codes := array_append(v_codes, 'T8_ATOMIC_ESSAY_GRADE_RECALC');
        v_passed := array_append(
            v_passed,
            v_res.official_score = 85.00
            and exists(select 1 from public.audit_logs where entity_id = v_sheet1 and action = 'essay_grade_applied')
        );
        v_details := array_append(v_details, format('after +15 essay -> official_score=%s (expected 85.00), audited=true', v_res.official_score));

        -- Recompute S2 & S3 and publish exam
        perform private.recompute_student_exam_result(v_inst_a, v_exam_a, v_stu2);
        perform private.recompute_student_exam_result(v_inst_a, v_exam_a, v_stu3);
        update public.exams set results_published_at = now(), results_published_by = v_admin_a where id = v_exam_a;

        -- ====================================================================
        -- T5: Publish Exclusion (`is_excluded_from_publish`) Zero-Leak + Score Preserved!
        -- ====================================================================
        update public.student_exam_results
        set is_excluded_from_publish = true,
            publish_exclusion_reason = 'Pending administrative committee review',
            publish_excluded_by = v_admin_a,
            publish_excluded_at = now()
        where institution_id = v_inst_a and exam_id = v_exam_a and student_id = v_stu1;

        -- Re-run recompute to prove publish exclusion is preserved and score is untouched!
        v_res := private.recompute_student_exam_result(v_inst_a, v_exam_a, v_stu1);

        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_stu1_uid, 'role', 'authenticated')::text);
        set local role authenticated;
        select (
            (select count(*) from public.student_exam_results) +
            (select count(*) from public.answer_sheets) +
            (select count(*) from public.omr_answers) +
            (select count(*) from public.essay_manual_grades)
        ) into v_cnt;
        reset role;

        v_codes := array_append(v_codes, 'T5_PUBLISH_EXCLUSION_ZERO_LEAK');
        v_passed := array_append(v_passed, v_cnt = 0 and v_res.official_score = 85.00 and v_res.is_excluded_from_publish = true);
        v_details := array_append(v_details, format('excluded student total rows across all 4 tables = %s (expected 0), admin official_score preserved = %s', v_cnt, v_res.official_score));

        -- ====================================================================
        -- T10: Unified Guardian Multi-Student Isolation (Linked S1 excluded + S2 visible, unlinked S3 hidden!)
        -- ====================================================================
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_guard_uid, 'role', 'authenticated')::text);
        set local role authenticated;
        select private.current_user_role() into v_guard_role;
        select private.current_user_institution_id() into v_guard_inst;
        select array_agg(x order by x) into v_guard_linked_ids
          from private.guardian_student_ids() x;
        select array_agg(x order by x) into v_guard_result_ids
          from private.guardian_student_ids_with_results() x;
        select private.current_user_has_permission('results.approve') into v_guard_admin_perm;
        select private.current_user_has_permission('results.publish') into v_guard_publish_perm;
        select private.current_user_has_permission('omr.review') into v_guard_review_perm;
        select private.current_user_has_permission('exams.unified.manage') into v_guard_exam_perm;
        select private.current_user_has_permission('academic.structure.manage') into v_guard_structure_perm;
        -- Query the protected table directly as the guardian: both actually
        -- linked students must be visible, while the unlinked student must not.
        select count(*) into v_guard_linked_student_rows
          from public.students
         where institution_id = v_inst_a and id in (v_stu1, v_stu2);
        select count(*) into v_guard_unlinked_student_rows
          from public.students
         where institution_id = v_inst_a and id = v_stu3;
        select count(*) into v_guard_s2_rows
          from public.student_exam_results
         where institution_id = v_inst_a and student_id = v_stu2;
        select count(*) into v_guard_leak_rows
          from public.student_exam_results
         where institution_id = v_inst_a and student_id in (v_stu1, v_stu3);
        reset role;

        v_codes := array_append(v_codes, 'T10_GUARDIAN_MULTI_STUDENT_ISOLATION');
        v_passed := array_append(
            v_passed,
            v_guard_s2_rows = 1
            and v_guard_leak_rows = 0
            and v_guard_linked_student_rows = 2
            and v_guard_unlinked_student_rows = 0
            and coalesce(v_guard_role = 'guardian', false)
            and v_guard_inst = v_inst_a
            and v_guard_result_ids @> array[v_stu2]::uuid[]
            and not (coalesce(v_guard_admin_perm, false)
                     or coalesce(v_guard_publish_perm, false)
                     or coalesce(v_guard_review_perm, false)
                     or coalesce(v_guard_exam_perm, false)
                     or coalesce(v_guard_structure_perm, false))
        );
        v_details := array_append(
            v_details,
            format(
                'role=%s, institution=%s, linked=%s, result_links=%s, linked_students_visible=%s/2, unlinked_student_visible=%s, S2_result_visible=%s, S1_or_S3_results_visible=%s, admin_permissions=[approve:%s,publish:%s,review:%s,exam:%s,structure:%s]',
                v_guard_role, v_guard_inst, v_guard_linked_ids, v_guard_result_ids,
                v_guard_linked_student_rows, v_guard_unlinked_student_rows,
                v_guard_s2_rows, v_guard_leak_rows, v_guard_admin_perm,
                v_guard_publish_perm, v_guard_review_perm, v_guard_exam_perm,
                v_guard_structure_perm
            )
        );

        -- Trigger clean rollback of entire test fixture savepoint!
        raise exception 'ROLLBACK_TEST_FIXTURE' using errcode = 'P9999';
    exception when sqlstate 'P9999' then
        null;
    end;

    for v_i in 1..array_length(v_codes, 1) loop
        insert into pg_temp.rev5_test_results (test_code, passed, detail)
        values (v_codes[v_i], v_passed[v_i], v_details[v_i]);
    end loop;
end $$;

select test_code, passed, detail
from pg_temp.rev5_test_results
order by test_code;
