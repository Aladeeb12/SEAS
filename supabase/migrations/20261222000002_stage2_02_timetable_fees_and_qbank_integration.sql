-- ============================================================================
-- SEAS OMR — Stage 2 Migration 02:
--   1. School Timetable Bell Schedules (`public.timetable_bell_schedules`) +
--      Teacher Eligibility Guard on `public.timetable_slots` (prevents
--      scheduling institution_owner / admin / unassigned users as teachers!)
--   2. Student Academic Year & Idempotent Batch Tuition Fee Charges
--   3. Hierarchical Academic Question Groups (`public.question_groups`) tied
--      to Year, Term/Month Period, Level/Class, Subject, and Teacher Profile
--      (Strictly preserving MCQ & TRUE_FALSE OMR scope + locked ExamVersions!)
--
-- PostgreSQL Target: 17.12
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Configurable School Bell Schedules (`public.timetable_bell_schedules`)
-- ----------------------------------------------------------------------------
create table if not exists public.timetable_bell_schedules (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    academic_year_id uuid not null,
    period_number smallint not null check (period_number between 1 and 12),
    label_ar text not null,
    label_en text not null,
    start_time time not null,
    end_time time not null,
    is_break boolean not null default false,
    display_order smallint not null default 1,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    check (end_time > start_time),
    unique (institution_id, academic_year_id, period_number, is_break),
    foreign key (institution_id, academic_year_id)
        references public.academic_years (institution_id, id) on delete cascade
);

create index if not exists idx_bell_schedules_inst_year
    on public.timetable_bell_schedules(institution_id, academic_year_id, display_order);

drop trigger if exists trg_bell_schedules_updated_at on public.timetable_bell_schedules;
create trigger trg_bell_schedules_updated_at before update on public.timetable_bell_schedules
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 2. Evolve `public.timetable_slots` with `teacher_profile_id` + Eligibility Guard
-- ----------------------------------------------------------------------------
alter table public.timetable_slots
    alter column teacher_id drop not null;

alter table public.timetable_slots
    add column if not exists teacher_profile_id uuid,
    add column if not exists teacher_assignment_id uuid;

do $$
begin
    alter table public.timetable_slots
        add constraint fk_timetable_slots_teacher_profile
        foreign key (institution_id, teacher_profile_id)
        references public.teacher_profiles (institution_id, id) on delete restrict;
exception when duplicate_object then null;
end $$;

alter table public.timetable_slots
    drop constraint if exists timetable_slots_teacher_actor_check;

alter table public.timetable_slots
    add constraint timetable_slots_teacher_actor_check
    check (teacher_id is not null or teacher_profile_id is not null);

-- Prevent teacher_profile double-booking across classes in same day & period
create unique index if not exists uq_timetable_teacher_profile_slot
    on public.timetable_slots (institution_id, academic_year_id, teacher_profile_id, day_of_week, period_number)
    where teacher_profile_id is not null and is_active = true and deleted_at is null;

create index if not exists idx_timetable_slots_teacher_profile
    on public.timetable_slots(institution_id, teacher_profile_id)
    where teacher_profile_id is not null;

-- Eligibility Trigger: when `teacher_profile_id` is provided, verify active
-- teacher_profile AND active teacher_assignment for (subject, unit, year)!
create or replace function private.enforce_timetable_teacher_eligibility()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_prof record;
    v_assign_id uuid;
begin
    if new.teacher_profile_id is not null then
        select id, user_id, employment_status, deleted_at
        into v_prof
        from public.teacher_profiles
        where id = new.teacher_profile_id
          and institution_id = new.institution_id;

        if not found or v_prof.deleted_at is not null or v_prof.employment_status <> 'active' then
            raise exception 'TEACHER_PROFILE_INACTIVE: cannot schedule an inactive or missing teacher profile.'
                using errcode = 'check_violation';
        end if;

        select ta.id
        into v_assign_id
        from public.teacher_assignments ta
        where ta.institution_id = new.institution_id
          and ta.teacher_profile_id = new.teacher_profile_id
          and ta.subject_id = new.subject_id
          and ta.academic_unit_id = new.academic_unit_id
          and ta.academic_year_id = new.academic_year_id
          and ta.is_active = true
          and ta.assignment_status = 'active'
          and ta.deleted_at is null
        limit 1;

        if not found then
            raise exception 'TEACHER_NOT_ASSIGNED_TO_SUBJECT_CLASS: teacher profile (%) is not actively assigned to this subject/class/year.',
                new.teacher_profile_id
                using errcode = 'check_violation';
        end if;

        new.teacher_assignment_id := v_assign_id;
        if new.teacher_id is null and v_prof.user_id is not null then
            new.teacher_id := v_prof.user_id;
        end if;
    elsif new.teacher_id is not null then
        -- Legacy teacher_id path: require an active teaching assignment in this institution
        -- (blocks institution_owner / institution_admin / non-teachers while preserving Pilot double-booking tests!)
        if not exists (
            select 1
            from public.teacher_assignments ta
            where ta.institution_id = new.institution_id
              and ta.teacher_id = new.teacher_id
              and ta.is_active = true
              and ta.assignment_status = 'active'
              and ta.deleted_at is null
        ) then
            raise exception 'TEACHER_NOT_ELIGIBLE_FOR_TIMETABLE: user (%) has no active teaching assignment in this institution.',
                new.teacher_id
                using errcode = 'check_violation';
        end if;
    end if;

    return new;
