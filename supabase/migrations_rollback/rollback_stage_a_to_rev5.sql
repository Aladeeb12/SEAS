-- ============================================================================
-- SEAS OMR — Stage A Complete, Executable, Zero-Omission Rollback Script
-- Reverts Stage A Migrations:
--   - 20261221000002_stage_a_02_rbac_helpers_anti_escalation_and_rls.sql
--   - 20261221000001_stage_a_01_multi_role_rbac_tables_and_seed.sql
-- Back to Exact Rev 5 Baseline (20261217000008_rev5_06_covering_composite_fk_indexes.sql).
--
-- Dependency-Safe Execution Order (Verified for PostgreSQL 17.12):
--   R1-1: Drop Stage A triggers (including bootstrap seal immutability trigger)
--   R1-2: Drop Stage A trigger functions & one-time bootstrap function
--   R1-3: Drop all 11 RLS policies on the 5 new Stage A tables (removes
--         dependencies on private.has_platform_role / private.has_institution_role)
--   R1-4: Restore all 10 modified Rev 5 `private.*` helper functions & exact
--         Rev 5 REVOKE/GRANT ACLs (removes all dependencies on Stage A helpers)
--   R1-5: Restore ALL 80 altered Rev 5 `public.*` RLS policies + ALL 4
--         `storage.objects` RLS policies verbatim (exact Rev 5 expressions)
--   R1-6: Drop all 5 new Stage A helper functions with RESTRICT (proves zero
--         remaining dependencies anywhere in the database!)
--   R2-1: Drop `private.platform_bootstrap_state` + 5 Stage A `public` tables
--         in FK-safe reverse order with RESTRICT (drops all Stage A indexes &
--         updated_at triggers)
--   R2-2: Restore `public.users` index, constraints, roles & columns to exact
--         Rev 5 definition
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- R1-1. Drop All Stage A Triggers (Must precede dropping functions & seal table)
-- ----------------------------------------------------------------------------
drop trigger if exists trg_user_perm_overrides_anti_escalation on public.user_permission_overrides;
drop trigger if exists trg_user_perm_overrides_updated_at on public.user_permission_overrides;
drop trigger if exists trg_sync_user_primary_role on public.user_roles;
drop trigger if exists trg_user_roles_anti_escalation on public.user_roles;
drop trigger if exists trg_user_roles_updated_at on public.user_roles;
drop trigger if exists trg_permissions_updated_at on public.permissions;
drop trigger if exists trg_roles_updated_at on public.roles;
drop trigger if exists trg_users_protect_privileged_columns on public.users;
drop trigger if exists trg_platform_bootstrap_state_immutable on private.platform_bootstrap_state;

-- ----------------------------------------------------------------------------
-- R1-2. Drop Stage A Trigger Functions & One-Time Bootstrap Function
-- ----------------------------------------------------------------------------
drop function if exists private.enforce_user_perm_overrides_anti_escalation() restrict;
drop function if exists private.sync_user_primary_role() restrict;
drop function if exists private.enforce_user_roles_anti_escalation() restrict;
drop function if exists private.enforce_users_privileged_columns() restrict;
drop function if exists private.enforce_platform_bootstrap_immutable() restrict;
drop function if exists private.bootstrap_first_platform_super_admin(uuid, text, text, text) restrict;

-- ----------------------------------------------------------------------------
-- R1-3. Drop All 11 Stage A Policies on New Tables (Removes Helper Dependencies)
-- ----------------------------------------------------------------------------
drop policy if exists "rls_user_perm_overrides_delete" on public.user_permission_overrides;
drop policy if exists "rls_user_perm_overrides_update" on public.user_permission_overrides;
drop policy if exists "rls_user_perm_overrides_insert" on public.user_permission_overrides;
drop policy if exists "rls_user_perm_overrides_select" on public.user_permission_overrides;

