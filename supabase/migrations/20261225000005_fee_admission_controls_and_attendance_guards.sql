-- SEAS OMR — Institution fee activation and admission/attendance policies.
-- Additive migration: existing institutions keep fees disabled and unrestricted.
-- Existing financial history, accounts, charges, payments and reversals are untouched.

alter table public.institutions
    add column if not exists fees_enabled boolean not null default false,
    add column if not exists fee_admission_policy text not null default 'allow';

-- Keep institutions that already used fee categories/accounts enabled after upgrade.
-- New institutions remain disabled by the column default.
update public.institutions i
   set fees_enabled = true
 where i.fees_enabled = false
   and (
       exists (select 1 from public.fee_categories c where c.institution_id = i.id and c.deleted_at is null)
       or exists (select 1 from public.student_fee_accounts a where a.institution_id = i.id)
   );

do $$
begin
    alter table public.institutions
        add constraint institutions_fee_admission_policy_check
        check (fee_admission_policy in ('allow', 'require_fee_setup', 'block_unpaid_entry'));
exception when duplicate_object then null;
end $$;

-- pending_fee is a non-active enrollment state used only while the institution
-- requires fee setup. Keep all historical lifecycle statuses unchanged.
alter table public.students
    drop constraint if exists students_enrollment_status_check;

alter table public.students
    add constraint students_enrollment_status_check
    check (enrollment_status in ('active', 'pending_fee', 'archived', 'transferred', 'graduated'));

create or replace function private.enforce_student_fee_admission_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_fees_enabled boolean;
    v_policy text;
    v_has_fee_setup boolean;
begin
    select i.fees_enabled, i.fee_admission_policy
      into v_fees_enabled, v_policy
      from public.institutions i
     where i.id = new.institution_id
       and i.deleted_at is null;

    if coalesce(v_fees_enabled, false) and v_policy = 'require_fee_setup'
       and new.enrollment_status = 'active' then
        select exists (
            select 1
              from public.student_fee_accounts a
             where a.institution_id = new.institution_id
               and a.student_id = new.id
               and (a.total_charged > 0 or a.is_exempted = true)
        ) into v_has_fee_setup;

        if not coalesce(v_has_fee_setup, false) then
            -- Keep the record, but do not activate enrollment. This also handles
            -- an upsert from an older cloud client without losing the student.
            new.enrollment_status := 'pending_fee';
        end if;
    end if;

    return new;
end;
$$;

revoke all on function private.enforce_student_fee_admission_status() from public, anon;
grant execute on function private.enforce_student_fee_admission_status() to authenticated, service_role;

drop trigger if exists trg_student_fee_admission_status on public.students;
drop trigger if exists trg_student_fee_admission_status_insert on public.students;
drop trigger if exists trg_student_fee_admission_status_update on public.students;
create trigger trg_student_fee_admission_status_insert
    before insert on public.students
    for each row execute function private.enforce_student_fee_admission_status();
create trigger trg_student_fee_admission_status_update
    before update of enrollment_status, institution_id on public.students
    for each row execute function private.enforce_student_fee_admission_status();

create or replace function private.apply_institution_fee_admission_policy()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not new.fees_enabled or new.fee_admission_policy <> 'require_fee_setup' then
        -- A student held solely for fee setup is restored when the institution
        -- explicitly disables fees or removes the admission restriction.
        update public.students
           set enrollment_status = 'active',
               updated_at = now()
         where institution_id = new.id
           and enrollment_status = 'pending_fee';
    elsif new.fee_admission_policy = 'require_fee_setup' then
        -- Apply the new requirement to existing active students without a
        -- charge or exemption, not only students created after this setting.
        update public.students s
           set enrollment_status = 'pending_fee',
               updated_at = now()
         where s.institution_id = new.id
           and s.enrollment_status = 'active'
           and not exists (
                select 1
                  from public.student_fee_accounts a
                 where a.institution_id = s.institution_id
                   and a.student_id = s.id
                   and (a.total_charged > 0 or a.is_exempted = true)
           );
    end if;
    return new;
end;
$$;

revoke all on function private.apply_institution_fee_admission_policy() from public, anon;
grant execute on function private.apply_institution_fee_admission_policy() to authenticated, service_role;

drop trigger if exists trg_institution_fee_admission_policy on public.institutions;
create trigger trg_institution_fee_admission_policy
    after update of fees_enabled, fee_admission_policy
    on public.institutions
    for each row
    when (
        old.fees_enabled is distinct from new.fees_enabled
        or old.fee_admission_policy is distinct from new.fee_admission_policy
    )
    execute function private.apply_institution_fee_admission_policy();

