-- ============================================================================
-- SEAS OMR — Rapid School Pilot Migration 01
-- Scope: Additive School Operations Core on top of Stage A (Multi-Role RBAC)
--   1. RBAC Pilot Extensions: `accountant` role + 15 canonical Pilot permissions
--      + `users.must_change_password` + strict separation of Accountant vs Grades
--   2. Account Activation Tokens (`public.account_activation_tokens`) — SHA-256
--      hashed single-use time-limited institutional activation codes
--   3. Linked Accounts Deduplication Indexes on `public.guardians` (phone/email)
--   4. Timetable Management (`public.timetable_slots`) with teacher & class
--      slot conflict prevention
--   5. Attendance System (`public.attendance_sessions`, `public.daily_attendance`,
--      `public.lesson_attendance`, `public.attendance_audit_history`)
--   6. Homework & Exercises (`public.homework_assignments`,
--      `public.homework_submissions`) — all 4 types, split completion & grading
--      statuses, nullable awarded_score (NEVER auto-0 before grading)
--   7. Enhanced Announcements (`expires_at`, `attachment_storage_path`,
--      `priority`) + Read Receipts (`public.announcement_reads`)
--   8. Student Notes (`public.student_notes`) with privacy levels
--   9. Central Notification Center (`public.notifications`,
--      `public.notification_deliveries`) with deduplication keys
--
-- PostgreSQL Target: 17.12
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. RBAC Pilot Extensions (`accountant` Role + 15 Canonical Pilot Permissions)
-- ----------------------------------------------------------------------------
alter table public.users
    add column if not exists must_change_password boolean not null default false;

alter table public.users
    drop constraint if exists users_role_check;

alter table public.users
    add constraint users_role_check check (
        role is null
        or role in (
            -- 4 Platform Roles
            'platform_super_admin',
            'billing_manager',
            'support_agent',
            'platform_ops_admin',
            -- 11 Institution Roles (2 Admin + 7 Staff incl. accountant + 2 Portal)
            'institution_owner',
            'institution_admin',
            'academic_manager',
            'exam_manager',
            'teacher',
            'omr_operator',
            'answer_reviewer',
            'results_approver',
            'accountant',
            'student',
            'guardian'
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
                    'institution_owner',
                    'institution_admin',
                    'academic_manager',
                    'exam_manager',
                    'teacher',
                    'omr_operator',
                    'answer_reviewer',
                    'results_approver',
                    'accountant',
                    'student',
                    'guardian'
                )
            )
        )
    );

insert into public.roles (code, scope, role_tier, name_ar, name_en, hierarchy_rank, is_system)
values
    ('accountant', 'institution', 'institution_staff', 'محاسب المدرسة', 'School Accountant', 58, true)
on conflict (code) do update set
    scope = excluded.scope,
    role_tier = excluded.role_tier,
    name_ar = excluded.name_ar,
    name_en = excluded.name_en,
    hierarchy_rank = excluded.hierarchy_rank,
    is_system = excluded.is_system;

