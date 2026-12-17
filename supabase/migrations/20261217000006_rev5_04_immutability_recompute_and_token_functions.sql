-- ============================================================================
-- SEAS OMR Enterprise v1.0 (Phase 2 Rev 5) — Migration 04
-- 1. Immutability & Data-Integrity Triggers (Snapshot Lock, Assignment Lock,
--    Answer Sheet Identity Lock, Auto Percentage Calculation, Append-Only Audit)
-- 2. Private RBAC / Tenant / Guardian / Teacher Helper Functions (`private.*`)
-- 3. Server-Transactional Core Functions (`recompute_student_exam_result`,
--    `effective_token_status`, `process_token_scan_atomic`, `apply_essay_grade_atomic`)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Immutability & Auto-Computation Triggers
-- ----------------------------------------------------------------------------

create or replace function private.enforce_exam_version_header_lock()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if old.is_locked = true then
        if new.is_locked = false
           or new.version_code is distinct from old.version_code
           or new.version_total_marks is distinct from old.version_total_marks
           or new.exam_id is distinct from old.exam_id
           or new.institution_id is distinct from old.institution_id then
            raise exception 'Cannot modify or unlock a locked exam_version (%).', old.id
                using errcode = 'check_violation';
        end if;
    end if;
    if new.is_locked = true and old.is_locked = false and new.locked_at is null then
        new.locked_at = now();
    end if;
    return new;
end;
$$;

create or replace trigger trg_lock_exam_version_header
    before update on public.exam_versions
    for each row execute function private.enforce_exam_version_header_lock();

create or replace function private.enforce_exam_version_snapshot_lock()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_locked boolean;
    v_version_id uuid;
begin
    v_version_id := case when tg_op = 'DELETE' then old.exam_version_id else new.exam_version_id end;
    select is_locked into v_locked from public.exam_versions where id = v_version_id;
    if coalesce(v_locked, false) = true then
        raise exception 'Cannot % exam_version_questions after exam_version (%) is locked.', tg_op, v_version_id
            using errcode = 'check_violation';
    end if;
    return case when tg_op = 'DELETE' then old else new end;
end;
$$;

create or replace trigger trg_lock_exam_version_snapshot
    before update or delete on public.exam_version_questions
    for each row execute function private.enforce_exam_version_snapshot_lock();

create or replace function private.enforce_assignment_version_lock()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_has_sheet boolean;
begin
    if new.exam_version_id is distinct from old.exam_version_id
       or new.exam_id is distinct from old.exam_id
       or new.student_id is distinct from old.student_id
       or new.attempt_number is distinct from old.attempt_number
       or new.institution_id is distinct from old.institution_id then
        select exists(select 1 from public.answer_sheets s where s.assignment_id = old.id)
        into v_has_sheet;

        if old.printed_at is not null
           or old.assignment_status in ('printed', 'submitted', 'grading', 'graded')
           or v_has_sheet then
            raise exception 'Cannot alter exam_version_id or identity of assignment (%) after printing or grading starts.', old.id
                using errcode = 'check_violation';
        end if;
    end if;
    return new;
end;
$$;

create or replace trigger trg_lock_assignment_version_on_grading
    before update on public.student_exam_assignments
    for each row execute function private.enforce_assignment_version_lock();

create or replace function private.enforce_answer_sheet_identity_and_pct()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if tg_op = 'UPDATE' then
        if new.institution_id is distinct from old.institution_id
           or new.exam_id is distinct from old.exam_id
           or new.exam_version_id is distinct from old.exam_version_id
           or new.student_id is distinct from old.student_id
           or new.attempt_number is distinct from old.attempt_number
           or new.assignment_id is distinct from old.assignment_id then
            raise exception 'Answer sheet identity columns are immutable after creation (%).', old.id
                using errcode = 'check_violation';
        end if;
    end if;

    new.percentage := least(
        100.00,
        greatest(
            0.00,
            round((new.final_score / nullif(new.total_marks, 0)) * 100.0, 2)
        )
    );
    return new;
