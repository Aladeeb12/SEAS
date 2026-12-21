-- ============================================================================
-- SEAS OMR — Rapid School Pilot Migration 03
-- Scope:
--   1. Server-Authoritative Business Functions & Integrity Triggers:
--      - `private.student_result_is_held(institution_id, exam_id, student_id)`
--      - `private.recalculate_student_fee_account(account_id)`
--      - `private.approve_attendance_session(session_id, actor_id)`
--      - `private.verify_tuition_payment(payment_id, verifier_id, approve, reason)`
--      - Attendance history audit triggers (daily & lesson)
--      - Homework submission guard (no auto-0, max_score check, student cannot self-grade)
--      - Verified Tuition Payment immutability trigger + charge/reversal auto-recalc
--      - Result Hold audit trail trigger
--   2. Strict Multi-Tenant RLS Policies (1 policy per (table, cmd) `TO authenticated`,
--      `(select ...)` InitPlan wrapped) across ALL 17 Pilot tables
--   3. Integrate Optional Fee Result Hold into `rls_student_exam_results_select`
--      and `rls_answer_sheets_select` (Student/Guardian branch ONLY; zero score mutation!)
--   4. Upgrade `rls_announcements_select` for class scoping + expiration
--   5. Private Storage Buckets (`homework-uploads`, `fee-receipts`, `announcement-attachments`)
--
-- PostgreSQL Target: 17.12
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Helper: Linked Guardian Student IDs (General & Class Scope)
-- ----------------------------------------------------------------------------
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
      and sg.deleted_at is null;
$$;

revoke all on function private.current_user_student_ids() from public, anon;
grant execute on function private.current_user_student_ids() to authenticated, service_role;

create or replace function private.current_user_academic_unit_ids()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select distinct s.academic_unit_id
    from public.students s
    where s.id in (select private.current_user_student_ids())
      and s.academic_unit_id is not null
      and s.deleted_at is null;
$$;