insert into public.permissions (code, scope, module, description_ar, description_en)
values
    ('timetable.manage',             'institution', 'timetable',      'إدارة الجدول الدراسي والحصص ومنع التعارض', 'Manage school timetable slots and conflict resolution'),
    ('attendance.record',            'institution', 'attendance',     'تسجيل الحضور اليومي وحضور الحصص', 'Record daily and lesson attendance'),
    ('attendance.approve',           'institution', 'attendance',     'اعتماد وإغلاق كشوف الحضور وإرسال تنبيهات الغياب', 'Approve/lock attendance sheets and trigger absence alerts'),
    ('homework.manage',              'institution', 'homework',       'إنشاء وإدارة الواجبات والتمارين بأنواعها الأربعة', 'Create and manage electronic, paper, photo, and practical homework'),
    ('homework.grade',               'institution', 'homework',       'تقييم وتصحيح تسليمات الواجبات للطلاب', 'Grade and review student homework submissions'),
    ('homework.approve',             'institution', 'homework',       'اعتماد درجات الواجبات قبل عرضها للطالب وولي الأمر', 'Approve homework grades before portal release'),
    ('notes.manage',                 'institution', 'notes',          'إضافة وإدارة ملاحظات الطلاب التربوية والسلوكية', 'Create and manage educational and behavioral student notes'),
    ('notes.view_sensitive',         'institution', 'notes',          'الاطلاع على الملاحظات السرية والخاصة بالإدارة', 'View sensitive admin-only student notes'),
    ('announcements.manage',         'institution', 'announcements',  'إنشاء ونشر الإعلانات المدرسية والفصلية', 'Create and publish school and class-scoped announcements'),
    ('notifications.manage',         'institution', 'notifications',  'إدارة وإرسال إشعارات مركز التنبيهات للمؤسسة', 'Manage and dispatch institutional notification center alerts'),
    ('fees.manage',                  'institution', 'tuition_fees',   'إدارة الرسوم الدراسية والخصومات والأقساط وحسابات الطلاب المالية', 'Manage student tuition fee categories, charges, discounts, and accounts'),
    ('fees.payments.record',         'institution', 'tuition_fees',   'تسجيل دفعات الرسوم النقدية والتحويلات البنكية للطلاب', 'Record student cash and bank-transfer tuition payments'),
    ('fees.payments.approve',        'institution', 'tuition_fees',   'اعتماد دفعات الرسوم وإصدار الإيصالات أو عكس الدفعات بتدقيق', 'Verify tuition payments, issue receipts, and record audited reversals'),
    ('results.access_policy.manage', 'institution', 'results_policy', 'إدارة سياسة حجب النتائج الاختيارية والاستثناءات الإدارية', 'Manage optional fee-based result access policy and exemptions'),
    ('integrations.whatsapp.manage', 'institution', 'integrations',   'إعداد تكامل WhatsApp Business Cloud API وقوالب الرسائل', 'Configure official WhatsApp Business Cloud API settings and templates')
on conflict (code) do update set
    scope = excluded.scope,
    module = excluded.module,
    description_ar = excluded.description_ar,
    description_en = excluded.description_en;

-- Grant Pilot permissions per role (Accountant strictly isolated from Exams/OMR/Grades/Result-Hold-Policy!)
insert into public.role_permissions (role_code, permission_code)
values
    -- Institution Owner (all 15)
    ('institution_owner', 'timetable.manage'),
    ('institution_owner', 'attendance.record'),
    ('institution_owner', 'attendance.approve'),
    ('institution_owner', 'homework.manage'),
    ('institution_owner', 'homework.grade'),
    ('institution_owner', 'homework.approve'),
    ('institution_owner', 'notes.manage'),
    ('institution_owner', 'notes.view_sensitive'),
    ('institution_owner', 'announcements.manage'),
    ('institution_owner', 'notifications.manage'),
    ('institution_owner', 'fees.manage'),
    ('institution_owner', 'fees.payments.record'),
    ('institution_owner', 'fees.payments.approve'),
    ('institution_owner', 'results.access_policy.manage'),
    ('institution_owner', 'integrations.whatsapp.manage'),

    -- Institution Admin (all 15)
    ('institution_admin', 'timetable.manage'),
    ('institution_admin', 'attendance.record'),
    ('institution_admin', 'attendance.approve'),
    ('institution_admin', 'homework.manage'),
    ('institution_admin', 'homework.grade'),
    ('institution_admin', 'homework.approve'),
    ('institution_admin', 'notes.manage'),
    ('institution_admin', 'notes.view_sensitive'),
    ('institution_admin', 'announcements.manage'),
    ('institution_admin', 'notifications.manage'),
    ('institution_admin', 'fees.manage'),
    ('institution_admin', 'fees.payments.record'),
    ('institution_admin', 'fees.payments.approve'),
    ('institution_admin', 'results.access_policy.manage'),
    ('institution_admin', 'integrations.whatsapp.manage'),

    -- Academic Manager
    ('academic_manager', 'timetable.manage'),
    ('academic_manager', 'attendance.record'),
    ('academic_manager', 'attendance.approve'),
    ('academic_manager', 'homework.manage'),
    ('academic_manager', 'notes.manage'),
    ('academic_manager', 'notes.view_sensitive'),
    ('academic_manager', 'announcements.manage'),
    ('academic_manager', 'notifications.manage'),

    -- Exam Manager
    ('exam_manager', 'timetable.manage'),
    ('exam_manager', 'announcements.manage'),

    -- Teacher (strictly NO fees or result hold permissions!)
    ('teacher', 'attendance.record'),
    ('teacher', 'attendance.approve'),
    ('teacher', 'homework.manage'),
    ('teacher', 'homework.grade'),
    ('teacher', 'homework.approve'),
    ('teacher', 'notes.manage'),

    -- School Accountant (strictly Tuition Fees + Financial Reports ONLY — ZERO academic grade edit or result hold!)
    ('accountant', 'fees.manage'),
    ('accountant', 'fees.payments.record'),
    ('accountant', 'fees.payments.approve'),
    ('accountant', 'reports.view'),
    ('accountant', 'reports.export')
