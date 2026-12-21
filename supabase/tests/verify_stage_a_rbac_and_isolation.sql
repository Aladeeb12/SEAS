-- ============================================================================
-- SEAS OMR Commercial SaaS — Stage A Layer-1 SQL Security & RBAC Test Suite
-- Execution Layer: In-Database PostgreSQL RLS & JWT Simulation
--   (`SET LOCAL ROLE authenticated/anon` + `request.jwt.claims` inside a
--    savepoint-rolled-back transaction — leaves ZERO test rows behind).
--
-- IMPORTANT DISTINCTION:
--   - Layer 1 (THIS FILE): Verifies PostgreSQL RLS, triggers, constraints,
--     and `private.*` helpers directly inside the database engine.
--   - Layer 2 (Real HTTP PostgREST / GoTrue Integration Tests): Executed ONLY
--     after explicit migration + test-account approval over live HTTPS
--     (`/auth/v1/token`, `/rest/v1/*`) to verify HTTP status codes (401/403),
--     JWT verification, refresh rotation, and PostgREST schema invisibility.
--
-- Tests Covered (12 Direct-SQL Assertions):
--   SA_01: One-Time Sealed Server-Side Bootstrap (1st ok, 2nd sealed, seal
--          immutable, anon/authenticated permission denied)
--   SA_02: Anti-Self-Escalation on `public.users` (closes RC-5)
--   SA_03: Anti-Escalation on `user_roles` & `user_permission_overrides`
--   SA_04: Single-Tenant-Per-Account & Spoofed `institution_id` Rejection
--   SA_05: Multi-Role Union + Explicit `deny` Override Precedence
--   SA_06: Default Academic Air-Gap Across ALL 4 Platform Roles
--   SA_07: Rev 5 Regression (Role Separation, Teacher Isolation, Zero-Leak Portal)
--   SA_08: Multi-Role Union Exercised Directly Against Rev 5 RLS Policies
--   SA_09: Deactivating Highest Active Role -> Exact Fallback Role Sync & Revocation
--   SA_10: Deleting Last Active Role -> NULL role + ZERO Stale Override/Helper Access
--   SA_11: Cross-Tenant Permission Non-Leakage (Inst-A Owner vs Inst-B Read/Write)
--   SA_12: Platform Roles Receive ZERO Institutional Academic Permissions / Writes
-- ============================================================================

create temp table if not exists pg_temp.stage_a_test_results (
    test_code text primary key,
    passed boolean not null,
    detail text not null
);
truncate pg_temp.stage_a_test_results;

do $$
declare
    -- Platform test users
    v_super_admin uuid := gen_random_uuid();
    v_super_admin_2 uuid := gen_random_uuid();
    v_ops_admin uuid := gen_random_uuid();
    v_billing_mgr uuid := gen_random_uuid();
    v_support_agent uuid := gen_random_uuid();

    -- Institutions A & B
    v_inst_a uuid := gen_random_uuid();
    v_inst_b uuid := gen_random_uuid();

    -- Institution A users
    v_owner_a uuid := gen_random_uuid();
    v_admin_a uuid := gen_random_uuid();
    v_exam_mgr_a uuid := gen_random_uuid();
    v_teacher_1 uuid := gen_random_uuid();
    v_teacher_2 uuid := gen_random_uuid();
    v_omr_op_a uuid := gen_random_uuid();
    v_stu1_uid uuid := gen_random_uuid();
    v_stu2_uid uuid := gen_random_uuid();
    v_stu3_uid uuid := gen_random_uuid();
    v_guard_uid uuid := gen_random_uuid();

    -- Institution B user
    v_owner_b uuid := gen_random_uuid();

    -- Academic fixture IDs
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
    v_exam_a uuid := gen_random_uuid();
    v_ver_a uuid := gen_random_uuid();
    v_asgn_1 uuid := gen_random_uuid();
    v_asgn_2 uuid := gen_random_uuid();
    v_asgn_3 uuid := gen_random_uuid();

    -- Assertion flags & counters
    v_boot_ok boolean := false;
    v_boot_second_blocked boolean := false;
    v_boot_seal_immutable boolean := false;
    v_boot_auth_blocked boolean := false;
    v_boot_anon_blocked boolean := false;

    v_self_role_blocked boolean := false;
    v_self_perm_blocked boolean := false;
    v_self_scope_blocked boolean := false;
    v_self_inst_blocked boolean := false;
    v_self_active_blocked boolean := false;
    v_self_profile_ok boolean := false;

    v_ur_self_blocked boolean := false;
    v_upo_self_blocked boolean := false;
    v_admin_grant_owner_blocked boolean := false;
    v_admin_grant_admin_blocked boolean := false;
    v_admin_revoke_owner_blocked boolean := false;
    v_admin_unheld_perm_blocked boolean := false;
    v_student_combo_blocked boolean := false;
    v_owner_platform_blocked boolean := false;
    v_admin_grant_reviewer_ok boolean := false;
    v_primary_role_synced boolean := false;
    v_owner_grant_admin_ok boolean := false;

    v_cross_inst_visible integer := 0;
    v_assert_same_ok boolean := false;
    v_assert_spoof_blocked boolean := false;
    v_cross_tenant_role_blocked boolean := false;
    v_platform_inst_role_blocked boolean := false;

    v_union_ok boolean := false;
    v_deny_wins boolean := false;

    v_airgap_all_zero boolean := true;
    v_airgap_detail text := '';
    v_plat_uid uuid;
    v_plat_name text;
    v_inst_meta_cnt integer;
    v_acad_leak_cnt integer;
    v_users_leak_cnt integer;

    v_omr_publish_blocked boolean := false;
    v_exam_mgr_publish_blocked boolean := false;
    v_teacher_iso_ok boolean := false;
    v_portal_zero_leak boolean := false;
    v_guardian_iso_ok boolean := false;

    -- SA_08..SA_12 assertion variables
    v_sa08_bank_ok boolean := false;
    v_sa08_job_ok boolean := false;
    v_sa08_sheets_cnt integer := 0;
    v_sa08_other_bank_cnt integer := 0;
    v_sa08_stu_insert_blocked boolean := false;
    v_sa08_job_id uuid := gen_random_uuid();

    v_sa09_promoted_ok boolean := false;
    v_sa09_unified_ok boolean := false;
    v_sa09_fallback_role text;
    v_sa09_fallback_fn_role text;
    v_sa09_unified_blocked boolean := false;
    v_sa09_lower_kept boolean := false;

    v_sa10_null_role boolean := false;
    v_sa10_fn_null boolean := false;
    v_sa10_zero_perms boolean := false;
    v_sa10_zero_rows integer := 0;
    v_sa10_bank_upd_cnt integer := 0;
    v_sa10_job_upd_cnt integer := 0;
    v_sa10_admin_manage_null_ok boolean := false;
    v_sa10_stu_revoked_zero boolean := false;

    v_sa11_read_cnt integer := 0;
    v_sa11_stu_ins_blocked boolean := false;
    v_sa11_exam_ins_blocked boolean := false;
    v_sa11_inst_upd_cnt integer := 0;

    v_sa12_all_zero_perms boolean := true;
    v_sa12_stu_ins_blocked boolean := false;
    v_sa12_exam_ins_blocked boolean := false;
    v_sa12_perm_hit boolean := false;

    v_cnt integer;
    v_synced_role text;
    v_tenant_out uuid;

    -- Results collector (survives savepoint rollback)
    v_codes text[] := array[]::text[];
    v_passed boolean[] := array[]::boolean[];
    v_details text[] := array[]::text[];
    v_i integer;
