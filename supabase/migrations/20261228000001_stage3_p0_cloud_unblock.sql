-- ============================================================================
-- SEAS OMR — Track 1 P0 Cloud Unblock, Service RPC Wrappers & RBAC Parity
-- Migration: 20261228000001_stage3_p0_cloud_unblock.sql
-- Additive, Idempotent, 100% Backward-Compatible with Rev 5, Stage A, Pilot,
-- Stage 2, Stage 3, and Stage 3 Remediation.
--
-- Scope:
--   1. Add `approval_status`, `approved_by`, `approved_at`, `reviewed_by`,
--      `reviewed_at`, `review_reason` to `public.submissions` (matches Drift v6).
--   2. Add `questions_snapshot_json` to `public.exam_versions` so Flutter pulls
--      the frozen snapshot cleanly alongside `public.exam_version_questions`.
--   3. Bridge `private.create_locked_exam_version` & `private.verify_exam_version_snapshot`
--      to resolve questions from BOTH `public.questions` AND Flutter-synced `public.question_bank`.
--   4. Bridge `private.approve_answer_sheet_atomic`, `private.publish_exam_results_atomic`,
--      `private.resolve_sheet_review_atomic`, and `private.correct_approved_score_atomic`
--      to operate seamlessly on BOTH `public.answer_sheets` AND `public.submissions`,
--      populating `public.student_exam_results` for the Student/Guardian Portal.
--   5. Create PostgREST-exposed `public.seas_svc_*` wrappers strictly restricted
--      to `service_role` ONLY (`REVOKE ALL FROM PUBLIC, anon, authenticated`) so
--      Edge Functions never hit `PGRST106` on non-exposed `private` schema.
--   6. Fix SQL RBAC & RLS Parity:
--      - `account_activation_tokens` -> canonical `'users.manage'`
--      - `attendance_audit_history` -> canonical `'audit.tenant.read'`
--      - Grant `teacher` `'omr.scan'` and `'omr.review'` (mobile camera grading)
--      - Grant `accountant` SELECT on `public.students` & `public.users` in tenant
--      - Honor `'announcements.manage'` in `rls_announcements_insert/update`
--      - Add tenant-scoped `storage.objects` policies for `homework-uploads`,
--        `fee-receipts`, and `announcement-attachments`
--
-- PostgreSQL Target: 17.12
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Extend `public.submissions` for Approval & Review Workflow Parity (Drift v6)
-- ----------------------------------------------------------------------------
alter table public.submissions
    add column if not exists approval_status text not null default 'auto_graded',
    add column if not exists review_reason text,
    add column if not exists reviewed_by uuid references public.users(id) on delete set null,
    add column if not exists reviewed_at timestamptz,
    add column if not exists approved_by uuid references public.users(id) on delete set null,
    add column if not exists approved_at timestamptz;

alter table public.submissions
    drop constraint if exists submissions_approval_status_check;

alter table public.submissions
    add constraint submissions_approval_status_check
    check (approval_status in ('auto_graded', 'pending_review', 'reviewed', 'approved', 'published'));

create index if not exists idx_submissions_inst_exam_approval
    on public.submissions(institution_id, exam_id, approval_status)
    where deleted_at is null;

-- ----------------------------------------------------------------------------
-- 2. Extend `public.exam_versions` with `questions_snapshot_json` for Mobile Pulls
--    and relax `public.question_groups` nullable columns for subject-level groups
-- ----------------------------------------------------------------------------
alter table public.exam_versions
    add column if not exists questions_snapshot_json jsonb not null default '[]'::jsonb;

alter table public.question_groups
    alter column question_bank_id drop not null,
    alter column academic_unit_id drop not null;

