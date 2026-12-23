-- ============================================================================
-- SEAS OMR — Stage 3 Complete Rollback to Stage 2 Baseline
-- Restores EVERY modified constraint, trigger, function, policy, and table
-- cleanly back to exact Stage 2 baseline (`0 DIFFS` on `pg_catalog`).
-- ============================================================================

-- 1. Drop Stage 3 table & its RLS policies
drop table if exists public.user_device_tokens cascade;

-- 2. Drop Stage 3 triggers & functions
drop trigger if exists trg_questions_locked_version_lineage on public.questions;
drop function if exists private.enforce_question_locked_version_lineage();
drop function if exists private.create_locked_exam_version(uuid, uuid, text, uuid[], uuid);
drop function if exists private.approve_answer_sheet_atomic(uuid, uuid, uuid, text);
drop function if exists private.publish_exam_results_atomic(uuid, uuid, uuid, text);
drop function if exists private.reverse_tuition_payment_atomic(uuid, uuid, uuid, text);

-- 3. Restore Stage 2 exact `private.recalculate_student_fee_account(uuid)`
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

-- 4. Restore Stage 2 exact CHECK constraint on `public.teacher_assignments.assignment_status`
alter table public.teacher_assignments
    drop constraint if exists teacher_assignments_assignment_status_check;

alter table public.teacher_assignments
    add constraint teacher_assignments_assignment_status_check
    check (assignment_status in ('active', 'ended'));
