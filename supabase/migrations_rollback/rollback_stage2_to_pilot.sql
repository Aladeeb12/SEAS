-- ============================================================================
-- SEAS OMR — Stage 2 Complete Rollback to Pilot Baseline
-- Restores EVERY modified function, trigger, constraint, column, index,
-- policy, and table cleanly back to the exact Pilot baseline (0 diffs).
-- ============================================================================

-- 1. Restore Stage A / Pilot exact helper & anti-escalation functions BEFORE dropping Stage 2 tables
create or replace function private.current_user_institution_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select u.institution_id
    from public.users u
    where u.id = (select auth.uid())
      and u.user_scope = 'institution'
      and u.institution_id is not null
      and u.is_active = true
      and u.deleted_at is null
    limit 1;
$$;

create or replace function private.has_institution_role(p_roles text[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists(
        select 1
        from public.users u
        join public.user_roles ur
          on ur.user_id = u.id
         and ur.institution_id = u.institution_id
        where u.id = (select auth.uid())
          and u.user_scope = 'institution'
          and u.institution_id is not null
          and u.is_active = true
          and u.deleted_at is null
          and ur.role_scope = 'institution'
          and ur.is_active = true
          and ur.role_code = any(p_roles)
    );
$$;

create or replace function private.current_user_role()
returns text
language sql
stable
security definer
set search_path = ''
as $$
    select ur.role_code
    from public.users u
    join public.user_roles ur
      on ur.user_id = u.id
     and ur.role_scope = u.user_scope
     and ur.institution_id is not distinct from u.institution_id
    join public.roles r
      on r.code = ur.role_code
    where u.id = (select auth.uid())
      and u.is_active = true
      and u.deleted_at is null
      and ur.is_active = true
    order by r.hierarchy_rank desc, r.code asc
    limit 1;
$$;

create or replace function private.current_user_has_permission(p_perm text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_uid uuid := (select auth.uid());
    v_user record;
    v_override text;
begin
    if v_uid is null or p_perm is null then
        return false;
    end if;

    select u.user_scope, u.institution_id, u.is_active, u.deleted_at
    into v_user
    from public.users u
    where u.id = v_uid
    limit 1;

    if not found or v_user.is_active is not true or v_user.deleted_at is not null then
        return false;
    end if;

    -- 0. Fail-Closed: a user with ZERO active roles holds ZERO effective permissions
    --    (prevents stale `allow` overrides from surviving full role revocation)
    if not exists (
        select 1
        from public.user_roles ur
        where ur.user_id = v_uid
          and ur.is_active = true
          and ur.role_scope = v_user.user_scope
          and ur.institution_id is not distinct from v_user.institution_id
    ) then
        return false;
    end if;

    -- 1. Check explicit per-user override (`deny` always wins; `allow` grants within matching scope)
    select upo.effect
    into v_override
    from public.user_permission_overrides upo
    where upo.user_id = v_uid
      and upo.permission_code = p_perm
      and upo.permission_scope = v_user.user_scope
      and upo.institution_id is not distinct from v_user.institution_id
    limit 1;

    if v_override = 'deny' then
        return false;
    elsif v_override = 'allow' then
        return true;
    end if;

    -- 2. Check union of default role_permissions across all active user_roles
    return exists(
        select 1
        from public.user_roles ur
        join public.role_permissions rp
          on rp.role_code = ur.role_code
        where ur.user_id = v_uid
          and ur.is_active = true
          and ur.role_scope = v_user.user_scope
          and ur.institution_id is not distinct from v_user.institution_id
          and rp.permission_code = p_perm
    );
end;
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
      and ta.deleted_at is null
      and (select private.has_institution_role(array['teacher']));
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
      and ta.deleted_at is null
      and (select private.has_institution_role(array['teacher']));
$$;

create or replace function private.enforce_user_roles_anti_escalation()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_actor_id uuid;
    v_target_user_id uuid;
    v_target_scope text;
    v_target_inst uuid;
    v_target_role_code text;
    v_user_rec record;
    v_role_rec record;
    v_target_role_rank smallint;
    v_old_role_rank smallint;
    v_actor_rank smallint;
    v_target_current_rank smallint;
begin
    -- 1. Always enforce data integrity & Single-Tenant-Per-Account (even for service_role)
    if tg_op in ('INSERT', 'UPDATE') then
        if tg_op = 'UPDATE' then
            if new.user_id is distinct from old.user_id
               or new.role_scope is distinct from old.role_scope
               or new.institution_id is distinct from old.institution_id then
                raise exception 'USER_ROLE_IDENTITY_IMMUTABLE: user_id, role_scope, and institution_id cannot be reassigned.'
                    using errcode = 'check_violation';
            end if;
        end if;

        select r.code, r.scope, r.hierarchy_rank
        into v_role_rec
        from public.roles r
        where r.code = new.role_code;

        if not found then
            raise exception 'UNKNOWN_ROLE_CODE: role (%) does not exist.', new.role_code
                using errcode = 'foreign_key_violation';
        end if;

        if v_role_rec.scope <> new.role_scope then
            raise exception 'ROLE_SCOPE_MISMATCH: role (%) belongs to scope (%), not (%).',
                new.role_code, v_role_rec.scope, new.role_scope
                using errcode = 'check_violation';
        end if;

        select u.id, u.user_scope, u.institution_id
        into v_user_rec
        from public.users u
        where u.id = new.user_id;

        if not found then
            raise exception 'TARGET_USER_NOT_FOUND_OR_UNAUTHORIZED: user (%) is not accessible.', new.user_id
                using errcode = 'insufficient_privilege';
        end if;

        -- Enforce Single-Tenant-Per-Account & strict Platform vs Institution separation
        if v_user_rec.user_scope <> new.role_scope
           or v_user_rec.institution_id is distinct from new.institution_id then
            raise exception 'SINGLE_TENANT_VIOLATION: role scope/institution_id must match target user (%).', new.user_id
                using errcode = 'check_violation';
        end if;

        -- Enforce incompatibility: `student` role cannot coexist with staff or guardian roles
        if new.is_active = true and new.role_scope = 'institution' then
            if new.role_code = 'student' and exists (
                select 1
                from public.user_roles ur
                where ur.user_id = new.user_id
                  and ur.is_active = true
                  and ur.role_code <> 'student'
                  and (tg_op = 'INSERT' or ur.id <> new.id)
            ) then
                raise exception 'INCOMPATIBLE_ROLE_COMBINATION: student role cannot be combined with staff or guardian roles.'
                    using errcode = 'check_violation';
            elsif new.role_code <> 'student' and exists (
                select 1
                from public.user_roles ur
                where ur.user_id = new.user_id
                  and ur.is_active = true
                  and ur.role_code = 'student'
                  and (tg_op = 'INSERT' or ur.id <> new.id)
            ) then
                raise exception 'INCOMPATIBLE_ROLE_COMBINATION: staff or guardian roles cannot be added to an active student account.'
                    using errcode = 'check_violation';
            end if;
        end if;
    end if;

    -- 2. Trusted server execution completes after integrity checks
    if current_user in ('postgres', 'supabase_admin', 'service_role') then
        return case when tg_op = 'DELETE' then old else new end;
    end if;

    -- 3. Authenticated direct-API anti-escalation checks
    v_actor_id := (select auth.uid());
    v_target_user_id := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
    v_target_scope := case when tg_op = 'DELETE' then old.role_scope else new.role_scope end;
    v_target_inst := case when tg_op = 'DELETE' then old.institution_id else new.institution_id end;
    v_target_role_code := case when tg_op = 'DELETE' then old.role_code else new.role_code end;

    if v_actor_id is null or v_actor_id = v_target_user_id then
        raise exception 'SELF_ROLE_MODIFICATION_FORBIDDEN: users cannot grant, modify, or revoke their own roles.'
            using errcode = 'insufficient_privilege';
    end if;

    if v_target_scope = 'platform' then
        if not private.has_platform_role(array['platform_super_admin']) then
            raise exception 'PLATFORM_ROLE_ESCALATION_FORBIDDEN: only platform_super_admin may manage platform roles.'
                using errcode = 'insufficient_privilege';
        end if;
    else
        if not private.has_platform_role(array['platform_super_admin']) then
            if v_target_inst is distinct from private.current_user_institution_id()
               or not private.current_user_has_permission('users.manage') then
                raise exception 'TENANT_ROLE_MANAGEMENT_FORBIDDEN'
                    using errcode = 'insufficient_privilege';
            end if;

            v_actor_rank := private.user_max_role_rank(v_actor_id);
            v_target_current_rank := private.user_max_role_rank(v_target_user_id);

            select r.hierarchy_rank into v_target_role_rank
            from public.roles r
            where r.code = v_target_role_code;

            if v_target_current_rank >= v_actor_rank then
                raise exception 'SUPERIOR_OR_PEER_ROLE_MODIFICATION_FORBIDDEN: cannot alter roles of an equal or higher ranked account.'
                    using errcode = 'insufficient_privilege';
            end if;

            if coalesce(v_target_role_rank, 100) >= v_actor_rank then
                raise exception 'ROLE_RANK_CEILING_EXCEEDED: cannot grant or revoke role (%) at or above your rank.', v_target_role_code
                    using errcode = 'insufficient_privilege';
            end if;

            if tg_op = 'UPDATE' and old.role_code <> new.role_code then
                select r.hierarchy_rank into v_old_role_rank
                from public.roles r
                where r.code = old.role_code;

                if coalesce(v_old_role_rank, 100) >= v_actor_rank then
                    raise exception 'ROLE_RANK_CEILING_EXCEEDED: cannot replace role (%) at or above your rank.', old.role_code
                        using errcode = 'insufficient_privilege';
                end if;
            end if;
        end if;
    end if;

    if tg_op = 'INSERT' then
        new.granted_by := v_actor_id;
    end if;

    return case when tg_op = 'DELETE' then old else new end;
end;
$$;

-- 2. Drop Stage 2 RPCs, triggers, and helper functions
drop trigger if exists trg_users_sync_default_membership on public.users;
drop trigger if exists trg_user_session_contexts_guard on public.user_session_contexts;
drop trigger if exists trg_timetable_slots_teacher_eligibility on public.timetable_slots;
drop trigger if exists trg_questions_group_omr_scope on public.questions;

drop function if exists private.sync_default_institution_membership();
drop function if exists private.enforce_user_session_context_guard();
drop function if exists private.enforce_timetable_teacher_eligibility();
drop function if exists private.enforce_timetable_slot_teacher_eligibility();
drop function if exists private.enforce_question_group_omr_scope();
drop function if exists private.request_header_value(text);
drop function if exists private.switch_session_institution(uuid, text, uuid, text, text);
drop function if exists private.link_teacher_profile_to_user(uuid, uuid, uuid, uuid);
drop function if exists private.generate_batch_fee_charges(uuid, uuid, uuid, uuid, text, numeric, numeric, date, smallint, text, uuid);

-- 3. Remove Stage 2 columns, constraints, and indexes from existing tables
drop index if exists public.idx_questions_group;
alter table public.questions
    drop constraint if exists fk_questions_group_tenant,
    drop constraint if exists fk_questions_group,
    drop column if exists question_group_id;

drop index if exists public.idx_fee_payments_charge;
alter table public.student_fee_payments
    drop constraint if exists fk_fee_payments_charge_tenant,
    drop constraint if exists fk_fee_payments_charge,
    drop column if exists charge_id;

drop index if exists public.uq_fee_charges_inst_idempotency;
drop index if exists public.idx_fee_charges_target_unit;
alter table public.student_fee_charges
    drop constraint if exists uq_student_fee_charges_inst_id,
    drop constraint if exists fk_fee_charges_target_unit,
    drop constraint if exists student_fee_charges_target_scope_check,
    drop column if exists target_academic_unit_id,
    drop column if exists target_scope,
    drop column if exists idempotency_key;

drop index if exists public.idx_students_academic_year;
drop index if exists public.idx_students_inst_academic_year;
alter table public.students
    drop constraint if exists fk_students_academic_year_tenant,
    drop constraint if exists fk_students_academic_year,
    drop column if exists academic_year_id;

drop index if exists public.uq_timetable_teacher_profile_slot;
drop index if exists public.idx_timetable_slots_teacher_profile;
drop index if exists public.idx_timetable_slots_teacher_assignment;
alter table public.timetable_slots
    drop constraint if exists timetable_slots_teacher_actor_check,
    drop constraint if exists fk_timetable_slots_teacher_assignment,
    drop constraint if exists fk_timetable_slots_teacher_profile,
    drop column if exists teacher_assignment_id,
    drop column if exists teacher_profile_id;
alter table public.timetable_slots
    alter column teacher_id set not null;

drop index if exists public.idx_teacher_assignments_profile;
drop index if exists public.uq_teacher_assignments_profile_scope;
alter table public.teacher_assignments
    drop constraint if exists teacher_assignments_actor_required_check,
    drop constraint if exists fk_teacher_assignments_profile_tenant,
    drop constraint if exists fk_teacher_assignments_profile,
    drop constraint if exists teacher_assignments_assignment_status_check,
    drop column if exists ended_at,
    drop column if exists assignment_status,
    drop column if exists teacher_profile_id;
alter table public.teacher_assignments
    alter column teacher_id set not null;

drop index if exists public.idx_activation_tokens_teacher_profile;
drop index if exists public.idx_activation_tokens_guardian;
alter table public.account_activation_tokens
    drop constraint if exists fk_activation_tokens_guardian,
    drop constraint if exists fk_activation_tokens_teacher_profile,
    drop constraint if exists account_activation_tokens_invitation_type_check,
    drop column if exists last_sent_at,
    drop column if exists resent_count,
    drop column if exists guardian_id,
    drop column if exists teacher_profile_id,
    drop column if exists invite_phone,
    drop column if exists invite_email,
    drop column if exists invitation_type;
alter table public.account_activation_tokens
    drop constraint if exists account_activation_tokens_target_role_check;
alter table public.account_activation_tokens
    add constraint account_activation_tokens_target_role_check
        check (target_role in ('student', 'guardian', 'teacher', 'staff'));
alter table public.account_activation_tokens
    alter column user_id set not null;

-- 4. Drop Stage 2 tables in reverse dependency order, then functions depended on by their policies
drop table if exists public.question_groups cascade;
drop function if exists private.teacher_has_active_assignment(uuid, uuid);
drop table if exists public.timetable_bell_schedules cascade;
drop table if exists public.teacher_profiles cascade;
drop table if exists private.auth_rate_limits cascade;
drop table if exists public.user_session_contexts cascade;
drop table if exists public.institution_memberships cascade;
