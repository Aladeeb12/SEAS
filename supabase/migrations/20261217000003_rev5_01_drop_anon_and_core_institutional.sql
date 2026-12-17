-- ============================================================================
-- SEAS OMR Enterprise v1.0 (Phase 2 Rev 5) — Migration 01
-- 1. Drop unauthenticated anon SECURITY DEFINER RPC (`S2` fix)
-- 2. Evolve Core Multi-Tenant Institutional Tables with Composite Unique Keys
--    and Strict 6-Role RBAC (`platform_admin`, `institution_admin`, `teacher`,
--    `exam_officer`, `student`, `guardian`) — zero `Learner` terminology
-- 3. Add Subscriptions, Academic Years, Terms, Subjects, Guardians,
--    Student-Guardians (M:N), and Teacher Assignments (explicit relational model)
-- ============================================================================

create extension if not exists "pgcrypto";

-- ----------------------------------------------------------------------------
-- 1. Remove Unauthenticated `anon` Portal Function (`S2` Security Remediation)
-- ----------------------------------------------------------------------------
drop function if exists public.get_learner_portal_results(text, text, text);

-- ----------------------------------------------------------------------------
-- 2. Evolve `public.institutions` + Create `public.subscriptions`
-- ----------------------------------------------------------------------------
alter table public.institutions
    add column if not exists logo_storage_path text,
    add column if not exists primary_color text not null default '#10283F',
    add column if not exists secondary_color text not null default '#1C4963',
    add column if not exists accent_color text not null default '#20B89A',
    add column if not exists default_locale text not null default 'ar'
        check (default_locale in ('ar', 'en')),
    add column if not exists settings jsonb not null default '{}'::jsonb,
    add column if not exists is_active boolean not null default true,
    add column if not exists subscription_status text not null default 'active'
        check (subscription_status in ('trial', 'active', 'grace_period', 'suspended', 'expired'));

create table if not exists public.subscriptions (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    plan_code text not null default 'enterprise_cloud'
        check (plan_code in ('starter_cloud', 'school_cloud', 'enterprise_cloud')),
    status text not null default 'active'
        check (status in ('trial', 'active', 'grace_period', 'suspended', 'expired', 'cancelled')),
    max_students integer not null default 5000 check (max_students > 0),
    max_staff_users integer not null default 200 check (max_staff_users > 0),
    max_devices integer not null default 50 check (max_devices > 0),
    offline_grace_hours integer not null default 72 check (offline_grace_hours >= 0),
    starts_at timestamptz not null default now(),
    expires_at timestamptz,
    features_json jsonb not null default '{"windows_scanner":true,"android_camera":true,"unified_exams":true,"essay_rubrics":true}'::jsonb,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create index if not exists idx_subscriptions_institution_id on public.subscriptions(institution_id);
drop trigger if exists trg_subscriptions_updated_at on public.subscriptions;
create trigger trg_subscriptions_updated_at before update on public.subscriptions
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 3. Evolve `public.users` to Exact 6 Commercial Roles + Composite Unique Key
-- ----------------------------------------------------------------------------
alter table public.users
    alter column institution_id drop not null;

alter table public.users
    drop constraint if exists users_role_check;

alter table public.users
    add constraint users_role_check
    check (role in ('platform_admin', 'institution_admin', 'teacher', 'exam_officer', 'student', 'guardian'));

alter table public.users
    drop constraint if exists users_institution_required_for_non_platform_check;

alter table public.users
    add constraint users_institution_required_for_non_platform_check
    check (role = 'platform_admin' or institution_id is not null);

alter table public.users
    add column if not exists preferred_locale text not null default 'ar'
        check (preferred_locale in ('ar', 'en')),
    add column if not exists phone text;

alter table public.users
    drop constraint if exists uq_users_institution_id_id;
alter table public.users
    add constraint uq_users_institution_id_id unique (institution_id, id);

-- ----------------------------------------------------------------------------
-- 4. Academic Years & Terms
-- ----------------------------------------------------------------------------
create table if not exists public.academic_years (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    name text not null,
    start_date date not null,
    end_date date not null,
    is_current boolean not null default false,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    check (end_date >= start_date),
    unique (institution_id, id),
    unique (institution_id, name)
);

create index if not exists idx_academic_years_institution_id on public.academic_years(institution_id);
drop trigger if exists trg_academic_years_updated_at on public.academic_years;
create trigger trg_academic_years_updated_at before update on public.academic_years
    for each row execute function private.touch_updated_at();

create table if not exists public.terms (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    academic_year_id uuid not null,
    name text not null,
    term_order smallint not null default 1 check (term_order >= 1),
    start_date date,
    end_date date,
    is_current boolean not null default false,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id),
    unique (institution_id, academic_year_id, name),
    foreign key (institution_id, academic_year_id)
        references public.academic_years (institution_id, id) on delete cascade
);

create index if not exists idx_terms_institution_id on public.terms(institution_id);
create index if not exists idx_terms_academic_year_id on public.terms(institution_id, academic_year_id);
drop trigger if exists trg_terms_updated_at on public.terms;
create trigger trg_terms_updated_at before update on public.terms
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 5. Evolve `public.academic_units` (Stages -> Levels -> Classes/Sections)
-- ----------------------------------------------------------------------------
alter table public.academic_units
    add column if not exists academic_year_id uuid,
    add column if not exists code text,
    add column if not exists display_order integer not null default 0;

alter table public.academic_units
    drop constraint if exists academic_units_unit_level_check;
alter table public.academic_units
    add constraint academic_units_unit_level_check
    check (unit_level in ('stage', 'level', 'class', 'section'));

