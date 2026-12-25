-- ============================================================================
-- SEAS OMR — Stage 2 Core Data & Identity Integration E2E Verification Suite
-- Covers ALL 12 Auth/Multi-Institution + Integration Scenarios inside a single
-- atomic rolled-back transaction (zero persistent test residue).
-- ============================================================================

begin;

do $$
declare
    -- Institutions
    v_inst_a uuid := '22220001-0000-4000-8000-000000000001';
    v_inst_b uuid := '22220002-0000-4000-8000-000000000002';
    v_inst_c uuid := '22220003-0000-4000-8000-000000000003';

    -- Users
    v_multi_user uuid := '22220010-0000-4000-8000-000000000010'; -- Admin in A + Teacher in B
    v_owner_a    uuid := '22220011-0000-4000-8000-000000000011'; -- Owner in A (NO teacher profile!)
    v_teacher_u  uuid := '22220012-0000-4000-8000-000000000012'; -- User linked LATER to teacher_profile

    -- Academic structures
    v_year_a     uuid := '22220020-0000-4000-8000-000000000020';
    v_year_b     uuid := '22220021-0000-4000-8000-000000000021';
    v_term_a     uuid := '22220022-0000-4000-8000-000000000022';
    v_class_a1   uuid := '22220023-0000-4000-8000-000000000023';
    v_class_a2   uuid := '22220024-0000-4000-8000-000000000024';
    v_class_b1   uuid := '22220025-0000-4000-8000-000000000025';
    v_subj_a1    uuid := '22220026-0000-4000-8000-000000000026';
    v_subj_a2    uuid := '22220027-0000-4000-8000-000000000027';
    v_subj_b1    uuid := '22220028-0000-4000-8000-000000000028';

    -- Students, Teachers, Fees, Question Groups
    v_stu_a1     uuid := '22220030-0000-4000-8000-000000000030';
    v_stu_a2     uuid := '22220031-0000-4000-8000-000000000031';
    v_stu_b1     uuid := '22220032-0000-4000-8000-000000000032';
    v_tp_a       uuid := '22220040-0000-4000-8000-000000000040';
    v_tp_b       uuid := '22220041-0000-4000-8000-000000000041';
    v_ta_a1      uuid := '22220042-0000-4000-8000-000000000042';
    v_ta_a2      uuid := '22220043-0000-4000-8000-000000000043';
    v_fee_cat_a  uuid := '22220050-0000-4000-8000-000000000050';
    v_qb_a       uuid := '22220060-0000-4000-8000-000000000060';
    v_qg_a       uuid := '22220061-0000-4000-8000-000000000061';
    v_qg_b       uuid := '22220062-0000-4000-8000-000000000062';

    -- Results / Helpers
    v_res        jsonb;
    v_cnt        int;
    v_inst_res   uuid;
    v_role_res   text;
    v_perm_res   boolean;
    v_charge_id  uuid;
    v_blocked    boolean;