on conflict (role_code, permission_code) do nothing;

-- ----------------------------------------------------------------------------
-- 2. Guardian Deduplication Indexes (Linked Accounts — Zero Duplicate Guardians)
-- ----------------------------------------------------------------------------
create unique index if not exists uq_guardians_inst_phone
    on public.guardians (institution_id, lower(regexp_replace(phone, '\s+', '', 'g')))
    where phone is not null and trim(phone) <> '' and deleted_at is null;

create unique index if not exists uq_guardians_inst_email
    on public.guardians (institution_id, lower(trim(email)))
    where email is not null and trim(email) <> '' and deleted_at is null;

-- ----------------------------------------------------------------------------
-- 3. Institutional Account Activation Tokens (SHA-256 Hash Only, Single-Use)
-- ----------------------------------------------------------------------------
create table if not exists public.account_activation_tokens (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    user_id uuid not null,
    target_role text not null check (target_role in ('student', 'guardian', 'teacher', 'staff')),
    student_id uuid,
    token_hash text not null unique,
    expires_at timestamptz not null,
    consumed_at timestamptz,
    revoked_at timestamptz,
    created_by uuid,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    check (expires_at > created_at),
    foreign key (institution_id, user_id)
        references public.users (institution_id, id) on delete cascade,
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete set null (student_id),
    foreign key (institution_id, created_by)
        references public.users (institution_id, id) on delete set null (created_by)
);

create index if not exists idx_activation_tokens_inst_user on public.account_activation_tokens(institution_id, user_id);
create index if not exists idx_activation_tokens_student on public.account_activation_tokens(institution_id, student_id);
create index if not exists idx_activation_tokens_created_by on public.account_activation_tokens(institution_id, created_by);

drop trigger if exists trg_activation_tokens_updated_at on public.account_activation_tokens;
create trigger trg_activation_tokens_updated_at before update on public.account_activation_tokens
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 4. Timetable Management (`public.timetable_slots`)
--    Prevents class and teacher double-booking in the same day & period
-- ----------------------------------------------------------------------------
create table if not exists public.timetable_slots (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    academic_year_id uuid not null,
    term_id uuid,
    academic_unit_id uuid not null,
    subject_id uuid not null,
    teacher_id uuid not null,
    day_of_week smallint not null check (day_of_week between 0 and 6),
    period_number smallint not null check (period_number between 1 and 12),
    start_time time not null,
    end_time time not null,
    room_name text,
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    check (end_time > start_time),
    unique (institution_id, id),
    foreign key (institution_id, academic_year_id)
        references public.academic_years (institution_id, id) on delete cascade,
    foreign key (institution_id, term_id)
        references public.terms (institution_id, id) on delete set null (term_id),
    foreign key (institution_id, academic_unit_id)
        references public.academic_units (institution_id, id) on delete cascade,
    foreign key (institution_id, subject_id)
        references public.subjects (institution_id, id) on delete cascade,
    foreign key (institution_id, teacher_id)
        references public.users (institution_id, id) on delete cascade
);

-- Prevent class conflict in the same period
create unique index if not exists uq_timetable_class_slot
    on public.timetable_slots (institution_id, academic_year_id, academic_unit_id, day_of_week, period_number)
    where is_active = true and deleted_at is null;

