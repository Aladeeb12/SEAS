-- ============================================================================
-- SEAS OMR Enterprise v1.0 (Phase 2 Rev 5) — Migration 05
-- Hardened Multi-Tenant Row-Level Security (RLS) & Private Storage Policies
-- Rules Enforced:
--   1. RLS enabled on EVERY table in `public` (Zero `anon` access anywhere)
--   2. Strict single policy per (table, command) for `TO authenticated`
--      (ZERO `multiple_permissive_policies` warnings!)
--   3. All auth/helper calls subquery-wrapped `(select ...)` for InitPlan speed
--   4. Exact Rev 5 Section 5 Zero-Leak Student & Guardian RLS on
--      `student_exam_results`, `answer_sheets`, `omr_answers`, `essay_manual_grades`
--   5. Existing policies upgraded in-place via `ALTER POLICY` (zero policy gap)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Enable RLS on Every Table in `public`
-- ----------------------------------------------------------------------------
alter table public.institutions enable row level security;
alter table public.subscriptions enable row level security;
alter table public.users enable row level security;
alter table public.academic_years enable row level security;
alter table public.terms enable row level security;
alter table public.academic_units enable row level security;
alter table public.subjects enable row level security;
alter table public.students enable row level security;
alter table public.guardians enable row level security;
alter table public.student_guardians enable row level security;
alter table public.teacher_assignments enable row level security;
alter table public.essay_rubric_templates enable row level security;
alter table public.question_banks enable row level security;
alter table public.questions enable row level security;
alter table public.question_options enable row level security;
alter table public.paper_templates enable row level security;
alter table public.omr_sheet_templates enable row level security;
alter table public.exams enable row level security;
alter table public.exam_target_classes enable row level security;
alter table public.exam_versions enable row level security;
alter table public.exam_version_questions enable row level security;
alter table public.student_exam_assignments enable row level security;
alter table public.assignment_tokens enable row level security;
alter table public.omr_processing_jobs enable row level security;
alter table public.answer_sheets enable row level security;
alter table public.omr_answers enable row level security;
alter table public.essay_manual_grades enable row level security;
alter table public.omr_conflicts_queue enable row level security;
alter table public.student_exam_results enable row level security;
alter table public.announcements enable row level security;
alter table public.audit_logs enable row level security;
alter table public.submissions enable row level security;
alter table public.question_bank enable row level security;

-- ----------------------------------------------------------------------------
-- 2. Upgrade Existing Table Policies In-Place via `ALTER POLICY` (Zero Gap)
-- ----------------------------------------------------------------------------

-- Institutions
alter policy "institutions_select_own" on public.institutions
    using (
        (select private.is_platform_admin())
        or id = (select private.current_user_institution_id())
    );

create policy "rls_institutions_insert" on public.institutions
    for insert to authenticated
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

-- Users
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

-- Academic Units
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

-- Students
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

-- Exams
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

-- Legacy v3.0/v3.1 tables tightened to staff-only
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
-- 3. New Institutional Table Policies
-- ----------------------------------------------------------------------------

create policy "rls_subscriptions_select" on public.subscriptions
    for select to authenticated
    using (
        (select private.is_platform_admin())
        or (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_role()) = 'institution_admin'
        )
    );

create policy "rls_subscriptions_insert" on public.subscriptions
    for insert to authenticated
    with check ((select private.is_platform_admin()));

create policy "rls_subscriptions_update" on public.subscriptions
    for update to authenticated
    using ((select private.is_platform_admin()))
    with check ((select private.is_platform_admin()));

create policy "rls_academic_years_select" on public.academic_years
    for select to authenticated
    using ((select private.is_platform_admin()) or institution_id = (select private.current_user_institution_id()));

create policy "rls_academic_years_insert" on public.academic_years
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_academic_years_update" on public.academic_years
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_terms_select" on public.terms
    for select to authenticated
    using ((select private.is_platform_admin()) or institution_id = (select private.current_user_institution_id()));

create policy "rls_terms_insert" on public.terms
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_terms_update" on public.terms
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_subjects_select" on public.subjects
    for select to authenticated
    using ((select private.is_platform_admin()) or institution_id = (select private.current_user_institution_id()));

create policy "rls_subjects_insert" on public.subjects
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_subjects_update" on public.subjects
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_guardians_select" on public.guardians
    for select to authenticated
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

create policy "rls_guardians_insert" on public.guardians
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_guardians_update" on public.guardians
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_student_guardians_select" on public.student_guardians
    for select to authenticated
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

create policy "rls_student_guardians_insert" on public.student_guardians
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_student_guardians_update" on public.student_guardians
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_student_guardians_delete" on public.student_guardians
    for delete to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_teacher_assignments_select" on public.teacher_assignments
    for select to authenticated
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

create policy "rls_teacher_assignments_insert" on public.teacher_assignments
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_teacher_assignments_update" on public.teacher_assignments
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