drop policy if exists "rls_user_roles_delete" on public.user_roles;
drop policy if exists "rls_user_roles_update" on public.user_roles;
drop policy if exists "rls_user_roles_insert" on public.user_roles;
drop policy if exists "rls_user_roles_select" on public.user_roles;

drop policy if exists "rls_role_permissions_select" on public.role_permissions;
drop policy if exists "rls_permissions_select" on public.permissions;
drop policy if exists "rls_roles_select" on public.roles;

-- ----------------------------------------------------------------------------
-- R1-4. Restore All 10 Exact Rev 5 `private.*` Helper Functions & Exact ACLs
--       (Must precede restoring Rev 5 policies AND dropping Stage A helpers)
-- ----------------------------------------------------------------------------
create or replace function private.current_user_institution_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select institution_id
    from public.users
    where id = (select auth.uid())
      and is_active = true
      and deleted_at is null
    limit 1;
$$;

create or replace function private.current_user_role()
returns text
language sql
stable
security definer
set search_path = ''
as $$
    select role
    from public.users
    where id = (select auth.uid())
      and is_active = true
      and deleted_at is null
    limit 1;
$$;

create or replace function private.is_platform_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists(
        select 1
        from public.users u
        where u.id = (select auth.uid())
          and u.role = 'platform_admin'
          and u.is_active = true
          and u.deleted_at is null
    );
$$;

create or replace function private.current_user_has_permission(p_perm text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists(
        select 1
        from public.users u
        where u.id = (select auth.uid())
          and u.is_active = true
          and u.deleted_at is null
          and (
              u.role in ('platform_admin', 'institution_admin')
              or coalesce((u.permissions ->> p_perm)::boolean, false) = true
          )
    );
$$;

create or replace function private.current_student_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select s.id
    from public.students s
    where s.user_id = (select auth.uid())
      and s.deleted_at is null
    limit 1;
$$;

create or replace function private.guardian_student_ids()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select sg.student_id
    from public.student_guardians sg
    join public.guardians g
      on g.id = sg.guardian_id
     and g.institution_id = sg.institution_id
    where g.user_id = (select auth.uid())
      and g.is_active = true
      and g.deleted_at is null
      and sg.deleted_at is null;
$$;

create or replace function private.guardian_student_ids_with_results()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select sg.student_id
    from public.student_guardians sg
    join public.guardians g
      on g.id = sg.guardian_id
     and g.institution_id = sg.institution_id
    where g.user_id = (select auth.uid())
      and g.is_active = true
      and g.deleted_at is null
      and sg.deleted_at is null
      and sg.can_view_results = true;
$$;

create or replace function private.guardian_student_ids_with_schedule()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select sg.student_id
    from public.student_guardians sg
    join public.guardians g
      on g.id = sg.guardian_id
     and g.institution_id = sg.institution_id
    where g.user_id = (select auth.uid())
      and g.is_active = true
      and g.deleted_at is null
      and sg.deleted_at is null
      and sg.can_view_schedule = true;
$$;

create or replace function private.teacher_assigned_class_ids()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select distinct ta.academic_unit_id
    from public.teacher_assignments ta
    where ta.teacher_id = (select auth.uid())
      and ta.institution_id = (select private.current_user_institution_id())
      and ta.is_active = true
      and ta.deleted_at is null;
$$;

create or replace function private.teacher_assigned_subject_ids()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select distinct ta.subject_id
    from public.teacher_assignments ta
    where ta.teacher_id = (select auth.uid())
      and ta.institution_id = (select private.current_user_institution_id())
      and ta.is_active = true
      and ta.deleted_at is null;
$$;

revoke all on function private.current_user_institution_id() from public, anon, authenticated, service_role;
grant execute on function private.current_user_institution_id() to authenticated;

revoke all on function private.current_user_role() from public, anon, authenticated, service_role;
grant execute on function private.current_user_role() to authenticated;

revoke all on function private.is_platform_admin() from public, anon, authenticated, service_role;
grant execute on function private.is_platform_admin() to authenticated;

revoke all on function private.current_user_has_permission(text) from public, anon, authenticated, service_role;
grant execute on function private.current_user_has_permission(text) to authenticated;

revoke all on function private.current_student_id() from public, anon, authenticated, service_role;
grant execute on function private.current_student_id() to authenticated;

revoke all on function private.guardian_student_ids() from public, anon, authenticated, service_role;
grant execute on function private.guardian_student_ids() to authenticated;

revoke all on function private.guardian_student_ids_with_results() from public, anon, authenticated, service_role;
grant execute on function private.guardian_student_ids_with_results() to authenticated;

revoke all on function private.guardian_student_ids_with_schedule() from public, anon, authenticated, service_role;
grant execute on function private.guardian_student_ids_with_schedule() to authenticated;

revoke all on function private.teacher_assigned_class_ids() from public, anon, authenticated, service_role;
grant execute on function private.teacher_assigned_class_ids() to authenticated;

revoke all on function private.teacher_assigned_subject_ids() from public, anon, authenticated, service_role;
grant execute on function private.teacher_assigned_subject_ids() to authenticated;

-- ----------------------------------------------------------------------------
-- R1-5A. Restore ALL 80 Altered Rev 5 `public.*` RLS Policies Verbatim
--        (Must precede dropping private.has_platform_role / has_institution_role)
-- ----------------------------------------------------------------------------
alter policy "institutions_select_own" on public.institutions
    using (
        (select private.is_platform_admin())
        or id = (select private.current_user_institution_id())
    );

alter policy "rls_institutions_insert" on public.institutions
    with check ((select private.is_platform_admin()));

alter policy "institutions_update_admin" on public.institutions
    using (
        (select private.is_platform_admin())
        or (
            id = (select private.current_user_institution_id())
            and (select private.current_user_role()) = 'institution_admin'
        )
    )
    with check (
        (select private.is_platform_admin())
        or (
            id = (select private.current_user_institution_id())
            and (select private.current_user_role()) = 'institution_admin'
        )
    );

alter policy "rls_subscriptions_select" on public.subscriptions
    using (
        (select private.is_platform_admin())
        or (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_role()) = 'institution_admin'
        )
    );

