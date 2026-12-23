-- ============================================================================
-- SEAS OMR — Stage 3 Migration 01: Complete Functional Workflows & Server Guards
-- Additive, 100% Backward-Compatible with Rev 5, Stage A, Pilot, and Stage 2.
--
-- Scope:
--   1. Support `paused` status on `public.teacher_assignments` (active | paused | ended)
--   2. Protect questions referenced by locked `exam_version_questions` against hard deletion
--   3. Atomic server-side Exam Version & Snapshot generator (`private.create_locked_exam_version`)
--   4. Atomic server-side OMR Results Review / Approve / Publish separation
--      (`private.approve_answer_sheet_atomic`, `private.publish_exam_results_atomic`)
--   5. Atomic server-side Audited Tuition Payment Reversal (`private.reverse_tuition_payment_atomic`)
--   6. FCM Device Push Token Registry (`public.user_device_tokens`) with strict own-user RLS
--
-- PostgreSQL Target: 17.12
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Support `paused` status on `public.teacher_assignments`
-- ----------------------------------------------------------------------------
alter table public.teacher_assignments
    drop constraint if exists teacher_assignments_assignment_status_check;

alter table public.teacher_assignments
    add constraint teacher_assignments_assignment_status_check
    check (assignment_status in ('active', 'paused', 'ended'));

-- ----------------------------------------------------------------------------
-- 2. Protect Questions Used in Locked Exam Versions Against Destructive Delete
--    (Editing source questions NEVER affects locked `exam_version_questions`
--     snapshots; hard deletion is blocked to preserve historical audit lineage!)
-- ----------------------------------------------------------------------------
create or replace function private.enforce_question_locked_version_lineage()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if exists (
        select 1
        from public.exam_version_questions evq
        join public.exam_versions ev
          on ev.id = evq.exam_version_id
         and ev.institution_id = evq.institution_id
        where evq.source_question_id = old.id
          and evq.institution_id = old.institution_id
          and ev.is_locked = true
    ) then
        raise exception 'QUESTION_LOCKED_IN_EXAM_VERSION: cannot delete question (%) referenced by a locked exam version; archive it instead.',
            old.id
            using errcode = 'check_violation';
    end if;
    return old;
end;
$$;

revoke all on function private.enforce_question_locked_version_lineage() from public, anon, authenticated;

drop trigger if exists trg_questions_locked_version_lineage on public.questions;
create trigger trg_questions_locked_version_lineage
    before delete on public.questions
    for each row execute function private.enforce_question_locked_version_lineage();

-- ----------------------------------------------------------------------------
-- 3. Atomic Server-Side Multi-Version Exam Snapshot Lock (`MCQ` & `TRUE_FALSE` ONLY)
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
    v_opts jsonb;
    v_order integer := 0;
    v_total_marks numeric(8,2) := 0;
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

    -- Pre-validate all questions & compute total marks BEFORE inserting header (`version_total_marks > 0`)
    foreach v_qid in array p_question_ids loop
        select q.id, q.question_type, q.max_marks
        into v_q
        from public.questions q
        where q.id = v_qid
          and q.institution_id = p_institution_id
          and q.deleted_at is null;

        if not found then
            raise exception 'QUESTION_NOT_FOUND_IN_TENANT: %', v_qid
                using errcode = 'foreign_key_violation';
        end if;

        if v_q.question_type not in ('MCQ', 'TRUE_FALSE') then
            raise exception 'UNSUPPORTED_OMR_QUESTION_TYPE: exam version (%) allows only MCQ and TRUE_FALSE (got %).',
                v_clean_code, v_q.question_type
                using errcode = 'check_violation';
        end if;

        v_total_marks := v_total_marks + v_q.max_marks;
    end loop;

    if v_total_marks <= 0 then
        raise exception 'INVALID_EXAM_TOTAL_MARKS' using errcode = 'check_violation';
    end if;

    insert into public.exam_versions (
        institution_id, exam_id, version_code, is_locked, version_total_marks
    )
    values (
        p_institution_id, p_exam_id, v_clean_code, false, v_total_marks
    )
    returning id into v_version_id;

    foreach v_qid in array p_question_ids loop
        select q.id, q.question_type, q.question_text, q.option_label_style,
               q.correct_answer, q.max_marks, q.author_teacher_id
        into v_q
        from public.questions q
        where q.id = v_qid
          and q.institution_id = p_institution_id
          and q.deleted_at is null;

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

        v_order := v_order + 1;

        insert into public.exam_version_questions (
            institution_id, exam_id, exam_version_id, question_order,
            section_type, source_question_id, contributor_teacher_id,
            question_text_snapshot, option_label_style_snapshot,
            options_snapshot_json, mapped_correct_option, marks, snapshot_hash
        )
        values (
            p_institution_id, p_exam_id, v_version_id, v_order,
            v_q.question_type, v_q.id, v_q.author_teacher_id,
            v_q.question_text, v_q.option_label_style,
            v_opts, v_q.correct_answer, v_q.max_marks,
            encode(
                extensions.digest(
                    v_q.id::text || '|' || v_q.question_text || '|' || coalesce(v_q.correct_answer, '') || '|' || v_opts::text,
                    'sha256'
                ),
                'hex'
            )
        );
    end loop;

    -- Lock header permanently (`trg_lock_exam_version_header` sets locked_at & blocks future edits)
    update public.exam_versions
    set version_total_marks = v_total_marks,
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
        'is_locked', true
    );