-- Prevent teacher conflict in the same period across classes
create unique index if not exists uq_timetable_teacher_slot
    on public.timetable_slots (institution_id, academic_year_id, teacher_id, day_of_week, period_number)
    where is_active = true and deleted_at is null;

create index if not exists idx_timetable_inst_unit on public.timetable_slots(institution_id, academic_unit_id, day_of_week);
create index if not exists idx_timetable_inst_teacher on public.timetable_slots(institution_id, teacher_id, day_of_week);
create index if not exists idx_timetable_inst_subject on public.timetable_slots(institution_id, subject_id);
create index if not exists idx_timetable_inst_year_term on public.timetable_slots(institution_id, academic_year_id, term_id);

drop trigger if exists trg_timetable_slots_updated_at on public.timetable_slots;
create trigger trg_timetable_slots_updated_at before update on public.timetable_slots
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 5. Attendance System (Daily Attendance + Lesson Attendance + Audit History)
-- ----------------------------------------------------------------------------
create table if not exists public.attendance_sessions (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    academic_year_id uuid not null,
    academic_unit_id uuid not null,
    attendance_mode text not null check (attendance_mode in ('daily', 'lesson')),
    timetable_slot_id uuid,
    subject_id uuid,
    teacher_id uuid,
    attendance_date date not null,
    approval_status text not null default 'draft' check (approval_status in ('draft', 'approved')),
    recorded_by uuid not null,
    approved_by uuid,
    approved_at timestamptz,
    locked_at timestamptz,
    notes text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    check (
        (attendance_mode = 'daily' and timetable_slot_id is null)
        or (attendance_mode = 'lesson' and timetable_slot_id is not null)
    ),
    unique (institution_id, id),
    foreign key (institution_id, academic_year_id)
        references public.academic_years (institution_id, id) on delete cascade,
    foreign key (institution_id, academic_unit_id)
        references public.academic_units (institution_id, id) on delete cascade,
    foreign key (institution_id, timetable_slot_id)
        references public.timetable_slots (institution_id, id) on delete set null (timetable_slot_id),
    foreign key (institution_id, subject_id)
        references public.subjects (institution_id, id) on delete set null (subject_id),
    foreign key (institution_id, teacher_id)
        references public.users (institution_id, id) on delete set null (teacher_id),
    foreign key (institution_id, recorded_by)
        references public.users (institution_id, id) on delete restrict,
    foreign key (institution_id, approved_by)
        references public.users (institution_id, id) on delete set null (approved_by)
);

create unique index if not exists uq_attendance_sessions_daily
    on public.attendance_sessions (institution_id, academic_unit_id, attendance_date)
    where attendance_mode = 'daily';

create unique index if not exists uq_attendance_sessions_lesson
    on public.attendance_sessions (institution_id, academic_unit_id, timetable_slot_id, attendance_date)
    where attendance_mode = 'lesson' and timetable_slot_id is not null;

create index if not exists idx_att_sessions_inst_date on public.attendance_sessions(institution_id, attendance_date);
create index if not exists idx_att_sessions_year on public.attendance_sessions(institution_id, academic_year_id);
create index if not exists idx_att_sessions_slot on public.attendance_sessions(institution_id, timetable_slot_id);
create index if not exists idx_att_sessions_subject on public.attendance_sessions(institution_id, subject_id);
create index if not exists idx_att_sessions_teacher on public.attendance_sessions(institution_id, teacher_id);
create index if not exists idx_att_sessions_recorded_by on public.attendance_sessions(institution_id, recorded_by);
create index if not exists idx_att_sessions_approved_by on public.attendance_sessions(institution_id, approved_by);

drop trigger if exists trg_attendance_sessions_updated_at on public.attendance_sessions;
create trigger trg_attendance_sessions_updated_at before update on public.attendance_sessions
    for each row execute function private.touch_updated_at();

