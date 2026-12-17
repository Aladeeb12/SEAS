-- ============================================================================
-- SEAS OMR Enterprise v1.0 (Phase 2 Rev 5) — Migration 03
-- Exams, Immutable Version Snapshots, Multi-Attempt Assignments, Hashed-Only
-- QR Assignment Tokens, OMR Processing Jobs, Answer Sheets (scoring exclusion),
-- OMR Answers, Manual Essay Grades, Conflicts Queue, Student Exam Results
-- (Single Source of Truth for publish exclusion + official aggregate),
-- Announcements, and Append-Only Audit Logs
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Evolve `public.exams` + Create `public.exam_target_classes`
-- ----------------------------------------------------------------------------
alter table public.exams
    add column if not exists academic_year_id uuid,
    add column if not exists term_id uuid,
    add column if not exists subject_id uuid,
    add column if not exists paper_template_id uuid,
    add column if not exists omr_sheet_template_id uuid,
    add column if not exists exam_mode text not null default 'individual'
        check (exam_mode in ('individual', 'unified')),
    add column if not exists duration_minutes integer not null default 60 check (duration_minutes > 0),
    add column if not exists has_essay_section boolean not null default false,
    add column if not exists max_attempts smallint not null default 1 check (max_attempts between 1 and 10),
    add column if not exists attempt_scoring_policy text not null default 'HIGHEST_APPROVED'
        check (attempt_scoring_policy in ('HIGHEST_APPROVED', 'LATEST_APPROVED', 'FIRST_APPROVED', 'AVERAGE_APPROVED')),
    add column if not exists student_visible_attempts_mode text not null default 'ALL_APPROVED'
        check (student_visible_attempts_mode in ('ALL_APPROVED', 'OFFICIAL_ONLY')),
    add column if not exists allow_student_sheet_image_view boolean not null default false,
    add column if not exists results_published_at timestamptz,
    add column if not exists results_published_by uuid;

do $$
begin
    alter table public.exams add constraint uq_exams_institution_id_id unique (institution_id, id);
exception when duplicate_object then null;
end $$;

do $$
begin
    alter table public.exams add constraint fk_exams_year_tenant
        foreign key (institution_id, academic_year_id)
        references public.academic_years (institution_id, id) on delete set null;
exception when duplicate_object then null;
end $$;

do $$
begin
    alter table public.exams add constraint fk_exams_term_tenant
        foreign key (institution_id, term_id)
        references public.terms (institution_id, id) on delete set null;
exception when duplicate_object then null;
end $$;

do $$
begin
    alter table public.exams add constraint fk_exams_subject_tenant
        foreign key (institution_id, subject_id)
        references public.subjects (institution_id, id) on delete set null;
exception when duplicate_object then null;
end $$;

do $$
begin
    alter table public.exams add constraint fk_exams_paper_template_tenant
        foreign key (institution_id, paper_template_id)
        references public.paper_templates (institution_id, id) on delete set null;
exception when duplicate_object then null;
end $$;

do $$
begin
    alter table public.exams add constraint fk_exams_omr_template_tenant
        foreign key (institution_id, omr_sheet_template_id)
        references public.omr_sheet_templates (institution_id, id) on delete set null;
exception when duplicate_object then null;
end $$;

do $$
begin
    alter table public.exams add constraint fk_exams_published_by_tenant
        foreign key (institution_id, results_published_by)
        references public.users (institution_id, id) on delete set null;
exception when duplicate_object then null;
end $$;

create index if not exists idx_exams_year on public.exams(institution_id, academic_year_id);
create index if not exists idx_exams_term on public.exams(institution_id, term_id);
create index if not exists idx_exams_subject on public.exams(institution_id, subject_id);
create index if not exists idx_exams_paper_tpl on public.exams(institution_id, paper_template_id);
create index if not exists idx_exams_omr_tpl on public.exams(institution_id, omr_sheet_template_id);
create index if not exists idx_exams_published_by on public.exams(institution_id, results_published_by);