revoke all on function private.current_user_academic_unit_ids() from public, anon;
grant execute on function private.current_user_academic_unit_ids() to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 2. Optional Fee-Based Result Access Hold Evaluator (Read-Only Guard)
--    NEVER alters or deletes student_exam_results or answer_sheets!
-- ----------------------------------------------------------------------------
create or replace function private.student_result_is_held(
    p_institution_id uuid,
    p_exam_id uuid,
    p_student_id uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_policy record;
    v_total_due numeric(12,2);
    v_all_exempt boolean;
begin
    -- 1. Explicit administrative exemption ALWAYS releases hold immediately
    if exists (
        select 1
        from public.student_result_holds h
        where h.institution_id = p_institution_id
          and h.student_id = p_student_id
          and h.hold_status = 'exempted'
          and (h.exam_id is null or h.exam_id = p_exam_id)
    ) then
        return false;
    end if;

    -- 2. Explicit active per-student/exam hold
    if exists (
        select 1
        from public.student_result_holds h
        where h.institution_id = p_institution_id
          and h.student_id = p_student_id
          and h.hold_status = 'active'
          and (h.exam_id is null or h.exam_id = p_exam_id)
    ) then
        return true;
    end if;

    -- 3. Institutional Result Access Policy (optional; default is unrestricted/inactive)
    select p.policy_mode, p.min_arrears_amount, p.target_exam_ids, p.is_active
    into v_policy
    from public.result_access_policies p
    where p.institution_id = p_institution_id
    limit 1;

    if not found or v_policy.is_active = false or v_policy.policy_mode in ('unrestricted', 'warning_banner') then
        return false;
    end if;

    -- Check non-exempted outstanding balance across active student fee accounts
    select
        coalesce(sum(case when a.is_exempted then 0 else greatest(a.balance_due, 0) end), 0),
        coalesce(bool_and(a.is_exempted), false)
    into v_total_due, v_all_exempt
    from public.student_fee_accounts a
    where a.institution_id = p_institution_id
      and a.student_id = p_student_id;

    if v_all_exempt or v_total_due <= 0 then
        return false;
    end if;

    if v_policy.policy_mode = 'hold_specific_exams' then
        return p_exam_id = any(v_policy.target_exam_ids);
    end if;

    if v_policy.policy_mode = 'custom_threshold' then
        return v_policy.min_arrears_amount > 0 and v_total_due >= v_policy.min_arrears_amount;
    end if;

    return false;
end;
$$;

revoke all on function private.student_result_is_held(uuid, uuid, uuid) from public, anon;
grant execute on function private.student_result_is_held(uuid, uuid, uuid) to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 3. Tuition Fee Account Atomic Recalculation & Auto-Release of Settled Holds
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

    select coalesce(sum(r.reversed_amount), 0)
    into v_reversed
    from public.student_fee_reversals r
    where r.account_id = p_account_id;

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

    -- Auto-release active fee holds once balance is settled or exempted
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

-- ----------------------------------------------------------------------------
-- 4. Attendance Approval & Post-Approval Notification Dispatch (Atomic RPC)
--    STRICT RULE: Absence notifications are NEVER sent before approval!
-- ----------------------------------------------------------------------------
create or replace function private.approve_attendance_session(
    p_session_id uuid,
    p_actor_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sess record;
    v_absent record;
    v_recipient uuid;
    v_notified_count integer := 0;
    v_propagated_count integer := 0;
    v_dedup text;
begin
    select *
    into v_sess
    from public.attendance_sessions
    where id = p_session_id
    for update;

    if not found then
        raise exception 'ATTENDANCE_SESSION_NOT_FOUND';
    end if;

    update public.attendance_sessions
    set approval_status = 'approved',
        approved_by = p_actor_id,
        approved_at = now(),
        locked_at = now(),
        updated_at = now()
    where id = p_session_id;

    if v_sess.attendance_mode = 'daily' then
        update public.daily_attendance
        set approval_status = 'approved',
            approved_by = p_actor_id,
            approved_at = now(),
            updated_at = now()
        where session_id = p_session_id;

        -- Propagate approved daily absences to lesson_attendance sessions of the same day/unit
        for v_absent in
            select da.student_id, da.attendance_date, s.full_name
            from public.daily_attendance da
            join public.students s on s.id = da.student_id and s.institution_id = da.institution_id
            where da.session_id = p_session_id
              and da.status = 'absent'
        loop
            update public.lesson_attendance la
            set status = 'absent',
                inherited_from_daily = true,
                modified_by = p_actor_id,
                updated_at = now()
            where la.institution_id = v_sess.institution_id
              and la.student_id = v_absent.student_id
              and la.attendance_date = v_absent.attendance_date
              and la.override_reason is null
              and la.status <> 'absent';
            v_propagated_count := v_propagated_count + 1;

            -- Notify linked guardians + student account (DEDUPLICATED)
            v_dedup := 'att_daily_absent:' || v_absent.student_id::text || ':' || v_absent.attendance_date::text;
            for v_recipient in
                select distinct u_id from (
                    select s.user_id as u_id
                    from public.students s
                    where s.id = v_absent.student_id and s.user_id is not null
                    union all
                    select g.user_id as u_id
                    from public.student_guardians sg
                    join public.guardians g on g.id = sg.guardian_id and g.institution_id = sg.institution_id
                    where sg.institution_id = v_sess.institution_id
                      and sg.student_id = v_absent.student_id
                      and sg.deleted_at is null
                      and sg.can_receive_announcements = true
                      and g.user_id is not null
                      and g.is_active = true
                      and g.deleted_at is null
                ) r
            loop
                insert into public.notifications (
                    institution_id, user_id, student_id, event_type, title, body, deep_link_route, dedup_key
                )
                values (
                    v_sess.institution_id,
                    v_recipient,
                    v_absent.student_id,
                    'attendance_absent_daily',
                    'إشعار غياب يومي معتمد',
                    'تم اعتماد غياب الطالب ' || v_absent.full_name || ' بتاريخ ' || v_absent.attendance_date::text,
                    '/portal/attendance',
                    v_dedup
                )
                on conflict (institution_id, user_id, dedup_key) where dedup_key is not null do nothing;
                v_notified_count := v_notified_count + 1;
            end loop;
        end loop;
    else
        update public.lesson_attendance
        set approval_status = 'approved',
            approved_by = p_actor_id,
            approved_at = now(),
            updated_at = now()
        where session_id = p_session_id;

        for v_absent in
            select la.student_id, la.attendance_date, la.timetable_slot_id, s.full_name
            from public.lesson_attendance la
            join public.students s on s.id = la.student_id and s.institution_id = la.institution_id
            where la.session_id = p_session_id
              and la.status = 'absent'
        loop
            v_dedup := 'att_lesson_absent:' || v_absent.student_id::text || ':' || v_absent.timetable_slot_id::text || ':' || v_absent.attendance_date::text;
            for v_recipient in
                select distinct u_id from (
                    select s.user_id as u_id
                    from public.students s
                    where s.id = v_absent.student_id and s.user_id is not null
                    union all
                    select g.user_id as u_id
                    from public.student_guardians sg
                    join public.guardians g on g.id = sg.guardian_id and g.institution_id = sg.institution_id
                    where sg.institution_id = v_sess.institution_id
                      and sg.student_id = v_absent.student_id
                      and sg.deleted_at is null
                      and sg.can_receive_announcements = true
                      and g.user_id is not null
                      and g.is_active = true
                      and g.deleted_at is null
                ) r
            loop
                insert into public.notifications (
                    institution_id, user_id, student_id, event_type, title, body, deep_link_route, dedup_key
                )
                values (
                    v_sess.institution_id,
                    v_recipient,
                    v_absent.student_id,
                    'attendance_absent_lesson',
                    'إشعار غياب عن حصة دراسية',
                    'تم اعتماد غياب الطالب ' || v_absent.full_name || ' عن الحصة بتاريخ ' || v_absent.attendance_date::text,
                    '/portal/attendance',
                    v_dedup
                )
                on conflict (institution_id, user_id, dedup_key) where dedup_key is not null do nothing;
                v_notified_count := v_notified_count + 1;
            end loop;
        end loop;
    end if;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, metadata_json
    )
    values (
        v_sess.institution_id,
        p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'teacher'),
        'ATTENDANCE_SESSION_APPROVED',
        'attendance_sessions',
        p_session_id,
        jsonb_build_object(
            'attendance_mode', v_sess.attendance_mode,
            'attendance_date', v_sess.attendance_date,
            'notified_count', v_notified_count,
            'propagated_count', v_propagated_count
        )
    );

    return jsonb_build_object(
        'session_id', p_session_id,
        'approval_status', 'approved',
        'notified_count', v_notified_count,
        'propagated_count', v_propagated_count
    );