alter policy "rls_subscriptions_insert" on public.subscriptions
    with check ((select private.is_platform_admin()));

alter policy "rls_subscriptions_update" on public.subscriptions
    using ((select private.is_platform_admin()))
    with check ((select private.is_platform_admin()));

alter policy "users_select_own_tenant" on public.users
    using (
        (select private.is_platform_admin())
        or id = (select auth.uid())
        or (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
        )
    );

alter policy "users_insert_admin" on public.users
    with check (
        (select private.is_platform_admin())
        or (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_role()) = 'institution_admin'
            and role <> 'platform_admin'
        )
    );

alter policy "users_update_self_or_admin" on public.users
    using (
        (select private.is_platform_admin())
        or id = (select auth.uid())
        or (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_role()) = 'institution_admin'
            and role <> 'platform_admin'
        )
    )
    with check (
        (select private.is_platform_admin())
        or (
            id = (select auth.uid())
            and institution_id is not distinct from (select private.current_user_institution_id())
            and role = (select private.current_user_role())
        )
        or (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_role()) = 'institution_admin'
            and role <> 'platform_admin'
        )
    );

alter policy "rls_academic_years_select" on public.academic_years
    using ((select private.is_platform_admin()) or institution_id = (select private.current_user_institution_id()));

alter policy "rls_academic_years_insert" on public.academic_years
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_academic_years_update" on public.academic_years
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_terms_select" on public.terms
    using ((select private.is_platform_admin()) or institution_id = (select private.current_user_institution_id()));

alter policy "rls_terms_insert" on public.terms
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_terms_update" on public.terms
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "academic_units_select_tenant" on public.academic_units
    using ((select private.is_platform_admin()) or institution_id = (select private.current_user_institution_id()));