create table if not exists public.exam_target_classes (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    exam_id uuid not null,
    academic_unit_id uuid not null,
    created_at timestamptz not null default now(),
    unique (institution_id, exam_id, academic_unit_id),
    foreign key (institution_id, exam_id)
        references public.exams (institution_id, id) on delete cascade,
    foreign key (institution_id, academic_unit_id)
        references public.academic_units (institution_id, id) on delete cascade
);

create index if not exists idx_exam_target_classes_exam on public.exam_target_classes(institution_id, exam_id);
create index if not exists idx_exam_target_classes_unit on public.exam_target_classes(institution_id, academic_unit_id);

-- ----------------------------------------------------------------------------
-- 2. Immutable Exam Versions & Frozen Question Snapshots
-- ----------------------------------------------------------------------------
create table if not exists public.exam_versions (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    exam_id uuid not null,
    version_code text not null,
    version_total_marks numeric(6,2) not null check (version_total_marks > 0),
    is_locked boolean not null default false,
    locked_at timestamptz,
    snapshot_hash text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, exam_id, id),
    unique (institution_id, exam_id, version_code),
    foreign key (institution_id, exam_id)
        references public.exams (institution_id, id) on delete cascade
);

create index if not exists idx_exam_versions_exam on public.exam_versions(institution_id, exam_id);
create or replace trigger trg_exam_versions_updated_at before update on public.exam_versions
    for each row execute function private.touch_updated_at();

create table if not exists public.exam_version_questions (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    exam_id uuid not null,
    exam_version_id uuid not null,
    question_order integer not null check (question_order >= 1),
    section_type text not null check (section_type in ('TRUE_FALSE', 'MCQ', 'ESSAY')),
    source_question_id uuid,
    source_question_revision integer,
    contributor_teacher_id uuid,
    question_text_snapshot text not null,
    option_label_style_snapshot text not null default 'ABCD' check (option_label_style_snapshot in ('ABCD', '1234')),
    options_snapshot_json jsonb not null default '[]'::jsonb,
    mapped_correct_option text,
    marks numeric(6,2) not null check (marks > 0),
    essay_rubric_snapshot_json jsonb,
    snapshot_hash text not null,
    created_at timestamptz not null default now(),
    unique (institution_id, exam_version_id, question_order),
    foreign key (institution_id, exam_id, exam_version_id)
        references public.exam_versions (institution_id, exam_id, id) on delete cascade,
    foreign key (institution_id, source_question_id)
        references public.questions (institution_id, id) on delete set null,
    foreign key (institution_id, contributor_teacher_id)
        references public.users (institution_id, id) on delete set null
);

create index if not exists idx_evq_version on public.exam_version_questions(institution_id, exam_id, exam_version_id);
create index if not exists idx_evq_source_q on public.exam_version_questions(institution_id, source_question_id);
create index if not exists idx_evq_contributor on public.exam_version_questions(institution_id, contributor_teacher_id);

-- ----------------------------------------------------------------------------
-- 3. Multi-Attempt Student Assignments & Hashed-Only QR Tokens (`assignment_tokens`)
-- ----------------------------------------------------------------------------
create table if not exists public.student_exam_assignments (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    exam_id uuid not null,
    exam_version_id uuid not null,
    student_id uuid not null,
    attempt_number smallint not null default 1 check (attempt_number between 1 and 10),
    assignment_status text not null default 'assigned'
        check (assignment_status in ('assigned', 'printed', 'submitted', 'grading', 'graded', 'cancelled')),
    printed_at timestamptz,
    created_by uuid,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, id),
    unique (institution_id, exam_id, student_id, attempt_number),
    unique (institution_id, exam_id, exam_version_id, student_id, attempt_number, id),
    foreign key (institution_id, exam_id, exam_version_id)
        references public.exam_versions (institution_id, exam_id, id) on delete restrict,
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete restrict,
    foreign key (institution_id, created_by)
        references public.users (institution_id, id) on delete set null
);