end;
$$;

revoke all on function private.create_locked_exam_version(uuid, uuid, text, uuid[], uuid) from public, anon, authenticated;
grant execute on function private.create_locked_exam_version(uuid, uuid, text, uuid[], uuid) to service_role;

-- ----------------------------------------------------------------------------
-- 4. Atomic Server-Side Results Approval & Publishing Separation
--    - Blocks approving sheets with unresolved `requires_review = true`
--    - Recomputes `student_exam_results` atomically inside transaction
-- ----------------------------------------------------------------------------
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
begin
    select id, exam_id, student_id, approval_status, final_score, total_marks
    into v_sheet
    from public.answer_sheets
    where id = p_sheet_id
      and institution_id = p_institution_id
      and deleted_at is null
    for update;

    if not found then
        raise exception 'ANSWER_SHEET_NOT_FOUND';
    end if;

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
        'final_score', v_sheet.final_score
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
    v_pending_review integer;
    v_approved_count integer;
begin
    if not exists (
        select 1 from public.exams
        where id = p_exam_id and institution_id = p_institution_id and deleted_at is null
    ) then
        raise exception 'EXAM_NOT_FOUND';
    end if;

    select count(*) into v_pending_review
    from public.answer_sheets
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and approval_status = 'pending_review'
      and is_excluded_from_scoring = false
      and deleted_at is null;

    if v_pending_review > 0 then
        raise exception 'UNRESOLVED_REVIEWS_EXIST: % answer sheet(s) require human review before publishing exam (%).',
            v_pending_review, p_exam_id
            using errcode = 'check_violation';
    end if;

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

-- ----------------------------------------------------------------------------
-- 5. Atomic Server-Side Audited Tuition Payment Reversal (NEVER deletes verified payment!)
--    Also refines `private.recalculate_student_fee_account(uuid)` so full reversals
--    (`payment_status = 'reversed'`) are never double-subtracted alongside other verified payments.
-- ----------------------------------------------------------------------------
create or replace function private.recalculate_student_fee_account(p_account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_acct record;
    v_charged numeric(12,2);
    v_discounts numeric(12,2);
    v_paid numeric(12,2);
    v_reversed numeric(12,2);
    v_net_paid numeric(12,2);
    v_balance numeric(12,2);
    v_has_overdue boolean;
    v_status text;
begin
    select id, institution_id, student_id, is_exempted
    into v_acct
    from public.student_fee_accounts
    where id = p_account_id
    for update;

    if not found then
        return;
    end if;

    select
        coalesce(sum(c.gross_amount), 0),
        coalesce(sum(c.discount_amount), 0),
        coalesce(bool_or(c.due_date is not null and c.due_date < current_date), false)
    into v_charged, v_discounts, v_has_overdue
    from public.student_fee_charges c
    where c.account_id = p_account_id
      and c.deleted_at is null;

    select coalesce(sum(p.amount), 0)
    into v_paid
    from public.student_fee_payments p
    where p.account_id = p_account_id
      and p.payment_status = 'verified';

    -- Subtract ONLY partial reversals on still-verified payments (full reversals already changed payment_status='reversed')
    select coalesce(sum(r.reversed_amount), 0)
    into v_reversed
    from public.student_fee_reversals r
    join public.student_fee_payments p
      on p.id = r.payment_id
     and p.institution_id = r.institution_id
    where r.account_id = p_account_id
      and p.payment_status = 'verified';

    v_net_paid := greatest(v_paid - v_reversed, 0);
    v_balance := (v_charged - v_discounts) - v_net_paid;

    if v_acct.is_exempted then
        v_status := 'exempted';
    elsif v_balance <= 0 then
        v_status := 'clear';
    elsif v_has_overdue then
        v_status := 'overdue';
    elsif v_net_paid > 0 then
        v_status := 'partial';
    else
        v_status := 'partial';
    end if;

    update public.student_fee_accounts
    set total_charged = v_charged,
        total_discounts = v_discounts,
        total_paid = v_net_paid,
        balance_due = v_balance,
        account_status = v_status,
        updated_at = now()
    where id = p_account_id;

    if v_acct.is_exempted or v_balance <= 0 then
        update public.student_result_holds
        set hold_status = 'released',
            released_at = now(),
            release_reason = case when v_acct.is_exempted then 'auto_released_exempted' else 'auto_released_balance_settled' end,
            updated_at = now()
        where institution_id = v_acct.institution_id
          and student_id = v_acct.student_id
          and hold_status = 'active';
    end if;
end;
$$;

revoke all on function private.recalculate_student_fee_account(uuid) from public, anon, authenticated;
grant execute on function private.recalculate_student_fee_account(uuid) to service_role;

create or replace function private.reverse_tuition_payment_atomic(
    p_institution_id uuid,
    p_payment_id uuid,
    p_actor_id uuid,
    p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_pay record;
    v_rev_id uuid;
begin
    if nullif(trim(coalesce(p_reason, '')), '') is null then
        raise exception 'REVERSAL_REASON_REQUIRED' using errcode = 'check_violation';
    end if;

    select id, account_id, student_id, amount, currency_code, payment_status
    into v_pay
    from public.student_fee_payments
    where id = p_payment_id
      and institution_id = p_institution_id
    for update;

    if not found then
        raise exception 'PAYMENT_NOT_FOUND';
    end if;

    if v_pay.payment_status <> 'verified' then
        raise exception 'ONLY_VERIFIED_PAYMENTS_CAN_BE_REVERSED: current status is %.', v_pay.payment_status
            using errcode = 'check_violation';
    end if;

    insert into public.student_fee_reversals (
        institution_id, payment_id, account_id, reversed_amount, reason, reversed_by
    )
    values (
        p_institution_id, v_pay.id, v_pay.account_id, v_pay.amount, trim(p_reason), p_actor_id
    )
    returning id into v_rev_id;

    update public.student_fee_payments
    set payment_status = 'reversed',
        updated_at = now()
    where id = v_pay.id;

    perform private.recalculate_student_fee_account(v_pay.account_id);

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id,
        p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'accountant'),
        'TUITION_PAYMENT_REVERSED',
        'student_fee_payments',
        v_pay.id,
        trim(p_reason),
        jsonb_build_object('reversal_id', v_rev_id, 'reversed_amount', v_pay.amount, 'student_id', v_pay.student_id)
    );

    return jsonb_build_object(
        'reversal_id', v_rev_id,
        'payment_id', v_pay.id,
        'reversed_amount', v_pay.amount,
        'status', 'reversed'
    );