-- ----------------------------------------------------------------------------
-- 3. Upgrade `private.create_locked_exam_version` & `private.verify_exam_version_snapshot`
--    (Supports BOTH `public.questions` AND Flutter-synced `public.question_bank`!)
-- ----------------------------------------------------------------------------
create or replace function private.create_locked_exam_version(
    p_institution_id uuid,
    p_exam_id uuid,
    p_version_code text,
    p_question_ids uuid[],
    p_actor_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_version_id uuid;
    v_clean_code text := upper(trim(coalesce(p_version_code, '')));
    v_qid uuid;
    v_q record;
    v_qb record;
    v_is_legacy_qb boolean;
    v_q_type text;
    v_q_text text;
    v_opt_style text;
    v_correct text;
    v_marks numeric(8,2);
    v_author_id uuid;
    v_source_qid uuid;
    v_opts jsonb;
    v_order integer := 0;
    v_total_marks numeric(8,2) := 0;
    v_snapshot_arr jsonb := '[]'::jsonb;
    v_hash_seed text;
begin
    if p_institution_id is null or p_exam_id is null or v_clean_code = ''
       or p_question_ids is null or array_length(p_question_ids, 1) is null then
        raise exception 'INVALID_EXAM_VERSION_INPUT' using errcode = 'check_violation';
    end if;

    if not exists (
        select 1 from public.exams e
        where e.id = p_exam_id
          and e.institution_id = p_institution_id
          and e.deleted_at is null
    ) then
        raise exception 'EXAM_NOT_FOUND' using errcode = 'foreign_key_violation';
    end if;

    -- Pass 1: Pre-validate all question IDs (from `public.questions` OR `public.question_bank`)
    foreach v_qid in array p_question_ids loop
        select q.id, q.question_type, q.max_marks
        into v_q
        from public.questions q
        where q.id = v_qid
          and q.institution_id = p_institution_id
          and q.deleted_at is null;

        if found then
            v_q_type := v_q.question_type;
            v_marks := v_q.max_marks;
        else
            select qb.id, qb.question_type, qb.marks
            into v_qb
            from public.question_bank qb
            where qb.id = v_qid
              and qb.institution_id = p_institution_id
              and qb.deleted_at is null;

            if not found then
                raise exception 'QUESTION_NOT_FOUND_IN_TENANT: %', v_qid
                    using errcode = 'foreign_key_violation';
            end if;
            v_q_type := v_qb.question_type;
            v_marks := v_qb.marks;
        end if;

        if v_q_type not in ('MCQ', 'TRUE_FALSE') then
            raise exception 'UNSUPPORTED_OMR_QUESTION_TYPE: exam version (%) allows only MCQ and TRUE_FALSE (got %).',
                v_clean_code, v_q_type
                using errcode = 'check_violation';
        end if;

        v_total_marks := v_total_marks + v_marks;
    end loop;

    if v_total_marks <= 0 then
        raise exception 'INVALID_EXAM_TOTAL_MARKS' using errcode = 'check_violation';
    end if;

    insert into public.exam_versions (
        institution_id, exam_id, version_code, is_locked, version_total_marks, questions_snapshot_json
    )
    values (
        p_institution_id, p_exam_id, v_clean_code, false, v_total_marks, '[]'::jsonb
    )
    returning id into v_version_id;

    -- Pass 2: Freeze immutable question snapshots & build `questions_snapshot_json`
    foreach v_qid in array p_question_ids loop
        v_is_legacy_qb := false;
        select q.id, q.question_type, q.question_text, q.option_label_style,
               q.correct_answer, q.max_marks, q.author_teacher_id
        into v_q
        from public.questions q
        where q.id = v_qid
          and q.institution_id = p_institution_id
          and q.deleted_at is null;

        if found then
            v_q_type := v_q.question_type;
            v_q_text := v_q.question_text;
            v_opt_style := v_q.option_label_style;
            v_correct := v_q.correct_answer;
            v_marks := v_q.max_marks;
            v_author_id := v_q.author_teacher_id;
            v_source_qid := v_q.id;

            select coalesce(
                jsonb_agg(
                    jsonb_build_object(
                        'option_key', qo.option_key,
                        'option_text', qo.option_text,
                        'display_order', qo.display_order
                    )
                    order by qo.display_order asc
                ),
                '[]'::jsonb
            )
            into v_opts
            from public.question_options qo
            where qo.question_id = v_q.id
              and qo.institution_id = p_institution_id;
        else
            v_is_legacy_qb := true;
            select qb.id, qb.question_type, qb.question_text, qb.options,
                   qb.correct_option, qb.marks, qb.created_by
            into v_qb
            from public.question_bank qb
            where qb.id = v_qid
              and qb.institution_id = p_institution_id
              and qb.deleted_at is null;

            v_q_type := v_qb.question_type;
            v_q_text := v_qb.question_text;
            v_opt_style := 'ABCD';
            v_correct := v_qb.correct_option;
            v_marks := v_qb.marks;
            -- Only link contributor_teacher_id if user belongs to this institution (composite FK safe)
            select u.id into v_author_id
            from public.users u
            where u.id = v_qb.created_by
              and u.institution_id = p_institution_id
            limit 1;
            v_source_qid := null;
            v_opts := coalesce(v_qb.options, '[]'::jsonb);
        end if;

        v_order := v_order + 1;
        v_hash_seed := coalesce(v_source_qid::text, 'qbank:' || v_order::text)
            || '|' || v_q_text || '|' || coalesce(v_correct, '') || '|' || v_opts::text;

        insert into public.exam_version_questions (
            institution_id, exam_id, exam_version_id, question_order,
            section_type, source_question_id, contributor_teacher_id,
            question_text_snapshot, option_label_style_snapshot,
            options_snapshot_json, mapped_correct_option, marks, snapshot_hash
        )
        values (
            p_institution_id, p_exam_id, v_version_id, v_order,
            v_q_type, v_source_qid, v_author_id,
            v_q_text, v_opt_style,
            v_opts, v_correct, v_marks,
            encode(extensions.digest(v_hash_seed, 'sha256'), 'hex')
        );

        v_snapshot_arr := v_snapshot_arr || jsonb_build_array(
            jsonb_build_object(
                'question_number', v_order,
                'source_question_id', v_qid,
                'question_type', v_q_type,
                'question_text', v_q_text,
                'options', v_opts,
                'correct_option', v_correct,
                'marks', v_marks,
                'from_question_bank', v_is_legacy_qb
            )
        );
    end loop;

    -- Lock header permanently (`trg_lock_exam_version_header` blocks future edits once locked)
    update public.exam_versions
    set version_total_marks = v_total_marks,
        questions_snapshot_json = v_snapshot_arr,
        is_locked = true,
        locked_at = now(),
        updated_at = now()
    where id = v_version_id;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, metadata_json
    )
    values (
        p_institution_id,
        p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'exam_manager'),
        'EXAM_VERSION_SNAPSHOT_LOCKED',
        'exam_versions',
        v_version_id,
        jsonb_build_object(
            'exam_id', p_exam_id,
            'version_code', v_clean_code,
            'question_count', v_order,
            'total_marks', v_total_marks
        )
    );

    return jsonb_build_object(
        'exam_version_id', v_version_id,
        'version_code', v_clean_code,
        'question_count', v_order,
        'total_marks', v_total_marks,
        'questions_snapshot_json', v_snapshot_arr,
        'is_locked', true
    );
end;
$$;

revoke all on function private.create_locked_exam_version(uuid, uuid, text, uuid[], uuid) from public, anon, authenticated;
grant execute on function private.create_locked_exam_version(uuid, uuid, text, uuid[], uuid) to service_role;

create or replace function private.verify_exam_version_snapshot(
    p_institution_id uuid,
    p_exam_version_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_row record;
    v_expected text;
    v_checked integer := 0;
    v_bad integer := 0;
    v_bad_orders integer[] := '{}';
begin
    if not exists (
        select 1 from public.exam_versions ev
        where ev.id = p_exam_version_id
          and ev.institution_id = p_institution_id
    ) then
        raise exception 'EXAM_VERSION_NOT_FOUND' using errcode = 'foreign_key_violation';
    end if;

    for v_row in
        select evq.question_order,
               evq.source_question_id,
               evq.question_text_snapshot,
               evq.mapped_correct_option,
               evq.options_snapshot_json,
               evq.snapshot_hash
        from public.exam_version_questions evq
        where evq.exam_version_id = p_exam_version_id
          and evq.institution_id = p_institution_id
        order by evq.question_order
    loop
        v_checked := v_checked + 1;
        v_expected := encode(
            extensions.digest(
                coalesce(v_row.source_question_id::text, 'qbank:' || v_row.question_order::text)
                    || '|' || v_row.question_text_snapshot || '|'
                    || coalesce(v_row.mapped_correct_option, '') || '|'
                    || v_row.options_snapshot_json::text,
                'sha256'
            ),
            'hex'
        );
        if v_expected is distinct from v_row.snapshot_hash then
            v_bad := v_bad + 1;
            v_bad_orders := v_bad_orders || v_row.question_order;
        end if;
    end loop;

    return jsonb_build_object(
        'exam_version_id', p_exam_version_id,
        'checked', v_checked,
        'mismatches', v_bad,
        'mismatched_question_orders', to_jsonb(v_bad_orders),
        'valid', (v_checked > 0 and v_bad = 0)
    );
end;
$$;

revoke all on function private.verify_exam_version_snapshot(uuid, uuid) from public, anon, authenticated;
grant execute on function private.verify_exam_version_snapshot(uuid, uuid) to service_role;

-- ----------------------------------------------------------------------------
-- 4. Bridge `public.answer_sheets` + `public.submissions` in Review/Approve/Publish
-- ----------------------------------------------------------------------------
create or replace function private.resolve_sheet_review_atomic(
    p_institution_id uuid,
    p_sheet_id uuid,
    p_actor_id uuid,
    p_final_score numeric default null,
    p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sheet record;
    v_sub record;
begin
    select id, approval_status, final_score, total_marks
    into v_sheet
    from public.answer_sheets
    where id = p_sheet_id
      and institution_id = p_institution_id
      and deleted_at is null
    for update;

    if found then
        if v_sheet.approval_status = 'approved' then
            raise exception 'ALREADY_APPROVED: use post_approval_correction for approved sheets.'
                using errcode = 'check_violation';
        end if;
        if p_final_score is not null and (p_final_score < 0 or p_final_score > v_sheet.total_marks) then
            raise exception 'SCORE_OUT_OF_RANGE' using errcode = 'check_violation';
        end if;

        update public.answer_sheets
        set approval_status = 'reviewed',
            final_score = coalesce(p_final_score, final_score),
            reviewed_by = p_actor_id,
            reviewed_at = now(),
            review_reason = p_reason,
            updated_at = now()
        where id = p_sheet_id;

        insert into public.audit_logs (
            institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
        )
        values (
            p_institution_id, p_actor_id,
            coalesce((select role from public.users where id = p_actor_id), 'answer_reviewer'),
            'OMR_SHEET_REVIEW_RESOLVED', 'answer_sheets', p_sheet_id, p_reason,
            jsonb_build_object('final_score', coalesce(p_final_score, v_sheet.final_score))
        );

        return jsonb_build_object('sheet_id', p_sheet_id, 'status', 'reviewed', 'source', 'answer_sheets');
    end if;

    -- Fallback: Flutter-synced `public.submissions`
    select id, approval_status, final_score, total_marks
    into v_sub
    from public.submissions
    where id = p_sheet_id
      and institution_id = p_institution_id
      and deleted_at is null
    for update;

    if not found then
        raise exception 'ANSWER_SHEET_NOT_FOUND';
    end if;

    if v_sub.approval_status in ('approved', 'published') then
        raise exception 'ALREADY_APPROVED: use post_approval_correction for approved submissions.'
            using errcode = 'check_violation';
    end if;
    if p_final_score is not null and (p_final_score < 0 or (v_sub.total_marks > 0 and p_final_score > v_sub.total_marks)) then
        raise exception 'SCORE_OUT_OF_RANGE' using errcode = 'check_violation';
    end if;

    update public.submissions
    set approval_status = 'reviewed',
        requires_review = false,
        final_score = coalesce(p_final_score, final_score),
        is_manual_override = (p_final_score is not null and p_final_score is distinct from final_score) or is_manual_override,
        reviewed_by = p_actor_id,
        reviewed_at = now(),
        review_reason = p_reason,
        updated_at = now()
    where id = p_sheet_id;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id, p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'answer_reviewer'),
        'OMR_SHEET_REVIEW_RESOLVED', 'submissions', p_sheet_id, p_reason,
        jsonb_build_object('final_score', coalesce(p_final_score, v_sub.final_score))
    );

    return jsonb_build_object('sheet_id', p_sheet_id, 'status', 'reviewed', 'source', 'submissions');
