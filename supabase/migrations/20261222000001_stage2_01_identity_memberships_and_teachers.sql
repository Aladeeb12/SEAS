-- ============================================================================
-- SEAS OMR — Stage 2 Migration 01: Multi-Institution Identity, Session Context,
-- Unified Invitations, and Decoupled Teacher Profiles & Multi-Class Assignments
--
-- Design Invariants:
--   1. Multi-Institution Membership (`public.institution_memberships`) supports
--      users belonging to 1..N institutions without breaking Rev 5 / Stage A.
--   2. Session-Scoped Active Tenant (`public.user_session_contexts`) ensures
--      switching institution in Session A NEVER affects Session B on another device!
--   3. Reuses & evolves `public.account_activation_tokens` for ALL roles
--      (ZERO duplicate invitation tables!).
--   4. Strict Separation of Person Profile (`public.teacher_profiles`) vs
--      Auth Account (`public.users`) vs Role (`public.user_roles`) vs
--      Teaching Assignment (`public.teacher_assignments`).
--   5. 100% Additive & Backward-Compatible with Rev 5, Stage A, and Pilot.
--
-- PostgreSQL Target: 17.12
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Multi-Institution Memberships (`public.institution_memberships`)
-- ----------------------------------------------------------------------------
create table if not exists public.institution_memberships (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references public.users(id) on delete cascade,
    institution_id uuid not null references public.institutions(id) on delete cascade,
    membership_status text not null default 'active'
        check (membership_status in ('invited', 'pending_activation', 'active', 'suspended', 'disabled')),
    is_default boolean not null default false,
    joined_at timestamptz not null default now(),
    suspended_at timestamptz,
    invited_by uuid references public.users(id) on delete set null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (user_id, institution_id)
);

create index if not exists idx_inst_memberships_user_status
    on public.institution_memberships(user_id, membership_status) where deleted_at is null;
create index if not exists idx_inst_memberships_inst
    on public.institution_memberships(institution_id, membership_status) where deleted_at is null;
create index if not exists idx_inst_memberships_invited_by
    on public.institution_memberships(invited_by);

drop trigger if exists trg_institution_memberships_updated_at on public.institution_memberships;
create trigger trg_institution_memberships_updated_at before update on public.institution_memberships
    for each row execute function private.touch_updated_at();

-- Backfill existing institution-scoped users into `institution_memberships` safely
insert into public.institution_memberships (user_id, institution_id, membership_status, is_default)
select
    u.id,
    u.institution_id,
    case when u.is_active then 'active' else 'suspended' end,
    true
from public.users u
where u.user_scope = 'institution'
  and u.institution_id is not null
  and u.deleted_at is null
on conflict (user_id, institution_id) do nothing;

-- Auto-sync default membership when legacy code inserts/updates `public.users`
create or replace function private.sync_default_institution_membership()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if new.user_scope = 'institution' and new.institution_id is not null and new.deleted_at is null then
        insert into public.institution_memberships (user_id, institution_id, membership_status, is_default)
        values (
            new.id,
            new.institution_id,
            case when new.is_active then 'active' else 'suspended' end,
            not exists (
                select 1 from public.institution_memberships m
                where m.user_id = new.id and m.is_default = true and m.deleted_at is null
            )
        )
        on conflict (user_id, institution_id) do update
        set membership_status = case
                when new.is_active = false then 'suspended'
                when public.institution_memberships.membership_status = 'suspended' and new.is_active = true then 'active'
                else public.institution_memberships.membership_status
            end,
            updated_at = now();
    end if;
    return new;
end;
$$;

revoke all on function private.sync_default_institution_membership() from public, anon, authenticated;

drop trigger if exists trg_users_sync_default_membership on public.users;
create trigger trg_users_sync_default_membership
    after insert or update of institution_id, is_active, user_scope on public.users
    for each row execute function private.sync_default_institution_membership();

-- Allow `user_roles` across any institution where user holds an active `institution_memberships` row
-- while preserving 100% of Stage A anti-self-escalation, rank ceiling, and student incompatibility rules!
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
    v_has_membership boolean := false;
