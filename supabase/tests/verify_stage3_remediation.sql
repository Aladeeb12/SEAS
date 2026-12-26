-- ============================================================================
-- SEAS OMR — Stage 3 Remediation Verification Suite (R_01..R_06)
-- Atomic, rolled-back transaction (zero residue).
-- ============================================================================
begin;

do $$
declare
    v_a      uuid := '44440001-0000-4000-8000-000000000001';
    v_b      uuid := '44440002-0000-4000-8000-000000000002';
    v_owner  uuid := '44440010-0000-4000-8000-000000000010';
    v_acct_u uuid := '44440011-0000-4000-8000-000000000011';
    v_teach  uuid := '44440012-0000-4000-8000-000000000012';
    v_year   uuid := '44440020-0000-4000-8000-000000000020';
    v_term   uuid := '44440021-0000-4000-8000-000000000021';
    v_unit   uuid := '44440022-0000-4000-8000-000000000022';
    v_subj   uuid := '44440023-0000-4000-8000-000000000023';
    v_stu    uuid := '44440030-0000-4000-8000-000000000030';
    v_cat    uuid := '44440040-0000-4000-8000-000000000040';
    v_account uuid := '44440041-0000-4000-8000-000000000041';
    v_pay    uuid := '44440042-0000-4000-8000-000000000042';
    v_qb     uuid := '44440050-0000-4000-8000-000000000050';
    v_q1     uuid := '44440051-0000-4000-8000-000000000051';
    v_q2     uuid := '44440052-0000-4000-8000-000000000052';
    v_exam   uuid := '44440060-0000-4000-8000-000000000060';
    v_ver    uuid;
    v_res    jsonb;
    v_cnt    integer;
    v_bal    numeric;
    v_blocked boolean;