end;
$$;

revoke all on function private.resolve_sheet_review_atomic(uuid, uuid, uuid, numeric, text) from public, anon, authenticated;
grant execute on function private.resolve_sheet_review_atomic(uuid, uuid, uuid, numeric, text) to service_role;

create or replace function private.approve_answer_sheet_atomic(
    p_institution_id uuid,
    p_sheet_id uuid,
    p_actor_id uuid,
    p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sheet record;
    v_sub record;
    v_policy text;
    v_total numeric(6,2);
    v_pct numeric(5,2);
begin
    select id, exam_id, student_id, approval_status, final_score, total_marks
    into v_sheet
    from public.answer_sheets
    where id = p_sheet_id
      and institution_id = p_institution_id
      and deleted_at is null
    for update;

    if found then
        if v_sheet.approval_status = 'pending_review' then
            raise exception 'REVIEW_REQUIRED_BEFORE_APPROVAL: sheet (%) is still pending_review for ambiguous/low-confidence marks.',
                p_sheet_id
                using errcode = 'check_violation';
        end if;

        update public.answer_sheets
        set approval_status = 'approved',
            approved_by = p_actor_id,
            approved_at = now(),
            updated_at = now()
        where id = p_sheet_id;

        perform private.recompute_student_exam_result(p_institution_id, v_sheet.exam_id, v_sheet.student_id);

        insert into public.audit_logs (
            institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
        )
        values (
            p_institution_id,
            p_actor_id,
            coalesce((select role from public.users where id = p_actor_id), 'results_approver'),
            'ANSWER_SHEET_APPROVED',
            'answer_sheets',
            p_sheet_id,
            p_reason,
            jsonb_build_object('exam_id', v_sheet.exam_id, 'student_id', v_sheet.student_id, 'final_score', v_sheet.final_score)
        );

        return jsonb_build_object(
            'sheet_id', p_sheet_id,
            'approval_status', 'approved',
            'final_score', v_sheet.final_score,
            'source', 'answer_sheets'
        );
    end if;

    -- Fallback: Flutter-synced `public.submissions` -> atomically approve & populate `student_exam_results`
    select id, exam_id, student_id, approval_status, requires_review, final_score, total_marks
    into v_sub
    from public.submissions
    where id = p_sheet_id
      and institution_id = p_institution_id
      and deleted_at is null
    for update;

    if not found then
        raise exception 'ANSWER_SHEET_NOT_FOUND';
    end if;

    if v_sub.approval_status = 'pending_review' or v_sub.requires_review = true then
        raise exception 'REVIEW_REQUIRED_BEFORE_APPROVAL: submission (%) still requires human review before approval.',
            p_sheet_id
            using errcode = 'check_violation';
    end if;

    update public.submissions
    set approval_status = 'approved',
        approved_by = p_actor_id,
        approved_at = now(),
        updated_at = now()
    where id = p_sheet_id;

    select coalesce(e.attempt_scoring_policy, 'HIGHEST_APPROVED'),
           greatest(coalesce(nullif(v_sub.total_marks, 0), e.total_marks, 1), 0.01)
    into v_policy, v_total
    from public.exams e
    where e.id = v_sub.exam_id
      and e.institution_id = p_institution_id;

    v_policy := coalesce(v_policy, 'HIGHEST_APPROVED');
    v_total := greatest(coalesce(v_total, 1), 0.01);
    v_pct := round(least(100.00, greatest(0.00, (v_sub.final_score / v_total) * 100.00)), 2);

    insert into public.student_exam_results (
        institution_id, exam_id, student_id, scoring_policy_used,
        approved_attempts_count, official_answer_sheet_id,
        official_score, official_total_marks, official_percentage,
        computed_at
    )
    values (
        p_institution_id, v_sub.exam_id, v_sub.student_id, v_policy,
        1, null,
        v_sub.final_score, v_total, v_pct,
        now()
    )
    on conflict (institution_id, exam_id, student_id) do update
    set scoring_policy_used = excluded.scoring_policy_used,
        approved_attempts_count = greatest(public.student_exam_results.approved_attempts_count, 1),
        official_score = excluded.official_score,
        official_total_marks = excluded.official_total_marks,
        official_percentage = excluded.official_percentage,
        computed_at = now(),
        updated_at = now();

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id,
        p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'results_approver'),
        'ANSWER_SHEET_APPROVED',
        'submissions',
        p_sheet_id,
        p_reason,
        jsonb_build_object('exam_id', v_sub.exam_id, 'student_id', v_sub.student_id, 'final_score', v_sub.final_score)
    );

    return jsonb_build_object(
        'sheet_id', p_sheet_id,
        'approval_status', 'approved',
        'final_score', v_sub.final_score,
        'source', 'submissions'
    );