create table if not exists public.daily_attendance (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    session_id uuid not null,
    student_id uuid not null,
    academic_unit_id uuid not null,
    attendance_date date not null,
    status text not null check (status in ('present', 'absent', 'late', 'excused')),
    reason text,
    recorded_by uuid not null,
    modified_by uuid,
    approval_status text not null default 'draft' check (approval_status in ('draft', 'approved')),
    approved_by uuid,
    approved_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, student_id, attendance_date),
    foreign key (institution_id, session_id)
        references public.attendance_sessions (institution_id, id) on delete cascade,
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, academic_unit_id)
        references public.academic_units (institution_id, id) on delete cascade,
    foreign key (institution_id, recorded_by)
        references public.users (institution_id, id) on delete restrict,
    foreign key (institution_id, modified_by)
        references public.users (institution_id, id) on delete set null (modified_by),
    foreign key (institution_id, approved_by)
        references public.users (institution_id, id) on delete set null (approved_by)
);

create index if not exists idx_daily_att_session on public.daily_attendance(institution_id, session_id);
create index if not exists idx_daily_att_unit_date on public.daily_attendance(institution_id, academic_unit_id, attendance_date);
create index if not exists idx_daily_att_recorded_by on public.daily_attendance(institution_id, recorded_by);
create index if not exists idx_daily_att_modified_by on public.daily_attendance(institution_id, modified_by);
create index if not exists idx_daily_att_approved_by on public.daily_attendance(institution_id, approved_by);

drop trigger if exists trg_daily_attendance_updated_at on public.daily_attendance;
create trigger trg_daily_attendance_updated_at before update on public.daily_attendance
    for each row execute function private.touch_updated_at();

create table if not exists public.lesson_attendance (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    session_id uuid not null,
    timetable_slot_id uuid not null,
    student_id uuid not null,
    academic_unit_id uuid not null,
    subject_id uuid not null,
    teacher_id uuid not null,
    attendance_date date not null,
    status text not null check (status in ('present', 'absent', 'late', 'excused')),
    inherited_from_daily boolean not null default false,
    override_reason text,
    recorded_by uuid not null,
    modified_by uuid,
    approval_status text not null default 'draft' check (approval_status in ('draft', 'approved')),
    approved_by uuid,
    approved_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, student_id, timetable_slot_id, attendance_date),
    foreign key (institution_id, session_id)
        references public.attendance_sessions (institution_id, id) on delete cascade,
    foreign key (institution_id, timetable_slot_id)
        references public.timetable_slots (institution_id, id) on delete cascade,
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, academic_unit_id)
        references public.academic_units (institution_id, id) on delete cascade,
    foreign key (institution_id, subject_id)
        references public.subjects (institution_id, id) on delete cascade,
    foreign key (institution_id, teacher_id)
        references public.users (institution_id, id) on delete restrict,
    foreign key (institution_id, recorded_by)
        references public.users (institution_id, id) on delete restrict,
    foreign key (institution_id, modified_by)
        references public.users (institution_id, id) on delete set null (modified_by),
    foreign key (institution_id, approved_by)
        references public.users (institution_id, id) on delete set null (approved_by)
);

create index if not exists idx_lesson_att_session on public.lesson_attendance(institution_id, session_id);
create index if not exists idx_lesson_att_slot_date on public.lesson_attendance(institution_id, timetable_slot_id, attendance_date);
create index if not exists idx_lesson_att_unit_date on public.lesson_attendance(institution_id, academic_unit_id, attendance_date);
create index if not exists idx_lesson_att_subject on public.lesson_attendance(institution_id, subject_id);
create index if not exists idx_lesson_att_teacher on public.lesson_attendance(institution_id, teacher_id);
create index if not exists idx_lesson_att_recorded_by on public.lesson_attendance(institution_id, recorded_by);
create index if not exists idx_lesson_att_modified_by on public.lesson_attendance(institution_id, modified_by);
create index if not exists idx_lesson_att_approved_by on public.lesson_attendance(institution_id, approved_by);

drop trigger if exists trg_lesson_attendance_updated_at on public.lesson_attendance;
create trigger trg_lesson_attendance_updated_at before update on public.lesson_attendance
    for each row execute function private.touch_updated_at();

create table if not exists public.attendance_audit_history (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    record_scope text not null check (record_scope in ('daily', 'lesson')),
    record_id uuid not null,
    student_id uuid not null,
    old_status text,
    new_status text not null check (new_status in ('present', 'absent', 'late', 'excused')),
    reason text,
    changed_by uuid,
    changed_at timestamptz not null default now(),
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, changed_by)
        references public.users (institution_id, id) on delete set null (changed_by)
);