alter policy "academic_units_insert_tenant" on public.academic_units
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "academic_units_update_tenant" on public.academic_units
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_subjects_select" on public.subjects
    using ((select private.is_platform_admin()) or institution_id = (select private.current_user_institution_id()));

alter policy "rls_subjects_insert" on public.subjects
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_subjects_update" on public.subjects
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "students_select_tenant" on public.students
    using (
        (select private.is_platform_admin())
        or (
            institution_id = (select private.current_user_institution_id())
            and (
                (select private.current_user_role()) in ('institution_admin', 'exam_officer')
                or (
                    (select private.current_user_role()) = 'teacher'
                    and academic_unit_id in (select private.teacher_assigned_class_ids())
                )
                or id = (select private.current_student_id())
                or id in (select private.guardian_student_ids())
            )
        )
    );

alter policy "students_insert_tenant" on public.students
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "students_update_tenant" on public.students
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_guardians_select" on public.guardians
    using (
        (select private.is_platform_admin())
        or (
            institution_id = (select private.current_user_institution_id())
            and (
                (select private.current_user_role()) = 'institution_admin'
                or user_id = (select auth.uid())
            )
        )
    );

alter policy "rls_guardians_insert" on public.guardians
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_guardians_update" on public.guardians
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_student_guardians_select" on public.student_guardians
    using (
        (select private.is_platform_admin())
        or (
            institution_id = (select private.current_user_institution_id())
            and (
                (select private.current_user_role()) = 'institution_admin'
                or student_id = (select private.current_student_id())
                or student_id in (select private.guardian_student_ids())
            )
        )
    );

alter policy "rls_student_guardians_insert" on public.student_guardians
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_student_guardians_update" on public.student_guardians
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_student_guardians_delete" on public.student_guardians
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_teacher_assignments_select" on public.teacher_assignments
    using (
        (select private.is_platform_admin())
        or (
            institution_id = (select private.current_user_institution_id())
            and (
                (select private.current_user_role()) in ('institution_admin', 'exam_officer')
                or teacher_id = (select auth.uid())
            )
        )
    );

alter policy "rls_teacher_assignments_insert" on public.teacher_assignments
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_teacher_assignments_update" on public.teacher_assignments
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_essay_rubrics_select" on public.essay_rubric_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "rls_essay_rubrics_insert" on public.essay_rubric_templates
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_essay_rubrics_update" on public.essay_rubric_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_question_banks_select" on public.question_banks
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (
                (select private.current_user_role()) = 'teacher'
                and (
                    (scope_type = 'private' and owner_teacher_id = (select auth.uid()))
                    or (
                        scope_type = 'shared'
                        and subject_id in (select private.teacher_assigned_subject_ids())
                    )
                )
            )
        )
    );

alter policy "rls_question_banks_insert" on public.question_banks
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (
                (select private.current_user_role()) = 'teacher'
                and scope_type = 'private'
                and owner_teacher_id = (select auth.uid())
                and subject_id in (select private.teacher_assigned_subject_ids())
            )
        )
    );

alter policy "rls_question_banks_update" on public.question_banks
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (scope_type = 'private' and owner_teacher_id = (select auth.uid()))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (scope_type = 'private' and owner_teacher_id = (select auth.uid()))
        )
    );

alter policy "rls_questions_select" on public.questions
    using (
        institution_id = (select private.current_user_institution_id())
        and exists(
            select 1
            from public.question_banks qb
            where qb.id = questions.question_bank_id
              and qb.institution_id = questions.institution_id
              and (
                  (select private.current_user_role()) = 'institution_admin'
                  or (
                      (select private.current_user_role()) = 'teacher'
                      and (
                          (qb.scope_type = 'private' and qb.owner_teacher_id = (select auth.uid()))
                          or (
                              qb.scope_type = 'shared'
                              and qb.subject_id in (select private.teacher_assigned_subject_ids())
                              and (questions.approval_status = 'approved' or questions.author_teacher_id = (select auth.uid()))
                          )
                      )
                  )
              )
        )
    );