-- ----------------------------------------------------------------------------
-- 4. Question Banks (Private Teacher Isolation vs Shared), Rubrics & Templates
-- ----------------------------------------------------------------------------

create policy "rls_essay_rubrics_select" on public.essay_rubric_templates
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

create policy "rls_essay_rubrics_insert" on public.essay_rubric_templates
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_essay_rubrics_update" on public.essay_rubric_templates
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_question_banks_select" on public.question_banks
    for select to authenticated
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

create policy "rls_question_banks_insert" on public.question_banks
    for insert to authenticated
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

create policy "rls_question_banks_update" on public.question_banks
    for update to authenticated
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

create policy "rls_questions_select" on public.questions
    for select to authenticated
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

create policy "rls_questions_insert" on public.questions
    for insert to authenticated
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

create policy "rls_questions_update" on public.questions
    for update to authenticated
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

create policy "rls_question_options_select" on public.question_options
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and exists(
            select 1 from public.questions q
            where q.id = question_options.question_id
              and q.institution_id = question_options.institution_id
        )
    );

create policy "rls_question_options_insert" on public.question_options
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

create policy "rls_question_options_update" on public.question_options
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

create policy "rls_paper_templates_select" on public.paper_templates
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

create policy "rls_paper_templates_insert" on public.paper_templates
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_paper_templates_update" on public.paper_templates
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_omr_sheet_templates_select" on public.omr_sheet_templates
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

create policy "rls_omr_sheet_templates_insert" on public.omr_sheet_templates
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_omr_sheet_templates_update" on public.omr_sheet_templates
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

-- ----------------------------------------------------------------------------
-- 5. Exam Versions, Assignments, Hashed Tokens, Jobs, Zero-Leak Results & Sheets
-- ----------------------------------------------------------------------------

create policy "rls_exam_target_classes_select" on public.exam_target_classes
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

create policy "rls_exam_target_classes_insert" on public.exam_target_classes
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

create policy "rls_exam_versions_select" on public.exam_versions
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

create policy "rls_exam_versions_insert" on public.exam_versions
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

create policy "rls_exam_versions_update" on public.exam_versions
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

create policy "rls_evq_select" on public.exam_version_questions
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

create policy "rls_evq_insert" on public.exam_version_questions
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

create policy "rls_sea_select" on public.student_exam_assignments
    for select to authenticated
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

create policy "rls_sea_insert" on public.student_exam_assignments
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher')
    );

create policy "rls_sea_update" on public.student_exam_assignments
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'exam_officer')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'exam_officer')
    );

create policy "rls_assignment_tokens_select" on public.assignment_tokens
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'exam_officer')
    );

create policy "rls_omr_jobs_select" on public.omr_processing_jobs
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
    );

create policy "rls_omr_jobs_insert" on public.omr_processing_jobs
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('omr.scan'))
        and operator_user_id = (select auth.uid())
    );

create policy "rls_omr_jobs_update" on public.omr_processing_jobs
    for update to authenticated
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

create policy "rls_student_exam_results_select" on public.student_exam_results
    for select to authenticated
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

create policy "rls_answer_sheets_select" on public.answer_sheets
    for select to authenticated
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

create policy "rls_answer_sheets_insert" on public.answer_sheets
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('omr.scan'))
        and approval_status in ('auto_graded', 'pending_review')
        and is_official_result = false
        and is_excluded_from_scoring = false
    );

create policy "rls_omr_answers_select" on public.omr_answers
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and exists(
            select 1 from public.answer_sheets s
            where s.id = omr_answers.answer_sheet_id
              and s.institution_id = omr_answers.institution_id
        )
    );

create policy "rls_omr_answers_insert" on public.omr_answers
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('omr.scan'))
    );

create policy "rls_essay_grades_select" on public.essay_manual_grades
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and exists(
            select 1 from public.answer_sheets s
            where s.id = essay_manual_grades.answer_sheet_id
              and s.institution_id = essay_manual_grades.institution_id
        )
    );

create policy "rls_omr_conflicts_select" on public.omr_conflicts_queue
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('institution_admin', 'exam_officer')
    );

create policy "rls_announcements_select" on public.announcements
    for select to authenticated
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

create policy "rls_announcements_insert" on public.announcements
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_announcements_update" on public.announcements
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'institution_admin'
    );

create policy "rls_audit_logs_select" on public.audit_logs
    for select to authenticated
    using (
        (select private.is_platform_admin())
        or (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_role()) = 'institution_admin'
        )
    );

-- ----------------------------------------------------------------------------
-- 6. Upgrade Private Storage Bucket Policies In-Place (`S6` Remediation)
-- ----------------------------------------------------------------------------
alter policy "exam_sheets_select_tenant" on storage.objects
    using (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (select private.current_user_role()) in ('institution_admin', 'teacher', 'exam_officer')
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

alter policy "exam_sheets_delete_admin" on storage.objects
    using (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (select private.current_user_role()) = 'institution_admin'
    );