end;
$$;

revoke all on function private.enforce_timetable_teacher_eligibility() from public, anon, authenticated;

drop trigger if exists trg_timetable_slots_teacher_eligibility on public.timetable_slots;
create trigger trg_timetable_slots_teacher_eligibility
    before insert or update on public.timetable_slots
    for each row execute function private.enforce_timetable_teacher_eligibility();

-- ----------------------------------------------------------------------------
-- 3. Student Academic Year + Idempotent Batch Tuition Fee Charges & Payment Link
-- ----------------------------------------------------------------------------
alter table public.students
    add column if not exists academic_year_id uuid;

do $$
begin
    alter table public.students
        add constraint fk_students_academic_year_tenant
        foreign key (institution_id, academic_year_id)
        references public.academic_years (institution_id, id) on delete set null (academic_year_id);
exception when duplicate_object then null;
end $$;

create index if not exists idx_students_academic_year
    on public.students(institution_id, academic_year_id)
    where academic_year_id is not null;

alter table public.student_fee_charges
    add column if not exists idempotency_key text,
    add column if not exists target_scope text not null default 'student'
        check (target_scope in ('student', 'section', 'class', 'level', 'all')),
    add column if not exists target_academic_unit_id uuid;

alter table public.student_fee_charges
    drop constraint if exists uq_student_fee_charges_inst_id;
alter table public.student_fee_charges
    add constraint uq_student_fee_charges_inst_id unique (institution_id, id);

create unique index if not exists uq_fee_charges_inst_idempotency
    on public.student_fee_charges(institution_id, idempotency_key)
    where idempotency_key is not null and deleted_at is null;

alter table public.student_fee_payments
    add column if not exists charge_id uuid;

do $$
begin
    alter table public.student_fee_payments
        add constraint fk_fee_payments_charge_tenant
        foreign key (institution_id, charge_id)
        references public.student_fee_charges (institution_id, id) on delete set null (charge_id);
exception when duplicate_object then null;
end $$;

create index if not exists idx_fee_payments_charge
    on public.student_fee_payments(institution_id, charge_id)
    where charge_id is not null;

-- ----------------------------------------------------------------------------
-- 4. Hierarchical Question Groups (`public.question_groups`) & OMR Type Guard
--    Connects Question Bank to Year, Term/Month Period, Class/Level, Subject,
--    and Teacher Profile while preserving MCQ & TRUE_FALSE OMR scope!
-- ----------------------------------------------------------------------------
create table if not exists public.question_groups (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    question_bank_id uuid not null,
    academic_year_id uuid not null,
    term_id uuid,
    period_label text not null default 'عام',
    academic_unit_id uuid not null,
    subject_id uuid not null,
    teacher_profile_id uuid,
    title text not null,
    topic text,
    description text,
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id),
    foreign key (institution_id, question_bank_id)
        references public.question_banks (institution_id, id) on delete cascade,
    foreign key (institution_id, academic_year_id)
        references public.academic_years (institution_id, id) on delete cascade,
    foreign key (institution_id, term_id)
        references public.terms (institution_id, id) on delete set null (term_id),
    foreign key (institution_id, academic_unit_id)
        references public.academic_units (institution_id, id) on delete cascade,
    foreign key (institution_id, subject_id)
        references public.subjects (institution_id, id) on delete restrict,
    foreign key (institution_id, teacher_profile_id)
        references public.teacher_profiles (institution_id, id) on delete set null (teacher_profile_id)
);

create index if not exists idx_question_groups_bank on public.question_groups(institution_id, question_bank_id);
create index if not exists idx_question_groups_scope on public.question_groups(institution_id, academic_year_id, subject_id, academic_unit_id);
create index if not exists idx_question_groups_teacher on public.question_groups(institution_id, teacher_profile_id);
create index if not exists idx_question_groups_term on public.question_groups(institution_id, term_id);

drop trigger if exists trg_question_groups_updated_at on public.question_groups;
create trigger trg_question_groups_updated_at before update on public.question_groups
    for each row execute function private.touch_updated_at();

alter table public.questions
    add column if not exists question_group_id uuid;

do $$
begin
    alter table public.questions
        add constraint fk_questions_group_tenant
        foreign key (institution_id, question_group_id)
        references public.question_groups (institution_id, id) on delete set null (question_group_id);
exception when duplicate_object then null;
end $$;

create index if not exists idx_questions_group
    on public.questions(institution_id, question_group_id)
    where question_group_id is not null;

-- Enforce approved OMR scope (MCQ & TRUE_FALSE ONLY) for structured Question Groups
create or replace function private.enforce_question_group_omr_scope()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.question_group_id is not null and new.question_type not in ('MCQ', 'TRUE_FALSE') then
        raise exception 'UNSUPPORTED_OMR_QUESTION_TYPE: structured question groups support only MCQ and TRUE_FALSE (got %).',
            new.question_type
            using errcode = 'check_violation';
    end if;
    return new;
end;
$$;

revoke all on function private.enforce_question_group_omr_scope() from public, anon, authenticated;

drop trigger if exists trg_questions_group_omr_scope on public.questions;
create trigger trg_questions_group_omr_scope
    before insert or update of question_group_id, question_type on public.questions
    for each row execute function private.enforce_question_group_omr_scope();