end;
$$;

revoke all on function private.approve_answer_sheet_atomic(uuid, uuid, uuid, text) from public, anon, authenticated;
grant execute on function private.approve_answer_sheet_atomic(uuid, uuid, uuid, text) to service_role;

create or replace function private.publish_exam_results_atomic(
    p_institution_id uuid,
    p_exam_id uuid,
    p_actor_id uuid,
    p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_pending_sheets integer;
    v_pending_subs integer;
    v_pending_review integer;
    v_approved_count integer;
begin
    if not exists (
        select 1 from public.exams
        where id = p_exam_id and institution_id = p_institution_id and deleted_at is null
    ) then
        raise exception 'EXAM_NOT_FOUND';
    end if;

    select count(*) into v_pending_sheets
    from public.answer_sheets
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and approval_status = 'pending_review'
      and is_excluded_from_scoring = false
      and deleted_at is null;

    select count(*) into v_pending_subs
    from public.submissions
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and (approval_status = 'pending_review' or requires_review = true)
      and deleted_at is null;

    v_pending_review := coalesce(v_pending_sheets, 0) + coalesce(v_pending_subs, 0);

    if v_pending_review > 0 then
        raise exception 'UNRESOLVED_REVIEWS_EXIST: % answer sheet(s) require human review before publishing exam (%).',
            v_pending_review, p_exam_id
            using errcode = 'check_violation';
    end if;

    -- Transition approved Flutter-synced submissions to `published`
    update public.submissions
    set approval_status = 'published',
        updated_at = now()
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and approval_status = 'approved'
      and deleted_at is null;

    select count(*) into v_approved_count
    from public.student_exam_results
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and approved_attempts_count > 0;

    update public.exams
    set results_published_at = now(),
        results_published_by = p_actor_id,
        updated_at = now()
    where id = p_exam_id
      and institution_id = p_institution_id;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id,
        p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'results_approver'),
        'EXAM_RESULTS_PUBLISHED',
        'exams',
        p_exam_id,
        p_reason,
        jsonb_build_object('approved_students_count', v_approved_count)
    );

    return jsonb_build_object(
        'exam_id', p_exam_id,
        'published', true,
        'approved_students_count', v_approved_count
    );
end;
$$;

revoke all on function private.publish_exam_results_atomic(uuid, uuid, uuid, text) from public, anon, authenticated;
grant execute on function private.publish_exam_results_atomic(uuid, uuid, uuid, text) to service_role;

create or replace function private.correct_approved_score_atomic(
    p_institution_id uuid,
    p_sheet_id uuid,
    p_actor_id uuid,
    p_new_score numeric,
    p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sheet record;
    v_sub record;
    v_total numeric(6,2);
    v_pct numeric(5,2);
begin
    if p_new_score is null or p_new_score < 0 or length(trim(coalesce(p_reason, ''))) < 4 then
        raise exception 'INVALID_CORRECTION_INPUT' using errcode = 'check_violation';
    end if;

    select id, exam_id, student_id, final_score, total_marks
    into v_sheet
    from public.answer_sheets
    where id = p_sheet_id
      and institution_id = p_institution_id
      and deleted_at is null
    for update;

    if found then
        if p_new_score > v_sheet.total_marks then
            raise exception 'SCORE_EXCEEDS_TOTAL_MARKS' using errcode = 'check_violation';
        end if;

        update public.answer_sheets
        set final_score = p_new_score,
            updated_at = now()
        where id = p_sheet_id;

        perform private.recompute_student_exam_result(p_institution_id, v_sheet.exam_id, v_sheet.student_id);

        insert into public.audit_logs (
            institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
        )
        values (
            p_institution_id, p_actor_id,
            coalesce((select role from public.users where id = p_actor_id), 'results_approver'),
            'POST_APPROVAL_SCORE_CORRECTED', 'answer_sheets', p_sheet_id, trim(p_reason),
            jsonb_build_object('previous_score', v_sheet.final_score, 'new_score', p_new_score)
        );

        return jsonb_build_object('sheet_id', p_sheet_id, 'status', 'corrected', 'final_score', p_new_score);
    end if;

    select id, exam_id, student_id, final_score, total_marks
    into v_sub
    from public.submissions
    where id = p_sheet_id
      and institution_id = p_institution_id
      and deleted_at is null
    for update;

    if not found then
        raise exception 'ANSWER_SHEET_NOT_FOUND';
    end if;

    v_total := greatest(coalesce(nullif(v_sub.total_marks, 0), 1), 0.01);
    if v_sub.total_marks > 0 and p_new_score > v_sub.total_marks then
        raise exception 'SCORE_EXCEEDS_TOTAL_MARKS' using errcode = 'check_violation';
    end if;
    v_pct := round(least(100.00, greatest(0.00, (p_new_score / v_total) * 100.00)), 2);

    update public.submissions
    set final_score = p_new_score,
        is_manual_override = true,
        updated_at = now()
    where id = p_sheet_id;

    update public.student_exam_results
    set official_score = p_new_score,
        official_percentage = v_pct,
        computed_at = now(),
        updated_at = now()
    where institution_id = p_institution_id
      and exam_id = v_sub.exam_id
      and student_id = v_sub.student_id;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id, p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'results_approver'),
        'POST_APPROVAL_SCORE_CORRECTED', 'submissions', p_sheet_id, trim(p_reason),
        jsonb_build_object('previous_score', v_sub.final_score, 'new_score', p_new_score)
    );

    return jsonb_build_object('sheet_id', p_sheet_id, 'status', 'corrected', 'final_score', p_new_score);
end;
$$;

revoke all on function private.correct_approved_score_atomic(uuid, uuid, uuid, numeric, text) from public, anon, authenticated;
grant execute on function private.correct_approved_score_atomic(uuid, uuid, uuid, numeric, text) to service_role;