alter policy "rls_questions_insert" on public.questions
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (
                (select private.current_user_role()) = 'teacher'
                and author_teacher_id = (select auth.uid())
                and subject_id in (select private.teacher_assigned_subject_ids())
                and approval_status in ('draft', 'submitted')
            )
        )
    );

alter policy "rls_questions_update" on public.questions
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (
                (select private.current_user_role()) = 'teacher'
                and author_teacher_id = (select auth.uid())
                and approval_status in ('draft', 'submitted')
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (
                (select private.current_user_role()) = 'teacher'
                and author_teacher_id = (select auth.uid())
                and approval_status in ('draft', 'submitted')
            )
        )
    );

alter policy "rls_question_options_insert" on public.question_options
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

alter policy "rls_question_options_update" on public.question_options
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

alter policy "rls_paper_templates_select" on public.paper_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "rls_paper_templates_insert" on public.paper_templates
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_paper_templates_update" on public.paper_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_omr_sheet_templates_select" on public.omr_sheet_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "rls_omr_sheet_templates_insert" on public.omr_sheet_templates
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_omr_sheet_templates_update" on public.omr_sheet_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "exams_select_tenant" on public.exams
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_role()) in ('institution_admin', 'exam_officer')
            or (
                (select private.current_user_role()) = 'teacher'
                and (
                    created_by = (select auth.uid())
                    or subject_id in (select private.teacher_assigned_subject_ids())
                )
            )
            or (
                (select private.current_user_role()) in ('student', 'guardian')
                and exists(
                    select 1
                    from public.student_exam_assignments sea
                    where sea.exam_id = exams.id
                      and sea.institution_id = exams.institution_id
                      and (
                          sea.student_id = (select private.current_student_id())
                          or sea.student_id in (select private.guardian_student_ids_with_schedule())
                      )
                )
            )
        )
    );

alter policy "exams_insert_tenant" on public.exams
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (
                (select private.current_user_role()) = 'teacher'
                and exam_mode = 'individual'
                and results_published_at is null
            )
        )
    );

alter policy "exams_update_tenant" on public.exams
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (
                (select private.current_user_role()) = 'teacher'
                and created_by = (select auth.uid())
                and results_published_at is null
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (
                (select private.current_user_role()) = 'teacher'
                and created_by = (select auth.uid())
                and results_published_at is null
            )
        )
    );

alter policy "rls_exam_target_classes_select" on public.exam_target_classes
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "rls_exam_target_classes_insert" on public.exam_target_classes
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

alter policy "rls_exam_versions_select" on public.exam_versions
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "rls_exam_versions_insert" on public.exam_versions
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

alter policy "rls_exam_versions_update" on public.exam_versions
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

alter policy "rls_evq_select" on public.exam_version_questions
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "rls_evq_insert" on public.exam_version_questions
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

alter policy "rls_sea_select" on public.student_exam_assignments
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) in ('institution_admin', 'exam_officer')
            or (
                (select private.current_user_role()) = 'teacher'
                and exists(
                    select 1 from public.students s
                    where s.id = student_exam_assignments.student_id
                      and s.institution_id = student_exam_assignments.institution_id
                      and s.academic_unit_id in (select private.teacher_assigned_class_ids())
                )
            )
            or student_id = (select private.current_student_id())
            or student_id in (select private.guardian_student_ids_with_schedule())
        )
    );

alter policy "rls_sea_insert" on public.student_exam_assignments
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

alter policy "rls_sea_update" on public.student_exam_assignments
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'exam_officer')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'exam_officer')
    );

alter policy "rls_assignment_tokens_select" on public.assignment_tokens
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'exam_officer')
    );

alter policy "rls_omr_jobs_select" on public.omr_processing_jobs
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "rls_omr_jobs_update" on public.omr_processing_jobs
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or operator_user_id = (select auth.uid())
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) = 'institution_admin'
            or operator_user_id = (select auth.uid())
        )
    );