end;
$$;

revoke all on function private.approve_attendance_session(uuid, uuid) from public, anon, authenticated;
grant execute on function private.approve_attendance_session(uuid, uuid) to service_role;

-- ----------------------------------------------------------------------------
-- 5. Tuition Payment Atomic Verification (Maker-Checker + Receipt + Recalc)
-- ----------------------------------------------------------------------------
create or replace function private.verify_tuition_payment(
    p_payment_id uuid,
    p_verifier_id uuid,
    p_approve boolean,
    p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_pay record;
    v_verifier_is_owner boolean;
    v_receipt text;
begin
    select *
    into v_pay
    from public.student_fee_payments
    where id = p_payment_id
    for update;

    if not found then
        raise exception 'TUITION_PAYMENT_NOT_FOUND';
    end if;

    if v_pay.payment_status not in ('pending', 'submitted') then
        raise exception 'TUITION_PAYMENT_ALREADY_FINALIZED: status=%', v_pay.payment_status
            using errcode = 'check_violation';
    end if;

    -- Maker-Checker check: recorder cannot verify own payment unless institution_owner with audit
    select exists(
        select 1 from public.user_roles ur
        where ur.user_id = p_verifier_id
          and ur.institution_id = v_pay.institution_id
          and ur.role_code = 'institution_owner'
          and ur.is_active = true
    ) into v_verifier_is_owner;

    if p_approve and v_pay.recorded_by = p_verifier_id and not v_verifier_is_owner then
        raise exception 'MAKER_CHECKER_VIOLATION: payment recorder cannot verify their own tuition payment.'
            using errcode = 'insufficient_privilege';
    end if;

    if p_approve then
        v_receipt := coalesce(
            v_pay.receipt_number,
            'RCP-' || to_char(now() at time zone 'UTC', 'YYYYMMDD') || '-' || upper(substr(replace(v_pay.id::text, '-', ''), 1, 8))
        );

        update public.student_fee_payments
        set payment_status = 'verified',
            receipt_number = v_receipt,
            verified_by = p_verifier_id,
            verified_at = now(),
            updated_at = now()
        where id = p_payment_id;

        perform private.recalculate_student_fee_account(v_pay.account_id);
    else
        update public.student_fee_payments
        set payment_status = 'rejected',
            verified_by = p_verifier_id,
            verified_at = now(),
            rejection_reason = coalesce(nullif(trim(p_reason), ''), 'Rejected during verification'),
            updated_at = now()
        where id = p_payment_id;
    end if;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
    )
    values (
        v_pay.institution_id,
        p_verifier_id,
        coalesce((select role from public.users where id = p_verifier_id), 'accountant'),
        case when p_approve then 'TUITION_PAYMENT_VERIFIED' else 'TUITION_PAYMENT_REJECTED' end,
        'student_fee_payments',
        p_payment_id,
        p_reason,
        jsonb_build_object(
            'account_id', v_pay.account_id,
            'student_id', v_pay.student_id,
            'amount', v_pay.amount,
            'currency_code', v_pay.currency_code,
            'payment_method', v_pay.payment_method,
            'receipt_number', v_receipt
        )
    );

    return jsonb_build_object(
        'payment_id', p_payment_id,
        'payment_status', case when p_approve then 'verified' else 'rejected' end,
        'receipt_number', v_receipt
    );
end;
$$;

revoke all on function private.verify_tuition_payment(uuid, uuid, boolean, text) from public, anon, authenticated;
grant execute on function private.verify_tuition_payment(uuid, uuid, boolean, text) to service_role;

-- ----------------------------------------------------------------------------
-- 6. Integrity & Audit Triggers
-- ----------------------------------------------------------------------------

-- 6.1 Attendance change audit history
create or replace function private.log_attendance_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_scope text := tg_argv[0];
begin
    if tg_op = 'INSERT' or old.status is distinct from new.status then
        insert into public.attendance_audit_history (
            institution_id, record_scope, record_id, student_id, old_status, new_status, reason, changed_by
        )
        values (
            new.institution_id,
            v_scope,
            new.id,
            new.student_id,
            case when tg_op = 'UPDATE' then old.status else null end,
            new.status,
            coalesce(to_jsonb(new) ->> 'reason', to_jsonb(new) ->> 'override_reason'),
            coalesce(new.modified_by, new.recorded_by, (select auth.uid()))
        );
    end if;
    return new;
end;
$$;

revoke all on function private.log_attendance_change() from public, anon, authenticated;

drop trigger if exists trg_daily_attendance_history on public.daily_attendance;
create trigger trg_daily_attendance_history
    after insert or update on public.daily_attendance
    for each row execute function private.log_attendance_change('daily');

drop trigger if exists trg_lesson_attendance_history on public.lesson_attendance;
create trigger trg_lesson_attendance_history
    after insert or update on public.lesson_attendance
    for each row execute function private.log_attendance_change('lesson');

-- 6.2 Homework submission guard (max_score check + prevent student self-grading + no ungraded score)
create or replace function private.guard_homework_submission()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_max_score numeric(6,2);
    v_is_student_only boolean;
