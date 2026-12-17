-- ============================================================================
-- SEAS OMR Enterprise v1.0 (Phase 2 Rev 5) — Migration 02
-- Question Banks (Private + Shared Governance), Configurable 4-Level Essay
-- Rubrics, Paper Header Templates, and OMR Sheet Template Registry
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Configurable 4-Level Essay Rubric Templates (`public.essay_rubric_templates`)
-- ----------------------------------------------------------------------------
create table if not exists public.essay_rubric_templates (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    name text not null,
    name_en text,
    is_default boolean not null default false,
    level_1_label_ar text not null default 'ضعيف',
    level_1_label_en text not null default 'Needs Improvement',
    level_1_ratio numeric(4,3) not null default 0.250 check (level_1_ratio >= 0 and level_1_ratio <= 1),
    level_2_label_ar text not null default 'مقبول',
    level_2_label_en text not null default 'Satisfactory',
    level_2_ratio numeric(4,3) not null default 0.500 check (level_2_ratio >= 0 and level_2_ratio <= 1),
    level_3_label_ar text not null default 'جيد جداً',
    level_3_label_en text not null default 'Very Good',
    level_3_ratio numeric(4,3) not null default 0.750 check (level_3_ratio >= 0 and level_3_ratio <= 1),
    level_4_label_ar text not null default 'ممتاز',
    level_4_label_en text not null default 'Excellent',
    level_4_ratio numeric(4,3) not null default 1.000 check (level_4_ratio >= 0 and level_4_ratio <= 1),
    created_by uuid,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id),
    foreign key (institution_id, created_by)
        references public.users (institution_id, id) on delete set null
);

create index if not exists idx_essay_rubrics_inst on public.essay_rubric_templates(institution_id);
create index if not exists idx_essay_rubrics_created_by on public.essay_rubric_templates(institution_id, created_by);
create or replace trigger trg_essay_rubrics_updated_at before update on public.essay_rubric_templates
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 2. Question Banks (`public.question_banks`: Private Teacher vs Shared Subject)
-- ----------------------------------------------------------------------------
create table if not exists public.question_banks (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    scope_type text not null default 'private' check (scope_type in ('private', 'shared')),
    owner_teacher_id uuid,
    subject_id uuid not null,
    academic_unit_id uuid,
    name text not null,
    description text,
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    check (scope_type = 'shared' or owner_teacher_id is not null),
    unique (institution_id, id),
    foreign key (institution_id, owner_teacher_id)
        references public.users (institution_id, id) on delete set null,
    foreign key (institution_id, subject_id)
        references public.subjects (institution_id, id) on delete restrict,
    foreign key (institution_id, academic_unit_id)
        references public.academic_units (institution_id, id) on delete set null
);

create index if not exists idx_question_banks_inst on public.question_banks(institution_id);
create index if not exists idx_question_banks_owner on public.question_banks(institution_id, owner_teacher_id);
create index if not exists idx_question_banks_subject on public.question_banks(institution_id, subject_id);
create index if not exists idx_question_banks_unit on public.question_banks(institution_id, academic_unit_id);
create or replace trigger trg_question_banks_updated_at before update on public.question_banks
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 3. Questions (`public.questions`) & Options (`public.question_options`)
-- ----------------------------------------------------------------------------
create table if not exists public.questions (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    question_bank_id uuid not null,
    subject_id uuid not null,
    academic_unit_id uuid,
    author_teacher_id uuid not null,
    question_type text not null default 'MCQ' check (question_type in ('TRUE_FALSE', 'MCQ', 'ESSAY')),
    question_text text not null,
    option_label_style text not null default 'ABCD' check (option_label_style in ('ABCD', '1234')),
    correct_answer text,
    max_marks numeric(6,2) not null default 1.00 check (max_marks > 0),
    topic text,
    difficulty text not null default 'medium' check (difficulty in ('easy', 'medium', 'hard')),
    essay_rubric_template_id uuid,
    approval_status text not null default 'draft'
        check (approval_status in ('draft', 'submitted', 'approved', 'archived')),
    approved_by uuid,
    approved_at timestamptz,
    revision_number integer not null default 1 check (revision_number >= 1),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id),
    foreign key (institution_id, question_bank_id)
        references public.question_banks (institution_id, id) on delete cascade,
    foreign key (institution_id, subject_id)
        references public.subjects (institution_id, id) on delete restrict,
    foreign key (institution_id, academic_unit_id)
        references public.academic_units (institution_id, id) on delete set null,
    foreign key (institution_id, author_teacher_id)
        references public.users (institution_id, id) on delete restrict,
    foreign key (institution_id, approved_by)
        references public.users (institution_id, id) on delete set null,
    foreign key (institution_id, essay_rubric_template_id)
        references public.essay_rubric_templates (institution_id, id) on delete set null
);