create index if not exists idx_sea_version on public.student_exam_assignments(institution_id, exam_id, exam_version_id);
create index if not exists idx_sea_student on public.student_exam_assignments(institution_id, student_id);
create index if not exists idx_sea_created_by on public.student_exam_assignments(institution_id, created_by);
create or replace trigger trg_sea_updated_at before update on public.student_exam_assignments
    for each row execute function private.touch_updated_at();

create table if not exists public.assignment_tokens (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    assignment_id uuid not null,
    token_revision integer not null default 1 check (token_revision >= 1),
    token_hash text not null unique,
    token_hint text not null,
    token_state text not null default 'active' check (token_state in ('active', 'consumed', 'revoked')),
    token_expires_at timestamptz not null,
    consumed_at timestamptz,
    consumed_by_sheet_id uuid,
    revoked_at timestamptz,
    revoked_by uuid,
    revocation_reason text,
    created_at timestamptz not null default now(),
    unique (institution_id, id),
    unique (institution_id, assignment_id, token_revision),
    foreign key (institution_id, assignment_id)
        references public.student_exam_assignments (institution_id, id) on delete restrict,
    foreign key (institution_id, revoked_by)
        references public.users (institution_id, id) on delete set null
);

create unique index if not exists uq_assignment_tokens_single_active
    on public.assignment_tokens(institution_id, assignment_id)
    where token_state = 'active';
create index if not exists idx_assignment_tokens_assignment on public.assignment_tokens(institution_id, assignment_id, token_state);
create index if not exists idx_assignment_tokens_revoked_by on public.assignment_tokens(institution_id, revoked_by);

-- ----------------------------------------------------------------------------
-- 4. OMR Processing Jobs, Answer Sheets (Scoring Exclusion Only), Answers & Essays
-- ----------------------------------------------------------------------------
create table if not exists public.omr_processing_jobs (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    exam_id uuid not null,
    operator_user_id uuid not null,
    source_type text not null check (source_type in ('windows_scanner_batch', 'android_camera_capture')),
    device_id text not null,
    device_platform text not null check (device_platform in ('windows', 'android')),
    app_version text not null default '1.0.0',
    total_sheets integer not null default 0 check (total_sheets >= 0),
    processed_sheets integer not null default 0 check (processed_sheets >= 0),
    flagged_sheets integer not null default 0 check (flagged_sheets >= 0),
    status text not null default 'processing'
        check (status in ('processing', 'completed', 'completed_with_exceptions', 'failed')),
    started_at timestamptz not null default now(),
    completed_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, id),
    foreign key (institution_id, exam_id)
        references public.exams (institution_id, id) on delete cascade,
    foreign key (institution_id, operator_user_id)
        references public.users (institution_id, id) on delete restrict
);

create index if not exists idx_omr_jobs_exam on public.omr_processing_jobs(institution_id, exam_id);
create index if not exists idx_omr_jobs_operator on public.omr_processing_jobs(institution_id, operator_user_id);
create or replace trigger trg_omr_jobs_updated_at before update on public.omr_processing_jobs
    for each row execute function private.touch_updated_at();