begin
    select hw.max_score
    into v_max_score
    from public.homework_assignments hw
    where hw.id = new.homework_id
      and hw.institution_id = new.institution_id;

    if new.awarded_score is not null and v_max_score is not null and new.awarded_score > v_max_score then
        raise exception 'HOMEWORK_SCORE_EXCEEDS_MAX: awarded_score (%) exceeds max_score (%).', new.awarded_score, v_max_score
            using errcode = 'check_violation';
    end if;

    -- Prevent students from modifying grading fields when acting via authenticated role
    if (select auth.uid()) is not null then
        v_is_student_only := (select private.has_institution_role(array['student']))
            and not (select private.current_user_has_permission('homework.grade'))
            and not (select private.current_user_has_permission('homework.approve'));

        if v_is_student_only then
            if tg_op = 'INSERT' then
                if new.awarded_score is not null or new.grading_status <> 'pending_review' or new.approved_at is not null then
                    raise exception 'HOMEWORK_SELF_GRADE_FORBIDDEN' using errcode = 'insufficient_privilege';
                end if;
            elsif tg_op = 'UPDATE' then
                if new.awarded_score is distinct from old.awarded_score
                   or new.grading_status is distinct from old.grading_status
                   or new.graded_by is distinct from old.graded_by
                   or new.approved_by is distinct from old.approved_by
                   or new.approved_at is distinct from old.approved_at then
                    raise exception 'HOMEWORK_SELF_GRADE_FORBIDDEN' using errcode = 'insufficient_privilege';
                end if;
            end if;
        end if;
    end if;

    return new;
end;
$$;

revoke all on function private.guard_homework_submission() from public, anon, authenticated;

drop trigger if exists trg_homework_submissions_guard on public.homework_submissions;
create trigger trg_homework_submissions_guard
    before insert or update on public.homework_submissions
    for each row execute function private.guard_homework_submission();

-- 6.3 Tuition Payment Immutability (Verified Payments CANNOT be edited or deleted silently!)
create or replace function private.enforce_tuition_payment_immutability()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if tg_op = 'DELETE' then
        if old.payment_status in ('verified', 'reversed') then
            raise exception 'TUITION_PAYMENT_IMMUTABLE: verified payments cannot be deleted; record an audited reversal instead.'
                using errcode = 'insufficient_privilege';
        end if;
        return old;
    end if;

    if tg_op = 'UPDATE' and old.payment_status in ('verified', 'reversed') then
        -- Allow ONLY status transition verified -> reversed via reversal workflow
        if old.payment_status = 'verified'
           and new.payment_status = 'reversed'
           and new.amount = old.amount
           and new.receipt_number is not distinct from old.receipt_number
           and new.payment_method = old.payment_method
           and new.account_id = old.account_id
           and new.student_id = old.student_id then
            return new;
        end if;
        raise exception 'TUITION_PAYMENT_IMMUTABLE: verified tuition payments cannot be altered silently.'
            using errcode = 'insufficient_privilege';
    end if;

    return new;
end;
$$;

revoke all on function private.enforce_tuition_payment_immutability() from public, anon, authenticated;

drop trigger if exists trg_student_fee_payments_immutable on public.student_fee_payments;
create trigger trg_student_fee_payments_immutable
    before update or delete on public.student_fee_payments
    for each row execute function private.enforce_tuition_payment_immutability();

-- 6.4 Auto-recalculate Student Fee Account on charge / reversal changes
create or replace function private.trg_recalc_fee_account_from_child()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_acct_id uuid := coalesce(new.account_id, old.account_id);
begin
    if v_acct_id is not null then
        perform private.recalculate_student_fee_account(v_acct_id);
    end if;
    return coalesce(new, old);
end;
$$;

revoke all on function private.trg_recalc_fee_account_from_child() from public, anon, authenticated;

drop trigger if exists trg_student_fee_charges_recalc on public.student_fee_charges;
create trigger trg_student_fee_charges_recalc
    after insert or update or delete on public.student_fee_charges
    for each row execute function private.trg_recalc_fee_account_from_child();

drop trigger if exists trg_student_fee_reversals_recalc on public.student_fee_reversals;
create trigger trg_student_fee_reversals_recalc
    after insert on public.student_fee_reversals
    for each row execute function private.trg_recalc_fee_account_from_child();

-- 6.5 Audit trail on Result Hold creation / exemption / release
create or replace function private.audit_student_result_hold()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
    )
    values (
        new.institution_id,
        coalesce((select auth.uid()), new.released_by, new.created_by),
        coalesce((select private.current_user_role()), 'system'),
        case
            when tg_op = 'INSERT' then 'RESULT_HOLD_CREATED'
            else 'RESULT_HOLD_' || upper(new.hold_status)
        end,
        'student_result_holds',
        new.id,
        coalesce(new.release_reason, new.reason),
        jsonb_build_object(
            'student_id', new.student_id,
            'exam_id', new.exam_id,
            'hold_status', new.hold_status
        )
    );
    return new;
end;
$$;

revoke all on function private.audit_student_result_hold() from public, anon, authenticated;

drop trigger if exists trg_student_result_holds_audit on public.student_result_holds;
create trigger trg_student_result_holds_audit
    after insert or update of hold_status on public.student_result_holds
    for each row execute function private.audit_student_result_hold();

-- ----------------------------------------------------------------------------
-- 7. Row-Level Security (RLS) on ALL 17 New Pilot Public Tables
--    1 permissive policy per (table, cmd), TO authenticated, InitPlan wrapped
-- ----------------------------------------------------------------------------

-- 7.1 account_activation_tokens (admin only; activation runs via Edge Function service_role)
alter table public.account_activation_tokens enable row level security;