begin
    insert into public.institutions (id, code, name, is_active) values
        (v_a, 'rm-a', 'Remediation School A', true),
        (v_b, 'rm-b', 'Remediation School B', true);
    insert into auth.users (id, email) values
        (v_owner, 'rm-owner@seas.test'), (v_acct_u, 'rm-acct@seas.test'), (v_teach, 'rm-teach@seas.test');
    insert into public.users (id, institution_id, user_scope, full_name, email_or_username, role, is_active) values
        (v_owner, v_a, 'institution', 'Owner R', 'rm-owner@seas.test', 'institution_owner', true),
        (v_acct_u, v_a, 'institution', 'Acct R', 'rm-acct@seas.test', 'accountant', true),
        (v_teach, v_a, 'institution', 'Teach R', 'rm-teach@seas.test', 'teacher', true);
    insert into public.user_roles (user_id, role_code, role_scope, institution_id, is_active) values
        (v_owner, 'institution_owner', 'institution', v_a, true),
        (v_acct_u, 'accountant', 'institution', v_a, true),
        (v_teach, 'teacher', 'institution', v_a, true);
    insert into public.academic_years (id, institution_id, name, start_date, end_date, is_current)
        values (v_year, v_a, '2026-2027', '2026-09-01', '2027-06-30', true);
    insert into public.terms (id, institution_id, academic_year_id, name, term_order, is_current)
        values (v_term, v_a, v_year, 'Term 1', 1, true);
    insert into public.academic_units (id, institution_id, academic_year_id, name, unit_level)
        values (v_unit, v_a, v_year, 'Grade 9-A', 'section');
    insert into public.subjects (id, institution_id, code, name) values (v_subj, v_a, 'SCI9', 'Science');
    insert into public.students (id, institution_id, academic_year_id, academic_unit_id, academic_number, seating_number, full_name)
        values (v_stu, v_a, v_year, v_unit, '2026401', 'S-401', 'Student R');

    -- ------------------------------------------------------------------
    -- R_01: Flutter fee-charge payload contract (account first, then 50 charges).
    --        Exact key set emitted by generateBatchFeeCharges + account upsert.
    -- ------------------------------------------------------------------
    insert into public.fee_categories (id, institution_id, code, name_ar, name_en, default_amount, currency_code)
        values (v_cat, v_a, 'RM-REG', 'رسوم', 'Registration', 100.00, 'USD');
    insert into public.student_fee_accounts (id, institution_id, student_id, academic_year_id, currency_code)
        values (v_account, v_a, v_stu, v_year, 'USD');

    insert into public.student_fee_charges (
        id, institution_id, account_id, student_id, fee_category_id, description,
        gross_amount, discount_amount, due_date, idempotency_key, target_scope, target_academic_unit_id
    )
    select gen_random_uuid(), v_a, v_account, v_stu, v_cat, 'Tuition Charge',
           10.00, 0.00, current_date + 30, 'rm-batch:' || g::text, 'all', null
    from generate_series(1, 50) g;
    select count(*) into v_cnt from public.student_fee_charges where institution_id = v_a;
    if v_cnt <> 50 then
        raise exception 'R_01 FAILED: expected 50 charges from Flutter payload, got %', v_cnt;
    end if;

    -- Same row id re-sent (PostgREST on_conflict=id) must be idempotent.
    insert into public.student_fee_charges (
        id, institution_id, account_id, student_id, fee_category_id, description,
        gross_amount, discount_amount, due_date, idempotency_key, target_scope, target_academic_unit_id
    )
    select c.id, c.institution_id, c.account_id, c.student_id, c.fee_category_id, c.description,
           c.gross_amount, c.discount_amount, c.due_date, c.idempotency_key, c.target_scope, c.target_academic_unit_id
    from public.student_fee_charges c where c.institution_id = v_a
    on conflict (id) do update set description = excluded.description;
    select count(*) into v_cnt from public.student_fee_charges where institution_id = v_a;
    if v_cnt <> 50 then
        raise exception 'R_01b FAILED: idempotent re-send created duplicates (%)', v_cnt;
    end if;

    -- A second device generating the same batch key with NEW row ids must be rejected by the unique key.
    v_blocked := false;
    begin
        insert into public.student_fee_charges (
            id, institution_id, account_id, student_id, fee_category_id, description,
            gross_amount, discount_amount, idempotency_key, target_scope
        ) values (
            gen_random_uuid(), v_a, v_account, v_stu, v_cat, 'Tuition Charge',
            10.00, 0.00, 'rm-batch:1', 'all'
        );
    exception when unique_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'R_01c FAILED: duplicate idempotency_key with a new id was accepted!';
    end if;

    -- ------------------------------------------------------------------
    -- R_02: Double reversal protection + cross-tenant + non-verified.
    -- ------------------------------------------------------------------
    insert into public.student_fee_payments (
        id, institution_id, account_id, student_id, amount, currency_code,
        payment_method, payment_status, receipt_number, recorded_by, verified_by, verified_at
    ) values (
        v_pay, v_a, v_account, v_stu, 100.00, 'USD',
        'cash', 'verified', 'RM-REC-1', v_acct_u, v_owner, now()
    );
    perform private.recalculate_student_fee_account(v_account);

    -- cross-tenant reversal (institution B asks to reverse a payment of A)
    v_blocked := false;
    begin
        perform private.reverse_tuition_payment_atomic(v_b, v_pay, v_owner, 'cross tenant attempt');
    exception when others then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'R_02a FAILED: cross-tenant reversal was accepted!';
    end if;

    v_res := private.reverse_tuition_payment_atomic(v_a, v_pay, v_owner, 'first reversal');
    select count(*) into v_cnt from public.student_fee_reversals where payment_id = v_pay;
    if v_cnt <> 1 then
        raise exception 'R_02b FAILED: expected exactly 1 reversal row, got %', v_cnt;
    end if;

    v_blocked := false;
    begin
        perform private.reverse_tuition_payment_atomic(v_a, v_pay, v_owner, 'second reversal');
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'R_02c FAILED: second reversal of the same payment was accepted!';
    end if;

    -- Direct duplicate insert must hit the unique index.
    v_blocked := false;
    begin
        insert into public.student_fee_reversals (institution_id, payment_id, account_id, reversed_amount, reason, reversed_by)
        values (v_a, v_pay, v_account, 100.00, 'direct duplicate', v_owner);
    exception when unique_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'R_02d FAILED: duplicate reversal row accepted by unique index!';
    end if;

    -- Original payment row must still exist (never deleted).
    select count(*) into v_cnt from public.student_fee_payments where id = v_pay and payment_status = 'reversed';
    if v_cnt <> 1 then
        raise exception 'R_02e FAILED: original payment row missing or not marked reversed';
    end if;
    select balance_due into v_bal from public.student_fee_accounts where id = v_account;
    if v_bal is distinct from 500.00 then
        raise exception 'R_02f FAILED: expected balance_due=500 (50 x 10) after reversal, got %', v_bal;
    end if;

    -- ------------------------------------------------------------------
    -- R_03: snapshot_hash verification (valid, then tampered).
    -- ------------------------------------------------------------------
    insert into public.question_banks (id, institution_id, subject_id, name, owner_teacher_id)
        values (v_qb, v_a, v_subj, 'Science Bank', v_teach);
    insert into public.questions (id, institution_id, question_bank_id, subject_id, author_teacher_id, question_type, question_text, correct_answer, max_marks, approval_status) values
        (v_q1, v_a, v_qb, v_subj, v_teach, 'MCQ', 'Q1 text', '2', 5.0, 'approved'),
        (v_q2, v_a, v_qb, v_subj, v_teach, 'TRUE_FALSE', 'Q2 text', 'T', 5.0, 'approved');
    insert into public.exams (id, institution_id, academic_year_id, term_id, subject_id, created_by, title, subject_name, question_count, total_marks, answer_key)
        values (v_exam, v_a, v_year, v_term, v_subj, v_teach, 'Remediation Exam', 'Science', 2, 10.0, '{}'::jsonb);

    v_res := private.create_locked_exam_version(v_a, v_exam, 'A', array[v_q1, v_q2], v_owner);
    v_ver := (v_res->>'exam_version_id')::uuid;

    v_res := private.verify_exam_version_snapshot(v_a, v_ver);
    if (v_res->>'valid')::boolean is not true or (v_res->>'checked')::int <> 2 then
        raise exception 'R_03a FAILED: untouched snapshot should verify, got %', v_res;
    end if;

    -- Locked rows cannot be updated through normal paths (Rev 5 trigger).
    v_blocked := false;
    begin
        update public.exam_version_questions set question_text_snapshot = 'tampered'
        where exam_version_id = v_ver and question_order = 1;
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'R_03b FAILED: locked snapshot row update was allowed!';
    end if;
    v_blocked := false;
    begin
        delete from public.exam_version_questions where exam_version_id = v_ver and question_order = 1;
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'R_03c FAILED: locked snapshot row delete was allowed!';
    end if;

    -- Out-of-band tampering (trigger bypassed by a superuser) must be detected by the hash check.
    alter table public.exam_version_questions disable trigger trg_lock_exam_version_snapshot;
    update public.exam_version_questions set question_text_snapshot = 'tampered'
    where exam_version_id = v_ver and question_order = 1;
    alter table public.exam_version_questions enable trigger trg_lock_exam_version_snapshot;

    v_res := private.verify_exam_version_snapshot(v_a, v_ver);
    if (v_res->>'valid')::boolean is not false or (v_res->>'mismatches')::int <> 1 then
        raise exception 'R_03d FAILED: tampered snapshot not detected, got %', v_res;
    end if;

    -- Cross-tenant verification request must fail.
    v_blocked := false;
    begin
        perform private.verify_exam_version_snapshot(v_b, v_ver);
    exception when foreign_key_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'R_03e FAILED: cross-tenant snapshot verification accepted';
    end if;

    raise notice 'ALL STAGE 3 REMEDIATION CHECKS (R_01..R_03) PASSED 100%%!';
end $$;

rollback;