create table if not exists public.answer_sheets (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    exam_id uuid not null,
    exam_version_id uuid not null,
    student_id uuid not null,
    attempt_number smallint not null check (attempt_number between 1 and 10),
    assignment_id uuid not null unique,
    job_id uuid,
    token_id uuid,
    idempotency_key uuid not null,
    source_type text not null check (source_type in ('windows_scanner_batch', 'android_camera_capture')),
    device_id text not null,
    device_platform text not null check (device_platform in ('windows', 'android')),
    scanned_by uuid,
    scanned_at timestamptz not null default now(),
    objective_score numeric(6,2) not null default 0.00 check (objective_score >= 0),
    essay_score numeric(6,2) not null default 0.00 check (essay_score >= 0),
    final_score numeric(6,2) not null default 0.00 check (final_score >= 0),
    total_marks numeric(6,2) not null check (total_marks > 0),
    percentage numeric(5,2) not null default 0.00 check (percentage >= 0 and percentage <= 100),
    confidence_score numeric(4,3) not null default 1.000 check (confidence_score >= 0 and confidence_score <= 1),
    blank_count integer not null default 0 check (blank_count >= 0),
    double_mark_count integer not null default 0 check (double_mark_count >= 0),
    weak_mark_count integer not null default 0 check (weak_mark_count >= 0),
    approval_status text not null default 'auto_graded'
        check (approval_status in ('auto_graded', 'pending_review', 'reviewed', 'approved')),
    review_reason text,
    reviewed_by uuid,
    reviewed_at timestamptz,
    approved_by uuid,
    approved_at timestamptz,
    is_review_bypassed boolean not null default false,
    review_bypass_reason text,
    is_excluded_from_scoring boolean not null default false,
    scoring_exclusion_reason text,
    scoring_excluded_by uuid,
    scoring_excluded_at timestamptz,
    is_official_result boolean not null default false,
    raw_image_path text,
    annotated_image_path text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    check (not is_excluded_from_scoring or length(trim(coalesce(scoring_exclusion_reason, ''))) >= 10),
    check (not is_review_bypassed or length(trim(coalesce(review_bypass_reason, ''))) >= 15),
    unique (institution_id, id),
    unique (institution_id, exam_id, student_id, attempt_number),
    unique (institution_id, exam_id, student_id, id),
    unique (institution_id, idempotency_key),
    foreign key (institution_id, exam_id, exam_version_id, student_id, attempt_number, assignment_id)
        references public.student_exam_assignments (institution_id, exam_id, exam_version_id, student_id, attempt_number, id)
        on delete restrict,
    foreign key (institution_id, job_id)
        references public.omr_processing_jobs (institution_id, id) on delete set null,
    foreign key (institution_id, token_id)
        references public.assignment_tokens (institution_id, id) on delete set null,
    foreign key (institution_id, scanned_by)
        references public.users (institution_id, id) on delete set null,
    foreign key (institution_id, reviewed_by)
        references public.users (institution_id, id) on delete set null,
    foreign key (institution_id, approved_by)
        references public.users (institution_id, id) on delete set null,
    foreign key (institution_id, scoring_excluded_by)
        references public.users (institution_id, id) on delete set null
);

create unique index if not exists uq_answer_sheets_single_official
    on public.answer_sheets(institution_id, exam_id, student_id)
    where is_official_result = true and deleted_at is null;

create index if not exists idx_answer_sheets_exam_student on public.answer_sheets(institution_id, exam_id, student_id);
create index if not exists idx_answer_sheets_assignment on public.answer_sheets(institution_id, exam_id, exam_version_id, student_id, attempt_number, assignment_id);
create index if not exists idx_answer_sheets_job on public.answer_sheets(institution_id, job_id);
create index if not exists idx_answer_sheets_token on public.answer_sheets(institution_id, token_id);
create index if not exists idx_answer_sheets_scanned_by on public.answer_sheets(institution_id, scanned_by);
create index if not exists idx_answer_sheets_reviewed_by on public.answer_sheets(institution_id, reviewed_by);
create index if not exists idx_answer_sheets_approved_by on public.answer_sheets(institution_id, approved_by);
create index if not exists idx_answer_sheets_excluded_by on public.answer_sheets(institution_id, scoring_excluded_by);

create or replace trigger trg_answer_sheets_updated_at before update on public.answer_sheets
    for each row execute function private.touch_updated_at();

do $$
begin
    alter table public.assignment_tokens
        add constraint fk_assignment_tokens_consumed_sheet
        foreign key (institution_id, consumed_by_sheet_id)
        references public.answer_sheets (institution_id, id) on delete set null;
exception when duplicate_object then null;
end $$;

create index if not exists idx_assignment_tokens_consumed_sheet
    on public.assignment_tokens(institution_id, consumed_by_sheet_id);