create index if not exists idx_att_history_inst_record on public.attendance_audit_history(institution_id, record_scope, record_id);
create index if not exists idx_att_history_student on public.attendance_audit_history(institution_id, student_id, changed_at desc);
create index if not exists idx_att_history_changed_by on public.attendance_audit_history(institution_id, changed_by);

-- ----------------------------------------------------------------------------
-- 6. Homework & Exercises (4 Types + Split Completion vs Grading Status)
-- ----------------------------------------------------------------------------
create table if not exists public.homework_assignments (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    academic_year_id uuid not null,
    term_id uuid,
    academic_unit_id uuid not null,
    subject_id uuid not null,
    teacher_id uuid not null,
    title text not null,
    description text,
    homework_type text not null
        check (homework_type in ('electronic', 'paper', 'paper_photo', 'practical_oral')),
    questions_json jsonb not null default '[]'::jsonb,
    max_score numeric(6,2) not null default 10.00 check (max_score > 0),
    due_at timestamptz,
    allow_late_submission boolean not null default true,
    require_grade_approval boolean not null default true,
    is_published boolean not null default true,
    attachment_storage_path text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id),
    foreign key (institution_id, academic_year_id)
        references public.academic_years (institution_id, id) on delete cascade,
    foreign key (institution_id, term_id)
        references public.terms (institution_id, id) on delete set null (term_id),
    foreign key (institution_id, academic_unit_id)
        references public.academic_units (institution_id, id) on delete cascade,
    foreign key (institution_id, subject_id)
        references public.subjects (institution_id, id) on delete cascade,
    foreign key (institution_id, teacher_id)
        references public.users (institution_id, id) on delete restrict
);

create index if not exists idx_hw_inst_unit on public.homework_assignments(institution_id, academic_unit_id, due_at);
create index if not exists idx_hw_inst_subject on public.homework_assignments(institution_id, subject_id);
create index if not exists idx_hw_inst_teacher on public.homework_assignments(institution_id, teacher_id);
create index if not exists idx_hw_inst_year_term on public.homework_assignments(institution_id, academic_year_id, term_id);

drop trigger if exists trg_homework_assignments_updated_at on public.homework_assignments;
create trigger trg_homework_assignments_updated_at before update on public.homework_assignments
    for each row execute function private.touch_updated_at();

create table if not exists public.homework_submissions (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    homework_id uuid not null,
    student_id uuid not null,
    -- Strictly separated Completion Status vs Grading Status
    completion_status text not null default 'not_started'
        check (completion_status in (
            'not_started',
            'in_progress',
            'submitted',
            'late_submission',
            'not_submitted',
            'completed_in_class'
        )),
    grading_status text not null default 'pending_review'
        check (grading_status in (
            'pending_review',
            'needs_revision',
            'graded',
            'approved'
        )),
    answers_json jsonb not null default '{}'::jsonb,
    attachment_storage_path text,
    submitted_at timestamptz,
    -- NULLABLE by design: NEVER auto-assigned 0 before explicit grading!
    awarded_score numeric(6,2) check (awarded_score is null or awarded_score >= 0),
    auto_graded_score numeric(6,2) check (auto_graded_score is null or auto_graded_score >= 0),
    teacher_feedback text,
    graded_by uuid,
    graded_at timestamptz,
    approved_by uuid,
    approved_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, homework_id, student_id),
    foreign key (institution_id, homework_id)
        references public.homework_assignments (institution_id, id) on delete cascade,
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, graded_by)
        references public.users (institution_id, id) on delete set null (graded_by),
    foreign key (institution_id, approved_by)
        references public.users (institution_id, id) on delete set null (approved_by)
);

create index if not exists idx_hw_sub_hw on public.homework_submissions(institution_id, homework_id);
create index if not exists idx_hw_sub_student on public.homework_submissions(institution_id, student_id);
create index if not exists idx_hw_sub_graded_by on public.homework_submissions(institution_id, graded_by);
create index if not exists idx_hw_sub_approved_by on public.homework_submissions(institution_id, approved_by);

