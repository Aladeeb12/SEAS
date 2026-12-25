-- SEAS OMR — Institution Fee Admission & Attendance Guard Verification
-- Runs inside a rolled-back transaction against an isolated local database.
begin;

do $$
declare
    v_inst uuid := '88880001-0000-4000-8000-000000000001';
    v_year uuid := '88880002-0000-4000-8000-000000000002';
    v_unit uuid := '88880003-0000-4000-8000-000000000003';
    v_user uuid := '88880004-0000-4000-8000-000000000004';
    v_student_paid uuid := '88880005-0000-4000-8000-000000000005';
    v_student_unpaid uuid := '88880006-0000-4000-8000-000000000006';
    v_student_pending uuid := '88880007-0000-4000-8000-000000000007';
    v_account uuid := '88880008-0000-4000-8000-000000000008';
    v_category uuid := '88880009-0000-4000-8000-000000000009';
    v_charge uuid := '88880010-0000-4000-8000-000000000010';
    v_session uuid := '88880011-0000-4000-8000-000000000011';
    v_status text;
    v_blocked boolean;
    v_count integer;
begin
    insert into public.institutions (id, code, name, fees_enabled, fee_admission_policy)
    values (v_inst, 'FEE-GUARD-CI', 'Fee Guard CI', true, 'require_fee_setup');

    insert into public.academic_years (id, institution_id, name, start_date, end_date, is_current)
    values (v_year, v_inst, 'CI-2026', date '2026-01-01', date '2026-12-31', true);

    insert into public.academic_units (id, institution_id, name, unit_level)
    values (v_unit, v_inst, 'CI Class A', 'section');

    insert into auth.users (id, email)
    values (v_user, 'fee-guard-ci@seas.test');

    insert into public.users (id, institution_id, full_name, email_or_username, role, is_active)
    values (v_user, v_inst, 'Fee Guard Teacher', 'fee-guard-ci@seas.test', 'teacher', true);

    insert into public.students (id, institution_id, academic_unit_id, academic_number, full_name, enrollment_status)
    values
      (v_student_paid, v_inst, v_unit, 'FG-001', 'Student Fee Setup', 'active'),
      (v_student_unpaid, v_inst, v_unit, 'FG-002', 'Student No Fee Account', 'active'),
      (v_student_pending, v_inst, v_unit, 'FG-003', 'Student Pending Fee', 'active');

    select enrollment_status into v_status from public.students where id = v_student_paid;
    if v_status <> 'pending_fee' then
        raise exception 'FEE_ADMISSION_INSERT_FAILED: expected pending_fee, got %', v_status;
    end if;

    insert into public.student_fee_accounts (
        id, institution_id, student_id, academic_year_id,
        total_charged, total_paid, balance_due, account_status, is_exempted
    ) values (
        v_account, v_inst, v_student_paid, v_year,
        100, 0, 100, 'partial', false
    );

    update public.students set enrollment_status = 'active' where id = v_student_paid;
    select enrollment_status into v_status from public.students where id = v_student_paid;
    if v_status <> 'active' then
        raise exception 'FEE_ADMISSION_ACTIVATION_FAILED: configured student remained %', v_status;
    end if;

    insert into public.fee_categories (
        id, institution_id, code, name_ar, name_en, default_amount, currency_code
    ) values (v_category, v_inst, 'FG-CAT', 'رسوم اختبار', 'Exam Fee', 100, 'YER');

    insert into public.student_fee_charges (
        id, institution_id, account_id, student_id, fee_category_id, description, gross_amount
    ) values (
        v_charge, v_inst, v_account, v_student_paid, v_category, 'Historical fee charge', 100
    );

    update public.institutions
       set fee_admission_policy = 'block_unpaid_entry'
     where id = v_inst;

    select enrollment_status into v_status from public.students where id = v_student_pending;
    if v_status <> 'active' then
        raise exception 'FEE_POLICY_TRANSITION_FAILED: pending student was not restored for block_unpaid_entry.';
    end if;

    insert into public.attendance_sessions (
        id, institution_id, academic_year_id, academic_unit_id,
        attendance_mode, attendance_date, recorded_by
    ) values (
        v_session, v_inst, v_year, v_unit, 'daily', date '2026-12-25', v_user
    );

    v_blocked := false;
    begin
        insert into public.daily_attendance (
            institution_id, session_id, student_id, academic_unit_id,
            attendance_date, status, recorded_by
        ) values (
            v_inst, v_session, v_student_unpaid, v_unit,
            date '2026-12-25', 'present', v_user
        );
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'FEE_ATTENDANCE_MISSING_ACCOUNT_FAILED: attendance was not blocked.';
    end if;

    v_blocked := false;
    begin
        insert into public.daily_attendance (
            institution_id, session_id, student_id, academic_unit_id,
            attendance_date, status, recorded_by
        ) values (
            v_inst, v_session, v_student_paid, v_unit,
            date '2026-12-25', 'present', v_user
        );
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'FEE_ATTENDANCE_UNPAID_FAILED: unpaid attendance was not blocked.';
    end if;

    update public.student_fee_accounts
       set total_paid = 100, balance_due = 0, account_status = 'clear'
     where id = v_account;

    insert into public.daily_attendance (
        institution_id, session_id, student_id, academic_unit_id,
        attendance_date, status, recorded_by
    ) values (
        v_inst, v_session, v_student_paid, v_unit,
        date '2026-12-25', 'present', v_user
    );

    update public.student_fee_accounts
       set total_paid = 0, balance_due = 100, account_status = 'partial'
     where id = v_account;

    v_blocked := false;
    begin
        update public.daily_attendance
           set approval_status = 'approved'
         where institution_id = v_inst and student_id = v_student_paid;
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'FEE_ATTENDANCE_APPROVAL_FAILED: approval-time unpaid balance was not blocked.';
    end if;

    update public.student_fee_accounts
       set is_exempted = true,
           exemption_reason = 'CI exemption',
           balance_due = 0,
           account_status = 'exempted'
     where id = v_account;
    update public.daily_attendance
       set approval_status = 'approved'
     where institution_id = v_inst and student_id = v_student_paid;

    update public.institutions set fee_admission_policy = 'require_fee_setup' where id = v_inst;
    select enrollment_status into v_status from public.students where id = v_student_pending;
    if v_status <> 'pending_fee' then
        raise exception 'FEE_ADMISSION_REENABLE_FAILED: expected pending_fee, got %', v_status;
    end if;

    update public.institutions
       set fees_enabled = false, fee_admission_policy = 'allow'
     where id = v_inst;

    select enrollment_status into v_status from public.students where id = v_student_pending;
    if v_status <> 'active' then
        raise exception 'FEE_ADMISSION_DISABLE_FAILED: expected active, got %', v_status;
    end if;

    select count(*) into v_count from public.student_fee_accounts where id = v_account;
    if v_count <> 1 then
        raise exception 'FEE_HISTORY_ACCOUNT_DELETED: expected 1 account, got %', v_count;
    end if;

    select count(*) into v_count from public.student_fee_charges where id = v_charge;
    if v_count <> 1 then
        raise exception 'FEE_HISTORY_CHARGE_DELETED: expected 1 charge, got %', v_count;
    end if;

    v_blocked := false;
    begin
        insert into public.student_fee_charges (
            id, institution_id, account_id, student_id, fee_category_id, description, gross_amount
        ) values (
            gen_random_uuid(), v_inst, v_account, v_student_paid, v_category, 'Forbidden new fee', 25
        );
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'FEES_DISABLED_NEW_CHARGE_FAILED: new charge was accepted while fees disabled.';
    end if;

    select count(*) into v_count from public.student_fee_charges where id = v_charge;
    if v_count <> 1 then
        raise exception 'FEE_HISTORY_CHANGED: existing fee charge was modified or deleted.';
    end if;

    -- The server-side batch generator must reject disabled fees before it
    -- creates even an empty student_fee_account for a student.
    v_blocked := false;
    begin
        perform private.generate_batch_fee_charges(
            v_inst, v_year, v_category, v_unit, 'Forbidden disabled-fee batch',
            25.00, 0.00, current_date + 1, 1::smallint,
            'disabled-fee-batch', v_user
        );
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'FEES_DISABLED_BATCH_FAILED: server batch generator accepted a disabled-fee institution.';
    end if;

    select count(*) into v_count
      from public.student_fee_accounts
     where institution_id = v_inst and student_id = v_student_unpaid;
    if v_count <> 0 then
        raise exception 'FEES_DISABLED_BATCH_CREATED_ACCOUNT: expected no account for unpaid student, got %', v_count;
    end if;

    raise notice 'FEE_ADMISSION_POLICY_PASS: pending activation, unpaid attendance denial, approval recheck, exemption, fee disable, history retention and batch-generator denial verified.';
end;
$$;

rollback;