create index if not exists idx_questions_bank on public.questions(institution_id, question_bank_id);
create index if not exists idx_questions_subject on public.questions(institution_id, subject_id);
create index if not exists idx_questions_unit on public.questions(institution_id, academic_unit_id);
create index if not exists idx_questions_author on public.questions(institution_id, author_teacher_id);
create index if not exists idx_questions_approved_by on public.questions(institution_id, approved_by);
create index if not exists idx_questions_rubric on public.questions(institution_id, essay_rubric_template_id);
create index if not exists idx_questions_approval_status on public.questions(institution_id, approval_status);

create or replace trigger trg_questions_updated_at before update on public.questions
    for each row execute function private.touch_updated_at();

create table if not exists public.question_options (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    question_id uuid not null,
    option_key text not null,
    option_text text not null,
    is_correct boolean not null default false,
    display_order smallint not null default 1 check (display_order >= 1),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, question_id, option_key),
    foreign key (institution_id, question_id)
        references public.questions (institution_id, id) on delete cascade
);

create index if not exists idx_question_options_question on public.question_options(institution_id, question_id);
create or replace trigger trg_question_options_updated_at before update on public.question_options
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 4. Configurable Paper Templates & OMR Sheet Template Versions (Hold Gate Ready)
-- ----------------------------------------------------------------------------
create table if not exists public.paper_templates (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    name text not null,
    locale text not null default 'ar' check (locale in ('ar', 'en')),
    show_institution_logo boolean not null default true,
    header_fields_json jsonb not null default '[]'::jsonb,
    footer_text text not null default 'مع تمنياتنا لكم بالنجاح',
    is_default boolean not null default false,
    template_version integer not null default 1 check (template_version >= 1),
    created_by uuid,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id),
    foreign key (institution_id, created_by)
        references public.users (institution_id, id) on delete set null
);

create index if not exists idx_paper_templates_inst on public.paper_templates(institution_id);
create index if not exists idx_paper_templates_created_by on public.paper_templates(institution_id, created_by);
create or replace trigger trg_paper_templates_updated_at before update on public.paper_templates
    for each row execute function private.touch_updated_at();

create table if not exists public.omr_sheet_templates (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    code text not null,
    name text not null,
    page_orientation text not null default 'landscape' check (page_orientation in ('landscape', 'portrait')),
    spec_version text not null default 'PENDING_PHYSICAL_TEMPLATE_CALIBRATION',
    geometry_spec_json jsonb not null default '{}'::jsonb,
    is_locked boolean not null default false,
    status text not null default 'draft'
        check (status in ('draft', 'pending_physical_calibration', 'verified', 'deprecated')),
    created_by uuid,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id),
    unique (institution_id, code, spec_version),
    foreign key (institution_id, created_by)
        references public.users (institution_id, id) on delete set null
);

create index if not exists idx_omr_sheet_templates_inst on public.omr_sheet_templates(institution_id);
create index if not exists idx_omr_sheet_templates_created_by on public.omr_sheet_templates(institution_id, created_by);
create or replace trigger trg_omr_sheet_templates_updated_at before update on public.omr_sheet_templates
    for each row execute function private.touch_updated_at();