drop trigger if exists trg_homework_submissions_updated_at on public.homework_submissions;
create trigger trg_homework_submissions_updated_at before update on public.homework_submissions
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 7. Enhanced Announcements + Read Receipts (`public.announcement_reads`)
-- ----------------------------------------------------------------------------
alter table public.announcements
    add column if not exists expires_at timestamptz,
    add column if not exists attachment_storage_path text,
    add column if not exists priority text not null default 'normal'
        check (priority in ('normal', 'important', 'urgent'));

alter table public.announcements
    drop constraint if exists uq_announcements_institution_id_id;
alter table public.announcements
    add constraint uq_announcements_institution_id_id unique (institution_id, id);

create table if not exists public.announcement_reads (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    announcement_id uuid not null,
    user_id uuid not null,
    read_at timestamptz not null default now(),
    unique (institution_id, announcement_id, user_id),
    foreign key (institution_id, announcement_id)
        references public.announcements (institution_id, id) on delete cascade,
    foreign key (institution_id, user_id)
        references public.users (institution_id, id) on delete cascade
);

create index if not exists idx_ann_reads_user on public.announcement_reads(institution_id, user_id);
create index if not exists idx_ann_reads_ann on public.announcement_reads(institution_id, announcement_id);

-- ----------------------------------------------------------------------------
-- 8. Student Notes (`public.student_notes`) with Strict Privacy Levels
-- ----------------------------------------------------------------------------
create table if not exists public.student_notes (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    student_id uuid not null,
    author_user_id uuid not null,
    note_type text not null default 'educational'
        check (note_type in ('educational', 'behavioral', 'general')),
    privacy_level text not null default 'staff_only'
        check (privacy_level in ('staff_only', 'admin_only', 'guardian_visible', 'student_and_guardian')),
    title text not null,
    body text not null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, author_user_id)
        references public.users (institution_id, id) on delete restrict
);

create index if not exists idx_student_notes_student on public.student_notes(institution_id, student_id, created_at desc);
create index if not exists idx_student_notes_author on public.student_notes(institution_id, author_user_id);

drop trigger if exists trg_student_notes_updated_at on public.student_notes;
create trigger trg_student_notes_updated_at before update on public.student_notes
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 9. Central Notification Center (`notifications` + `notification_deliveries`)
-- ----------------------------------------------------------------------------
create table if not exists public.notifications (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    user_id uuid not null,
    student_id uuid,
    event_type text not null,
    title text not null,
    body text not null,
    deep_link_route text,
    payload_json jsonb not null default '{}'::jsonb,
    dedup_key text,
    is_read boolean not null default false,
    read_at timestamptz,
    created_at timestamptz not null default now(),
    unique (institution_id, id),
    foreign key (institution_id, user_id)
        references public.users (institution_id, id) on delete cascade,
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete set null (student_id)
);

create unique index if not exists uq_notifications_dedup
    on public.notifications (institution_id, user_id, dedup_key)
    where dedup_key is not null;

create index if not exists idx_notifications_user_unread on public.notifications(institution_id, user_id, is_read, created_at desc);
create index if not exists idx_notifications_student on public.notifications(institution_id, student_id);

create table if not exists public.notification_deliveries (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    notification_id uuid not null,
    channel text not null check (channel in ('in_app', 'push_fcm', 'whatsapp', 'sms')),
    recipient_address text,
    status text not null default 'queued'
        check (status in ('queued', 'sent', 'delivered', 'failed', 'skipped')),
    retry_count smallint not null default 0 check (retry_count >= 0),
    last_error text,
    provider_message_id text,
    attempted_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    foreign key (institution_id, notification_id)
        references public.notifications (institution_id, id) on delete cascade
);

create index if not exists idx_notif_deliveries_notif on public.notification_deliveries(institution_id, notification_id);
create index if not exists idx_notif_deliveries_channel_status on public.notification_deliveries(institution_id, channel, status);

drop trigger if exists trg_notification_deliveries_updated_at on public.notification_deliveries;
create trigger trg_notification_deliveries_updated_at before update on public.notification_deliveries
    for each row execute function private.touch_updated_at();