-- ----------------------------------------------------------------------------
-- 5. PostgREST-Exposed Service-Role-Only Wrappers (`public.seas_svc_*`)
--    Eliminates `PGRST106` when Edge Functions invoke `private.*` via PostgREST.
--    ZERO access for `public`, `anon`, or `authenticated` — strictly `service_role`.
-- ----------------------------------------------------------------------------
create or replace function public.seas_svc_approve_attendance_session(
    p_session_id uuid,
    p_actor_id uuid
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
    select private.approve_attendance_session(p_session_id, p_actor_id);
$$;
revoke all on function public.seas_svc_approve_attendance_session(uuid, uuid) from public, anon, authenticated;
grant execute on function public.seas_svc_approve_attendance_session(uuid, uuid) to service_role;

create or replace function public.seas_svc_create_locked_exam_version(
    p_institution_id uuid,
    p_exam_id uuid,
    p_version_code text,
    p_question_ids uuid[],
    p_actor_id uuid
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
    select private.create_locked_exam_version(p_institution_id, p_exam_id, p_version_code, p_question_ids, p_actor_id);
$$;
revoke all on function public.seas_svc_create_locked_exam_version(uuid, uuid, text, uuid[], uuid) from public, anon, authenticated;
grant execute on function public.seas_svc_create_locked_exam_version(uuid, uuid, text, uuid[], uuid) to service_role;

create or replace function public.seas_svc_recalculate_student_fee_account(
    p_account_id uuid
)
returns void
language sql
security definer
set search_path = ''
as $$
    select private.recalculate_student_fee_account(p_account_id);
$$;
revoke all on function public.seas_svc_recalculate_student_fee_account(uuid) from public, anon, authenticated;
grant execute on function public.seas_svc_recalculate_student_fee_account(uuid) to service_role;

create or replace function public.seas_svc_approve_answer_sheet(
    p_institution_id uuid,
    p_sheet_id uuid,
    p_actor_id uuid,
    p_reason text default null
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
    select private.approve_answer_sheet_atomic(p_institution_id, p_sheet_id, p_actor_id, p_reason);
$$;
revoke all on function public.seas_svc_approve_answer_sheet(uuid, uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.seas_svc_approve_answer_sheet(uuid, uuid, uuid, text) to service_role;

create or replace function public.seas_svc_publish_exam_results(
    p_institution_id uuid,
    p_exam_id uuid,
    p_actor_id uuid,
    p_reason text default null
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
    select private.publish_exam_results_atomic(p_institution_id, p_exam_id, p_actor_id, p_reason);
$$;
revoke all on function public.seas_svc_publish_exam_results(uuid, uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.seas_svc_publish_exam_results(uuid, uuid, uuid, text) to service_role;

create or replace function public.seas_svc_resolve_sheet_review(
    p_institution_id uuid,
    p_sheet_id uuid,
    p_actor_id uuid,
    p_final_score numeric default null,
    p_reason text default null
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
    select private.resolve_sheet_review_atomic(p_institution_id, p_sheet_id, p_actor_id, p_final_score, p_reason);
$$;
revoke all on function public.seas_svc_resolve_sheet_review(uuid, uuid, uuid, numeric, text) from public, anon, authenticated;
grant execute on function public.seas_svc_resolve_sheet_review(uuid, uuid, uuid, numeric, text) to service_role;

create or replace function public.seas_svc_correct_approved_score(
    p_institution_id uuid,
    p_sheet_id uuid,
    p_actor_id uuid,
    p_new_score numeric,
    p_reason text
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
    select private.correct_approved_score_atomic(p_institution_id, p_sheet_id, p_actor_id, p_new_score, p_reason);
$$;
revoke all on function public.seas_svc_correct_approved_score(uuid, uuid, uuid, numeric, text) from public, anon, authenticated;
grant execute on function public.seas_svc_correct_approved_score(uuid, uuid, uuid, numeric, text) to service_role;

create or replace function public.seas_svc_verify_tuition_payment(
    p_payment_id uuid,
    p_verifier_id uuid,
    p_approve boolean,
    p_reason text default null
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
    select private.verify_tuition_payment(p_payment_id, p_verifier_id, p_approve, p_reason);
$$;
revoke all on function public.seas_svc_verify_tuition_payment(uuid, uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.seas_svc_verify_tuition_payment(uuid, uuid, boolean, text) to service_role;

create or replace function public.seas_svc_reverse_tuition_payment(
    p_institution_id uuid,
    p_payment_id uuid,
    p_actor_id uuid,
    p_reason text
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
    select private.reverse_tuition_payment_atomic(p_institution_id, p_payment_id, p_actor_id, p_reason);
$$;
revoke all on function public.seas_svc_reverse_tuition_payment(uuid, uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.seas_svc_reverse_tuition_payment(uuid, uuid, uuid, text) to service_role;

create or replace function public.seas_svc_get_whatsapp_credentials(
    p_institution_id uuid
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce(
        (
            select jsonb_build_object(
                'institution_id', c.institution_id,
                'access_token_encrypted', c.access_token_encrypted,
                'app_secret_encrypted', c.app_secret_encrypted,
                'webhook_verify_token_hash', c.webhook_verify_token_hash
            )
            from private.whatsapp_credentials c
            where c.institution_id = p_institution_id
            limit 1
        ),
        '{}'::jsonb
    );
$$;
revoke all on function public.seas_svc_get_whatsapp_credentials(uuid) from public, anon, authenticated;
grant execute on function public.seas_svc_get_whatsapp_credentials(uuid) to service_role;

create or replace function public.seas_svc_verify_whatsapp_webhook_token(
    p_institution_id uuid,
    p_token_hash text
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists(
        select 1
        from private.whatsapp_credentials c
        where c.institution_id = p_institution_id
          and c.webhook_verify_token_hash = p_token_hash
    );
$$;
revoke all on function public.seas_svc_verify_whatsapp_webhook_token(uuid, text) from public, anon, authenticated;
grant execute on function public.seas_svc_verify_whatsapp_webhook_token(uuid, text) to service_role;

create or replace function public.seas_svc_check_and_record_rate_limit(
    p_identifier_hash text,
    p_action_type text,
    p_max_attempts integer default 10,
    p_window_seconds integer default 900
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_row record;
    v_now timestamptz := now();
begin
    select id, failed_attempts, window_started_at, locked_until
    into v_row
    from private.auth_rate_limits
    where identifier_hash = p_identifier_hash
      and action_type = p_action_type
    for update;

    if not found then
        insert into private.auth_rate_limits (
            identifier_hash, action_type, failed_attempts, window_started_at, locked_until, updated_at
        )
        values (p_identifier_hash, p_action_type, 1, v_now, null, v_now);
        return true;
    end if;

    if v_row.locked_until is not null and v_row.locked_until > v_now then
        return false;
    end if;

    if v_row.window_started_at + make_interval(secs => p_window_seconds) < v_now then
        update private.auth_rate_limits
        set failed_attempts = 1,
            window_started_at = v_now,
            locked_until = null,
            updated_at = v_now
        where id = v_row.id;
        return true;
    end if;

    if v_row.failed_attempts >= p_max_attempts then
        update private.auth_rate_limits
        set locked_until = v_now + make_interval(secs => p_window_seconds),
            updated_at = v_now
        where id = v_row.id;
        return false;
    end if;

    update private.auth_rate_limits
    set failed_attempts = failed_attempts + 1,
        updated_at = v_now
    where id = v_row.id;
    return true;
end;
$$;
revoke all on function public.seas_svc_check_and_record_rate_limit(text, text, integer, integer) from public, anon, authenticated;
grant execute on function public.seas_svc_check_and_record_rate_limit(text, text, integer, integer) to service_role;

-- ----------------------------------------------------------------------------
-- 6. SQL RBAC & RLS Parity Fixes
-- ----------------------------------------------------------------------------

-- 6.1 Grant `teacher` canonical `omr.scan` & `omr.review` (aligns with mobile camera grading)
insert into public.role_permissions (role_code, permission_code)
values
    ('teacher', 'omr.scan'),
    ('teacher', 'omr.review')
on conflict do nothing;

-- 6.2 Fix `account_activation_tokens` RLS to use canonical `'users.manage'`
alter policy "rls_activation_tokens_select" on public.account_activation_tokens
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('students.manage'))
            or (select private.current_user_has_permission('users.manage'))
        )
    );

alter policy "rls_activation_tokens_insert" on public.account_activation_tokens
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('students.manage'))
            or (select private.current_user_has_permission('users.manage'))
        )
    );

alter policy "rls_activation_tokens_update" on public.account_activation_tokens
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('students.manage'))
            or (select private.current_user_has_permission('users.manage'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('students.manage'))
            or (select private.current_user_has_permission('users.manage'))
        )
    );

-- 6.3 Fix `attendance_audit_history` RLS to use canonical `'audit.tenant.read'`
alter policy "rls_att_history_select" on public.attendance_audit_history
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.approve'))
            or (select private.current_user_has_permission('audit.tenant.read'))
        )
    );

-- 6.4 Add `'accountant'` to `students_select_tenant` & `users_select_own_tenant`
alter policy "students_select_tenant" on public.students
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.has_institution_role(array[
                'institution_owner',
                'institution_admin',
                'academic_manager',
                'exam_manager',
                'accountant',
                'omr_operator',
                'answer_reviewer',
                'results_approver'
            ]))
            or (
                (select private.has_institution_role(array['teacher']))
                and academic_unit_id in (select private.teacher_assigned_class_ids())
            )
            or id = (select private.current_student_id())
            or id in (select private.guardian_student_ids())
        )
    );

alter policy "users_select_own_tenant" on public.users
    using (
        id = (select auth.uid())
        or (select private.has_platform_role(array['platform_super_admin', 'platform_ops_admin']))
        or (
            user_scope = 'institution'
            and institution_id = (select private.current_user_institution_id())
            and (select private.has_institution_role(array[
                'institution_owner',
                'institution_admin',
                'academic_manager',
                'exam_manager',
                'accountant',
                'teacher',
                'omr_operator',
                'answer_reviewer',
                'results_approver'
            ]))
        )
    );

-- 6.5 Honor `'announcements.manage'` in `rls_announcements_insert` & `rls_announcements_update`
alter policy "rls_announcements_insert" on public.announcements
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('announcements.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    );

alter policy "rls_announcements_update" on public.announcements
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('announcements.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('announcements.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    );

-- 6.6 Per-Bucket Role/Owner-Scoped `storage.objects` RLS Policies for Private Pilot Buckets
drop policy if exists "seas_pilot_buckets_select_tenant" on storage.objects;
drop policy if exists "seas_pilot_buckets_insert_tenant" on storage.objects;
drop policy if exists "seas_pilot_buckets_update_tenant" on storage.objects;

-- Fee Receipts: Finance staff OR student/guardian for their own subfolder `<inst_id>/<student_id>/...`
drop policy if exists "seas_fee_receipts_select_tenant" on storage.objects;
create policy "seas_fee_receipts_select_tenant" on storage.objects
    for select to authenticated
    using (
        bucket_id = 'fee-receipts'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('fees.manage'))
            or (select private.current_user_has_permission('fees.payments.record'))
            or (select private.current_user_has_permission('fees.payments.approve'))
            or (storage.foldername(name))[2] in (select id::text from private.current_user_student_ids() as id)
        )
    );

drop policy if exists "seas_fee_receipts_insert_tenant" on storage.objects;
create policy "seas_fee_receipts_insert_tenant" on storage.objects
    for insert to authenticated
    with check (
        bucket_id = 'fee-receipts'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('fees.manage'))
            or (select private.current_user_has_permission('fees.payments.record'))
            or (select private.current_user_has_permission('fees.payments.approve'))
        )
    );