drop policy if exists "rls_activation_tokens_select" on public.account_activation_tokens;
create policy "rls_activation_tokens_select" on public.account_activation_tokens
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('students.manage'))
            or (select private.current_user_has_permission('institution.users.manage'))
        )
    );

drop policy if exists "rls_activation_tokens_insert" on public.account_activation_tokens;
create policy "rls_activation_tokens_insert" on public.account_activation_tokens
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('students.manage'))
            or (select private.current_user_has_permission('institution.users.manage'))
        )
    );

drop policy if exists "rls_activation_tokens_update" on public.account_activation_tokens;
create policy "rls_activation_tokens_update" on public.account_activation_tokens
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('students.manage'))
            or (select private.current_user_has_permission('institution.users.manage'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('students.manage'))
            or (select private.current_user_has_permission('institution.users.manage'))
        )
    );

-- 7.2 timetable_slots
alter table public.timetable_slots enable row level security;

drop policy if exists "rls_timetable_select" on public.timetable_slots;
create policy "rls_timetable_select" on public.timetable_slots
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_has_permission('timetable.manage'))
            or (select private.has_institution_role(array['institution_owner', 'institution_admin', 'academic_manager', 'exam_manager']))
            or teacher_id = (select auth.uid())
            or academic_unit_id in (select private.current_user_academic_unit_ids())
        )
    );

drop policy if exists "rls_timetable_insert" on public.timetable_slots;
create policy "rls_timetable_insert" on public.timetable_slots
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('timetable.manage'))
    );

drop policy if exists "rls_timetable_update" on public.timetable_slots;
create policy "rls_timetable_update" on public.timetable_slots
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('timetable.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('timetable.manage'))
    );

-- 7.3 attendance_sessions
alter table public.attendance_sessions enable row level security;

drop policy if exists "rls_att_sessions_select" on public.attendance_sessions;
create policy "rls_att_sessions_select" on public.attendance_sessions
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.record'))
            or (select private.current_user_has_permission('attendance.approve'))
            or academic_unit_id in (select private.current_user_academic_unit_ids())
        )
    );

drop policy if exists "rls_att_sessions_insert" on public.attendance_sessions;
create policy "rls_att_sessions_insert" on public.attendance_sessions
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('attendance.record'))
    );

drop policy if exists "rls_att_sessions_update" on public.attendance_sessions;
create policy "rls_att_sessions_update" on public.attendance_sessions
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.approve'))
            or (
                (select private.current_user_has_permission('attendance.record'))
                and approval_status = 'draft'
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.approve'))
            or (
                (select private.current_user_has_permission('attendance.record'))
                and approval_status = 'draft'
            )
        )
    );

-- 7.4 daily_attendance
alter table public.daily_attendance enable row level security;

drop policy if exists "rls_daily_att_select" on public.daily_attendance;
create policy "rls_daily_att_select" on public.daily_attendance
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.record'))
            or (select private.current_user_has_permission('attendance.approve'))
            or (
                student_id in (select private.current_user_student_ids())
                and approval_status = 'approved'
            )
        )
    );

drop policy if exists "rls_daily_att_insert" on public.daily_attendance;
create policy "rls_daily_att_insert" on public.daily_attendance
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('attendance.record'))
    );

drop policy if exists "rls_daily_att_update" on public.daily_attendance;
create policy "rls_daily_att_update" on public.daily_attendance
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.approve'))
            or (
                (select private.current_user_has_permission('attendance.record'))
                and approval_status = 'draft'
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.approve'))
            or (
                (select private.current_user_has_permission('attendance.record'))
                and approval_status = 'draft'
            )
        )
    );

-- 7.5 lesson_attendance
alter table public.lesson_attendance enable row level security;

drop policy if exists "rls_lesson_att_select" on public.lesson_attendance;
create policy "rls_lesson_att_select" on public.lesson_attendance
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.record'))
            or (select private.current_user_has_permission('attendance.approve'))
            or (
                student_id in (select private.current_user_student_ids())
                and approval_status = 'approved'
            )
        )
    );

drop policy if exists "rls_lesson_att_insert" on public.lesson_attendance;
create policy "rls_lesson_att_insert" on public.lesson_attendance
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('attendance.record'))
    );

drop policy if exists "rls_lesson_att_update" on public.lesson_attendance;
create policy "rls_lesson_att_update" on public.lesson_attendance
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.approve'))
            or (
                (select private.current_user_has_permission('attendance.record'))
                and approval_status = 'draft'
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.approve'))
            or (
                (select private.current_user_has_permission('attendance.record'))
                and approval_status = 'draft'
            )
        )
    );

-- 7.6 attendance_audit_history (staff read-only; written by trigger)
alter table public.attendance_audit_history enable row level security;

drop policy if exists "rls_att_history_select" on public.attendance_audit_history;
create policy "rls_att_history_select" on public.attendance_audit_history
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.approve'))
            or (select private.current_user_has_permission('institution.audit.read'))
        )
    );

-- 7.7 homework_assignments (never blocked by financial hold!)
alter table public.homework_assignments enable row level security;

drop policy if exists "rls_hw_assignments_select" on public.homework_assignments;
create policy "rls_hw_assignments_select" on public.homework_assignments
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_has_permission('homework.manage'))
            or (select private.current_user_has_permission('homework.grade'))
            or (
                is_published = true
                and academic_unit_id in (select private.current_user_academic_unit_ids())
            )
        )
    );

