-- ============================================================================
-- SEAS OMR v3.1 — Institution Branding, Granular RBAC, Question Bank & Read-Only Portal
-- 1:1 parity with Drift SQLite schemaVersion 2
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Extend `public.institutions` for Universal Entity Types, Logo & Contact Info
-- ----------------------------------------------------------------------------

alter table public.institutions
    drop constraint if exists institutions_institution_type_check;

alter table public.institutions
    add constraint institutions_institution_type_check
    check (institution_type in ('SCHOOL', 'INSTITUTE', 'UNIVERSITY', 'ACADEMY', 'TRAINING_CENTER'));

alter table public.institutions
    add column if not exists logo_base64 text,
    add column if not exists contact_phone text,
    add column if not exists contact_email text,
    add column if not exists address text,
    add column if not exists portal_enabled boolean not null default true;

-- ----------------------------------------------------------------------------
-- 2. Extend `public.users` for Universal Roles (Admin, Instructor, Grader, Learner, Guardian)
-- ----------------------------------------------------------------------------

alter table public.users
    drop constraint if exists users_role_check;

alter table public.users
    add constraint users_role_check
    check (role in ('admin', 'teacher', 'grader', 'student', 'guardian'));

alter table public.users
    add column if not exists linked_student_id uuid references public.students(id) on delete set null;

create index if not exists idx_users_linked_student_id on public.users(linked_student_id);

-- Helper to return the linked learner UUID for student/guardian accounts
create or replace function private.current_user_linked_student_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select linked_student_id
    from public.users
    where id = (select auth.uid())
      and is_active = true
      and deleted_at is null
    limit 1;
$$;

revoke all on function private.current_user_linked_student_id() from public, anon;
grant execute on function private.current_user_linked_student_id() to authenticated;

-- Allow institution admins to insert staff/member profiles in their tenant
drop policy if exists "users_insert_admin" on public.users;
create policy "users_insert_admin" on public.users
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) = 'admin'
    );

-- Tighten students / exams / submissions SELECT policies so student/guardian roles ONLY read their own results
drop policy if exists "students_select_tenant" on public.students;
create policy "students_select_tenant" on public.students
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) in ('admin', 'teacher', 'grader')
            or id = (select private.current_user_linked_student_id())
        )
    );

drop policy if exists "exams_select_tenant" on public.exams;
create policy "exams_select_tenant" on public.exams
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher', 'grader')
    );

drop policy if exists "submissions_select_tenant" on public.submissions;
create policy "submissions_select_tenant" on public.submissions
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_role()) in ('admin', 'teacher', 'grader')
            or student_id = (select private.current_user_linked_student_id())
        )
    );

-- ----------------------------------------------------------------------------
-- 3. Question Bank Table (`public.question_bank`) — Manual & Automated Import
-- ----------------------------------------------------------------------------

create table if not exists public.question_bank (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    created_by uuid references public.users(id) on delete set null,
    subject_name text not null,
    topic text,
    question_text text not null,
    question_type text not null default 'MCQ' check (question_type in ('MCQ', 'TRUE_FALSE')),
    options jsonb not null default '[]'::jsonb,
    correct_option text not null,
    marks numeric(5,2) not null default 1.00,
    difficulty text not null default 'medium' check (difficulty in ('easy', 'medium', 'hard')),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz
);

create index if not exists idx_question_bank_inst_updated on public.question_bank(institution_id, updated_at);
create index if not exists idx_question_bank_created_by on public.question_bank(created_by);
create index if not exists idx_question_bank_subject on public.question_bank(institution_id, subject_name);

drop trigger if exists trg_question_bank_updated_at on public.question_bank;
create trigger trg_question_bank_updated_at before update on public.question_bank
    for each row execute function private.touch_updated_at();

alter table public.question_bank enable row level security;

create policy "question_bank_select_staff" on public.question_bank
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    );

create policy "question_bank_insert_staff" on public.question_bank
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    );

create policy "question_bank_update_staff" on public.question_bank
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) in ('admin', 'teacher')
    );

-- ----------------------------------------------------------------------------
-- 4. Read-Only Learner / Guardian Portal RPC (Zero Answer-Key / Cross-Student Leak)
-- ----------------------------------------------------------------------------

create or replace function public.get_learner_portal_results(
    p_institution_code text,
    p_academic_number text,
    p_guardian_phone text default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_inst record;
    v_student record;
    v_results jsonb;
    v_clean_phone text;
    v_stored_phone text;
begin
    select id, code, name, institution_type, academic_year, logo_base64, contact_phone, portal_enabled
    into v_inst
    from public.institutions
    where lower(code) = lower(trim(coalesce(p_institution_code, '')))
      and deleted_at is null
    limit 1;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'لم يتم العثور على المؤسسة بهذا الرمز.');
    end if;

    if not v_inst.portal_enabled then
        return jsonb_build_object('ok', false, 'error', 'بوابة النتائج متوقفة مؤقتاً من قِبل إدارة المؤسسة.');
    end if;

    select id, academic_number, full_name, class_section, guardian_phone
    into v_student
    from public.students
    where institution_id = v_inst.id
      and trim(academic_number) = trim(coalesce(p_academic_number, ''))
      and deleted_at is null
    limit 1;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'الرقم التعريفي غير مسجل في هذه المؤسسة.');
    end if;

    v_stored_phone := regexp_replace(coalesce(v_student.guardian_phone, ''), '[^0-9]', '', 'g');
    v_clean_phone := regexp_replace(coalesce(p_guardian_phone, ''), '[^0-9]', '', 'g');

    if length(v_stored_phone) >= 4 then
        if length(v_clean_phone) < 4 or right(v_stored_phone, 4) <> right(v_clean_phone, 4) then
            return jsonb_build_object('ok', false, 'error', 'يرجى إدخال رقم الجوال المسجل للتحقق من الهوية.');
        end if;
    end if;

    select coalesce(
        jsonb_agg(
            jsonb_build_object(
                'submission_id', s.id,
                'exam_id', e.id,
                'exam_title', e.title,
                'subject_name', e.subject_name,
                'exam_date', e.exam_date,
                'version_code', s.version_code,
                'final_score', s.final_score,
                'total_marks', s.total_marks,
                'correct_count', s.correct_count,
                'wrong_count', s.wrong_count,
                'blank_count', s.blank_count,
                'double_mark_count', s.double_mark_count,
                'requires_review', s.requires_review,
                'scanned_at', s.scanned_at
            )
            order by e.exam_date desc, s.scanned_at desc
        ),
        '[]'::jsonb
    )
    into v_results
    from public.submissions s
    join public.exams e on e.id = s.exam_id
    where s.student_id = v_student.id
      and s.institution_id = v_inst.id
      and s.deleted_at is null
      and e.deleted_at is null
      and e.status = 'published';

    return jsonb_build_object(
        'ok', true,
        'institution', jsonb_build_object(
            'id', v_inst.id,
            'code', v_inst.code,
            'name', v_inst.name,
            'institution_type', v_inst.institution_type,
            'academic_year', v_inst.academic_year,
            'logo_base64', v_inst.logo_base64,
            'contact_phone', v_inst.contact_phone
        ),
        'learner', jsonb_build_object(
            'id', v_student.id,
            'academic_number', v_student.academic_number,
            'full_name', v_student.full_name,
            'class_section', v_student.class_section
        ),
        'results', v_results
    );
end;
$$;

revoke all on function public.get_learner_portal_results(text, text, text) from public;
grant execute on function public.get_learner_portal_results(text, text, text) to anon, authenticated;