drop policy if exists "seas_fee_receipts_update_tenant" on storage.objects;
create policy "seas_fee_receipts_update_tenant" on storage.objects
    for update to authenticated
    using (
        bucket_id = 'fee-receipts'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('fees.manage'))
            or (select private.current_user_has_permission('fees.payments.approve'))
        )
    )
    with check (
        bucket_id = 'fee-receipts'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('fees.manage'))
            or (select private.current_user_has_permission('fees.payments.approve'))
        )
    );

-- Announcement Attachments: Read for active tenant members; Write strictly for announcement managers
drop policy if exists "seas_ann_attachments_select_tenant" on storage.objects;
create policy "seas_ann_attachments_select_tenant" on storage.objects
    for select to authenticated
    using (
        bucket_id = 'announcement-attachments'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
    );

drop policy if exists "seas_ann_attachments_insert_tenant" on storage.objects;
create policy "seas_ann_attachments_insert_tenant" on storage.objects
    for insert to authenticated
    with check (
        bucket_id = 'announcement-attachments'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('announcements.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    );

drop policy if exists "seas_ann_attachments_update_tenant" on storage.objects;
create policy "seas_ann_attachments_update_tenant" on storage.objects
    for update to authenticated
    using (
        bucket_id = 'announcement-attachments'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('announcements.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    )
    with check (
        bucket_id = 'announcement-attachments'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('announcements.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    );

-- Homework Uploads: Homework staff OR own student subfolder `<inst_id>/<student_id>/...`
drop policy if exists "seas_hw_uploads_select_tenant" on storage.objects;
create policy "seas_hw_uploads_select_tenant" on storage.objects
    for select to authenticated
    using (
        bucket_id = 'homework-uploads'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('homework.manage'))
            or (select private.current_user_has_permission('homework.grade'))
            or (storage.foldername(name))[2] in (select id::text from private.current_user_student_ids() as id)
        )
    );

drop policy if exists "seas_hw_uploads_insert_tenant" on storage.objects;
create policy "seas_hw_uploads_insert_tenant" on storage.objects
    for insert to authenticated
    with check (
        bucket_id = 'homework-uploads'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('homework.manage'))
            or (storage.foldername(name))[2] = (select private.current_student_id())::text
        )
    );

drop policy if exists "seas_hw_uploads_update_tenant" on storage.objects;
create policy "seas_hw_uploads_update_tenant" on storage.objects
    for update to authenticated
    using (
        bucket_id = 'homework-uploads'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('homework.manage'))
            or (storage.foldername(name))[2] = (select private.current_student_id())::text
        )
    )
    with check (
        bucket_id = 'homework-uploads'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (
            (select private.current_user_has_permission('homework.manage'))
            or (storage.foldername(name))[2] = (select private.current_student_id())::text
        )
    );

-- ----------------------------------------------------------------------------
-- 7. Deep Security Hardening (Zero Privilege Escalation / Zero Tampering)
-- ----------------------------------------------------------------------------

