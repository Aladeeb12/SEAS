-- ============================================================================
-- SEAS OMR — Track 1 P0 Cloud Unblock Verification Suite (T1_01..T1_04)
-- Atomic, rolled-back transaction (zero residue).
-- ============================================================================
begin;

do $$
declare
    v_inst   uuid := '55550001-0000-4000-8000-000000000001';
    v_owner  uuid := '55550010-0000-4000-8000-000000000010';
    v_acct   uuid := '55550011-0000-4000-8000-000000000011';
    v_teach  uuid := '55550012-0000-4000-8000-000000000012';
    v_acmgr  uuid := '55550013-0000-4000-8000-000000000013';
    v_year   uuid := '55550020-0000-4000-8000-000000000020';
    v_term   uuid := '55550021-0000-4000-8000-000000000021';
    v_unit   uuid := '55550022-0000-4000-8000-000000000022';
    v_subj   uuid := '55550023-0000-4000-8000-000000000023';
    v_stu    uuid := '55550030-0000-4000-8000-000000000030';
    v_qb1    uuid := '55550051-0000-4000-8000-000000000051';
    v_qb2    uuid := '55550052-0000-4000-8000-000000000052';
    v_exam   uuid := '55550060-0000-4000-8000-000000000060';
    v_sub    uuid := '55550070-0000-4000-8000-000000000070';
    v_ver    uuid;
    v_res    jsonb;
    v_cnt    integer;
    v_score  numeric;
    v_blocked boolean;
    v_allowed boolean;