alter table public.academic_units
    drop constraint if exists uq_academic_units_institution_id_id;
alter table public.academic_units
    add constraint uq_academic_units_institution_id_id unique (institution_id, id);

alter table public.academic_units
    drop constraint if exists fk_academic_units_parent_tenant;
alter table public.academic_units
    add constraint fk_academic_units_parent_tenant
    foreign key (institution_id, parent_id)
    references public.academic_units (institution_id, id) on delete cascade;

alter table public.academic_units
    drop constraint if exists fk_academic_units_year_tenant;
alter table public.academic_units
    add constraint fk_academic_units_year_tenant
    foreign key (institution_id, academic_year_id)
    references public.academic_years (institution_id, id) on delete set null;

create index if not exists idx_academic_units_year_tenant on public.academic_units(institution_id, academic_year_id);

-- ----------------------------------------------------------------------------
-- 6. Subjects (`public.subjects`)
-- ----------------------------------------------------------------------------
create table if not exists public.subjects (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    stage_unit_id uuid,
    code text not null,
    name text not null,
    name_en text,
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id),
    unique (institution_id, code),
    foreign key (institution_id, stage_unit_id)
        references public.academic_units (institution_id, id) on delete set null
);

create index if not exists idx_subjects_institution_id on public.subjects(institution_id);
create index if not exists idx_subjects_stage_unit on public.subjects(institution_id, stage_unit_id);
drop trigger if exists trg_subjects_updated_at on public.subjects;
create trigger trg_subjects_updated_at before update on public.subjects
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 7. Evolve `public.students` + Create `public.guardians` & `student_guardians`
-- ----------------------------------------------------------------------------
alter table public.students
    add column if not exists user_id uuid unique references public.users(id) on delete set null,
    add column if not exists seating_number text,
    add column if not exists enrollment_status text not null default 'active'
        check (enrollment_status in ('active', 'archived', 'transferred', 'graduated')),
    add column if not exists qr_identity_code text;

alter table public.students
    drop constraint if exists uq_students_institution_id_id;
alter table public.students
    add constraint uq_students_institution_id_id unique (institution_id, id);

alter table public.students
    drop constraint if exists fk_students_unit_tenant;
alter table public.students
    add constraint fk_students_unit_tenant
    foreign key (institution_id, academic_unit_id)
    references public.academic_units (institution_id, id) on delete set null;

create unique index if not exists uq_students_inst_seating_number
    on public.students(institution_id, seating_number)
    where seating_number is not null and deleted_at is null;

create unique index if not exists uq_students_inst_qr_identity
    on public.students(institution_id, qr_identity_code)
    where qr_identity_code is not null and deleted_at is null;

create index if not exists idx_students_user_id on public.students(user_id);

create table if not exists public.guardians (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    user_id uuid unique references public.users(id) on delete set null,
    full_name text not null,
    phone text,
    email text,
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id)
);

create index if not exists idx_guardians_institution_id on public.guardians(institution_id);
create index if not exists idx_guardians_user_id on public.guardians(user_id);
drop trigger if exists trg_guardians_updated_at on public.guardians;
create trigger trg_guardians_updated_at before update on public.guardians
    for each row execute function private.touch_updated_at();

create table if not exists public.student_guardians (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    student_id uuid not null,
    guardian_id uuid not null,
    relationship_type text not null default 'parent'
        check (relationship_type in ('father', 'mother', 'parent', 'legal_guardian', 'other')),
    can_view_results boolean not null default true,
    can_view_schedule boolean not null default true,
    can_receive_announcements boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, student_id, guardian_id),
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, guardian_id)
        references public.guardians (institution_id, id) on delete cascade
);

create index if not exists idx_student_guardians_student on public.student_guardians(institution_id, student_id);
create index if not exists idx_student_guardians_guardian on public.student_guardians(institution_id, guardian_id);
drop trigger if exists trg_student_guardians_updated_at on public.student_guardians;
create trigger trg_student_guardians_updated_at before update on public.student_guardians
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 8. Teacher Assignments (Explicit Teacher <-> Subject <-> Class <-> Year)
-- ----------------------------------------------------------------------------
create table if not exists public.teacher_assignments (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    teacher_id uuid not null,
    subject_id uuid not null,
    academic_unit_id uuid not null,
    academic_year_id uuid not null,
    term_id uuid,
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, teacher_id, subject_id, academic_unit_id, academic_year_id),
    foreign key (institution_id, teacher_id)
        references public.users (institution_id, id) on delete cascade,
    foreign key (institution_id, subject_id)
        references public.subjects (institution_id, id) on delete cascade,
    foreign key (institution_id, academic_unit_id)
        references public.academic_units (institution_id, id) on delete cascade,
    foreign key (institution_id, academic_year_id)
        references public.academic_years (institution_id, id) on delete cascade,
    foreign key (institution_id, term_id)
        references public.terms (institution_id, id) on delete set null
);

create index if not exists idx_teacher_assignments_teacher on public.teacher_assignments(institution_id, teacher_id);
create index if not exists idx_teacher_assignments_subject on public.teacher_assignments(institution_id, subject_id);
create index if not exists idx_teacher_assignments_class on public.teacher_assignments(institution_id, academic_unit_id);
create index if not exists idx_teacher_assignments_year on public.teacher_assignments(institution_id, academic_year_id);
create index if not exists idx_teacher_assignments_term on public.teacher_assignments(institution_id, term_id);

drop trigger if exists trg_teacher_assignments_updated_at on public.teacher_assignments;
create trigger trg_teacher_assignments_updated_at before update on public.teacher_assignments
    for each row execute function private.touch_updated_at();