begin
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

        if v_user_rec.user_scope <> new.role_scope then
            raise exception 'SINGLE_TENANT_VIOLATION: role scope must match target user (%).', new.user_id
                using errcode = 'check_violation';
        end if;

        if new.role_scope = 'platform' then
            if new.institution_id is not null or v_user_rec.institution_id is not null then
                raise exception 'SINGLE_TENANT_VIOLATION: platform role must have institution_id IS NULL (%).', new.user_id
                    using errcode = 'check_violation';
            end if;
        else
            select exists(
                select 1 from public.institution_memberships m
                where m.user_id = new.user_id
                  and m.institution_id = new.institution_id
                  and m.deleted_at is null
            ) into v_has_membership;

            if v_user_rec.institution_id is distinct from new.institution_id and not v_has_membership then
                raise exception 'SINGLE_TENANT_VIOLATION: role institution_id must match target user or an active membership (%).', new.user_id
                    using errcode = 'check_violation';
            end if;
        end if;

        -- Enforce incompatibility within the same institution: `student` role cannot coexist with staff/guardian roles
        if new.is_active = true and new.role_scope = 'institution' then
            if new.role_code = 'student' and exists (
                select 1
                from public.user_roles ur
                where ur.user_id = new.user_id
                  and ur.institution_id = new.institution_id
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
                  and ur.institution_id = new.institution_id
                  and ur.is_active = true
                  and ur.role_code = 'student'
                  and (tg_op = 'INSERT' or ur.id <> new.id)
            ) then
                raise exception 'INCOMPATIBLE_ROLE_COMBINATION: staff or guardian roles cannot be added to an active student account.'
                    using errcode = 'check_violation';
            end if;
        end if;
    end if;

    if current_user in ('postgres', 'supabase_admin', 'service_role') then
        return case when tg_op = 'DELETE' then old else new end;
    end if;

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

-- ----------------------------------------------------------------------------
-- 2. Session-Scoped Active Institution Context (`public.user_session_contexts`)
--    Enables concurrent multi-device sessions in DIFFERENT institutions!
-- ----------------------------------------------------------------------------
create table if not exists public.user_session_contexts (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references public.users(id) on delete cascade,
    session_key_hash text not null unique,
    active_institution_id uuid not null references public.institutions(id) on delete cascade,
    device_label text,
    platform text check (platform is null or platform in ('windows', 'android', 'ios', 'linux', 'web')),
    last_seen_at timestamptz not null default now(),
    expires_at timestamptz not null default (now() + interval '30 days'),
    revoked_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    foreign key (user_id, active_institution_id)
        references public.institution_memberships (user_id, institution_id) on delete cascade
);

create index if not exists idx_user_session_contexts_user
    on public.user_session_contexts(user_id, revoked_at);
create index if not exists idx_user_session_contexts_inst
    on public.user_session_contexts(active_institution_id);

drop trigger if exists trg_user_session_contexts_updated_at on public.user_session_contexts;
create trigger trg_user_session_contexts_updated_at before update on public.user_session_contexts
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 3. Server-Only Auth Rate Limiting (`private.auth_rate_limits`)
-- ----------------------------------------------------------------------------
create table if not exists private.auth_rate_limits (
    id uuid primary key default gen_random_uuid(),
    identifier_hash text not null,
    action_type text not null check (action_type in ('login', 'password_reset', 'invite_accept', 'portal_activate')),
    failed_attempts integer not null default 0 check (failed_attempts >= 0),
    window_started_at timestamptz not null default now(),
    locked_until timestamptz,
    updated_at timestamptz not null default now(),
    unique (identifier_hash, action_type)
);

revoke all on table private.auth_rate_limits from public, anon, authenticated;
grant select, insert, update, delete on table private.auth_rate_limits to service_role;

-- ----------------------------------------------------------------------------
-- 4. Decoupled Teacher Profiles (`public.teacher_profiles`)
--    Allows creating a teacher BEFORE creating a login account, linking an
--    existing user without duplication, or inviting later!
-- ----------------------------------------------------------------------------
create table if not exists public.teacher_profiles (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    user_id uuid references public.users(id) on delete set null,
    full_name text not null check (char_length(trim(full_name)) >= 2),
    phone text,
    email text,
    employee_number text,
    specialization text,
    qualification text,
    employment_status text not null default 'active'
        check (employment_status in ('active', 'on_leave', 'inactive', 'terminated')),
    hire_date date,
    notes text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id)
);

create unique index if not exists uq_teacher_profiles_inst_user
    on public.teacher_profiles(institution_id, user_id)
    where user_id is not null and deleted_at is null;

create unique index if not exists uq_teacher_profiles_inst_emp_no
    on public.teacher_profiles(institution_id, lower(trim(employee_number)))
    where employee_number is not null and trim(employee_number) <> '' and deleted_at is null;