end;
$$;

create or replace trigger trg_lock_answer_sheet_identity
    before insert or update on public.answer_sheets
    for each row execute function private.enforce_answer_sheet_identity_and_pct();

create or replace function private.enforce_audit_logs_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    raise exception 'Audit logs are strictly append-only; % is prohibited.', tg_op
        using errcode = 'insufficient_privilege';
end;
$$;

create or replace trigger trg_audit_logs_append_only
    before update or delete on public.audit_logs
    for each row execute function private.enforce_audit_logs_append_only();

-- ----------------------------------------------------------------------------
-- 2. Private RBAC, Tenant, Student, Guardian & Teacher Scope Helpers
-- ----------------------------------------------------------------------------

create or replace function private.is_platform_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists(
        select 1
        from public.users u
        where u.id = (select auth.uid())
          and u.role = 'platform_admin'
          and u.is_active = true
          and u.deleted_at is null
    );
$$;

create or replace function private.current_user_has_permission(p_perm text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists(
        select 1
        from public.users u
        where u.id = (select auth.uid())
          and u.is_active = true
          and u.deleted_at is null
          and (
              u.role in ('platform_admin', 'institution_admin')
              or coalesce((u.permissions ->> p_perm)::boolean, false) = true
          )
    );
$$;

create or replace function private.current_student_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select s.id
    from public.students s
    where s.user_id = (select auth.uid())
      and s.deleted_at is null
    limit 1;
$$;

create or replace function private.guardian_student_ids()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select sg.student_id
    from public.student_guardians sg
    join public.guardians g
      on g.id = sg.guardian_id
     and g.institution_id = sg.institution_id
    where g.user_id = (select auth.uid())
      and g.is_active = true
      and g.deleted_at is null
      and sg.deleted_at is null;
$$;

create or replace function private.guardian_student_ids_with_results()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select sg.student_id
    from public.student_guardians sg
    join public.guardians g
      on g.id = sg.guardian_id
     and g.institution_id = sg.institution_id
    where g.user_id = (select auth.uid())
      and g.is_active = true
      and g.deleted_at is null
      and sg.deleted_at is null
      and sg.can_view_results = true;
$$;

create or replace function private.guardian_student_ids_with_schedule()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select sg.student_id
    from public.student_guardians sg
    join public.guardians g
      on g.id = sg.guardian_id
     and g.institution_id = sg.institution_id
    where g.user_id = (select auth.uid())
      and g.is_active = true
      and g.deleted_at is null
      and sg.deleted_at is null
      and sg.can_view_schedule = true;
$$;

create or replace function private.teacher_assigned_class_ids()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select distinct ta.academic_unit_id
    from public.teacher_assignments ta
    where ta.teacher_id = (select auth.uid())
      and ta.institution_id = (select private.current_user_institution_id())
      and ta.is_active = true
      and ta.deleted_at is null;
$$;

create or replace function private.teacher_assigned_subject_ids()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select distinct ta.subject_id
    from public.teacher_assignments ta
    where ta.teacher_id = (select auth.uid())
      and ta.institution_id = (select private.current_user_institution_id())
      and ta.is_active = true
      and ta.deleted_at is null;
$$;

revoke all on function private.is_platform_admin() from public, anon;
grant execute on function private.is_platform_admin() to authenticated;

revoke all on function private.current_user_has_permission(text) from public, anon;
grant execute on function private.current_user_has_permission(text) to authenticated;

revoke all on function private.current_student_id() from public, anon;
grant execute on function private.current_student_id() to authenticated;

revoke all on function private.guardian_student_ids() from public, anon;
grant execute on function private.guardian_student_ids() to authenticated;

revoke all on function private.guardian_student_ids_with_results() from public, anon;
grant execute on function private.guardian_student_ids_with_results() to authenticated;

revoke all on function private.guardian_student_ids_with_schedule() from public, anon;
grant execute on function private.guardian_student_ids_with_schedule() to authenticated;

revoke all on function private.teacher_assigned_class_ids() from public, anon;
grant execute on function private.teacher_assigned_class_ids() to authenticated;

revoke all on function private.teacher_assigned_subject_ids() from public, anon;
grant execute on function private.teacher_assigned_subject_ids() to authenticated;

-- ----------------------------------------------------------------------------
-- 3. Derived QR Token Effective Status (`expired` strictly derived at runtime)
-- ----------------------------------------------------------------------------
create or replace function private.effective_token_status(
    p_token_state text,
    p_token_expires_at timestamptz
)
returns text
language sql
stable
set search_path = ''
as $$
    select case
        when p_token_state = 'revoked' then 'revoked'
        when p_token_state = 'consumed' then 'consumed'
        when p_token_state = 'active' and now() > p_token_expires_at then 'expired'
        else 'active'
    end;
$$;

revoke all on function private.effective_token_status(text, timestamptz) from public, anon;
grant execute on function private.effective_token_status(text, timestamptz) to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 4. Server-Transactional Official Result Recompute (`Rev 5 Exact Algorithm`)
--    - Row-locks `student_exam_assignments` with `FOR UPDATE`
--    - Eligible set E: `deleted_at IS NULL AND approval_status = 'approved'
--      AND is_excluded_from_scoring = false` (NEVER affected by `is_excluded_from_publish`)
--    - Preserves `is_excluded_from_publish` and `publish_exclusion_reason`
--    - Implements HIGHEST_APPROVED, LATEST_APPROVED, FIRST_APPROVED, AVERAGE_APPROVED
--      (with percentage normalization when `total_marks` differ across attempts)
-- ----------------------------------------------------------------------------
create or replace function private.recompute_student_exam_result(
    p_institution_id uuid,
    p_exam_id uuid,
    p_student_id uuid
)
returns public.student_exam_results
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_exam record;
    v_approved_count integer := 0;
    v_latest_unapproved smallint;
    v_winner record;
    v_distinct_totals integer := 0;
    v_avg_pct numeric(5,2);
    v_avg_raw numeric(6,2);
    v_official_sheet_id uuid := null;
    v_official_score numeric(6,2) := null;
    v_official_total numeric(6,2) := null;
    v_official_pct numeric(5,2) := null;
    v_used_norm boolean := false;
    v_result public.student_exam_results;
begin
    -- 1. Lock exam & student attempts to prevent concurrent official-result races
    select id, attempt_scoring_policy, total_marks
    into v_exam
    from public.exams
    where id = p_exam_id
      and institution_id = p_institution_id;

    if not found then
        raise exception 'Exam (%) not found in institution (%).', p_exam_id, p_institution_id;
    end if;

    perform id
    from public.student_exam_assignments
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and student_id = p_student_id
    order by attempt_number
    for update;

    -- Track latest unapproved attempt (for staff visibility under LATEST_APPROVED)
    select max(attempt_number)
    into v_latest_unapproved
    from public.answer_sheets
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and student_id = p_student_id
      and deleted_at is null
      and is_excluded_from_scoring = false
      and approval_status <> 'approved';

    -- Count eligible set E (approved, non-deleted, NOT excluded from scoring)
    select count(*)
    into v_approved_count
    from public.answer_sheets
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and student_id = p_student_id
      and deleted_at is null
      and approval_status = 'approved'
      and is_excluded_from_scoring = false;

    -- Reset all individual official flags first (atomic inside this transaction)
    update public.answer_sheets
    set is_official_result = false
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and student_id = p_student_id
      and is_official_result = true;

    if v_approved_count > 0 then
        if v_exam.attempt_scoring_policy = 'AVERAGE_APPROVED' then
            -- AVERAGE_APPROVED: all individual sheets remain is_official_result = false,
            -- official_answer_sheet_id = NULL, aggregate lives exclusively in student_exam_results
            select
                count(distinct total_marks),
                round(avg(percentage)::numeric, 2),
                round(avg(final_score)::numeric, 2)
            into v_distinct_totals, v_avg_pct, v_avg_raw
            from public.answer_sheets
            where institution_id = p_institution_id
              and exam_id = p_exam_id
              and student_id = p_student_id
              and deleted_at is null
              and approval_status = 'approved'
              and is_excluded_from_scoring = false;

            v_official_sheet_id := null;
            v_official_total := v_exam.total_marks;
            v_official_pct := v_avg_pct;

            -- Check if all eligible attempts share exams.total_marks or require percentage normalization
            if v_distinct_totals = 1 and exists(
                select 1
                from public.answer_sheets
                where institution_id = p_institution_id
                  and exam_id = p_exam_id
                  and student_id = p_student_id
                  and deleted_at is null
                  and approval_status = 'approved'
                  and is_excluded_from_scoring = false
                  and total_marks = v_exam.total_marks
            ) then
                v_official_score := v_avg_raw;
                v_used_norm := false;
            else
                v_official_score := round((v_avg_pct / 100.0) * v_exam.total_marks, 2);
                v_used_norm := true;
            end if;

        else
            -- Single winning sheet policies with deterministic tie-breaking
            if v_exam.attempt_scoring_policy = 'HIGHEST_APPROVED' then
                select id, final_score, total_marks, percentage
                into v_winner
                from public.answer_sheets
                where institution_id = p_institution_id
                  and exam_id = p_exam_id
                  and student_id = p_student_id
                  and deleted_at is null
                  and approval_status = 'approved'
                  and is_excluded_from_scoring = false
                order by percentage desc, final_score desc, attempt_number desc, approved_at desc nulls last, id desc
                limit 1;

            elsif v_exam.attempt_scoring_policy = 'LATEST_APPROVED' then
                select id, final_score, total_marks, percentage
                into v_winner
                from public.answer_sheets
                where institution_id = p_institution_id
                  and exam_id = p_exam_id
                  and student_id = p_student_id
                  and deleted_at is null
                  and approval_status = 'approved'
                  and is_excluded_from_scoring = false
                order by attempt_number desc, approved_at desc nulls last, id desc
                limit 1;

            elsif v_exam.attempt_scoring_policy = 'FIRST_APPROVED' then
                select id, final_score, total_marks, percentage
                into v_winner
                from public.answer_sheets
                where institution_id = p_institution_id
                  and exam_id = p_exam_id
                  and student_id = p_student_id
                  and deleted_at is null
                  and approval_status = 'approved'
                  and is_excluded_from_scoring = false
                order by attempt_number asc, approved_at asc nulls last, id asc
                limit 1;
            end if;

            if v_winner.id is not null then
                update public.answer_sheets
                set is_official_result = true
                where id = v_winner.id
                  and institution_id = p_institution_id;

                v_official_sheet_id := v_winner.id;
                v_official_score := v_winner.final_score;
                v_official_total := v_winner.total_marks;
                v_official_pct := v_winner.percentage;
            end if;
        end if;
    end if;

    -- Upsert student_exam_results while strictly PRESERVING is_excluded_from_publish!
    insert into public.student_exam_results (
        institution_id,
        exam_id,
        student_id,
        scoring_policy_used,
        approved_attempts_count,
        latest_unapproved_attempt_number,
        official_answer_sheet_id,
        official_score,
        official_total_marks,
        official_percentage,
        used_percentage_normalization,
        computed_at
    )
    values (
        p_institution_id,
        p_exam_id,
        p_student_id,
        v_exam.attempt_scoring_policy,
        v_approved_count,
        v_latest_unapproved,
        v_official_sheet_id,
        v_official_score,
        v_official_total,
        v_official_pct,
        v_used_norm,
        now()
    )
    on conflict (institution_id, exam_id, student_id)
    do update set
        scoring_policy_used = excluded.scoring_policy_used,
        approved_attempts_count = excluded.approved_attempts_count,
        latest_unapproved_attempt_number = excluded.latest_unapproved_attempt_number,
        official_answer_sheet_id = excluded.official_answer_sheet_id,
        official_score = excluded.official_score,
        official_total_marks = excluded.official_total_marks,
        official_percentage = excluded.official_percentage,
        used_percentage_normalization = excluded.used_percentage_normalization,
        computed_at = now(),
        updated_at = now()
    returning * into v_result;

    return v_result;
end;
$$;

revoke all on function private.recompute_student_exam_result(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function private.recompute_student_exam_result(uuid, uuid, uuid) to service_role;

-- ----------------------------------------------------------------------------
-- 5. Atomic Essay Grade Update + Official Result Recalculation + Audit Log
-- ----------------------------------------------------------------------------
create or replace function private.apply_essay_grade_atomic(
    p_institution_id uuid,
    p_answer_sheet_id uuid,
    p_question_order integer,
    p_selected_level smallint,
    p_awarded_score numeric,
    p_max_score numeric,
    p_examiner_id uuid,
    p_examiner_notes text,
    p_actor_role text,
    p_keep_approved_with_reason text default null
)
returns public.student_exam_results
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sheet public.answer_sheets;
    v_total_essay numeric(6,2);
    v_new_final numeric(6,2);
    v_next_status text;
    v_res public.student_exam_results;
begin
    select * into v_sheet
    from public.answer_sheets
    where id = p_answer_sheet_id
      and institution_id = p_institution_id
    for update;

    if not found then
        raise exception 'Answer sheet (%) not found in institution (%).', p_answer_sheet_id, p_institution_id;
    end if;

    insert into public.essay_manual_grades (
        institution_id, answer_sheet_id, question_order, selected_level,
        awarded_score, max_score, examiner_id, examiner_notes, graded_at
    )
    values (
        p_institution_id, p_answer_sheet_id, p_question_order, p_selected_level,
        p_awarded_score, p_max_score, p_examiner_id, p_examiner_notes, now()
    )
    on conflict (institution_id, answer_sheet_id, question_order)
    do update set
        selected_level = excluded.selected_level,
        awarded_score = excluded.awarded_score,
        max_score = excluded.max_score,
        examiner_id = excluded.examiner_id,
        examiner_notes = excluded.examiner_notes,
        graded_at = now(),
        updated_at = now();

    select coalesce(sum(awarded_score), 0.00)
    into v_total_essay
    from public.essay_manual_grades
    where institution_id = p_institution_id
      and answer_sheet_id = p_answer_sheet_id;

    v_new_final := least(v_sheet.total_marks, v_sheet.objective_score + v_total_essay);

    if v_sheet.approval_status = 'approved' and length(trim(coalesce(p_keep_approved_with_reason, ''))) >= 10 then
        v_next_status := 'approved';
    elsif v_sheet.approval_status = 'approved' then
        v_next_status := 'reviewed';
    else
        v_next_status := v_sheet.approval_status;
    end if;

    update public.answer_sheets
    set essay_score = v_total_essay,
        final_score = v_new_final,
        approval_status = v_next_status,
        updated_at = now()
    where id = p_answer_sheet_id
      and institution_id = p_institution_id;

    v_res := private.recompute_student_exam_result(p_institution_id, v_sheet.exam_id, v_sheet.student_id);

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id,
        p_examiner_id,
        p_actor_role,
        'essay_grade_applied',
        'answer_sheets',
        p_answer_sheet_id,
        coalesce(p_keep_approved_with_reason, 'Manual essay grading update'),
        jsonb_build_object(
            'question_order', p_question_order,
            'selected_level', p_selected_level,
            'awarded_score', p_awarded_score,
            'new_essay_score', v_total_essay,
            'new_final_score', v_new_final,
            'next_approval_status', v_next_status
        )
    );

    return v_res;
end;
$$;

revoke all on function private.apply_essay_grade_atomic(uuid, uuid, integer, smallint, numeric, numeric, uuid, text, text, text)
    from public, anon, authenticated;
grant execute on function private.apply_essay_grade_atomic(uuid, uuid, integer, smallint, numeric, numeric, uuid, text, text, text)
    to service_role;

-- ----------------------------------------------------------------------------
-- 6. Serialized QR Token Scan Verification & State Machine Enforcement
--    - NEVER receives or logs plaintext raw tokens (SHA-256 `p_token_hash` only!)
--    - Acquires `FOR UPDATE` on assignment + token to serialize Scan vs Revoke/Reissue
-- ----------------------------------------------------------------------------
create or replace function private.process_token_scan_atomic(
    p_institution_id uuid,
    p_token_hash text,
    p_idempotency_key uuid,
    p_operator_user_id uuid,
    p_operator_role text,
    p_source_type text,
    p_device_id text,
    p_device_platform text,
    p_objective_score numeric,
    p_total_marks numeric,
    p_confidence_score numeric default 1.000
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_token public.assignment_tokens;
    v_assignment public.student_exam_assignments;
    v_existing_idem public.answer_sheets;
    v_eff_status text;
    v_sheet_id uuid;
    v_approval_status text;
    v_review_reason text;
    v_conflict_id uuid;
begin
    -- 1. Check idempotency key first (safe retry)
    select * into v_existing_idem
    from public.answer_sheets
    where institution_id = p_institution_id
      and idempotency_key = p_idempotency_key
    limit 1;

    if found then
        return jsonb_build_object(
            'status', 'idempotent_ok',
            'answer_sheet_id', v_existing_idem.id,
            'approval_status', v_existing_idem.approval_status
        );
    end if;

    -- 2. Locate token by SHA-256 hash ONLY
    select * into v_token
    from public.assignment_tokens
    where institution_id = p_institution_id
      and token_hash = p_token_hash
    limit 1;

    if not found then
        return jsonb_build_object(
            'status', 'rejected_unrecognized_token',
            'error', 'UNRECOGNIZED_QR'
        );
    end if;

    -- 3. Serialize Scan vs Revoke vs Reissue by locking parent assignment FIRST, then token
    select * into v_assignment
    from public.student_exam_assignments
    where id = v_token.assignment_id
      and institution_id = p_institution_id
    for update;

    select * into v_token
    from public.assignment_tokens
    where id = v_token.id
      and institution_id = p_institution_id
    for update;

    v_eff_status := private.effective_token_status(v_token.token_state, v_token.token_expires_at);

    -- 4. Handle REVOKED -> Quarantine (never auto-grade, admin override only)
    if v_eff_status = 'revoked' then
        insert into public.omr_conflicts_queue (
            institution_id, exam_id, assignment_id, token_id, conflict_type,
            submitted_by, device_id, device_platform, payload_summary_json
        )
        values (
            p_institution_id, v_assignment.exam_id, v_assignment.id, v_token.id,
            'REVOKED_TOKEN_QUARANTINED', p_operator_user_id, p_device_id, p_device_platform,
            jsonb_build_object('token_hint', v_token.token_hint, 'objective_score', p_objective_score)
        )
        returning id into v_conflict_id;

        insert into public.audit_logs (
            institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
        )
        values (
            p_institution_id, p_operator_user_id, p_operator_role, 'revoked_token_scan_quarantined',
            'omr_conflicts_queue', v_conflict_id, 'Scanned revoked QR token routed to quarantine',
            jsonb_build_object('assignment_id', v_assignment.id, 'token_hint', v_token.token_hint)
        );

        return jsonb_build_object(
            'status', 'quarantined',
            'reason_code', 'REVOKED_TOKEN_QUARANTINED',
            'conflict_id', v_conflict_id
        );
    end if;

    -- 5. Handle CONSUMED with different idempotency_key -> DUPLICATE_SCAN_CONFLICT (zero silent overwrite)
    if v_eff_status = 'consumed' then
        insert into public.omr_conflicts_queue (
            institution_id, exam_id, assignment_id, token_id, conflict_type,
            submitted_by, device_id, device_platform, payload_summary_json
        )
        values (
            p_institution_id, v_assignment.exam_id, v_assignment.id, v_token.id,
            'DUPLICATE_SCAN_CONFLICT', p_operator_user_id, p_device_id, p_device_platform,
            jsonb_build_object(
                'token_hint', v_token.token_hint,
                'existing_sheet_id', v_token.consumed_by_sheet_id,
                'incoming_score', p_objective_score
            )
        )
        returning id into v_conflict_id;

        insert into public.audit_logs (
            institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
        )
        values (
            p_institution_id, p_operator_user_id, p_operator_role, 'duplicate_scan_conflict',
            'omr_conflicts_queue', v_conflict_id, 'Duplicate scan on consumed token blocked from silent overwrite',
            jsonb_build_object('assignment_id', v_assignment.id, 'token_hint', v_token.token_hint)
        );

        return jsonb_build_object(
            'status', 'conflict',
            'reason_code', 'DUPLICATE_SCAN_CONFLICT',
            'conflict_id', v_conflict_id,
            'existing_sheet_id', v_token.consumed_by_sheet_id
        );
    end if;

    -- 6. Handle ACTIVE or DERIVED EXPIRED -> Create Answer Sheet & Consume Token atomically
    if v_eff_status = 'expired' then
        v_approval_status := 'pending_review';
        v_review_reason := 'EXPIRED_TOKEN_USED';
    elsif p_confidence_score < 0.850 then
        v_approval_status := 'pending_review';
        v_review_reason := 'LOW_OMR_CONFIDENCE';
    else
        v_approval_status := 'auto_graded';
        v_review_reason := null;
    end if;

    insert into public.answer_sheets (
        institution_id, exam_id, exam_version_id, student_id, attempt_number,
        assignment_id, token_id, idempotency_key, source_type, device_id,
        device_platform, scanned_by, objective_score, essay_score, final_score,
        total_marks, confidence_score, approval_status, review_reason
    )
    values (
        p_institution_id, v_assignment.exam_id, v_assignment.exam_version_id,
        v_assignment.student_id, v_assignment.attempt_number, v_assignment.id,
        v_token.id, p_idempotency_key, p_source_type, p_device_id,
        p_device_platform, p_operator_user_id, p_objective_score, 0.00,
        p_objective_score, p_total_marks, p_confidence_score,
        v_approval_status, v_review_reason
    )
    returning id into v_sheet_id;

    update public.assignment_tokens
    set token_state = 'consumed',
        consumed_at = now(),
        consumed_by_sheet_id = v_sheet_id
    where id = v_token.id
      and institution_id = p_institution_id;

    update public.student_exam_assignments
    set assignment_status = 'graded',
        updated_at = now()
    where id = v_assignment.id
      and institution_id = p_institution_id;

    if v_eff_status = 'expired' then
        insert into public.audit_logs (
            institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
        )
        values (
            p_institution_id, p_operator_user_id, p_operator_role, 'expired_token_scan_flagged',
            'answer_sheets', v_sheet_id, 'Late scan of printed sheet with expired token routed to pending_review',
            jsonb_build_object('assignment_id', v_assignment.id, 'token_hint', v_token.token_hint)
        );
    end if;

    return jsonb_build_object(
        'status', 'accepted',
        'effective_token_status', v_eff_status,
        'answer_sheet_id', v_sheet_id,
        'approval_status', v_approval_status,
        'review_reason', v_review_reason
    );
end;
$$;

revoke all on function private.process_token_scan_atomic(uuid, text, uuid, uuid, text, text, text, text, numeric, numeric, numeric)
    from public, anon, authenticated;
grant execute on function private.process_token_scan_atomic(uuid, text, uuid, uuid, text, text, text, text, numeric, numeric, numeric)
    to service_role;