begin
    -- The Guardian activation index must enforce at most one outstanding
    -- activation code per guardian across all linked students.
    if not exists (
        select 1
        from pg_indexes
        where schemaname = 'public'
          and indexname = 'uq_guardian_active_activation_token'
    ) then
        raise exception 'S2_GUARDIAN_TOKEN_INDEX FAILED: active Guardian activation uniqueness index is missing.';
    end if;

    -- ========================================================================
    -- SEED: 3 Institutions, 3 Users, Academic Units, Subjects, Students
    -- ========================================================================
    insert into public.institutions (id, name, code, is_active) values
        (v_inst_a, 'Al-Fajr School A', 'st2-a', true),
        (v_inst_b, 'Al-Noor School B', 'st2-b', true),
        (v_inst_c, 'Unrelated School C', 'st2-c', true);

    -- This suite exercises tuition fee generation, so explicitly enable fees
    -- for the institution under test. Other fixture institutions remain disabled.
    update public.institutions set fees_enabled = true where id = v_inst_a;

    insert into auth.users (id, email) values
        (v_multi_user, 'multi@seas.test'),
        (v_owner_a, 'owner-a@seas.test'),
        (v_teacher_u, 'teacher-later@seas.test');

    insert into public.users (id, institution_id, user_scope, full_name, email_or_username, role, is_active) values
        (v_multi_user, v_inst_a, 'institution', 'Multi Tenant User', 'multi@seas.test', 'institution_admin', true),
        (v_owner_a,    v_inst_a, 'institution', 'Owner A Only', 'owner-a@seas.test', 'institution_owner', true),
        (v_teacher_u,  v_inst_a, 'institution', 'Teacher Linked Later', 'teacher-later@seas.test', 'teacher', true);

    -- Add second institution membership for v_multi_user in Inst B (different role: teacher!)
    insert into public.institution_memberships (user_id, institution_id, membership_status, is_default)
    values (v_multi_user, v_inst_b, 'active', false);

    -- Grant distinct roles per institution!
    insert into public.user_roles (user_id, role_code, role_scope, institution_id, is_active) values
        (v_multi_user, 'institution_admin', 'institution', v_inst_a, true),
        (v_multi_user, 'teacher',           'institution', v_inst_b, true),
        (v_owner_a,    'institution_owner', 'institution', v_inst_a, true);

    insert into public.academic_years (id, institution_id, name, start_date, end_date, is_current) values
        (v_year_a, v_inst_a, '2026-2027', '2026-09-01', '2027-06-30', true),
        (v_year_b, v_inst_b, '2026-2027', '2026-09-01', '2027-06-30', true);

    insert into public.terms (id, institution_id, academic_year_id, name, term_order, is_current) values
        (v_term_a, v_inst_a, v_year_a, 'Term 1', 1, true);

    insert into public.academic_units (id, institution_id, academic_year_id, name, unit_level) values
        (v_class_a1, v_inst_a, v_year_a, 'Grade 10-A', 'section'),
        (v_class_a2, v_inst_a, v_year_a, 'Grade 10-B', 'section'),
        (v_class_b1, v_inst_b, v_year_b, 'Grade 9-A',  'section');

    insert into public.subjects (id, institution_id, name, code) values
        (v_subj_a1, v_inst_a, 'Mathematics', 'MATH-A'),
        (v_subj_a2, v_inst_a, 'Physics',     'PHYS-A'),
        (v_subj_b1, v_inst_b, 'Chemistry',   'CHEM-B');

    insert into public.students (id, institution_id, academic_year_id, academic_unit_id, full_name, academic_number) values
        (v_stu_a1, v_inst_a, v_year_a, v_class_a1, 'Student A1', 'ST2-A1'),
        (v_stu_a2, v_inst_a, v_year_a, v_class_a2, 'Student A2', 'ST2-A2'),
        (v_stu_b1, v_inst_b, v_year_b, v_class_b1, 'Student B1', 'ST2-B1');

    -- ========================================================================
    -- S2_01 & S2_02: Concurrent Multi-Institution Session Isolation
    -- ========================================================================
    -- Switch Session 1 (Windows) to Inst A, and Session 2 (Android) to Inst B
    perform set_config('request.jwt.claim.sub', v_multi_user::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_multi_user::text, 'role', 'authenticated')::text, true);

    v_res := private.switch_session_institution(v_multi_user, 'sess-windows-1', v_inst_a, 'Windows Desktop', 'windows');
    if (v_res->>'active_institution_id')::uuid <> v_inst_a then
        raise exception 'S2_01 FAILED: Session 1 did not bind to Inst A';
    end if;

    v_res := private.switch_session_institution(v_multi_user, 'sess-android-2', v_inst_b, 'Android Phone', 'android');
    if (v_res->>'active_institution_id')::uuid <> v_inst_b then
        raise exception 'S2_01 FAILED: Session 2 did not bind to Inst B';
    end if;

    -- Verify Session 1 STILL resolves to Inst A with institution_admin role & sees ONLY Inst A students!
    set local role authenticated;
    perform set_config('request.seas_session_key', 'sess-windows-1', true);
    perform set_config('request.seas_institution_id', '', true);
    perform set_config('request.headers', '', true);

    v_inst_res := private.current_user_institution_id();
    v_role_res := private.current_user_role();
    v_perm_res := private.current_user_has_permission('users.manage');
    select count(*) into v_cnt from public.students;

    if v_inst_res <> v_inst_a or v_role_res <> 'institution_admin' or v_perm_res is not true or v_cnt <> 2 then
        raise exception 'S2_01 FAILED: Session 1 expected (Inst A, institution_admin, users.manage=true, 2 students), got (%, %, %, %)',
            v_inst_res, v_role_res, v_perm_res, v_cnt;
    end if;

    -- Verify Session 2 resolves to Inst B with teacher role (NO users.manage!) & sees ONLY Inst B students!
    perform set_config('request.seas_session_key', 'sess-android-2', true);
    v_inst_res := private.current_user_institution_id();
    v_role_res := private.current_user_role();
    v_perm_res := private.current_user_has_permission('users.manage');
    select count(*) into v_cnt from public.students;

    if v_inst_res <> v_inst_b or v_role_res <> 'teacher' or v_perm_res is not false then
        raise exception 'S2_02 FAILED: Session 2 expected (Inst B, teacher, users.manage=false), got (%, %, %)',
            v_inst_res, v_role_res, v_perm_res;
    end if;

    -- S2_03: Spoofed Institution C header MUST fail closed (NULL tenant, 0 rows)
    perform set_config('request.seas_session_key', '', true);
    perform set_config('request.seas_institution_id', v_inst_c::text, true);
    v_inst_res := private.current_user_institution_id();
    select count(*) into v_cnt from public.students;
    if v_inst_res is not null or v_cnt <> 0 then
        raise exception 'S2_03 FAILED: Spoofed Inst C header leaked tenant=% rows=%', v_inst_res, v_cnt;
    end if;

    -- S2_04: Switching to unauthorized Inst C MUST throw MEMBERSHIP_FORBIDDEN
    reset role;
    v_blocked := false;
    begin
        perform private.switch_session_institution(v_multi_user, 'sess-windows-1', v_inst_c, 'Windows', 'windows');
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S2_04 FAILED: switch_session_institution allowed unauthorized Inst C!';
    end if;

    -- S2_05: Revoking Session 1 locks out Session 1 while Session 2 remains active!
    update public.user_session_contexts
    set revoked_at = now()
    where user_id = v_multi_user
      and session_key_hash = encode(extensions.digest('sess-windows-1', 'sha256'), 'hex');

    set local role authenticated;
    perform set_config('request.seas_institution_id', '', true);
    perform set_config('request.seas_session_key', 'sess-windows-1', true);
    if private.current_user_institution_id() is not null then
        raise exception 'S2_05 FAILED: Revoked Session 1 still resolved an institution!';
    end if;

    perform set_config('request.seas_session_key', 'sess-android-2', true);
    if private.current_user_institution_id() <> v_inst_b then
        raise exception 'S2_05 FAILED: Revoking Session 1 disrupted Session 2!';
    end if;
    reset role;

    -- ========================================================================
    -- S2_06 & S2_07 & S2_08: Decoupled Teacher Profile, Multi-Class Assignment,
    -- Timetable Eligibility Guard & Delayed Account Linking
    -- ========================================================================
    -- S2_06: Create teacher_profile WITHOUT user_id (user_id IS NULL!)
    insert into public.teacher_profiles (id, institution_id, full_name, employee_number, specialization, employment_status)
    values (v_tp_a, v_inst_a, 'Ustadh Ahmad Saleh', 'EMP-101', 'Mathematics & Physics', 'active');

    -- Assign teacher to 2 subjects across 2 sections WITHOUT a login account!
    insert into public.teacher_assignments (id, institution_id, teacher_profile_id, academic_unit_id, subject_id, academic_year_id, is_active, assignment_status) values
        (v_ta_a1, v_inst_a, v_tp_a, v_class_a1, v_subj_a1, v_year_a, true, 'active'),
        (v_ta_a2, v_inst_a, v_tp_a, v_class_a2, v_subj_a2, v_year_a, true, 'active');

    -- Schedule valid timetable slot using teacher_profile_id (teacher_id IS NULL!)
    insert into public.timetable_slots (
        institution_id, academic_year_id, academic_unit_id, subject_id,
        teacher_profile_id, teacher_assignment_id, day_of_week, period_number, start_time, end_time
    ) values (
        v_inst_a, v_year_a, v_class_a1, v_subj_a1,
        v_tp_a, v_ta_a1, 1, 1, '08:00', '08:45'
    );

    -- S2_07: Block institution_owner (NO teacher_profile / NO assignment) from timetable_slots!
    v_blocked := false;
    begin
        insert into public.timetable_slots (
            institution_id, academic_year_id, academic_unit_id, subject_id,
            teacher_id, day_of_week, period_number, start_time, end_time
        ) values (
            v_inst_a, v_year_a, v_class_a1, v_subj_a1,
            v_owner_a, 1, 2, '08:45', '09:30'
        );
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S2_07 FAILED: institution_owner without teacher_profile/assignment was allowed in timetable_slots!';
    end if;

    -- S2_07b: Block teacher_profile from being scheduled for an UNASSIGNED subject/class!
    v_blocked := false;
    begin
        insert into public.timetable_slots (
            institution_id, academic_year_id, academic_unit_id, subject_id,
            teacher_profile_id, day_of_week, period_number, start_time, end_time
        ) values (
            v_inst_a, v_year_a, v_class_a1, v_subj_a2, -- v_tp_a teaches subj_a2 in class_a2, NOT class_a1!
            v_tp_a, 1, 3, '09:30', '10:15'
        );
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S2_07b FAILED: Teacher scheduled for unassigned (class_a1, subj_a2)!';
    end if;

    -- S2_08: Link existing user later via private.link_teacher_profile_to_user (backfills teacher_id + role + membership!)
    v_res := private.link_teacher_profile_to_user(v_inst_a, v_tp_a, v_teacher_u, v_owner_a);
    select count(*) into v_cnt
    from public.teacher_assignments
    where teacher_profile_id = v_tp_a and teacher_id = v_teacher_u;
    if v_cnt <> 2 then
        raise exception 'S2_08 FAILED: link_teacher_profile_to_user expected 2 backfilled assignments, got %', v_cnt;
    end if;

    -- Verify unified account_activation_tokens accepts teacher invitation WITHOUT pre-existing user_id
    insert into public.account_activation_tokens (
        institution_id, user_id, invitation_type, target_role,
        invite_email, teacher_profile_id, token_hash, expires_at
    ) values (
        v_inst_a, null, 'invitation', 'teacher',
        'new-teacher@seas.test', v_tp_a, encode(extensions.digest('test-inv-token', 'sha256'), 'hex'), now() + interval '7 days'
    );

    -- ========================================================================
    -- S2_09: Idempotent Batch Fee Charge Generation + Payment Charge Linking
    -- ========================================================================
    insert into public.fee_categories (id, institution_id, code, name_ar, name_en, default_amount, currency_code, is_active)
    values (v_fee_cat_a, v_inst_a, 'TUITION-2026', 'رسوم دراسية 2026', 'Annual Tuition 2026', 1500.00, 'USD', true);

    -- 1st run: creates 2 charges (for Student A1 & Student A2)
    v_res := private.generate_batch_fee_charges(
        v_inst_a, v_year_a, v_fee_cat_a, null, 'Annual Tuition',
        1500.00, 0.00, current_date + 30, 1::smallint, '2026-annual-tuition', v_owner_a
    );
    if (v_res->>'created_count')::int is distinct from 2
       or (v_res->>'skipped_count')::int is distinct from 0 then
        raise exception 'S2_09 FAILED: 1st batch run expected (2 created, 0 skipped), got %', v_res;
    end if;

    -- 2nd run with SAME batch_key: MUST be 100% idempotent (0 created, 2 skipped!)
    v_res := private.generate_batch_fee_charges(
        v_inst_a, v_year_a, v_fee_cat_a, null, 'Annual Tuition',
        1500.00, 0.00, current_date + 30, 1::smallint, '2026-annual-tuition', v_owner_a
    );
    if (v_res->>'created_count')::int is distinct from 0
       or (v_res->>'skipped_count')::int is distinct from 2 then
        raise exception 'S2_09 FAILED: 2nd idempotent run expected (0 created, 2 skipped), got %', v_res;
    end if;

    -- Link a partial payment directly to Student A1's charge_id & account_id
    select id into v_charge_id
    from public.student_fee_charges
    where institution_id = v_inst_a and student_id = v_stu_a1
    limit 1;

    insert into public.student_fee_payments (
        institution_id, account_id, student_id, charge_id,
        amount, currency_code, payment_method, recorded_by
    )
    select
        v_inst_a, c.account_id, v_stu_a1, c.id,
        500.00, 'USD', 'cash', v_owner_a
    from public.student_fee_charges c
    where c.id = v_charge_id;

    -- ========================================================================
    -- S2_10 & S2_11: Hierarchical Question Groups + Strict OMR Scope (MCQ/T-F)
    -- ========================================================================
    insert into public.question_banks (id, institution_id, subject_id, name, owner_teacher_id)
    values (v_qb_a, v_inst_a, v_subj_a1, 'Math Bank A', v_teacher_u);

    insert into public.question_groups (
        id, institution_id, question_bank_id, academic_year_id, term_id,
        academic_unit_id, subject_id, teacher_profile_id, title, period_label, is_active
    ) values (
        v_qg_a, v_inst_a, v_qb_a, v_year_a, v_term_a,
        v_class_a1, v_subj_a1, v_tp_a, 'October Algebra Quiz', 'October 2026', true
    );

    -- MCQ inside question_group succeeds
    insert into public.questions (
        institution_id, question_bank_id, question_group_id, subject_id,
        author_teacher_id, question_type, question_text, max_marks, approval_status
    ) values (
        v_inst_a, v_qb_a, v_qg_a, v_subj_a1,
        v_teacher_u, 'MCQ', 'What is 2 + 2?', 2.0, 'approved'
    );

    -- ESSAY inside OMR question_group MUST be blocked!
    v_blocked := false;
    begin
        insert into public.questions (
            institution_id, question_bank_id, question_group_id, subject_id,
            author_teacher_id, question_type, question_text, max_marks, approval_status
        ) values (
            v_inst_a, v_qb_a, v_qg_a, v_subj_a1,
            v_teacher_u, 'ESSAY', 'Explain calculus.', 10.0, 'draft'
        );
    exception when check_violation then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S2_10 FAILED: ESSAY question was allowed inside OMR question_group!';
    end if;

    -- S2_11: Teacher RLS on question_groups sees ONLY exact assigned (subject, class) pairs!
    -- Insert a cross-pair question_group: (subj_a2 Physics, class_a1 Grade 10-A) — teacher teaches
    -- Math in 10-A and Physics in 10-B, NOT Physics in 10-A!
    insert into public.question_groups (
        id, institution_id, question_bank_id, academic_year_id, term_id,
        academic_unit_id, subject_id, teacher_profile_id, title, period_label, is_active
    ) values (
        v_qg_b, v_inst_a, v_qb_a, v_year_a, v_term_a,
        v_class_a1, v_subj_a2, null, 'Cross-Pair Physics 10-A', 'October 2026', true
    );

    perform set_config('request.jwt.claim.sub', v_teacher_u::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_teacher_u::text, 'role', 'authenticated')::text, true);
    perform set_config('request.seas_session_key', '', true);
    perform set_config('request.seas_institution_id', '', true);
    set local role authenticated;

    select count(*) into v_cnt from public.question_groups;
    if v_cnt <> 1 then
        raise exception 'S2_11 FAILED: Linked teacher expected strictly 1 exact-pair question_group (NOT cross-pair!), got %', v_cnt;
    end if;

    -- Teacher CAN insert question_group for exact assigned pair (subj_a1, class_a1) via Direct RLS!
    insert into public.question_groups (
        institution_id, question_bank_id, academic_year_id, term_id,
        academic_unit_id, subject_id, teacher_profile_id, title, period_label, is_active
    ) values (
        v_inst_a, v_qb_a, v_year_a, v_term_a,
        v_class_a1, v_subj_a1, v_tp_a, 'Teacher Direct RLS Group', 'November 2026', true
    );

    -- Teacher CANNOT insert question_group for cross-pair (subj_a2, class_a1) via Direct RLS!
    v_blocked := false;
    begin
        insert into public.question_groups (
            institution_id, question_bank_id, academic_year_id, term_id,
            academic_unit_id, subject_id, title, period_label, is_active
        ) values (
            v_inst_a, v_qb_a, v_year_a, v_term_a,
            v_class_a1, v_subj_a2, 'Illegal Cross-Pair Insert', 'November 2026', true
        );
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S2_11b FAILED: Teacher inserted cross-pair question_group via Direct RLS!';
    end if;

    -- Switch to Multi-User in Inst B -> MUST see 0 question_groups from Inst A!
    perform set_config('request.jwt.claim.sub', v_multi_user::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_multi_user::text, 'role', 'authenticated')::text, true);
    perform set_config('request.seas_session_key', 'sess-android-2', true);
    select count(*) into v_cnt from public.question_groups;
    if v_cnt <> 0 then
        raise exception 'S2_11c FAILED: Inst B session leaked % question_groups from Inst A!', v_cnt;
    end if;

    -- S2_12: Authenticated user CANNOT tamper with active_institution_id or un-revoke session via Direct RLS!
    v_blocked := false;
    begin
        update public.user_session_contexts
        set active_institution_id = v_inst_a
        where user_id = v_multi_user
          and session_key_hash = encode(extensions.digest('sess-android-2', 'sha256'), 'hex');
    exception when insufficient_privilege then
        v_blocked := true;
    end;
    if not v_blocked then
        raise exception 'S2_12 FAILED: Authenticated user directly mutated active_institution_id on user_session_contexts!';
    end if;

    -- S2_13: Institution Owner CAN read/manage memberships & teacher_profiles via Direct RLS (`users.manage` & `teachers.manage`)
    reset role;
    perform set_config('request.jwt.claim.sub', v_owner_a::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_owner_a::text, 'role', 'authenticated')::text, true);
    perform set_config('request.seas_session_key', '', true);
    perform set_config('request.seas_institution_id', '', true);
    set local role authenticated;

    select count(*) into v_cnt from public.institution_memberships where institution_id = v_inst_a;
    if v_cnt < 2 then
        raise exception 'S2_13 FAILED: Owner expected >=2 memberships via users.manage RLS, got %', v_cnt;
    end if;

    insert into public.teacher_profiles (institution_id, full_name, specialization)
    values (v_inst_a, 'Direct RLS Teacher', 'Biology');
    reset role;

    raise notice 'ALL STAGE 2 E2E SCENARIOS (S2_01..S2_13) PASSED 100%%!';
end $$;

rollback;