alter policy "rls_student_exam_results_select" on public.student_exam_results
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) in ('institution_admin', 'exam_officer')
            or (
                (select private.current_user_role()) = 'teacher'
                and exists(
                    select 1 from public.students s
                    where s.id = student_exam_results.student_id
                      and s.institution_id = student_exam_results.institution_id
                      and s.academic_unit_id in (select private.teacher_assigned_class_ids())
                )
            )
            or (
                (
                    student_id = (select private.current_student_id())
                    or student_id in (select private.guardian_student_ids_with_results())
                )
                and student_exam_results.approved_attempts_count > 0
                and student_exam_results.is_excluded_from_publish = false
                and exists(
                    select 1 from public.exams e
                    where e.id = student_exam_results.exam_id
                      and e.institution_id = student_exam_results.institution_id
                      and e.results_published_at is not null
                      and e.deleted_at is null
                )
            )
        )
    );

alter policy "rls_answer_sheets_select" on public.answer_sheets
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) in ('institution_admin', 'exam_officer')
            or (
                (select private.current_user_role()) = 'teacher'
                and exists(
                    select 1 from public.students s
                    where s.id = answer_sheets.student_id
                      and s.institution_id = answer_sheets.institution_id
                      and s.academic_unit_id in (select private.teacher_assigned_class_ids())
                )
            )
            or (
                (
                    answer_sheets.student_id = (select private.current_student_id())
                    or answer_sheets.student_id in (select private.guardian_student_ids_with_results())
                )
                and answer_sheets.approval_status = 'approved'
                and answer_sheets.is_excluded_from_scoring = false
                and answer_sheets.deleted_at is null
                and exists(
                    select 1
                    from public.student_exam_results ser
                    join public.exams e
                      on e.id = ser.exam_id
                     and e.institution_id = ser.institution_id
                    where ser.institution_id = answer_sheets.institution_id
                      and ser.exam_id = answer_sheets.exam_id
                      and ser.student_id = answer_sheets.student_id
                      and ser.approved_attempts_count > 0
                      and ser.is_excluded_from_publish = false
                      and e.results_published_at is not null
                      and e.deleted_at is null
                      and (
                          e.student_visible_attempts_mode = 'ALL_APPROVED'
                          or answer_sheets.is_official_result = true
                      )
                )
            )
        )
    );

alter policy "rls_omr_conflicts_select" on public.omr_conflicts_queue
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'exam_officer')
    );

alter policy "rls_announcements_select" on public.announcements
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_role()) = 'institution_admin'
            or (
                is_published = true
                and (
                    audience = 'all'
                    or (audience = 'staff' and (select private.current_user_role()) in ('teacher', 'exam_officer'))
                    or (audience = 'teachers' and (select private.current_user_role()) = 'teacher')
                    or (
                        audience = 'students_guardians'
                        and (select private.current_user_role()) in ('student', 'guardian')
                    )
                )
            )
        )
    );

alter policy "rls_announcements_insert" on public.announcements
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_announcements_update" on public.announcements
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "rls_audit_logs_select" on public.audit_logs
    using (
        (select private.is_platform_admin())
        or (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_role()) = 'institution_admin'
        )
    );

alter policy "submissions_select_tenant" on public.submissions
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "submissions_insert_tenant" on public.submissions
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "submissions_update_tenant" on public.submissions
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "question_bank_select_staff" on public.question_bank
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

alter policy "question_bank_insert_staff" on public.question_bank
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

alter policy "question_bank_update_staff" on public.question_bank
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

