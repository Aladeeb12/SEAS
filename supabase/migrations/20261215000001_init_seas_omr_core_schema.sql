-- ============================================================================
-- SEAS OMR v3.0 — Production Supabase PostgreSQL Schema, Indexes, RLS & Storage
-- Meticulously aligned 1:1 with Local Drift (SQLite) Schema & Supabase Best Practices:
--   1. Non-exposed `private` schema for SECURITY DEFINER tenant lookup helper
--   2. Explicit `TO authenticated` + `USING` + `WITH CHECK` on all RLS policies
--   3. Subquery-wrapped `(select private.current_user_institution_id())` for InitPlan caching
--   4. Explicit B-Tree indexes on every Foreign Key & sync watermark column
--   5. Private `exam-sheets` Storage Bucket with SELECT + INSERT + UPDATE + DELETE policies
-- ============================================================================

create extension if not exists "pgcrypto";

-- ----------------------------------------------------------------------------
-- 1. Core Multi-Tenant Tables (1:1 parity with Drift SQLite)
-- ----------------------------------------------------------------------------

create table if not exists public.institutions (
    id uuid primary key default gen_random_uuid(),
    code text unique not null,
    name text not null,
    institution_type text not null default 'SCHOOL' check (institution_type in ('SCHOOL', 'INSTITUTE')),
    academic_year text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz
);

create table if not exists public.users (
    id uuid primary key references auth.users(id) on delete cascade,
    institution_id uuid not null references public.institutions(id) on delete cascade,
    full_name text not null,
    email_or_username text not null,
    role text not null default 'teacher' check (role in ('admin', 'teacher', 'grader')),
    permissions jsonb not null default '{}'::jsonb,
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz
);

create table if not exists public.academic_units (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    parent_id uuid references public.academic_units(id) on delete cascade,
    name text not null,
    unit_level text not null default 'section',
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz
);

create table if not exists public.students (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    academic_unit_id uuid references public.academic_units(id) on delete set null,
    academic_number text not null,
    full_name text not null,
    class_section text,
    guardian_phone text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, academic_number)
);

create table if not exists public.exams (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    academic_unit_id uuid references public.academic_units(id) on delete set null,
    created_by uuid references public.users(id) on delete set null,
    title text not null,
    subject_name text not null,
    exam_date date not null default current_date,
    question_count integer not null check (question_count between 1 and 100),
    total_marks numeric(6,2) not null default 100.00,
    answer_key jsonb not null,
    sheet_template_spec jsonb not null default '{"spec_version":"SEAS_A4_OMR_V3.0"}'::jsonb,
    status text not null default 'published' check (status in ('draft', 'published', 'archived')),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz
);

create table if not exists public.submissions (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    exam_id uuid not null references public.exams(id) on delete cascade,
    student_id uuid not null references public.students(id) on delete cascade,
    graded_by uuid references public.users(id) on delete set null,
    version_code text not null default 'A',
    qr_payload text,
    read_answers jsonb not null,
    final_score numeric(6,2) not null default 0,
    total_marks numeric(6,2) not null default 0,
    correct_count integer not null default 0,
    wrong_count integer not null default 0,
    blank_count integer not null default 0,
    double_mark_count integer not null default 0,
    requires_review boolean not null default false,
    is_manual_override boolean not null default false,
    sheet_image_path text,
    device_platform text,
    scanned_at timestamptz not null default now(),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (exam_id, student_id)
);

-- ----------------------------------------------------------------------------
-- 2. Foreign Key & Incremental Sync Watermark Indexes (Performance Best Practice)
-- ----------------------------------------------------------------------------

create index if not exists idx_users_institution_id on public.users(institution_id);
create index if not exists idx_users_inst_updated on public.users(institution_id, updated_at);

create index if not exists idx_academic_units_inst_updated on public.academic_units(institution_id, updated_at);
create index if not exists idx_academic_units_parent_id on public.academic_units(parent_id);

create index if not exists idx_students_inst_updated on public.students(institution_id, updated_at);
create index if not exists idx_students_academic_unit_id on public.students(academic_unit_id);

create index if not exists idx_exams_inst_updated on public.exams(institution_id, updated_at);
create index if not exists idx_exams_academic_unit_id on public.exams(academic_unit_id);
create index if not exists idx_exams_created_by on public.exams(created_by);

create index if not exists idx_submissions_inst_updated on public.submissions(institution_id, updated_at);
create index if not exists idx_submissions_exam_id on public.submissions(exam_id);
create index if not exists idx_submissions_student_id on public.submissions(student_id);
create index if not exists idx_submissions_graded_by on public.submissions(graded_by);

-- ----------------------------------------------------------------------------
-- 3. Automatic Server-Side `updated_at` Trigger (Preserves Sync Watermarks)
-- ----------------------------------------------------------------------------