create unique index if not exists uq_teacher_profiles_inst_email
    on public.teacher_profiles(institution_id, lower(trim(email)))
    where email is not null and trim(email) <> '' and deleted_at is null;

create unique index if not exists uq_teacher_profiles_inst_phone
    on public.teacher_profiles(institution_id, lower(regexp_replace(phone, '\s+', '', 'g')))
    where phone is not null and trim(phone) <> '' and deleted_at is null;

create index if not exists idx_teacher_profiles_inst_status
    on public.teacher_profiles(institution_id, employment_status) where deleted_at is null;
create index if not exists idx_teacher_profiles_user_id
    on public.teacher_profiles(user_id) where user_id is not null;

drop trigger if exists trg_teacher_profiles_updated_at on public.teacher_profiles;
create trigger trg_teacher_profiles_updated_at before update on public.teacher_profiles
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 5. Evolve Existing `public.account_activation_tokens` into Unified Invitations
--    (NO duplicate invitation table! Preserves 100% of Pilot activation flow.)
-- ----------------------------------------------------------------------------
alter table public.account_activation_tokens
    alter column user_id drop not null;

alter table public.account_activation_tokens
    drop constraint if exists account_activation_tokens_target_role_check;

alter table public.account_activation_tokens
    add constraint account_activation_tokens_target_role_check check (
        target_role in (
            'institution_owner', 'institution_admin', 'academic_manager', 'exam_manager',
            'results_approver', 'answer_reviewer', 'omr_operator', 'accountant',
            'teacher', 'student', 'guardian', 'staff'
        )
    );

alter table public.account_activation_tokens
    add column if not exists invitation_type text not null default 'activation'
        check (invitation_type in ('activation', 'invitation')),
    add column if not exists invite_email text,
    add column if not exists invite_phone text,
    add column if not exists teacher_profile_id uuid,
    add column if not exists guardian_id uuid,
    add column if not exists resent_count smallint not null default 0 check (resent_count >= 0),
    add column if not exists last_sent_at timestamptz not null default now();

do $$
begin
    alter table public.account_activation_tokens
        add constraint fk_activation_tokens_teacher_profile
        foreign key (institution_id, teacher_profile_id)
        references public.teacher_profiles (institution_id, id) on delete set null (teacher_profile_id);
exception when duplicate_object then null;
end $$;

do $$
begin
    alter table public.account_activation_tokens
        add constraint fk_activation_tokens_guardian
        foreign key (institution_id, guardian_id)
        references public.guardians (institution_id, id) on delete set null (guardian_id);
exception when duplicate_object then null;
end $$;

create index if not exists idx_activation_tokens_teacher_profile
    on public.account_activation_tokens(institution_id, teacher_profile_id)
    where teacher_profile_id is not null;
create index if not exists idx_activation_tokens_guardian
    on public.account_activation_tokens(institution_id, guardian_id)
    where guardian_id is not null;

-- ----------------------------------------------------------------------------
-- 6. Evolve `public.teacher_assignments` to Support `teacher_profile_id`
--    (Allows assigning teachers to multiple subjects/classes/sections BEFORE
--    or AFTER they have a login account, with active/ended status tracking!)
-- ----------------------------------------------------------------------------
alter table public.teacher_assignments
    alter column teacher_id drop not null;

alter table public.teacher_assignments
    add column if not exists teacher_profile_id uuid,
    add column if not exists assignment_status text not null default 'active'
        check (assignment_status in ('active', 'ended')),
    add column if not exists ended_at timestamptz;

do $$
begin
    alter table public.teacher_assignments
        add constraint fk_teacher_assignments_profile_tenant
        foreign key (institution_id, teacher_profile_id)
        references public.teacher_profiles (institution_id, id) on delete cascade;
exception when duplicate_object then null;
end $$;

alter table public.teacher_assignments
    drop constraint if exists teacher_assignments_actor_required_check;

alter table public.teacher_assignments
    add constraint teacher_assignments_actor_required_check
    check (teacher_id is not null or teacher_profile_id is not null);

create unique index if not exists uq_teacher_assignments_profile_scope
    on public.teacher_assignments(institution_id, teacher_profile_id, subject_id, academic_unit_id, academic_year_id)
    where teacher_profile_id is not null and assignment_status = 'active' and deleted_at is null;

create index if not exists idx_teacher_assignments_profile
    on public.teacher_assignments(institution_id, teacher_profile_id)
    where teacher_profile_id is not null;