drop policy if exists "rls_hw_assignments_insert" on public.homework_assignments;
create policy "rls_hw_assignments_insert" on public.homework_assignments
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('homework.manage'))
    );

drop policy if exists "rls_hw_assignments_update" on public.homework_assignments;
create policy "rls_hw_assignments_update" on public.homework_assignments
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('homework.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('homework.manage'))
    );

-- 7.8 homework_submissions
alter table public.homework_submissions enable row level security;

drop policy if exists "rls_hw_submissions_select" on public.homework_submissions;
create policy "rls_hw_submissions_select" on public.homework_submissions
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('homework.manage'))
            or (select private.current_user_has_permission('homework.grade'))
            or student_id in (select private.current_user_student_ids())
        )
    );

drop policy if exists "rls_hw_submissions_insert" on public.homework_submissions;
create policy "rls_hw_submissions_insert" on public.homework_submissions
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('homework.manage'))
            or (select private.current_user_has_permission('homework.grade'))
            or student_id = (select private.current_student_id())
        )
    );

drop policy if exists "rls_hw_submissions_update" on public.homework_submissions;
create policy "rls_hw_submissions_update" on public.homework_submissions
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('homework.grade'))
            or (select private.current_user_has_permission('homework.approve'))
            or (
                student_id = (select private.current_student_id())
                and grading_status in ('pending_review', 'needs_revision')
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('homework.grade'))
            or (select private.current_user_has_permission('homework.approve'))
            or (
                student_id = (select private.current_student_id())
                and grading_status in ('pending_review', 'needs_revision')
            )
        )
    );

-- 7.9 announcement_reads
alter table public.announcement_reads enable row level security;

drop policy if exists "rls_ann_reads_select" on public.announcement_reads;
create policy "rls_ann_reads_select" on public.announcement_reads
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            user_id = (select auth.uid())
            or (select private.current_user_has_permission('announcements.manage'))
        )
    );

drop policy if exists "rls_ann_reads_insert" on public.announcement_reads;
create policy "rls_ann_reads_insert" on public.announcement_reads
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and user_id = (select auth.uid())
    );

-- 7.10 student_notes (Strict privacy_level enforcement!)
alter table public.student_notes enable row level security;

drop policy if exists "rls_student_notes_select" on public.student_notes;
create policy "rls_student_notes_select" on public.student_notes
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_has_permission('notes.view_sensitive'))
            or (
                privacy_level <> 'admin_only'
                and (select private.current_user_has_permission('notes.manage'))
            )
            or (
                privacy_level = 'student_and_guardian'
                and student_id in (select private.current_user_student_ids())
            )
            or (
                privacy_level = 'guardian_visible'
                and (select private.has_institution_role(array['guardian']))
                and student_id in (select private.current_user_student_ids())
            )
        )
    );

drop policy if exists "rls_student_notes_insert" on public.student_notes;
create policy "rls_student_notes_insert" on public.student_notes
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('notes.manage'))
        and author_user_id = (select auth.uid())
    );

drop policy if exists "rls_student_notes_update" on public.student_notes;
create policy "rls_student_notes_update" on public.student_notes
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('notes.view_sensitive'))
            or (
                (select private.current_user_has_permission('notes.manage'))
                and author_user_id = (select auth.uid())
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('notes.view_sensitive'))
            or (
                (select private.current_user_has_permission('notes.manage'))
                and author_user_id = (select auth.uid())
            )
        )
    );

-- 7.11 notifications & notification_deliveries
alter table public.notifications enable row level security;

drop policy if exists "rls_notifications_select" on public.notifications;
create policy "rls_notifications_select" on public.notifications
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            user_id = (select auth.uid())
            or (select private.current_user_has_permission('notifications.manage'))
        )
    );

drop policy if exists "rls_notifications_insert" on public.notifications;
create policy "rls_notifications_insert" on public.notifications
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('notifications.manage'))
    );

drop policy if exists "rls_notifications_update" on public.notifications;
create policy "rls_notifications_update" on public.notifications
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and user_id = (select auth.uid())
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and user_id = (select auth.uid())
    );

alter table public.notification_deliveries enable row level security;

drop policy if exists "rls_notif_deliveries_select" on public.notification_deliveries;
create policy "rls_notif_deliveries_select" on public.notification_deliveries
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('notifications.manage'))
    );

-- 7.12 Student Tuition Fees Tables (Strictly isolated to fees.* perms + guardian/student own view)
alter table public.fee_categories enable row level security;

drop policy if exists "rls_fee_categories_select" on public.fee_categories;
create policy "rls_fee_categories_select" on public.fee_categories
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_has_permission('fees.manage'))
            or (select private.current_user_has_permission('fees.payments.record'))
            or (select private.has_institution_role(array['student', 'guardian']))
        )
    );

drop policy if exists "rls_fee_categories_insert" on public.fee_categories;
create policy "rls_fee_categories_insert" on public.fee_categories
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.manage'))
    );

drop policy if exists "rls_fee_categories_update" on public.fee_categories;
create policy "rls_fee_categories_update" on public.fee_categories
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.manage'))
    );

alter table public.student_fee_accounts enable row level security;

drop policy if exists "rls_fee_accounts_select" on public.student_fee_accounts;
create policy "rls_fee_accounts_select" on public.student_fee_accounts
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('fees.manage'))
            or (select private.current_user_has_permission('fees.payments.record'))
            or (select private.current_user_has_permission('results.access_policy.manage'))
            or student_id in (select private.current_user_student_ids())
        )
    );