-- 7.1 Block self-update of `email_or_username` and `must_change_password` on `public.users`
--     (Prevents cross-tenant invitation hijacking and mandatory password-change bypass)
create or replace function private.enforce_users_privileged_columns()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_actor_id uuid;
    v_actor_rank smallint;
    v_target_rank smallint;
    v_role_rank smallint;
begin
    if current_user in ('postgres', 'supabase_admin', 'service_role') then
        return new;
    end if;

    v_actor_id := (select auth.uid());
    if v_actor_id is null then
        raise exception 'UNAUTHENTICATED_USER_MUTATION_FORBIDDEN'
            using errcode = 'insufficient_privilege';
    end if;

    if tg_op = 'INSERT' then
        if new.permissions is distinct from '{}'::jsonb then
            raise exception 'LEGACY_PERMISSIONS_JSONB_FORBIDDEN: use user_permission_overrides instead.'
                using errcode = 'insufficient_privilege';
        end if;

        if new.user_scope = 'platform' then
            if not private.has_platform_role(array['platform_super_admin']) then
                raise exception 'PLATFORM_USER_PROVISIONING_FORBIDDEN'
                    using errcode = 'insufficient_privilege';
            end if;
        else
            if not private.has_platform_role(array['platform_super_admin']) then
                if new.institution_id is distinct from private.current_user_institution_id()
                   or not private.current_user_has_permission('users.manage') then
                    raise exception 'TENANT_USER_PROVISIONING_FORBIDDEN'
                        using errcode = 'insufficient_privilege';
                end if;

                if new.role is not null then
                    v_actor_rank := private.user_max_role_rank(v_actor_id);
                    select r.hierarchy_rank into v_role_rank
                    from public.roles r
                    where r.code = new.role;

                    if coalesce(v_role_rank, 100) >= v_actor_rank then
                        raise exception 'ROLE_RANK_ESCALATION_FORBIDDEN: cannot provision user with equal or higher role (%).', new.role
                            using errcode = 'insufficient_privilege';
                    end if;
                end if;
            end if;
        end if;

        return new;
    end if;

    if new.user_scope is distinct from old.user_scope
       or new.institution_id is distinct from old.institution_id
       or new.role is distinct from old.role
       or new.permissions is distinct from old.permissions then
        raise exception 'PRIVILEGED_USER_COLUMN_IMMUTABLE: user_scope, institution_id, role, and permissions cannot be modified directly on public.users.'
            using errcode = 'insufficient_privilege';
    end if;

    if old.id = v_actor_id then
        if new.is_active is distinct from old.is_active
           or new.deleted_at is distinct from old.deleted_at
           or new.linked_student_id is distinct from old.linked_student_id
           or new.email_or_username is distinct from old.email_or_username
           or new.must_change_password is distinct from old.must_change_password then
            raise exception 'SELF_PRIVILEGE_MODIFICATION_FORBIDDEN: cannot alter privileged identity/security columns on your own account.'
                using errcode = 'insufficient_privilege';
        end if;
        return new;
    end if;

    if not private.has_platform_role(array['platform_super_admin']) then
        if old.user_scope <> 'institution'
           or old.institution_id is distinct from private.current_user_institution_id()
           or not private.current_user_has_permission('users.manage') then
            raise exception 'UNAUTHORIZED_USER_UPDATE'
                using errcode = 'insufficient_privilege';
        end if;

        v_actor_rank := private.user_max_role_rank(v_actor_id);
        v_target_rank := private.user_max_role_rank(old.id);
        if v_target_rank >= v_actor_rank then
            raise exception 'SUPERIOR_OR_PEER_USER_UPDATE_FORBIDDEN: cannot modify an account with equal or higher role rank.'
                using errcode = 'insufficient_privilege';
        end if;
    end if;

    return new;
end;
$$;

-- 7.2 Fail-closed suspended/disabled membership check in `private.current_user_institution_id()`
create or replace function private.current_user_institution_id()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_uid uuid := (select auth.uid());
    v_user record;
    v_headers jsonb;
    v_claims jsonb;
    v_session_key text;
    v_session_inst uuid;
    v_header_inst_raw text;
    v_header_inst uuid;
    v_default_inst uuid;
begin
    if v_uid is null then
        return null;
    end if;

    select u.user_scope, u.institution_id, u.is_active, u.deleted_at
    into v_user
    from public.users u
    where u.id = v_uid
    limit 1;

    if not found
       or v_user.user_scope <> 'institution'
       or v_user.is_active = false
       or v_user.deleted_at is not null then
        return null;
    end if;

    begin
        v_headers := nullif(current_setting('request.headers', true), '')::jsonb;
    exception when others then
        v_headers := null;
    end;

    begin
        v_claims := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
    exception when others then
        v_claims := null;
    end;

    v_session_key := nullif(
        trim(coalesce(
            current_setting('request.seas_session_key', true),
            v_headers ->> 'x-seas-session-id',
            v_claims ->> 'seas_session_key'
        )),
        ''
    );

    if v_session_key is not null then
        select sc.active_institution_id
        into v_session_inst
        from public.user_session_contexts sc
        join public.institution_memberships m
          on m.user_id = sc.user_id
         and m.institution_id = sc.active_institution_id
        where sc.user_id = v_uid
          and sc.session_key_hash = encode(extensions.digest(v_session_key, 'sha256'), 'hex')
          and sc.revoked_at is null
          and sc.expires_at > now()
          and m.membership_status = 'active'
          and m.deleted_at is null
        limit 1;

        return v_session_inst;
    end if;

    v_header_inst_raw := nullif(
        trim(coalesce(
            current_setting('request.seas_institution_id', true),
            v_headers ->> 'x-seas-institution-id',
            v_claims ->> 'active_institution_id'
        )),
        ''
    );

    if v_header_inst_raw is not null then
        begin
            v_header_inst := v_header_inst_raw::uuid;
        exception when others then
            return null;
        end;

        if exists (
            select 1
            from public.institution_memberships m
            where m.user_id = v_uid
              and m.institution_id = v_header_inst
              and m.membership_status = 'active'
              and m.deleted_at is null
        ) then
            return v_header_inst;
        end if;

        return null;
    end if;

    select m.institution_id
    into v_default_inst
    from public.institution_memberships m
    where m.user_id = v_uid
      and m.membership_status = 'active'
      and m.deleted_at is null
    order by m.is_default desc, m.joined_at asc
    limit 1;

    if v_default_inst is not null then
        return v_default_inst;
    end if;

    -- Fail-closed: if a non-active/deleted membership row exists for legacy users.institution_id, block access!
    if v_user.institution_id is not null and exists (
        select 1
        from public.institution_memberships m
        where m.user_id = v_uid
          and m.institution_id = v_user.institution_id
    ) then
        return null;
    end if;

    return v_user.institution_id;
end;
$$;