create table if not exists public.omr_answers (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    answer_sheet_id uuid not null,
    question_order integer not null check (question_order >= 1),
    detected_option text,
    expected_option text,
    fill_ratio numeric(4,3) not null default 0.000 check (fill_ratio >= 0 and fill_ratio <= 1),
    confidence numeric(4,3) not null default 1.000 check (confidence >= 0 and confidence <= 1),
    mark_status text not null default 'valid'
        check (mark_status in ('valid', 'blank', 'double_mark', 'weak_mark', 'manual_override')),
    is_correct boolean not null default false,
    awarded_marks numeric(6,2) not null default 0.00 check (awarded_marks >= 0),
    reviewed_by uuid,
    reviewed_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, answer_sheet_id, question_order),
    foreign key (institution_id, answer_sheet_id)
        references public.answer_sheets (institution_id, id) on delete cascade,
    foreign key (institution_id, reviewed_by)
        references public.users (institution_id, id) on delete set null
);

create index if not exists idx_omr_answers_sheet on public.omr_answers(institution_id, answer_sheet_id);
create index if not exists idx_omr_answers_reviewed_by on public.omr_answers(institution_id, reviewed_by);
create or replace trigger trg_omr_answers_updated_at before update on public.omr_answers
    for each row execute function private.touch_updated_at();

create table if not exists public.essay_manual_grades (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    answer_sheet_id uuid not null,
    question_order integer not null check (question_order >= 1),
    selected_level smallint check (selected_level between 1 and 4),
    awarded_score numeric(6,2) not null default 0.00 check (awarded_score >= 0),
    max_score numeric(6,2) not null check (max_score > 0),
    examiner_id uuid not null,
    examiner_notes text,
    graded_at timestamptz not null default now(),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    check (awarded_score <= max_score),
    unique (institution_id, answer_sheet_id, question_order),
    foreign key (institution_id, answer_sheet_id)
        references public.answer_sheets (institution_id, id) on delete cascade,
    foreign key (institution_id, examiner_id)
        references public.users (institution_id, id) on delete restrict
);

create index if not exists idx_essay_grades_sheet on public.essay_manual_grades(institution_id, answer_sheet_id);
create index if not exists idx_essay_grades_examiner on public.essay_manual_grades(institution_id, examiner_id);
create or replace trigger trg_essay_grades_updated_at before update on public.essay_manual_grades
    for each row execute function private.touch_updated_at();

create table if not exists public.omr_conflicts_queue (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    exam_id uuid not null,
    assignment_id uuid,
    token_id uuid,
    conflict_type text not null
        check (conflict_type in ('EXPIRED_TOKEN_USED', 'REVOKED_TOKEN_QUARANTINED', 'DUPLICATE_SCAN_CONFLICT', 'UNRECOGNIZED_QR', 'DAMAGED_SHEET')),
    submitted_by uuid,
    device_id text,
    device_platform text,
    payload_summary_json jsonb not null default '{}'::jsonb,
    resolution_status text not null default 'open' check (resolution_status in ('open', 'accepted_override', 'rejected')),
    resolved_by uuid,
    resolution_reason text,
    resolved_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    foreign key (institution_id, exam_id)
        references public.exams (institution_id, id) on delete cascade,
    foreign key (institution_id, assignment_id)
        references public.student_exam_assignments (institution_id, id) on delete set null,
    foreign key (institution_id, token_id)
        references public.assignment_tokens (institution_id, id) on delete set null,
    foreign key (institution_id, submitted_by)
        references public.users (institution_id, id) on delete set null,
    foreign key (institution_id, resolved_by)
        references public.users (institution_id, id) on delete set null
);