drop policy if exists "rls_fee_accounts_insert" on public.student_fee_accounts;
create policy "rls_fee_accounts_insert" on public.student_fee_accounts
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.manage'))
    );

drop policy if exists "rls_fee_accounts_update" on public.student_fee_accounts;
create policy "rls_fee_accounts_update" on public.student_fee_accounts
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.manage'))
    );

alter table public.student_fee_charges enable row level security;

drop policy if exists "rls_fee_charges_select" on public.student_fee_charges;
create policy "rls_fee_charges_select" on public.student_fee_charges
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_has_permission('fees.manage'))
            or (select private.current_user_has_permission('fees.payments.record'))
            or student_id in (select private.current_user_student_ids())
        )
    );

drop policy if exists "rls_fee_charges_insert" on public.student_fee_charges;
create policy "rls_fee_charges_insert" on public.student_fee_charges
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.manage'))
    );

drop policy if exists "rls_fee_charges_update" on public.student_fee_charges;
create policy "rls_fee_charges_update" on public.student_fee_charges
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.manage'))
    );

alter table public.student_fee_payments enable row level security;

drop policy if exists "rls_fee_payments_select" on public.student_fee_payments;
create policy "rls_fee_payments_select" on public.student_fee_payments
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('fees.manage'))
            or (select private.current_user_has_permission('fees.payments.record'))
            or (select private.current_user_has_permission('fees.payments.approve'))
            or student_id in (select private.current_user_student_ids())
        )
    );

drop policy if exists "rls_fee_payments_insert" on public.student_fee_payments;
create policy "rls_fee_payments_insert" on public.student_fee_payments
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.payments.record'))
        and recorded_by = (select auth.uid())
        and payment_status in ('pending', 'submitted')
    );

drop policy if exists "rls_fee_payments_update" on public.student_fee_payments;
create policy "rls_fee_payments_update" on public.student_fee_payments
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.payments.approve'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.payments.approve'))
    );

alter table public.student_fee_reversals enable row level security;

drop policy if exists "rls_fee_reversals_select" on public.student_fee_reversals;
create policy "rls_fee_reversals_select" on public.student_fee_reversals
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('fees.manage'))
            or (select private.current_user_has_permission('fees.payments.approve'))
        )
    );

drop policy if exists "rls_fee_reversals_insert" on public.student_fee_reversals;
create policy "rls_fee_reversals_insert" on public.student_fee_reversals
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('fees.payments.approve'))
        and reversed_by = (select auth.uid())
    );

-- 7.13 Result Access Policies & Holds (Separate permission `results.access_policy.manage`)
alter table public.result_access_policies enable row level security;

drop policy if exists "rls_result_policies_select" on public.result_access_policies;
create policy "rls_result_policies_select" on public.result_access_policies
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('results.access_policy.manage'))
            or (select private.has_institution_role(array['student', 'guardian']))
        )
    );

drop policy if exists "rls_result_policies_insert" on public.result_access_policies;
create policy "rls_result_policies_insert" on public.result_access_policies
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('results.access_policy.manage'))
    );

drop policy if exists "rls_result_policies_update" on public.result_access_policies;
create policy "rls_result_policies_update" on public.result_access_policies
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('results.access_policy.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('results.access_policy.manage'))
    );

alter table public.student_result_holds enable row level security;

drop policy if exists "rls_result_holds_select" on public.student_result_holds;
create policy "rls_result_holds_select" on public.student_result_holds
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('results.access_policy.manage'))
            or student_id in (select private.current_user_student_ids())
        )
    );

drop policy if exists "rls_result_holds_insert" on public.student_result_holds;
create policy "rls_result_holds_insert" on public.student_result_holds
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('results.access_policy.manage'))
        and created_by = (select auth.uid())
    );

drop policy if exists "rls_result_holds_update" on public.student_result_holds;
create policy "rls_result_holds_update" on public.student_result_holds
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('results.access_policy.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('results.access_policy.manage'))
    );

-- 7.14 WhatsApp Readiness Tables (STRICTLY admin `integrations.whatsapp.manage`)
alter table public.whatsapp_institution_configs enable row level security;

drop policy if exists "rls_wa_configs_select" on public.whatsapp_institution_configs;
create policy "rls_wa_configs_select" on public.whatsapp_institution_configs
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    );

drop policy if exists "rls_wa_configs_insert" on public.whatsapp_institution_configs;
create policy "rls_wa_configs_insert" on public.whatsapp_institution_configs
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    );

drop policy if exists "rls_wa_configs_update" on public.whatsapp_institution_configs;
create policy "rls_wa_configs_update" on public.whatsapp_institution_configs
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    );

alter table public.whatsapp_message_templates enable row level security;

drop policy if exists "rls_wa_templates_select" on public.whatsapp_message_templates;
create policy "rls_wa_templates_select" on public.whatsapp_message_templates
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    );

drop policy if exists "rls_wa_templates_insert" on public.whatsapp_message_templates;
create policy "rls_wa_templates_insert" on public.whatsapp_message_templates
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    );

drop policy if exists "rls_wa_templates_update" on public.whatsapp_message_templates;
create policy "rls_wa_templates_update" on public.whatsapp_message_templates
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    );