-- 7.3 Require active student/guardian role in `private.current_user_student_ids()`
create or replace function private.current_user_student_ids()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select s.id
    from public.students s
    where s.user_id = (select auth.uid())
      and s.institution_id = (select private.current_user_institution_id())
      and s.deleted_at is null
      and (select private.has_institution_role(array['student']))
    union
    select sg.student_id
    from public.guardians g
    join public.student_guardians sg
      on sg.guardian_id = g.id
     and sg.institution_id = g.institution_id
    where g.user_id = (select auth.uid())
      and g.institution_id = (select private.current_user_institution_id())
      and g.is_active = true
      and g.deleted_at is null
      and sg.deleted_at is null
      and (select private.has_institution_role(array['guardian']));
$$;

-- 7.4 Guard `public.submissions` against direct non-service_role approval/publish tampering
create or replace function private.guard_submissions_approval_integrity()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if current_user in ('postgres', 'supabase_admin', 'service_role') then
        return new;
    end if;

    if tg_op = 'INSERT' then
        if new.approval_status in ('approved', 'published')
           or new.approved_by is not null
           or new.approved_at is not null then
            raise exception 'SUBMISSION_APPROVAL_MUST_USE_SERVER_RPC'
                using errcode = 'insufficient_privilege';
        end if;
        return new;
    end if;

    if old.approval_status in ('approved', 'published') then
        raise exception 'APPROVED_SUBMISSION_IMMUTABLE: use post_approval_correction RPC.'
            using errcode = 'insufficient_privilege';
    end if;

    if new.approval_status in ('approved', 'published')
       or new.approved_by is distinct from old.approved_by
       or new.approved_at is distinct from old.approved_at then
        raise exception 'SUBMISSION_APPROVAL_MUST_USE_SERVER_RPC'
            using errcode = 'insufficient_privilege';
    end if;

    return new;
end;
$$;

drop trigger if exists trg_submissions_approval_guard on public.submissions;
create trigger trg_submissions_approval_guard
    before insert or update on public.submissions
    for each row execute function private.guard_submissions_approval_integrity();

-- 7.5 Guard `public.account_activation_tokens` against privilege escalation & unbound tokens
create or replace function private.guard_activation_tokens_anti_escalation()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_actor_id uuid;
    v_actor_rank smallint;
    v_target_role_rank smallint;
    v_target_user_rank smallint;
begin
    if current_user in ('postgres', 'supabase_admin', 'service_role') then
        return new;
    end if;

    v_actor_id := (select auth.uid());
    if v_actor_id is null then
        raise exception 'UNAUTHENTICATED_TOKEN_MUTATION'
            using errcode = 'insufficient_privilege';
    end if;

    if new.student_id is null and new.invite_email is null and new.invite_phone is null then
        raise exception 'ACTIVATION_TOKEN_IDENTITY_BINDING_REQUIRED'
            using errcode = 'check_violation';
    end if;

    if new.target_role = 'institution_owner' then
        raise exception 'OWNER_ACTIVATION_TOKEN_FORBIDDEN'
            using errcode = 'insufficient_privilege';
    end if;

    if not private.current_user_has_permission('users.manage')
       and new.target_role not in ('student', 'guardian') then
        raise exception 'STUDENTS_MANAGE_LIMITED_TO_PORTAL_ROLES'
            using errcode = 'insufficient_privilege';
    end if;

    v_actor_rank := private.user_max_role_rank(v_actor_id);
    select r.hierarchy_rank into v_target_role_rank
    from public.roles r
    where r.code = new.target_role;

    if coalesce(v_target_role_rank, 100) >= v_actor_rank then
        raise exception 'TOKEN_ROLE_RANK_ESCALATION_FORBIDDEN'
            using errcode = 'insufficient_privilege';
    end if;

    if new.user_id is not null then
        if not exists (
            select 1 from public.users u
            where u.id = new.user_id
              and u.institution_id = new.institution_id
              and u.user_scope = 'institution'
              and u.deleted_at is null
        ) then
            raise exception 'TOKEN_TARGET_USER_OUT_OF_TENANT'
                using errcode = 'insufficient_privilege';
        end if;
        v_target_user_rank := private.user_max_role_rank(new.user_id);
        if v_target_user_rank >= v_actor_rank then
            raise exception 'TOKEN_TARGET_SUPERIOR_OR_PEER_FORBIDDEN'
                using errcode = 'insufficient_privilege';
        end if;
    end if;

    return new;
end;
$$;

drop trigger if exists trg_activation_tokens_anti_escalation on public.account_activation_tokens;
create trigger trg_activation_tokens_anti_escalation
    before insert or update on public.account_activation_tokens
    for each row execute function private.guard_activation_tokens_anti_escalation();

-- 7.6 Restrict recipient direct UPDATE on `public.notifications` to `is_read` & `read_at` ONLY
create or replace function private.guard_notifications_recipient_update()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if current_user in ('postgres', 'supabase_admin', 'service_role') then
        return new;
    end if;

    if new.institution_id is distinct from old.institution_id
       or new.user_id is distinct from old.user_id
       or new.student_id is distinct from old.student_id
       or new.event_type is distinct from old.event_type
       or new.title is distinct from old.title
       or new.body is distinct from old.body
       or new.deep_link_route is distinct from old.deep_link_route
       or new.payload_json is distinct from old.payload_json
       or new.dedup_key is distinct from old.dedup_key then
        raise exception 'NOTIFICATION_CONTENT_IMMUTABLE: recipients may only update is_read/read_at.'
            using errcode = 'insufficient_privilege';
    end if;

    return new;
end;
$$;

drop trigger if exists trg_notifications_recipient_only_read on public.notifications;
create trigger trg_notifications_recipient_only_read
    before update on public.notifications
    for each row execute function private.guard_notifications_recipient_update();

-- 7.7 Enforce tenant check on `rls_user_device_tokens_update`, teacher `exam_mode = 'individual'`
--     on `exams_update_tenant`, and author ownership on `question_bank_update_staff`
alter policy "rls_user_device_tokens_update" on public.user_device_tokens
    using (user_id = (select auth.uid()))
    with check (
        user_id = (select auth.uid())
        and (
            institution_id is null
            or institution_id = (select private.current_user_institution_id())
        )
    );

alter policy "exams_update_tenant" on public.exams
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('results.publish'))
            or (
                (select private.current_user_has_permission('exams.unified.manage'))
                and results_published_at is null
            )
            or (
                (select private.current_user_has_permission('exams.individual.manage'))
                and exam_mode = 'individual'
                and created_by = (select auth.uid())
                and results_published_at is null
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            results_published_at is null
            or (select private.current_user_has_permission('results.publish'))
        )
        and (
            (select private.current_user_has_permission('results.publish'))
            or (
                (select private.current_user_has_permission('exams.unified.manage'))
                and results_published_at is null
            )
            or (
                (select private.current_user_has_permission('exams.individual.manage'))
                and exam_mode = 'individual'
                and created_by = (select auth.uid())
                and results_published_at is null
            )
        )
    );

alter policy "question_bank_update_staff" on public.question_bank
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (
                (select private.current_user_has_permission('qbank.private.manage'))
                and created_by = (select auth.uid())
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (
                (select private.current_user_has_permission('qbank.private.manage'))
                and created_by = (select auth.uid())
            )
        )
    );