create index if not exists idx_omr_conflicts_exam on public.omr_conflicts_queue(institution_id, exam_id);
create index if not exists idx_omr_conflicts_assignment on public.omr_conflicts_queue(institution_id, assignment_id);
create index if not exists idx_omr_conflicts_token on public.omr_conflicts_queue(institution_id, token_id);
create index if not exists idx_omr_conflicts_submitted_by on public.omr_conflicts_queue(institution_id, submitted_by);
create index if not exists idx_omr_conflicts_resolved_by on public.omr_conflicts_queue(institution_id, resolved_by);
create or replace trigger trg_omr_conflicts_updated_at before update on public.omr_conflicts_queue
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 5. Student Exam Results (Official Aggregate + SINGLE SOURCE OF TRUTH for Publish Exclusion)
-- ----------------------------------------------------------------------------
create table if not exists public.student_exam_results (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    exam_id uuid not null,
    student_id uuid not null,
    scoring_policy_used text not null
        check (scoring_policy_used in ('HIGHEST_APPROVED', 'LATEST_APPROVED', 'FIRST_APPROVED', 'AVERAGE_APPROVED')),
    approved_attempts_count integer not null default 0 check (approved_attempts_count >= 0),
    latest_unapproved_attempt_number smallint,
    official_answer_sheet_id uuid,
    official_score numeric(6,2),
    official_total_marks numeric(6,2),
    official_percentage numeric(5,2) check (official_percentage is null or (official_percentage >= 0 and official_percentage <= 100)),
    used_percentage_normalization boolean not null default false,
    is_excluded_from_publish boolean not null default false,
    publish_exclusion_reason text,
    publish_excluded_by uuid,
    publish_excluded_at timestamptz,
    computed_at timestamptz not null default now(),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    check (not is_excluded_from_publish or length(trim(coalesce(publish_exclusion_reason, ''))) >= 10),
    check (scoring_policy_used <> 'AVERAGE_APPROVED' or official_answer_sheet_id is null),
    unique (institution_id, exam_id, student_id),
    foreign key (institution_id, exam_id)
        references public.exams (institution_id, id) on delete cascade,
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, exam_id, student_id, official_answer_sheet_id)
        references public.answer_sheets (institution_id, exam_id, student_id, id) on delete set null,
    foreign key (institution_id, publish_excluded_by)
        references public.users (institution_id, id) on delete set null
);

create index if not exists idx_ser_exam_publish on public.student_exam_results(institution_id, exam_id, is_excluded_from_publish);
create index if not exists idx_ser_student on public.student_exam_results(institution_id, student_id);
create index if not exists idx_ser_official_sheet on public.student_exam_results(institution_id, exam_id, student_id, official_answer_sheet_id);
create index if not exists idx_ser_excluded_by on public.student_exam_results(institution_id, publish_excluded_by);
create or replace trigger trg_ser_updated_at before update on public.student_exam_results
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 6. Announcements & Append-Only Audit Logs
-- ----------------------------------------------------------------------------
create table if not exists public.announcements (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    target_academic_unit_id uuid,
    audience text not null default 'all' check (audience in ('all', 'students_guardians', 'teachers', 'staff')),
    title text not null,
    body text not null,
    is_published boolean not null default true,
    published_at timestamptz not null default now(),
    created_by uuid,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    foreign key (institution_id, target_academic_unit_id)
        references public.academic_units (institution_id, id) on delete set null,
    foreign key (institution_id, created_by)
        references public.users (institution_id, id) on delete set null
);

create index if not exists idx_announcements_inst on public.announcements(institution_id, published_at desc);
create index if not exists idx_announcements_unit on public.announcements(institution_id, target_academic_unit_id);
create index if not exists idx_announcements_created_by on public.announcements(institution_id, created_by);
create or replace trigger trg_announcements_updated_at before update on public.announcements
    for each row execute function private.touch_updated_at();

create table if not exists public.audit_logs (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid references public.institutions(id) on delete cascade,
    actor_user_id uuid references public.users(id) on delete set null,
    actor_role text not null,
    action text not null,
    entity_type text not null,
    entity_id uuid,
    reason text,
    metadata_json jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now()
);

create index if not exists idx_audit_logs_inst_created on public.audit_logs(institution_id, created_at desc);
create index if not exists idx_audit_logs_actor on public.audit_logs(actor_user_id);
create index if not exists idx_audit_logs_entity on public.audit_logs(institution_id, entity_type, entity_id);