alter table public.whatsapp_recipient_consents enable row level security;

drop policy if exists "rls_wa_consents_select" on public.whatsapp_recipient_consents;
create policy "rls_wa_consents_select" on public.whatsapp_recipient_consents
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    );

drop policy if exists "rls_wa_consents_insert" on public.whatsapp_recipient_consents;
create policy "rls_wa_consents_insert" on public.whatsapp_recipient_consents
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    );

drop policy if exists "rls_wa_consents_update" on public.whatsapp_recipient_consents;
create policy "rls_wa_consents_update" on public.whatsapp_recipient_consents
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    );

alter table public.whatsapp_message_logs enable row level security;

drop policy if exists "rls_wa_logs_select" on public.whatsapp_message_logs;
create policy "rls_wa_logs_select" on public.whatsapp_message_logs
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('integrations.whatsapp.manage'))
    );

-- ----------------------------------------------------------------------------
-- 8. Integrate Optional Fee Result Hold into Student/Guardian Results Policies
--    AND Enhance Announcements Class-Scoped Visibility
-- ----------------------------------------------------------------------------
alter policy "rls_student_exam_results_select" on public.student_exam_results
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('results.approve'))
            or (select private.current_user_has_permission('results.publish'))
            or (select private.current_user_has_permission('omr.review'))
            or (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('academic.structure.manage'))
            or (
                (select private.has_institution_role(array['teacher']))
                and exists(
                    select 1 from public.students s
                    where s.id = student_exam_results.student_id
                      and s.institution_id = student_exam_results.institution_id
                      and s.academic_unit_id in (select private.teacher_assigned_class_ids())
                )
            )
            or (
                (
                    student_id = (select private.current_student_id())
                    or student_id in (select private.guardian_student_ids_with_results())
                )
                and student_exam_results.approved_attempts_count > 0
                and student_exam_results.is_excluded_from_publish = false
                and not (select private.student_result_is_held(
                    student_exam_results.institution_id,
                    student_exam_results.exam_id,
                    student_exam_results.student_id
                ))
                and exists(
                    select 1 from public.exams e
                    where e.id = student_exam_results.exam_id
                      and e.institution_id = student_exam_results.institution_id
                      and e.results_published_at is not null
                      and e.deleted_at is null
                )
            )
        )
    );

alter policy "rls_answer_sheets_select" on public.answer_sheets
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('omr.scan'))
            or (select private.current_user_has_permission('omr.review'))
            or (select private.current_user_has_permission('results.approve'))
            or (select private.current_user_has_permission('exams.unified.manage'))
            or (
                (select private.has_institution_role(array['teacher']))
                and exists(
                    select 1 from public.students s
                    where s.id = answer_sheets.student_id
                      and s.institution_id = answer_sheets.institution_id
                      and s.academic_unit_id in (select private.teacher_assigned_class_ids())
                )
            )
            or (
                (
                    answer_sheets.student_id = (select private.current_student_id())
                    or answer_sheets.student_id in (select private.guardian_student_ids_with_results())
                )
                and answer_sheets.approval_status = 'approved'
                and answer_sheets.is_excluded_from_scoring = false
                and answer_sheets.deleted_at is null
                and not (select private.student_result_is_held(
                    answer_sheets.institution_id,
                    answer_sheets.exam_id,
                    answer_sheets.student_id
                ))
                and exists(
                    select 1
                    from public.student_exam_results ser
                    join public.exams e
                      on e.id = ser.exam_id
                     and e.institution_id = ser.institution_id
                    where ser.institution_id = answer_sheets.institution_id
                      and ser.exam_id = answer_sheets.exam_id
                      and ser.student_id = answer_sheets.student_id
                      and ser.approved_attempts_count > 0
                      and ser.is_excluded_from_publish = false
                      and e.results_published_at is not null
                      and e.deleted_at is null
                      and (
                          e.student_visible_attempts_mode = 'ALL_APPROVED'
                          or answer_sheets.is_official_result = true
                      )
                )
            )
        )
    );

alter policy "rls_announcements_select" on public.announcements
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_has_permission('institution.settings.manage'))
            or (select private.current_user_has_permission('announcements.manage'))
            or (
                is_published = true
                and (expires_at is null or expires_at > now())
                and (
                    target_academic_unit_id is null
                    or target_academic_unit_id in (select private.current_user_academic_unit_ids())
                    or target_academic_unit_id in (select private.teacher_assigned_class_ids())
                )
                and (
                    audience = 'all'
                    or (
                        audience = 'staff'
                        and (select private.has_institution_role(array[
                            'academic_manager',
                            'exam_manager',
                            'teacher',
                            'omr_operator',
                            'answer_reviewer',
                            'results_approver',
                            'accountant'
                        ]))
                    )
                    or (audience = 'teachers' and (select private.has_institution_role(array['teacher'])))
                    or (audience = 'students_guardians' and (select private.has_institution_role(array['student', 'guardian'])))
                )
            )
        )
    );

-- ----------------------------------------------------------------------------
-- 9. Private Storage Buckets for Pilot (Homework Uploads, Fee Receipts, Attachments)
-- ----------------------------------------------------------------------------
insert into storage.buckets (id, name, public)
values
    ('homework-uploads', 'homework-uploads', false),
    ('fee-receipts', 'fee-receipts', false),
    ('announcement-attachments', 'announcement-attachments', false)
on conflict (id) do nothing;
