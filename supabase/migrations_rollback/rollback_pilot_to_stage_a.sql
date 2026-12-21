-- ============================================================================
-- SEAS OMR — Rapid School Pilot Complete Rollback to Stage A Baseline
-- Restores EVERY modified policy, constraint, column, role, permission,
-- function, trigger, bucket, and table cleanly back to exact Stage A state.
-- ============================================================================

-- 1. Restore Stage A RLS policies BEFORE dropping Pilot helper functions
alter policy "rls_student_exam_results_select" on public.student_exam_results
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('results.approve'))
            or (select private.current_user_has_permission('results.publish'))
            or (select private.current_user_has_permission('omr.review'))
            or (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('academic.structure.manage'))
            or (
                (select private.has_institution_role(array['teacher']))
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
            (select private.current_user_has_permission('omr.scan'))
            or (select private.current_user_has_permission('omr.review'))
            or (select private.current_user_has_permission('results.approve'))
            or (select private.current_user_has_permission('exams.unified.manage'))
            or (
                (select private.has_institution_role(array['teacher']))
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

alter policy "rls_announcements_select" on public.announcements
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_has_permission('institution.settings.manage'))
            or (
                is_published = true
                and (
                    audience = 'all'
                    or (
                        audience = 'staff'
                        and (select private.has_institution_role(array[
                            'academic_manager',
                            'exam_manager',
                            'teacher',
                            'omr_operator',
                            'answer_reviewer',
                            'results_approver'
                        ]))
                    )
                    or (audience = 'teachers' and (select private.has_institution_role(array['teacher'])))
                    or (audience = 'students_guardians' and (select private.has_institution_role(array['student', 'guardian'])))
                )
            )
        )
    );

-- 2. Drop Pilot tables in reverse dependency order
drop table if exists public.whatsapp_message_logs cascade;
drop table if exists public.whatsapp_recipient_consents cascade;
drop table if exists public.whatsapp_message_templates cascade;
drop table if exists private.whatsapp_credentials cascade;
drop table if exists public.whatsapp_institution_configs cascade;

drop table if exists public.student_result_holds cascade;
drop table if exists public.result_access_policies cascade;

drop table if exists public.student_fee_reversals cascade;
drop table if exists public.student_fee_payments cascade;
drop table if exists public.student_fee_charges cascade;
drop table if exists public.student_fee_accounts cascade;
drop table if exists public.fee_categories cascade;

drop table if exists public.notification_deliveries cascade;
drop table if exists public.notifications cascade;
drop table if exists public.student_notes cascade;
drop table if exists public.announcement_reads cascade;
drop table if exists public.homework_submissions cascade;
drop table if exists public.homework_assignments cascade;
drop table if exists public.attendance_audit_history cascade;
drop table if exists public.lesson_attendance cascade;
drop table if exists public.daily_attendance cascade;
drop table if exists public.attendance_sessions cascade;
drop table if exists public.timetable_slots cascade;
drop table if exists public.account_activation_tokens cascade;

-- 3. Drop Pilot functions
drop function if exists private.audit_student_result_hold();
drop function if exists private.trg_recalc_fee_account_from_child();
drop function if exists private.enforce_tuition_payment_immutability();
drop function if exists private.guard_homework_submission();
drop function if exists private.log_attendance_change();
drop function if exists private.verify_tuition_payment(uuid, uuid, boolean, text);
drop function if exists private.approve_attendance_session(uuid, uuid);
drop function if exists private.recalculate_student_fee_account(uuid);
drop function if exists private.student_result_is_held(uuid, uuid, uuid);
drop function if exists private.current_user_academic_unit_ids();
drop function if exists private.current_user_student_ids();

-- 4. Restore announcements & guardians indexes/columns to Stage A
alter table public.announcements
    drop constraint if exists uq_announcements_institution_id_id,
    drop column if exists expires_at,
    drop column if exists attachment_storage_path,
    drop column if exists priority;

drop index if exists public.uq_guardians_inst_phone;
drop index if exists public.uq_guardians_inst_email;

-- 5. Remove Pilot RBAC additions and restore Stage A `public.users` constraints
delete from public.role_permissions
where role_code = 'accountant'
   or permission_code in (
       'timetable.manage', 'attendance.record', 'attendance.approve',
       'homework.manage', 'homework.grade', 'homework.approve',
       'notes.manage', 'notes.view_sensitive', 'announcements.manage',
       'notifications.manage', 'fees.manage', 'fees.payments.record',
       'fees.payments.approve', 'results.access_policy.manage',
       'integrations.whatsapp.manage'
   );

delete from public.user_roles where role_code = 'accountant';
delete from public.user_permission_overrides
where permission_code in (
    'timetable.manage', 'attendance.record', 'attendance.approve',
    'homework.manage', 'homework.grade', 'homework.approve',
    'notes.manage', 'notes.view_sensitive', 'announcements.manage',
    'notifications.manage', 'fees.manage', 'fees.payments.record',
    'fees.payments.approve', 'results.access_policy.manage',
    'integrations.whatsapp.manage'
);

delete from public.permissions
where code in (
    'timetable.manage', 'attendance.record', 'attendance.approve',
    'homework.manage', 'homework.grade', 'homework.approve',
    'notes.manage', 'notes.view_sensitive', 'announcements.manage',
    'notifications.manage', 'fees.manage', 'fees.payments.record',
    'fees.payments.approve', 'results.access_policy.manage',
    'integrations.whatsapp.manage'
);

delete from public.roles where code = 'accountant';

update public.users set role = null where role = 'accountant';

alter table public.users
    drop column if exists must_change_password;

alter table public.users
    drop constraint if exists users_role_check;

alter table public.users
    add constraint users_role_check check (
        role is null
        or role in (
            'platform_super_admin', 'billing_manager', 'support_agent', 'platform_ops_admin',
            'institution_owner', 'institution_admin', 'academic_manager', 'exam_manager',
            'teacher', 'omr_operator', 'answer_reviewer', 'results_approver',
            'student', 'guardian'
        )
    );

alter table public.users
    drop constraint if exists users_scope_institution_check;

alter table public.users
    add constraint users_scope_institution_check check (
        (
            user_scope = 'platform'
            and institution_id is null
            and (
                role is null
                or role in ('platform_super_admin', 'billing_manager', 'support_agent', 'platform_ops_admin')
            )
        )
        or (
            user_scope = 'institution'
            and institution_id is not null
            and (
                role is null
                or role in (
                    'institution_owner', 'institution_admin', 'academic_manager', 'exam_manager',
                    'teacher', 'omr_operator', 'answer_reviewer', 'results_approver',
                    'student', 'guardian'
                )
            )
        )
    );

-- 6. Remove Pilot storage buckets
delete from storage.buckets
where id in ('homework-uploads', 'fee-receipts', 'announcement-attachments');