create or replace function private.enforce_unpaid_fee_attendance()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_fees_enabled boolean;
    v_policy text;
    v_has_account boolean;
    v_has_outstanding boolean;
begin
    select i.fees_enabled, i.fee_admission_policy
      into v_fees_enabled, v_policy
      from public.institutions i
     where i.id = new.institution_id
       and i.deleted_at is null;

    if not coalesce(v_fees_enabled, false) or v_policy <> 'block_unpaid_entry' then
        return new;
    end if;

    select exists (
        select 1
          from public.student_fee_accounts a
         where a.institution_id = new.institution_id
           and a.student_id = new.student_id
    ) into v_has_account;

    if not v_has_account then
        raise exception 'FEE_ACCOUNT_REQUIRED: attendance is blocked until a fee account or exemption exists.'
            using errcode = 'check_violation';
    end if;

    select exists (
        select 1
          from public.student_fee_accounts a
         where a.institution_id = new.institution_id
           and a.student_id = new.student_id
           and a.is_exempted = false
           and a.balance_due > 0.005
    ) into v_has_outstanding;

    if v_has_outstanding then
        raise exception 'FEE_BALANCE_OUTSTANDING: attendance is blocked while the student has unpaid fees.'
            using errcode = 'check_violation';
    end if;

    return new;
end;
$$;

revoke all on function private.enforce_unpaid_fee_attendance() from public, anon;
grant execute on function private.enforce_unpaid_fee_attendance() to authenticated, service_role;

drop trigger if exists trg_daily_attendance_fee_gate on public.daily_attendance;
drop trigger if exists trg_daily_attendance_fee_gate_insert on public.daily_attendance;
drop trigger if exists trg_daily_attendance_fee_gate_update on public.daily_attendance;
create trigger trg_daily_attendance_fee_gate_insert
    before insert on public.daily_attendance
    for each row execute function private.enforce_unpaid_fee_attendance();
create trigger trg_daily_attendance_fee_gate_update
    before update of institution_id, student_id, approval_status on public.daily_attendance
    for each row execute function private.enforce_unpaid_fee_attendance();

drop trigger if exists trg_lesson_attendance_fee_gate on public.lesson_attendance;
drop trigger if exists trg_lesson_attendance_fee_gate_insert on public.lesson_attendance;
drop trigger if exists trg_lesson_attendance_fee_gate_update on public.lesson_attendance;
create trigger trg_lesson_attendance_fee_gate_insert
    before insert on public.lesson_attendance
    for each row execute function private.enforce_unpaid_fee_attendance();
create trigger trg_lesson_attendance_fee_gate_update
    before update of institution_id, student_id, approval_status on public.lesson_attendance
    for each row execute function private.enforce_unpaid_fee_attendance();

create or replace function private.enforce_fees_enabled_for_new_charges()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_fees_enabled boolean;
begin
    select i.fees_enabled into v_fees_enabled
      from public.institutions i
     where i.id = new.institution_id
       and i.deleted_at is null;

    if not coalesce(v_fees_enabled, false) then
        if tg_op = 'INSERT' then
            raise exception 'FEES_DISABLED: new fee charges are blocked while institution fees are disabled.'
                using errcode = 'check_violation';
        elsif new.gross_amount > old.gross_amount then
            raise exception 'FEES_DISABLED: fee charges cannot be increased while institution fees are disabled.'
                using errcode = 'check_violation';
        end if;
    end if;
    return new;
end;
$$;

revoke all on function private.enforce_fees_enabled_for_new_charges() from public, anon;
grant execute on function private.enforce_fees_enabled_for_new_charges() to authenticated, service_role;

drop trigger if exists trg_student_fee_charges_fees_enabled on public.student_fee_charges;
drop trigger if exists trg_student_fee_charges_fees_enabled_insert on public.student_fee_charges;
drop trigger if exists trg_student_fee_charges_fees_enabled_update on public.student_fee_charges;
create trigger trg_student_fee_charges_fees_enabled_insert
    before insert on public.student_fee_charges
    for each row execute function private.enforce_fees_enabled_for_new_charges();
create trigger trg_student_fee_charges_fees_enabled_update
    before update of gross_amount, institution_id on public.student_fee_charges
    for each row execute function private.enforce_fees_enabled_for_new_charges();

comment on column public.institutions.fees_enabled is
    'Institution-level switch for student tuition fees; disabling it never deletes fee history.';
comment on column public.institutions.fee_admission_policy is
    'allow | require_fee_setup | block_unpaid_entry. Attendance gate is enforced locally and by PostgreSQL.';