create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated;

create or replace function private.touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.updated_at is null or new.updated_at <= old.updated_at then
        new.updated_at = now();
    end if;
    return new;
end;
$$;

drop trigger if exists trg_institutions_updated_at on public.institutions;
create trigger trg_institutions_updated_at before update on public.institutions
    for each row execute function private.touch_updated_at();

drop trigger if exists trg_users_updated_at on public.users;
create trigger trg_users_updated_at before update on public.users
    for each row execute function private.touch_updated_at();

drop trigger if exists trg_academic_units_updated_at on public.academic_units;
create trigger trg_academic_units_updated_at before update on public.academic_units
    for each row execute function private.touch_updated_at();

drop trigger if exists trg_students_updated_at on public.students;
create trigger trg_students_updated_at before update on public.students
    for each row execute function private.touch_updated_at();

drop trigger if exists trg_exams_updated_at on public.exams;
create trigger trg_exams_updated_at before update on public.exams
    for each row execute function private.touch_updated_at();

drop trigger if exists trg_submissions_updated_at on public.submissions;
create trigger trg_submissions_updated_at before update on public.submissions
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 4. Private Non-Exposed Security Helper Functions (Zero Public RPC Exposure)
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

revoke all on function private.current_user_institution_id() from public, anon;
grant execute on function private.current_user_institution_id() to authenticated;

revoke all on function private.current_user_role() from public, anon;
grant execute on function private.current_user_role() to authenticated;

-- ----------------------------------------------------------------------------
-- 5. Hardened Row-Level Security (RLS) Policies — Multi-Tenant Isolation
-- ----------------------------------------------------------------------------

alter table public.institutions enable row level security;
alter table public.users enable row level security;
alter table public.academic_units enable row level security;
alter table public.students enable row level security;
alter table public.exams enable row level security;
alter table public.submissions enable row level security;

-- Institutions: members read their institution; admins update it
create policy "institutions_select_own" on public.institutions
    for select to authenticated
    using (id = (select private.current_user_institution_id()));

create policy "institutions_update_admin" on public.institutions
    for update to authenticated
    using (
        id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'admin'
    )
    with check (
        id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'admin'
    );

-- Users: members read staff in same institution; admins manage users
create policy "users_select_own_tenant" on public.users
    for select to authenticated
    using (institution_id = (select private.current_user_institution_id()));

create policy "users_update_self_or_admin" on public.users
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (id = (select auth.uid()) or (select private.current_user_role()) = 'admin')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (id = (select auth.uid()) or (select private.current_user_role()) = 'admin')
    );

-- Academic Units
create policy "academic_units_select_tenant" on public.academic_units
    for select to authenticated
    using (institution_id = (select private.current_user_institution_id()));

create policy "academic_units_insert_tenant" on public.academic_units
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    );

create policy "academic_units_update_tenant" on public.academic_units
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    );

-- Students
create policy "students_select_tenant" on public.students
    for select to authenticated
    using (institution_id = (select private.current_user_institution_id()));

create policy "students_insert_tenant" on public.students
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    );

create policy "students_update_tenant" on public.students
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    );

-- Exams
create policy "exams_select_tenant" on public.exams
    for select to authenticated
    using (institution_id = (select private.current_user_institution_id()));

create policy "exams_insert_tenant" on public.exams
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    );

create policy "exams_update_tenant" on public.exams
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    );

-- Submissions (Admins, Teachers, and Graders can read/insert/update within their institution)
create policy "submissions_select_tenant" on public.submissions
    for select to authenticated
    using (institution_id = (select private.current_user_institution_id()));

create policy "submissions_insert_tenant" on public.submissions
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher', 'grader')
    );

create policy "submissions_update_tenant" on public.submissions
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher', 'grader')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher', 'grader')
    );

-- ----------------------------------------------------------------------------
-- 6. Private Storage Bucket for Annotated OMR Audit Images (`exam-sheets`)
--    Path convention: `<institution_id>/<exam_id>/<submission_id>.jpg`
-- ----------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
    'exam-sheets',
    'exam-sheets',
    false,
    5242880, -- 5 MB max per compressed audit JPEG
    array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do nothing;

-- Storage Upsert requires SELECT + INSERT + UPDATE scoped to the tenant folder prefix
create policy "exam_sheets_select_tenant" on storage.objects
    for select to authenticated
    using (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
    );

create policy "exam_sheets_insert_tenant" on storage.objects
    for insert to authenticated
    with check (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
    );

create policy "exam_sheets_update_tenant" on storage.objects
    for update to authenticated
    using (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
    )
    with check (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
    );

create policy "exam_sheets_delete_admin" on storage.objects
    for delete to authenticated
    using (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (select private.current_user_role()) = 'admin'
    );