-- ----------------------------------------------------------------------------
-- R1-5B. Restore ALL 4 Rev 5 `storage.objects` RLS Policies Verbatim
-- ----------------------------------------------------------------------------
alter policy "exam_sheets_select_tenant" on storage.objects
    using (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

alter policy "exam_sheets_delete_admin" on storage.objects
    using (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (select private.current_user_role()) = 'institution_admin'
    );

alter policy "exam_sheets_insert_tenant" on storage.objects
    with check (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (select private.current_user_has_permission('omr.scan'))
    );

alter policy "exam_sheets_update_tenant" on storage.objects
    using (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (select private.current_user_has_permission('omr.scan'))
    )
    with check (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (select private.current_user_has_permission('omr.scan'))
    );

-- ----------------------------------------------------------------------------
-- R1-6. Drop All 5 New Stage A Helper Functions (RESTRICT proves 0 dependencies)
-- ----------------------------------------------------------------------------
drop function if exists private.user_max_role_rank(uuid) restrict;
drop function if exists private.assert_same_tenant(uuid) restrict;
drop function if exists private.has_institution_role(text[]) restrict;
drop function if exists private.has_platform_role(text[]) restrict;
drop function if exists private.current_user_scope() restrict;

-- ----------------------------------------------------------------------------
-- R2-1. Drop Unexposed Private Seal Table & 5 Stage A Public Tables (FK-Safe)
-- ----------------------------------------------------------------------------
drop table if exists private.platform_bootstrap_state restrict;
drop table if exists public.user_permission_overrides restrict;
drop table if exists public.user_roles restrict;
drop table if exists public.role_permissions restrict;
drop table if exists public.permissions restrict;
drop table if exists public.roles restrict;

-- ----------------------------------------------------------------------------
-- R2-2. Restore `public.users` Index, Constraints, Role Values & Columns
-- ----------------------------------------------------------------------------
drop index if exists public.uq_users_inst_emp_no;

alter table public.users
    drop constraint if exists users_scope_institution_check;

alter table public.users
    drop constraint if exists users_role_check;

-- Safe role normalization if any Stage A users (including role IS NULL) exist prior to rollback
update public.users
set role = 'platform_admin',
    institution_id = null,
    is_active = false
where role is null
  and user_scope = 'platform';

update public.users
set role = 'student',
    is_active = false
where role is null
  and user_scope = 'institution';

update public.users
set role = 'platform_admin',
    institution_id = null
where role in ('platform_super_admin', 'billing_manager', 'support_agent', 'platform_ops_admin');

update public.users
set role = 'institution_admin'
where role in ('institution_owner', 'academic_manager', 'exam_manager');

update public.users
set role = 'exam_officer'
where role in ('omr_operator', 'answer_reviewer', 'results_approver');

alter table public.users
    alter column role set default 'teacher',
    alter column role set not null;

alter table public.users
    add constraint users_role_check
    check (role in ('platform_admin', 'institution_admin', 'teacher', 'exam_officer', 'student', 'guardian'));

alter table public.users
    add constraint users_institution_required_for_non_platform_check
    check (role = 'platform_admin' or institution_id is not null);

alter table public.users
    drop column if exists last_login_at,
    drop column if exists specialization,
    drop column if exists employee_number,
    drop column if exists user_scope;

commit;

-- ============================================================================
-- Post-Rollback Read-Only Verification Queries (Optional Operator Check):
--   1. Expect 33 tables in public:
--      select count(*) from information_schema.tables where table_schema = 'public';
--   2. Expect 0 Stage A tables / functions / triggers remaining:
--      select proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--      where n.nspname = 'private'
--        and proname in ('current_user_scope','has_platform_role','has_institution_role',
--                        'assert_same_tenant','user_max_role_rank',
--                        'bootstrap_first_platform_super_admin');
--   3. Expect exact Rev 5 users constraints & zero Stage A columns:
--      select conname, pg_get_constraintdef(oid) from pg_constraint
--      where conrelid = 'public.users'::regclass and contype = 'c';
--   4. If rolling back via Supabase migration history, delete the two Stage A
--      version rows from `supabase_migrations.schema_migrations` (`20261221000001`,
--      `20261221000002`) after confirming commit succeeds.
-- ============================================================================