end;
$$;

revoke all on function private.reverse_tuition_payment_atomic(uuid, uuid, uuid, text) from public, anon, authenticated;
grant execute on function private.reverse_tuition_payment_atomic(uuid, uuid, uuid, text) to service_role;

-- ----------------------------------------------------------------------------
-- 6. FCM Push Notification Device Token Registry (`public.user_device_tokens`)
-- ----------------------------------------------------------------------------
create table if not exists public.user_device_tokens (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references public.users(id) on delete cascade,
    institution_id uuid references public.institutions(id) on delete cascade,
    platform text not null check (platform in ('android', 'windows', 'ios', 'linux', 'web')),
    fcm_token text not null,
    device_label text,
    is_active boolean not null default true,
    last_seen_at timestamptz not null default now(),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (user_id, fcm_token)
);

create index if not exists idx_user_device_tokens_user_active
    on public.user_device_tokens(user_id, is_active);
create index if not exists idx_user_device_tokens_inst
    on public.user_device_tokens(institution_id) where institution_id is not null;

drop trigger if exists trg_user_device_tokens_updated_at on public.user_device_tokens;
create trigger trg_user_device_tokens_updated_at before update on public.user_device_tokens
    for each row execute function private.touch_updated_at();

alter table public.user_device_tokens enable row level security;

drop policy if exists "rls_user_device_tokens_select" on public.user_device_tokens;
create policy "rls_user_device_tokens_select" on public.user_device_tokens
    for select to authenticated
    using (user_id = (select auth.uid()));

drop policy if exists "rls_user_device_tokens_insert" on public.user_device_tokens;
create policy "rls_user_device_tokens_insert" on public.user_device_tokens
    for insert to authenticated
    with check (
        user_id = (select auth.uid())
        and (
            institution_id is null
            or institution_id = (select private.current_user_institution_id())
        )
    );

drop policy if exists "rls_user_device_tokens_update" on public.user_device_tokens;
create policy "rls_user_device_tokens_update" on public.user_device_tokens
    for update to authenticated
    using (user_id = (select auth.uid()))
    with check (user_id = (select auth.uid()));

drop policy if exists "rls_user_device_tokens_delete" on public.user_device_tokens;
create policy "rls_user_device_tokens_delete" on public.user_device_tokens
    for delete to authenticated
    using (user_id = (select auth.uid()));