begin
    insert into public.institutions (id, code, name, is_active)
        values (v_inst, 't1-inst', 'Track 1 Test School', true);
    insert into auth.users (id, email) values
        (v_owner, 't1-owner@seas.test'),
        (v_acct,  't1-acct@seas.test'),
        (v_teach, 't1-teach@seas.test'),
        (v_acmgr, 't1-acmgr@seas.test');
    insert into public.users (id, institution_id, user_scope, full_name, email_or_username, role, is_active) values
        (v_owner, v_inst, 'institution', 'Owner T1', 't1-owner@seas.test', 'institution_owner', true),
        (v_acct,  v_inst, 'institution', 'Acct T1',  't1-acct@seas.test',  'accountant',        true),
        (v_teach, v_inst, 'institution', 'Teach T1', 't1-teach@seas.test', 'teacher',           true),
        (v_acmgr, v_inst, 'institution', 'AcMgr T1', 't1-acmgr@seas.test', 'academic_manager',  true);
    insert into public.user_roles (user_id, role_code, role_scope, institution_id, is_active) values
        (v_owner, 'institution_owner', 'institution', v_inst, true),
        (v_acct,  'accountant',        'institution', v_inst, true),
        (v_teach, 'teacher',           'institution', v_inst, true),
        (v_acmgr, 'academic_manager',  'institution', v_inst, true);
    insert into public.academic_years (id, institution_id, name, start_date, end_date, is_current)
        values (v_year, v_inst, '2026-2027', '2026-09-01', '2027-06-30', true);
    insert into public.terms (id, institution_id, academic_year_id, name, term_order, is_current)
        values (v_term, v_inst, v_year, 'Term 1', 1, true);
    insert into public.academic_units (id, institution_id, academic_year_id, name, unit_level)
        values (v_unit, v_inst, v_year, 'Grade 10-A', 'section');
    insert into public.subjects (id, institution_id, code, name)
        values (v_subj, v_inst, 'MTH10', 'Mathematics');
    insert into public.students (id, institution_id, academic_year_id, academic_unit_id, academic_number, seating_number, full_name)
        values (v_stu, v_inst, v_year, v_unit, '2026501', 'S-501', 'Student Track1');
    insert into public.exams (id, institution_id, academic_year_id, term_id, subject_id, created_by, title, subject_name, question_count, total_marks, answer_key)
        values (v_exam, v_inst, v_year, v_term, v_subj, v_teach, 'Track 1 Bridge Exam', 'Mathematics', 2, 20.00, '{}'::jsonb);

    -- ------------------------------------------------------------------------
    -- T1_01: `public.seas_svc_*` wrappers strictly deny `authenticated` & `anon`
    -- ------------------------------------------------------------------------
    if has_function_privilege('authenticated', 'public.seas_svc_approve_answer_sheet(uuid, uuid, uuid, text)', 'EXECUTE')
       or has_function_privilege('anon', 'public.seas_svc_approve_answer_sheet(uuid, uuid, uuid, text)', 'EXECUTE')
       or not has_function_privilege('service_role', 'public.seas_svc_approve_answer_sheet(uuid, uuid, uuid, text)', 'EXECUTE') then
        raise exception 'T1_01 FAILED: seas_svc_approve_answer_sheet privilege boundary violated!';
    end if;

    -- ------------------------------------------------------------------------
    -- T1_02: `seas_svc_create_locked_exam_version` resolves Flutter `public.question_bank`
    --        rows, populates `exam_versions.questions_snapshot_json`, and passes hash verify!
    -- ------------------------------------------------------------------------
    insert into public.question_bank (id, institution_id, created_by, subject_name, question_text, question_type, options, correct_option, marks) values
        (v_qb1, v_inst, v_teach, 'Mathematics', '2 + 2 = ?', 'MCQ', '["3","4","5","6"]'::jsonb, '2', 10.00),
        (v_qb2, v_inst, v_teach, 'Mathematics', '5 > 3', 'TRUE_FALSE', '["ص","خ"]'::jsonb, 'T', 10.00);

    v_res := public.seas_svc_create_locked_exam_version(v_inst, v_exam, 'A', array[v_qb1, v_qb2], v_owner);
    v_ver := (v_res->>'exam_version_id')::uuid;
    if jsonb_array_length(v_res->'questions_snapshot_json') <> 2 then
        raise exception 'T1_02a FAILED: expected 2 questions in snapshot json, got %', v_res;
    end if;

    v_res := private.verify_exam_version_snapshot(v_inst, v_ver);
    if (v_res->>'valid')::boolean is not true then
        raise exception 'T1_02b FAILED: question_bank version failed verify_exam_version_snapshot: %', v_res;
    end if;

    -- ------------------------------------------------------------------------
    -- T1_03: Flutter `public.submissions` Review -> Approve -> `student_exam_results`
    --        -> Publish -> Post-Approval Score Correction Bridge
    -- ------------------------------------------------------------------------
    insert into public.submissions (
        id, institution_id, exam_id, student_id, graded_by, version_code,
        read_answers, final_score, total_marks, correct_count, wrong_count,
        blank_count, double_mark_count, requires_review, approval_status
    ) values (
        v_sub, v_inst, v_exam, v_stu, v_teach, 'A',
        '[]'::jsonb, 15.00, 20.00, 1, 0, 1, 0, true, 'pending_review'
    );

    -- Approve MUST block while requires_review = true
    v_blocked := false;
    begin
        perform public.seas_svc_approve_answer_sheet(v_inst, v_sub, v_owner, 'premature');
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'T1_03a FAILED: approved pending_review submission!';
    end if;

    -- Resolve review -> Approve -> populates `student_exam_results`
    perform public.seas_svc_resolve_sheet_review(v_inst, v_sub, v_owner, 18.00, 'Verified blank bubble');
    perform public.seas_svc_approve_answer_sheet(v_inst, v_sub, v_owner, 'Final approval');

    select official_score into v_score
    from public.student_exam_results
    where institution_id = v_inst and exam_id = v_exam and student_id = v_stu;
    if v_score is distinct from 18.00 then
        raise exception 'T1_03b FAILED: expected official_score=18.00 in student_exam_results, got %', v_score;
    end if;

    -- Publish exam -> approved_students_count = 1 & submission transitions to published
    v_res := public.seas_svc_publish_exam_results(v_inst, v_exam, v_owner, 'Publish T1');
    if (v_res->>'approved_students_count')::int <> 1 then
        raise exception 'T1_03c FAILED: expected approved_students_count=1, got %', v_res;
    end if;

    select count(*) into v_cnt from public.submissions where id = v_sub and approval_status = 'published';
    if v_cnt <> 1 then
        raise exception 'T1_03d FAILED: submission was not transitioned to published!';
    end if;

    -- Post-approval score correction recomputes student_exam_results atomically
    perform public.seas_svc_correct_approved_score(v_inst, v_sub, v_owner, 19.00, 'Re-graded Q2');
    select official_score into v_score
    from public.student_exam_results
    where institution_id = v_inst and exam_id = v_exam and student_id = v_stu;
    if v_score is distinct from 19.00 then
        raise exception 'T1_03e FAILED: post_approval_correction did not recompute student_exam_results (got %)', v_score;
    end if;

    -- ------------------------------------------------------------------------
    -- T1_04: RBAC & RLS Parity + Rate Limit Guard
    -- ------------------------------------------------------------------------
    -- Teacher holds `omr.scan` & `omr.review`
    execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teach, 'role', 'authenticated')::text);
    set local role authenticated;
    if not private.current_user_has_permission('omr.scan') or not private.current_user_has_permission('omr.review') then
        raise exception 'T1_04a FAILED: teacher missing omr.scan or omr.review!';
    end if;
    reset role;

    -- Accountant sees tenant students, STILL sees 0 student_exam_results
    execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_acct, 'role', 'authenticated')::text);
    set local role authenticated;
    select count(*) into v_cnt from public.students where institution_id = v_inst;
    if v_cnt <> 1 then
        raise exception 'T1_04b FAILED: accountant could not read tenant students (got %)', v_cnt;
    end if;
    select count(*) into v_cnt from public.student_exam_results where institution_id = v_inst;
    if v_cnt <> 0 then
        raise exception 'T1_04c FAILED: accountant leaked student_exam_results (got %)', v_cnt;
    end if;
    reset role;

    -- Academic Manager can INSERT announcement via `announcements.manage`
    execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_acmgr, 'role', 'authenticated')::text);
    set local role authenticated;
    insert into public.announcements (institution_id, audience, title, body, created_by)
        values (v_inst, 'all', 'Academic Notice', 'Schedule updated', v_acmgr);
    reset role;

    -- Rate limit guard blocks after max_attempts = 2
    v_allowed := public.seas_svc_check_and_record_rate_limit('t1-hash-001', 'portal_activate', 2, 900);
    if not v_allowed then raise exception 'T1_04d FAILED: attempt 1 blocked'; end if;
    v_allowed := public.seas_svc_check_and_record_rate_limit('t1-hash-001', 'portal_activate', 2, 900);
    if not v_allowed then raise exception 'T1_04e FAILED: attempt 2 blocked'; end if;
    v_allowed := public.seas_svc_check_and_record_rate_limit('t1-hash-001', 'portal_activate', 2, 900);
    if v_allowed then raise exception 'T1_04f FAILED: attempt 3 was NOT rate-limited!'; end if;

    -- ------------------------------------------------------------------------
    -- T1_05: Deep Security Hardening Regressions
    -- ------------------------------------------------------------------------
    -- 5a. Self-update of `email_or_username` or `must_change_password` MUST be blocked!
    execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teach, 'role', 'authenticated')::text);
    set local role authenticated;
    v_blocked := false;
    begin
        update public.users set email_or_username = 'hijacked-victim@other.edu' where id = v_teach;
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'T1_05a FAILED: user was allowed to spoof email_or_username!';
    end if;

    -- 5b. Direct authenticated tampering of published submission MUST be blocked!
    v_blocked := false;
    begin
        update public.submissions set final_score = 20.00 where id = v_sub;
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'T1_05b FAILED: teacher directly modified published submission!';
    end if;
    reset role;

    -- 5c. Academic Manager (`students.manage` without `users.manage`) CANNOT issue admin/owner activation tokens!
    execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_acmgr, 'role', 'authenticated')::text);
    set local role authenticated;
    v_blocked := false;
    begin
        insert into public.account_activation_tokens (
            institution_id, user_id, invitation_type, target_role, invite_email, token_hash, expires_at
        ) values (
            v_inst, v_owner, 'activation', 'institution_owner', 't1-owner@seas.test', 'hash-bad-1', now() + interval '1 day'
        );
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'T1_05c FAILED: academic_manager issued institution_owner activation token!';
    end if;
    reset role;

    -- 5d. Suspended membership MUST fail-closed (NEVER fall back to legacy users.institution_id)!
    insert into public.institution_memberships (user_id, institution_id, membership_status)
        values (v_acct, v_inst, 'suspended')
        on conflict (user_id, institution_id) do update set membership_status = 'suspended';

    execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_acct, 'role', 'authenticated')::text);
    set local role authenticated;
    if private.current_user_institution_id() is not null then
        raise exception 'T1_05d FAILED: suspended membership fell back to users.institution_id!';
    end if;
    reset role;

    raise notice 'ALL TRACK 1 P0 CLOUD UNBLOCK & HARDENING CHECKS (T1_01..T1_05) PASSED 100%%!';
end $$;

rollback;