begin
    begin
        -- --------------------------------------------------------------------
        -- Seed Auth Users
        -- --------------------------------------------------------------------
        insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, created_at, updated_at)
        values
            (v_super_admin,   '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'super@stagea.seas',   'x', now(), now(), now()),
            (v_super_admin_2, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'super2@stagea.seas',  'x', now(), now(), now()),
            (v_ops_admin,     '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'ops@stagea.seas',     'x', now(), now(), now()),
            (v_billing_mgr,   '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'billing@stagea.seas', 'x', now(), now(), now()),
            (v_support_agent, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'support@stagea.seas', 'x', now(), now(), now()),
            (v_owner_a,       '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'owner_a@stagea.seas', 'x', now(), now(), now()),
            (v_admin_a,       '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'admin_a@stagea.seas', 'x', now(), now(), now()),
            (v_exam_mgr_a,    '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'exmgr_a@stagea.seas', 'x', now(), now(), now()),
            (v_teacher_1,     '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 't1_a@stagea.seas',    'x', now(), now(), now()),
            (v_teacher_2,     '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 't2_a@stagea.seas',    'x', now(), now(), now()),
            (v_omr_op_a,      '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'omr_a@stagea.seas',   'x', now(), now(), now()),
            (v_stu1_uid,      '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's1_a@stagea.seas',    'x', now(), now(), now()),
            (v_stu2_uid,      '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's2_a@stagea.seas',    'x', now(), now(), now()),
            (v_stu3_uid,      '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 's3_a@stagea.seas',    'x', now(), now(), now()),
            (v_guard_uid,     '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'g1_a@stagea.seas',    'x', now(), now(), now()),
            (v_owner_b,       '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'owner_b@stagea.seas', 'x', now(), now(), now());

        -- ====================================================================
        -- SA_01: One-Time Sealed Server-Side Bootstrap
        -- ====================================================================
        perform private.bootstrap_first_platform_super_admin(
            v_super_admin, 'SEAS Platform Super Admin', 'super@stagea.seas', 'stage_a_test'
        );
        v_boot_ok := exists(select 1 from private.platform_bootstrap_state where bootstrapped_user_id = v_super_admin)
                     and exists(select 1 from public.audit_logs where action = 'PLATFORM_SUPER_ADMIN_BOOTSTRAPPED' and entity_id = v_super_admin);

        -- Second invocation MUST fail even as privileged role
        begin
            perform private.bootstrap_first_platform_super_admin(
                v_super_admin_2, 'Rogue Second Super Admin', 'super2@stagea.seas', 'rogue_retry'
            );
        exception when insufficient_privilege then
            v_boot_second_blocked := true;
        end;

        -- Seal table UPDATE/DELETE MUST fail
        begin
            delete from private.platform_bootstrap_state;
        exception when insufficient_privilege then
            v_boot_seal_immutable := true;
        end;

        -- Authenticated caller MUST get permission denied
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_super_admin, 'role', 'authenticated')::text);
        set local role authenticated;
        begin
            perform private.bootstrap_first_platform_super_admin(
                v_super_admin_2, 'Auth Caller', 'super2@stagea.seas', 'flutter_attempt'
            );
        exception when insufficient_privilege then
            v_boot_auth_blocked := true;
        end;
        reset role;

        -- Anon caller MUST get permission denied
        set local role anon;
        begin
            perform private.bootstrap_first_platform_super_admin(
                v_super_admin_2, 'Anon Caller', 'super2@stagea.seas', 'anon_attempt'
            );
        exception when insufficient_privilege then
            v_boot_anon_blocked := true;
        end;
        reset role;

        v_codes := array_append(v_codes, 'SA_01_ONE_TIME_SEALED_BOOTSTRAP');
        v_passed := array_append(v_passed, v_boot_ok and v_boot_second_blocked and v_boot_seal_immutable and v_boot_auth_blocked and v_boot_anon_blocked);
        v_details := array_append(v_details, format(
            'first_ok=%s, second_blocked=%s, seal_immutable=%s, auth_blocked=%s, anon_blocked=%s',
            v_boot_ok, v_boot_second_blocked, v_boot_seal_immutable, v_boot_auth_blocked, v_boot_anon_blocked
        ));

        -- --------------------------------------------------------------------
        -- Seed Remaining Platform Staff, Institutions & Institutional Users
        -- --------------------------------------------------------------------
        insert into public.institutions (id, code, name, institution_type)
        values (v_inst_a, 'STAGE_A_INST_1', 'Al-Noor School', 'SCHOOL'),
               (v_inst_b, 'STAGE_A_INST_2', 'Al-Fajr Academy', 'ACADEMY');

        insert into public.users (id, institution_id, user_scope, full_name, email_or_username, role)
        values
            (v_ops_admin,     null,     'platform',    'Platform Ops',    'ops@stagea.seas',     'platform_ops_admin'),
            (v_billing_mgr,   null,     'platform',    'Billing Manager', 'billing@stagea.seas', 'billing_manager'),
            (v_support_agent, null,     'platform',    'Support Agent',   'support@stagea.seas', 'support_agent'),
            (v_owner_a,       v_inst_a, 'institution', 'Owner A',         'owner_a@stagea.seas', 'institution_owner'),
            (v_admin_a,       v_inst_a, 'institution', 'Admin A',         'admin_a@stagea.seas', 'institution_admin'),
            (v_exam_mgr_a,    v_inst_a, 'institution', 'Exam Manager A',  'exmgr_a@stagea.seas', 'exam_manager'),
            (v_teacher_1,     v_inst_a, 'institution', 'Teacher One',     't1_a@stagea.seas',    'teacher'),
            (v_teacher_2,     v_inst_a, 'institution', 'Teacher Two',     't2_a@stagea.seas',    'teacher'),
            (v_omr_op_a,      v_inst_a, 'institution', 'OMR Operator A',  'omr_a@stagea.seas',   'omr_operator'),
            (v_stu1_uid,      v_inst_a, 'institution', 'Student One',     's1_a@stagea.seas',    'student'),
            (v_stu2_uid,      v_inst_a, 'institution', 'Student Two',     's2_a@stagea.seas',    'student'),
            (v_stu3_uid,      v_inst_a, 'institution', 'Student Three',   's3_a@stagea.seas',    'student'),
            (v_guard_uid,     v_inst_a, 'institution', 'Guardian One',    'g1_a@stagea.seas',    'guardian'),
            (v_owner_b,       v_inst_b, 'institution', 'Owner B',         'owner_b@stagea.seas', 'institution_owner');

        insert into public.user_roles (user_id, role_code, role_scope, institution_id, is_active)
        values
            (v_ops_admin,     'platform_ops_admin', 'platform',    null,     true),
            (v_billing_mgr,   'billing_manager',    'platform',    null,     true),
            (v_support_agent, 'support_agent',      'platform',    null,     true),
            (v_owner_a,       'institution_owner',  'institution', v_inst_a, true),
            (v_admin_a,       'institution_admin',  'institution', v_inst_a, true),
            (v_exam_mgr_a,    'exam_manager',       'institution', v_inst_a, true),
            (v_teacher_1,     'teacher',            'institution', v_inst_a, true),
            (v_teacher_2,     'teacher',            'institution', v_inst_a, true),
            (v_omr_op_a,      'omr_operator',       'institution', v_inst_a, true),
            (v_stu1_uid,      'student',            'institution', v_inst_a, true),
            (v_stu2_uid,      'student',            'institution', v_inst_a, true),
            (v_stu3_uid,      'student',            'institution', v_inst_a, true),
            (v_guard_uid,     'guardian',           'institution', v_inst_a, true),
            (v_owner_b,       'institution_owner',  'institution', v_inst_b, true);

        -- ====================================================================
        -- SA_02: Direct-API Anti-Self-Escalation on `public.users` (Closes RC-5)
        -- ====================================================================
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teacher_1, 'role', 'authenticated')::text);
        set local role authenticated;

        begin
            update public.users set role = 'institution_owner' where id = v_teacher_1;
        exception when insufficient_privilege then
            v_self_role_blocked := true;
        end;

        begin
            update public.users set permissions = '{"users.manage": true, "results.publish": true}'::jsonb where id = v_teacher_1;
        exception when insufficient_privilege then
            v_self_perm_blocked := true;
        end;

        begin
            update public.users set user_scope = 'platform', institution_id = null, role = 'platform_super_admin' where id = v_teacher_1;
        exception when insufficient_privilege then
            v_self_scope_blocked := true;
        end;

        begin
            update public.users set institution_id = v_inst_b where id = v_teacher_1;
        exception when insufficient_privilege then
            v_self_inst_blocked := true;
        end;

        begin
            update public.users set is_active = false where id = v_teacher_1;
        exception when insufficient_privilege then
            v_self_active_blocked := true;
        end;

        -- Safe profile update MUST succeed
        update public.users
        set full_name = 'Teacher One Updated', preferred_locale = 'en', last_login_at = now()
        where id = v_teacher_1;
        get diagnostics v_cnt = row_count;
        v_self_profile_ok := (v_cnt = 1);

        reset role;

        v_codes := array_append(v_codes, 'SA_02_USERS_ANTI_SELF_ESCALATION');
        v_passed := array_append(v_passed, v_self_role_blocked and v_self_perm_blocked and v_self_scope_blocked and v_self_inst_blocked and v_self_active_blocked and v_self_profile_ok);
        v_details := array_append(v_details, format(
            'role_blocked=%s, jsonb_perm_blocked=%s, scope_blocked=%s, inst_blocked=%s, active_blocked=%s, safe_profile_ok=%s',
            v_self_role_blocked, v_self_perm_blocked, v_self_scope_blocked, v_self_inst_blocked, v_self_active_blocked, v_self_profile_ok
        ));

        -- ====================================================================
        -- SA_03: Direct-API Anti-Escalation on `user_roles` & `user_permission_overrides`
        -- ====================================================================
        -- 3a. Teacher cannot self-grant role or override
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teacher_1, 'role', 'authenticated')::text);
        set local role authenticated;
        begin
            insert into public.user_roles (user_id, role_code, role_scope, institution_id)
            values (v_teacher_1, 'institution_owner', 'institution', v_inst_a);
        exception when insufficient_privilege then
            v_ur_self_blocked := true;
        end;
        begin
            insert into public.user_permission_overrides (user_id, permission_code, permission_scope, institution_id, effect)
            values (v_teacher_1, 'users.manage', 'institution', v_inst_a, 'allow');
        exception when insufficient_privilege then
            v_upo_self_blocked := true;
        end;
        reset role;

        -- 3b. Institution Admin (rank 90) rank ceiling & unheld permission protection
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_admin_a, 'role', 'authenticated')::text);
        set local role authenticated;

        begin
            insert into public.user_roles (user_id, role_code, role_scope, institution_id)
            values (v_teacher_1, 'institution_owner', 'institution', v_inst_a);
        exception when insufficient_privilege then
            v_admin_grant_owner_blocked := true;
        end;

        begin
            insert into public.user_roles (user_id, role_code, role_scope, institution_id)
            values (v_teacher_1, 'institution_admin', 'institution', v_inst_a);
        exception when insufficient_privilege then
            v_admin_grant_admin_blocked := true;
        end;

        begin
            delete from public.user_roles where user_id = v_owner_a and role_code = 'institution_owner';
        exception when insufficient_privilege then
            v_admin_revoke_owner_blocked := true;
        end;

        begin
            insert into public.user_permission_overrides (user_id, permission_code, permission_scope, institution_id, effect, reason)
            values (v_teacher_1, 'institution.subscription.manage', 'institution', v_inst_a, 'allow', 'Escalation attempt');
        exception when insufficient_privilege then
            v_admin_unheld_perm_blocked := true;
        end;

        begin
            insert into public.user_roles (user_id, role_code, role_scope, institution_id)
            values (v_teacher_1, 'student', 'institution', v_inst_a);
        exception when check_violation then
            v_student_combo_blocked := true;
        end;

        -- Legitimate multi-role assignment: Admin grants answer_reviewer (rank 60) to teacher_1 (rank 50)
        insert into public.user_roles (user_id, role_code, role_scope, institution_id)
        values (v_teacher_1, 'answer_reviewer', 'institution', v_inst_a);
        v_admin_grant_reviewer_ok := true;
        reset role;

        select role into v_synced_role from public.users where id = v_teacher_1;
        v_primary_role_synced := (v_synced_role = 'answer_reviewer');

        -- 3c. Institution Owner (rank 100) cannot grant platform role, CAN grant institution_admin (rank 90)
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_owner_a, 'role', 'authenticated')::text);
        set local role authenticated;
        begin
            insert into public.user_roles (user_id, role_code, role_scope, institution_id)
            values (v_teacher_2, 'platform_super_admin', 'platform', null);
        exception when insufficient_privilege or check_violation then
            v_owner_platform_blocked := true;
        end;

        insert into public.user_roles (user_id, role_code, role_scope, institution_id)
        values (v_teacher_2, 'institution_admin', 'institution', v_inst_a);
        v_owner_grant_admin_ok := true;
        reset role;

        v_codes := array_append(v_codes, 'SA_03_ROLES_AND_OVERRIDES_ANTI_ESCALATION');
        v_passed := array_append(
            v_passed,
            v_ur_self_blocked and v_upo_self_blocked and v_admin_grant_owner_blocked
            and v_admin_grant_admin_blocked and v_admin_revoke_owner_blocked and v_admin_unheld_perm_blocked
            and v_student_combo_blocked and v_owner_platform_blocked and v_admin_grant_reviewer_ok
            and v_primary_role_synced and v_owner_grant_admin_ok
        );
        v_details := array_append(v_details, format(
            'self_ur=%s, self_upo=%s, adm_owner=%s, adm_peer=%s, rev_owner=%s, unheld_perm=%s, stu_mix=%s, own_plat=%s, multi_ok=%s, sync=%s, own_adm_ok=%s',
            v_ur_self_blocked, v_upo_self_blocked, v_admin_grant_owner_blocked,
            v_admin_grant_admin_blocked, v_admin_revoke_owner_blocked, v_admin_unheld_perm_blocked,
            v_student_combo_blocked, v_owner_platform_blocked, v_admin_grant_reviewer_ok,
            v_primary_role_synced, v_owner_grant_admin_ok
        ));

        -- ====================================================================
        -- SA_04: Single-Tenant-Per-Account & Spoofed `institution_id` Rejection
        -- ====================================================================
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_owner_a, 'role', 'authenticated')::text);
        set local role authenticated;
        select (
            (select count(*) from public.institutions where id = v_inst_b) +
            (select count(*) from public.users where institution_id = v_inst_b) +
            (select count(*) from public.user_roles where institution_id = v_inst_b)
        ) into v_cross_inst_visible;

        v_tenant_out := private.assert_same_tenant(v_inst_a);
        v_assert_same_ok := (v_tenant_out = v_inst_a);

        begin
            perform private.assert_same_tenant(v_inst_b);
        exception when insufficient_privilege then
            v_assert_spoof_blocked := true;
        end;
        reset role;

        -- Even service_role cannot assign a second institution's role to Inst-A user
        begin
            insert into public.user_roles (user_id, role_code, role_scope, institution_id)
            values (v_teacher_1, 'teacher', 'institution', v_inst_b);
        exception when check_violation then
            v_cross_tenant_role_blocked := true;
        end;

        begin
            insert into public.user_roles (user_id, role_code, role_scope, institution_id)
            values (v_super_admin, 'institution_owner', 'institution', v_inst_a);
        exception when check_violation then
            v_platform_inst_role_blocked := true;
        end;

        v_codes := array_append(v_codes, 'SA_04_SINGLE_TENANT_AND_SPOOFED_INST_ID');
        v_passed := array_append(
            v_passed,
            v_cross_inst_visible = 0 and v_assert_same_ok and v_assert_spoof_blocked
            and v_cross_tenant_role_blocked and v_platform_inst_role_blocked
        );
        v_details := array_append(v_details, format(
            'cross_visible=%s, same_ok=%s, spoof_blocked=%s, dual_tenant_blocked=%s, plat_inst_blocked=%s',
            v_cross_inst_visible, v_assert_same_ok, v_assert_spoof_blocked,
            v_cross_tenant_role_blocked, v_platform_inst_role_blocked
        ));

        -- ====================================================================
        -- SA_05: Multi-Role Union + Explicit `deny` Override Precedence
        -- ====================================================================
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teacher_1, 'role', 'authenticated')::text);
        set local role authenticated;
        v_union_ok := private.current_user_has_permission('qbank.private.manage') = true
                      and private.current_user_has_permission('omr.review') = true
                      and private.current_user_has_permission('essay.grade') = true
                      and private.current_user_has_permission('results.approve') = false;
        reset role;

        -- Admin explicitly denies `omr.review` for teacher_1
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_admin_a, 'role', 'authenticated')::text);
        set local role authenticated;
        insert into public.user_permission_overrides (user_id, permission_code, permission_scope, institution_id, effect, reason)
        values (v_teacher_1, 'omr.review', 'institution', v_inst_a, 'deny', 'Temporary review hold');
        reset role;

        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teacher_1, 'role', 'authenticated')::text);
        set local role authenticated;
        v_deny_wins := private.current_user_has_permission('omr.review') = false
                       and private.current_user_has_permission('essay.grade') = true;
        reset role;

        v_codes := array_append(v_codes, 'SA_05_MULTI_ROLE_UNION_AND_DENY_OVERRIDE');
        v_passed := array_append(v_passed, v_union_ok and v_deny_wins);
        v_details := array_append(v_details, format('multi_role_union_ok=%s, explicit_deny_overrides_role=%s', v_union_ok, v_deny_wins));

        -- --------------------------------------------------------------------
        -- Seed Academic & Exam Fixtures for SA_06 & SA_07
        -- --------------------------------------------------------------------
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

        insert into public.students (id, institution_id, academic_unit_id, user_id, academic_number, full_name)
        values (v_stu1, v_inst_a, v_class_1, v_stu1_uid, '2026001', 'Student One'),
               (v_stu2, v_inst_a, v_class_1, v_stu2_uid, '2026002', 'Student Two'),
               (v_stu3, v_inst_a, v_class_2, v_stu3_uid, '2026003', 'Student Three');

        insert into public.guardians (id, institution_id, user_id, full_name)
        values (v_guard1, v_inst_a, v_guard_uid, 'Guardian One');

        insert into public.student_guardians (institution_id, student_id, guardian_id, can_view_results, can_view_schedule)
        values (v_inst_a, v_stu1, v_guard1, true, true),
               (v_inst_a, v_stu2, v_guard1, true, true);

        insert into public.question_banks (id, institution_id, scope_type, owner_teacher_id, subject_id, name)
        values (v_bank_t1, v_inst_a, 'private', v_teacher_1, v_subj_math, 'T1 Private Math Bank'),
               (v_bank_t2, v_inst_a, 'private', v_teacher_2, v_subj_sci, 'T2 Private Science Bank');

        insert into public.exams (id, institution_id, academic_year_id, subject_id, created_by, title, subject_name, question_count, total_marks, answer_key, max_attempts, attempt_scoring_policy)
        values (v_exam_a, v_inst_a, v_year_a, v_subj_math, v_exam_mgr_a, 'Midterm Math', 'Mathematics', 10, 100.00, '{}'::jsonb, 2, 'HIGHEST_APPROVED');

        insert into public.exam_versions (id, institution_id, exam_id, version_code, version_total_marks, is_locked)
        values (v_ver_a, v_inst_a, v_exam_a, 'A', 100.00, true);

        insert into public.student_exam_assignments (id, institution_id, exam_id, exam_version_id, student_id, attempt_number)
        values (v_asgn_1, v_inst_a, v_exam_a, v_ver_a, v_stu1, 1),
               (v_asgn_2, v_inst_a, v_exam_a, v_ver_a, v_stu2, 1),
               (v_asgn_3, v_inst_a, v_exam_a, v_ver_a, v_stu3, 1);

        insert into public.answer_sheets (id, institution_id, exam_id, exam_version_id, student_id, attempt_number, assignment_id, idempotency_key, source_type, device_id, device_platform, objective_score, final_score, total_marks, approval_status)
        values
            (gen_random_uuid(), v_inst_a, v_exam_a, v_ver_a, v_stu1, 1, v_asgn_1, gen_random_uuid(), 'windows_scanner_batch', 'WIN-01', 'windows', 85.00, 85.00, 100.00, 'approved'),
            (gen_random_uuid(), v_inst_a, v_exam_a, v_ver_a, v_stu2, 1, v_asgn_2, gen_random_uuid(), 'android_camera_capture', 'AND-01', 'android', 91.00, 91.00, 100.00, 'approved'),
            (gen_random_uuid(), v_inst_a, v_exam_a, v_ver_a, v_stu3, 1, v_asgn_3, gen_random_uuid(), 'windows_scanner_batch', 'WIN-01', 'windows', 77.00, 77.00, 100.00, 'approved');

        perform private.recompute_student_exam_result(v_inst_a, v_exam_a, v_stu1);
        perform private.recompute_student_exam_result(v_inst_a, v_exam_a, v_stu2);
        perform private.recompute_student_exam_result(v_inst_a, v_exam_a, v_stu3);

        -- ====================================================================
        -- SA_06: Default Academic Air-Gap Across ALL 4 Platform Roles
        -- ====================================================================
        for v_plat_uid, v_plat_name in
            select * from (values
                (v_super_admin,   'platform_super_admin'),
                (v_ops_admin,     'platform_ops_admin'),
                (v_billing_mgr,   'billing_manager'),
                (v_support_agent, 'support_agent')
            ) as t(uid, rname)
        loop
            execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_plat_uid, 'role', 'authenticated')::text);
            set local role authenticated;

            select count(*) into v_inst_meta_cnt from public.institutions where id in (v_inst_a, v_inst_b);
            select (
                (select count(*) from public.students) +
                (select count(*) from public.guardians) +
                (select count(*) from public.student_guardians) +
                (select count(*) from public.academic_years) +
                (select count(*) from public.academic_units) +
                (select count(*) from public.subjects) +
                (select count(*) from public.teacher_assignments) +
                (select count(*) from public.question_banks) +
                (select count(*) from public.exams) +
                (select count(*) from public.answer_sheets) +
                (select count(*) from public.student_exam_results)
            ) into v_acad_leak_cnt;

            select count(*) into v_users_leak_cnt from public.users where id <> v_plat_uid and user_scope = 'institution';

            reset role;

            if v_inst_meta_cnt < 2 or v_acad_leak_cnt > 0 then
                v_airgap_all_zero := false;
            end if;
            if v_plat_name in ('billing_manager', 'support_agent') and v_users_leak_cnt > 0 then
                v_airgap_all_zero := false;
            end if;

            v_airgap_detail := v_airgap_detail || format('%s(meta=%s,acad=%s,inst_users=%s) ', v_plat_name, v_inst_meta_cnt, v_acad_leak_cnt, v_users_leak_cnt);
        end loop;

        v_codes := array_append(v_codes, 'SA_06_PLATFORM_ROLES_ACADEMIC_AIRGAP');
        v_passed := array_append(v_passed, v_airgap_all_zero);
        v_details := array_append(v_details, trim(v_airgap_detail));

        -- ====================================================================
        -- SA_07: Rev 5 Regression (Role Separation, Teacher & Portal Isolation)
        -- ====================================================================
        -- 7a. OMR Operator cannot publish exams
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_omr_op_a, 'role', 'authenticated')::text);
        set local role authenticated;
        update public.exams set results_published_at = now() where id = v_exam_a;
        get diagnostics v_cnt = row_count;
        v_omr_publish_blocked := (v_cnt = 0);
        reset role;

        -- 7b. Exam Manager cannot publish exams without `results.publish`
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_exam_mgr_a, 'role', 'authenticated')::text);
        set local role authenticated;
        begin
            update public.exams set results_published_at = now() where id = v_exam_a;
            v_exam_mgr_publish_blocked := false;
        exception when insufficient_privilege then
            v_exam_mgr_publish_blocked := true;
        end;
        reset role;

        -- 7c. Admin legitimately revokes `answer_reviewer` from teacher_1 -> verify primary role syncs back to `teacher`
        --     AND verify pure teacher_1 cannot see teacher_2's private bank OR unassigned Class 2 student S3!
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_admin_a, 'role', 'authenticated')::text);
        set local role authenticated;
        delete from public.user_roles where user_id = v_teacher_1 and role_code = 'answer_reviewer';
        reset role;

        select role into v_synced_role from public.users where id = v_teacher_1;

        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teacher_1, 'role', 'authenticated')::text);
        set local role authenticated;
        select (
            (select count(*) from public.question_banks where id = v_bank_t2) +
            (select count(*) from public.students where id = v_stu3)
        ) into v_cnt;
        v_teacher_iso_ok := (v_synced_role = 'teacher' and v_cnt = 0);
        reset role;

        -- 7d. Publish exam, exclude Student 1 from publish, verify zero-leak for S1 and guardian isolation
        update public.exams set results_published_at = now(), results_published_by = v_owner_a where id = v_exam_a;
        update public.student_exam_results
        set is_excluded_from_publish = true,
            publish_exclusion_reason = 'Committee review',
            publish_excluded_by = v_owner_a,
            publish_excluded_at = now()
        where institution_id = v_inst_a and exam_id = v_exam_a and student_id = v_stu1;

        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_stu1_uid, 'role', 'authenticated')::text);
        set local role authenticated;
        select (
            (select count(*) from public.student_exam_results) +
            (select count(*) from public.answer_sheets) +
            (select count(*) from public.omr_answers) +
            (select count(*) from public.essay_manual_grades)
        ) into v_cnt;
        v_portal_zero_leak := (v_cnt = 0);
        reset role;

        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_guard_uid, 'role', 'authenticated')::text);
        set local role authenticated;
        select count(*) into v_cnt from public.student_exam_results where student_id = v_stu2;
        if v_cnt = 1 then
            select count(*) into v_cnt from public.student_exam_results where student_id in (v_stu1, v_stu3);
            v_guardian_iso_ok := (v_cnt = 0);
        end if;
        reset role;

        v_codes := array_append(v_codes, 'SA_07_REV5_REGRESSION_10_ROLE_ISOLATION');
        v_passed := array_append(v_passed, v_omr_publish_blocked and v_exam_mgr_publish_blocked and v_teacher_iso_ok and v_portal_zero_leak and v_guardian_iso_ok);
        v_details := array_append(v_details, format(
            'omr_pub_blocked=%s, exmgr_pub_blocked=%s, t1_bank_iso=%s, excluded_s1_zero=%s, guardian_iso=%s',
            v_omr_publish_blocked, v_exam_mgr_publish_blocked, v_teacher_iso_ok, v_portal_zero_leak, v_guardian_iso_ok
        ));

        -- ====================================================================
        -- SA_08: Multi-Role Union Exercised Directly Through Rev 5 RLS Policies
        -- ====================================================================
        -- Admin grants `omr_operator` to `teacher_1` -> active roles = [teacher, omr_operator]
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_admin_a, 'role', 'authenticated')::text);
        set local role authenticated;
        insert into public.user_roles (user_id, role_code, role_scope, institution_id)
        values (v_teacher_1, 'omr_operator', 'institution', v_inst_a);
        reset role;

        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teacher_1, 'role', 'authenticated')::text);
        set local role authenticated;

        -- 8a. Teacher capability via Rev 5 RLS: insert own private question bank
        insert into public.question_banks (institution_id, scope_type, owner_teacher_id, subject_id, name)
        values (v_inst_a, 'private', v_teacher_1, v_subj_math, 'T1 Multi-Role Private Bank');
        v_sa08_bank_ok := true;

        -- 8b. OMR Operator capability via Rev 5 RLS: insert OMR processing job & view all Inst-A answer sheets
        insert into public.omr_processing_jobs (id, institution_id, exam_id, operator_user_id, source_type, device_id, device_platform)
        values (v_sa08_job_id, v_inst_a, v_exam_a, v_teacher_1, 'android_camera_capture', 'AND-MULTI-01', 'android');
        v_sa08_job_ok := true;

        select count(*) into v_sa08_sheets_cnt from public.answer_sheets where institution_id = v_inst_a;

        -- 8c. Boundaries still hold: cannot see T2 private bank, cannot insert students
        select count(*) into v_sa08_other_bank_cnt from public.question_banks where id = v_bank_t2;
        begin
            insert into public.students (institution_id, academic_unit_id, academic_number, full_name)
            values (v_inst_a, v_class_1, '2026999', 'Unauthorized Student');
        exception when insufficient_privilege then
            v_sa08_stu_insert_blocked := true;
        end;
        reset role;

        v_codes := array_append(v_codes, 'SA_08_MULTI_ROLE_UNION_IN_REV5_POLICIES');
        v_passed := array_append(
            v_passed,
            v_sa08_bank_ok and v_sa08_job_ok and v_sa08_sheets_cnt = 3
            and v_sa08_other_bank_cnt = 0 and v_sa08_stu_insert_blocked
        );
        v_details := array_append(v_details, format(
            'priv_bank_ok=%s, omr_job_ok=%s, sheets_visible=%s(exp 3), t2_bank=%s(exp 0), stu_insert_blocked=%s',
            v_sa08_bank_ok, v_sa08_job_ok, v_sa08_sheets_cnt, v_sa08_other_bank_cnt, v_sa08_stu_insert_blocked
        ));

        -- ====================================================================
        -- SA_09: Deactivating Highest Active Role -> Fallback Primary Sync
        -- ====================================================================
        -- Admin grants `exam_manager` (rank 70) -> active roles = [exam_manager(70), omr_operator(55), teacher(50)]
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_admin_a, 'role', 'authenticated')::text);
        set local role authenticated;
        insert into public.user_roles (user_id, role_code, role_scope, institution_id)
        values (v_teacher_1, 'exam_manager', 'institution', v_inst_a);
        reset role;

        select role into v_synced_role from public.users where id = v_teacher_1;
        v_sa09_promoted_ok := (v_synced_role = 'exam_manager');

        -- As teacher_1 with active exam_manager, inserting a unified exam succeeds
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teacher_1, 'role', 'authenticated')::text);
        set local role authenticated;
        insert into public.exams (institution_id, academic_year_id, subject_id, created_by, title, subject_name, exam_mode, question_count, total_marks, answer_key)
        values (v_inst_a, v_year_a, v_subj_math, v_teacher_1, 'Unified Exam Before Deactivate', 'Mathematics', 'unified', 10, 100.00, '{}'::jsonb);
        v_sa09_unified_ok := true;
        reset role;

        -- Admin deactivates highest role (`exam_manager`) while `omr_operator` & `teacher` remain active
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_admin_a, 'role', 'authenticated')::text);
        set local role authenticated;
        update public.user_roles
        set is_active = false
        where user_id = v_teacher_1 and role_code = 'exam_manager';
        reset role;

        select role into v_sa09_fallback_role from public.users where id = v_teacher_1;

        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teacher_1, 'role', 'authenticated')::text);
        set local role authenticated;
        v_sa09_fallback_fn_role := private.current_user_role();
        v_sa09_lower_kept := private.current_user_has_permission('omr.scan') = true
                             and private.current_user_has_permission('qbank.private.manage') = true
                             and private.current_user_has_permission('exams.unified.manage') = false;
        begin
            insert into public.exams (institution_id, academic_year_id, subject_id, created_by, title, subject_name, exam_mode, question_count, total_marks, answer_key)
            values (v_inst_a, v_year_a, v_subj_math, v_teacher_1, 'Unauthorized Unified After Deactivate', 'Mathematics', 'unified', 10, 100.00, '{}'::jsonb);
        exception when insufficient_privilege then
            v_sa09_unified_blocked := true;
        end;
        reset role;

        v_codes := array_append(v_codes, 'SA_09_DEACTIVATE_HIGHEST_ROLE_FALLBACK_SYNC');
        v_passed := array_append(
            v_passed,
            v_sa09_promoted_ok and v_sa09_unified_ok
            and v_sa09_fallback_role = 'omr_operator'
            and v_sa09_fallback_fn_role = 'omr_operator'
            and v_sa09_unified_blocked and v_sa09_lower_kept
        );
        v_details := array_append(v_details, format(
            'promoted=%s, unified_before=%s, fallback_users_role=%s, fallback_fn=%s, unified_after_blocked=%s, lower_roles_kept=%s',
            v_sa09_promoted_ok, v_sa09_unified_ok, v_sa09_fallback_role, v_sa09_fallback_fn_role, v_sa09_unified_blocked, v_sa09_lower_kept
        ));

        -- ====================================================================
        -- SA_10: Delete Last Active Role -> NULL Role + Zero Stale Permissions
        -- ====================================================================
        -- Add an explicit `allow` override (`essay.grade`) BEFORE deleting all active roles
        -- to prove stale `allow` overrides CANNOT survive full role revocation!
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_admin_a, 'role', 'authenticated')::text);
        set local role authenticated;
        insert into public.user_permission_overrides (user_id, permission_code, permission_scope, institution_id, effect, reason)
        values (v_teacher_1, 'essay.grade', 'institution', v_inst_a, 'allow', 'Temporary essay permission before revocation');

        delete from public.user_roles where user_id = v_teacher_1;
        reset role;

        select (role is null) into v_sa10_null_role from public.users where id = v_teacher_1;

        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_teacher_1, 'role', 'authenticated')::text);
        set local role authenticated;
        v_sa10_fn_null := (private.current_user_role() is null);
        v_sa10_zero_perms := (
            private.current_user_has_permission('qbank.private.manage') = false
            and private.current_user_has_permission('omr.scan') = false
            and private.current_user_has_permission('essay.grade') = false
        );

        select (
            (select count(*) from public.academic_years) +
            (select count(*) from public.academic_units) +
            (select count(*) from public.subjects) +
            (select count(*) from public.students) +
            (select count(*) from public.question_banks) +
            (select count(*) from public.exams) +
            (select count(*) from public.answer_sheets) +
            (select count(*) from public.student_exam_results)
        ) into v_sa10_zero_rows;

        -- Previously owned private bank and OMR job MUST NOT be updatable once all roles are removed
        update public.question_banks set name = 'Stale Mutated Bank' where id = v_bank_t1;
        get diagnostics v_sa10_bank_upd_cnt = row_count;

        update public.omr_processing_jobs set status = 'completed' where id = v_sa08_job_id;
        get diagnostics v_sa10_job_upd_cnt = row_count;
        reset role;

        -- Admin MUST still be able to manage/deactivate a user whose `role IS NULL` (no NULL <> trap!)
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_admin_a, 'role', 'authenticated')::text);
        set local role authenticated;
        update public.users set is_active = false where id = v_teacher_1;
        get diagnostics v_cnt = row_count;
        v_sa10_admin_manage_null_ok := (v_cnt = 1);

        -- Also revoke Student 2's last active role (`student`) -> verify current_student_id() becomes NULL & 0 rows visible!
        delete from public.user_roles where user_id = v_stu2_uid;
        reset role;

        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_stu2_uid, 'role', 'authenticated')::text);
        set local role authenticated;
        select (
            (select count(*) from public.students) +
            (select count(*) from public.student_exam_results) +
            (select count(*) from public.answer_sheets)
        ) into v_cnt;
        v_sa10_stu_revoked_zero := (private.current_student_id() is null and v_cnt = 0);
        reset role;

        v_codes := array_append(v_codes, 'SA_10_DELETE_LAST_ACTIVE_ROLE_ZERO_STALE_PRIVILEGE');
        v_passed := array_append(
            v_passed,
            v_sa10_null_role and v_sa10_fn_null and v_sa10_zero_perms
            and v_sa10_zero_rows = 0 and v_sa10_bank_upd_cnt = 0 and v_sa10_job_upd_cnt = 0
            and v_sa10_admin_manage_null_ok and v_sa10_stu_revoked_zero
        );
        v_details := array_append(v_details, format(
            'users_role_null=%s, fn_null=%s, zero_perms_incl_override=%s, visible_rows=%s, bank_upd=%s, job_upd=%s, admin_upd_null_ok=%s, stu_revoked_zero=%s',
            v_sa10_null_role, v_sa10_fn_null, v_sa10_zero_perms, v_sa10_zero_rows,
            v_sa10_bank_upd_cnt, v_sa10_job_upd_cnt, v_sa10_admin_manage_null_ok, v_sa10_stu_revoked_zero
        ));

        -- ====================================================================
        -- SA_11: Cross-Tenant Permission Non-Leakage (Inst-A Owner vs Inst-B)
        -- ====================================================================
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_owner_a, 'role', 'authenticated')::text);
        set local role authenticated;

        select (
            (select count(*) from public.institutions where id = v_inst_b) +
            (select count(*) from public.academic_years where institution_id = v_inst_b) +
            (select count(*) from public.academic_units where institution_id = v_inst_b) +
            (select count(*) from public.users where institution_id = v_inst_b) +
            (select count(*) from public.user_roles where institution_id = v_inst_b)
        ) into v_sa11_read_cnt;

        begin
            insert into public.students (institution_id, academic_unit_id, academic_number, full_name)
            values (v_inst_b, v_class_b, 'CROSS-001', 'Cross Tenant Student');
        exception when insufficient_privilege then
            v_sa11_stu_ins_blocked := true;
        end;

        begin
            insert into public.exams (institution_id, academic_year_id, title, subject_name, question_count, total_marks, answer_key)
            values (v_inst_b, v_year_b, 'Cross Tenant Exam', 'Math', 10, 100.00, '{}'::jsonb);
        exception when insufficient_privilege then
            v_sa11_exam_ins_blocked := true;
        end;

        update public.institutions set name = 'Hijacked Inst B' where id = v_inst_b;
        get diagnostics v_sa11_inst_upd_cnt = row_count;
        reset role;

        v_codes := array_append(v_codes, 'SA_11_CROSS_TENANT_PERMISSION_NON_LEAKAGE');
        v_passed := array_append(
            v_passed,
            v_sa11_read_cnt = 0 and v_sa11_stu_ins_blocked
            and v_sa11_exam_ins_blocked and v_sa11_inst_upd_cnt = 0
        );
        v_details := array_append(v_details, format(
            'inst_b_read=%s(exp 0), stu_insert_blocked=%s, exam_insert_blocked=%s, inst_b_upd=%s(exp 0)',
            v_sa11_read_cnt, v_sa11_stu_ins_blocked, v_sa11_exam_ins_blocked, v_sa11_inst_upd_cnt
        ));

        -- ====================================================================
        -- SA_12: Platform Roles Receive ZERO Institutional Academic Permissions
        -- ====================================================================
        for v_plat_uid, v_plat_name in
            select * from (values
                (v_super_admin,   'platform_super_admin'),
                (v_ops_admin,     'platform_ops_admin'),
                (v_billing_mgr,   'billing_manager'),
                (v_support_agent, 'support_agent')
            ) as t(uid, rname)
        loop
            execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_plat_uid, 'role', 'authenticated')::text);
            set local role authenticated;
            v_sa12_perm_hit := (
                private.current_user_institution_id() is not null
                or private.current_user_has_permission('students.manage')
                or private.current_user_has_permission('exams.unified.manage')
                or private.current_user_has_permission('omr.scan')
                or private.current_user_has_permission('omr.review')
                or private.current_user_has_permission('results.approve')
                or private.current_user_has_permission('results.publish')
                or private.current_user_has_permission('qbank.private.manage')
                or private.current_user_has_permission('qbank.shared.approve')
                or private.current_user_has_permission('users.manage')
            );
            if v_sa12_perm_hit then
                v_sa12_all_zero_perms := false;
            end if;
            reset role;
        end loop;

        -- Even platform_super_admin cannot write directly into institutional academic tables
        execute format('set local "request.jwt.claims" = %L', json_build_object('sub', v_super_admin, 'role', 'authenticated')::text);
        set local role authenticated;
        begin
            insert into public.students (institution_id, academic_unit_id, academic_number, full_name)
            values (v_inst_a, v_class_1, 'PLAT-STU-01', 'Platform Injected Student');
        exception when insufficient_privilege then
            v_sa12_stu_ins_blocked := true;
        end;

        begin
            insert into public.exams (institution_id, academic_year_id, subject_id, title, subject_name, question_count, total_marks, answer_key)
            values (v_inst_a, v_year_a, v_subj_math, 'Platform Injected Exam', 'Math', 10, 100.00, '{}'::jsonb);
        exception when insufficient_privilege then
            v_sa12_exam_ins_blocked := true;
        end;
        reset role;

        v_codes := array_append(v_codes, 'SA_12_PLATFORM_ROLES_ZERO_INSTITUTION_PERMISSIONS');
        v_passed := array_append(v_passed, v_sa12_all_zero_perms and v_sa12_stu_ins_blocked and v_sa12_exam_ins_blocked);
        v_details := array_append(v_details, format(
            'all_4_platform_roles_zero_inst_perms=%s, super_admin_stu_ins_blocked=%s, super_admin_exam_ins_blocked=%s',
            v_sa12_all_zero_perms, v_sa12_stu_ins_blocked, v_sa12_exam_ins_blocked
        ));

        -- Cleanly roll back the entire test savepoint so ZERO test rows persist
        raise exception 'ROLLBACK_STAGE_A_TEST_FIXTURE' using errcode = 'P9999';
    exception when sqlstate 'P9999' then
        null;
    end;

    for v_i in 1..array_length(v_codes, 1) loop
        insert into pg_temp.stage_a_test_results (test_code, passed, detail)
        values (v_codes[v_i], v_passed[v_i], v_details[v_i]);
    end loop;
end $$;

select test_code, passed, detail
from pg_temp.stage_a_test_results
order by test_code;
