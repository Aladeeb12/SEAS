-- ============================================================================
-- SEAS OMR Commercial SaaS — Stage A Migration 02
-- Scope: Multi-Role RBAC Helpers, One-Time Sealed Super-Admin Bootstrap,
--        Single-Tenant-Per-Account Enforcement, Anti-Self-Escalation Triggers,
--        and Hardened RLS Policies for All 14 Canonical Roles
--
-- Security & Advisor Guarantees:
--   1. One-time server-only bootstrap (`private.bootstrap_first_platform_super_admin`)
--      revoked from PUBLIC/anon/authenticated, sealed permanently after first run
--   2. Zero self-escalation across `users`, `user_roles`, `user_permission_overrides`
--   3. Server-enforced Single-Tenant-Per-Account (`private.assert_same_tenant` + triggers)
--   4. Default Academic Air-Gap: ALL 4 platform roles see ZERO institutional academic rows
--   5. Strictly ONE permissive policy per (table, command) for `TO authenticated`
--      with `(select ...)` InitPlan wrapping (ZERO Advisor warnings)
--   6. Preserves 100% of Rev 5 Student/Guardian zero-leak policies (`T1`–`T10`)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. One-Time Sealed Server-Side Bootstrap for First `platform_super_admin`
-- ----------------------------------------------------------------------------
create or replace function private.enforce_platform_bootstrap_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    raise exception 'BOOTSTRAP_SEAL_IMMUTABLE: private.platform_bootstrap_state cannot be modified, reset, or re-enabled (%).', tg_op
        using errcode = 'insufficient_privilege';
end;
$$;

drop trigger if exists trg_platform_bootstrap_state_immutable on private.platform_bootstrap_state;
create trigger trg_platform_bootstrap_state_immutable
    before update or delete on private.platform_bootstrap_state
    for each row execute function private.enforce_platform_bootstrap_immutable();

revoke all on function private.enforce_platform_bootstrap_immutable() from public, anon, authenticated;

create or replace function private.bootstrap_first_platform_super_admin(
    p_user_id uuid,
    p_full_name text,
    p_email text,
    p_bootstrap_source text default 'server_runbook'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_auth_email text;
    v_clean_email text := lower(trim(coalesce(p_email, '')));
    v_clean_name text := trim(coalesce(p_full_name, ''));
begin
    -- Serialize concurrent bootstrap attempts across sessions
    perform pg_advisory_xact_lock(hashtext('seas_omr_platform_bootstrap_v1'));

    -- Reject permanently if bootstrap has already run OR any super admin exists
    if exists (select 1 from private.platform_bootstrap_state)
       or exists (select 1 from public.user_roles where role_code = 'platform_super_admin') then
        raise exception 'BOOTSTRAP_ALREADY_SEALED: initial platform_super_admin bootstrap has already been completed and permanently sealed.'
            using errcode = 'insufficient_privilege';
    end if;

    if p_user_id is null or length(v_clean_name) < 2 or length(v_clean_email) < 3 then
        raise exception 'INVALID_BOOTSTRAP_INPUT: valid p_user_id, p_full_name, and p_email are required.'
            using errcode = 'check_violation';
    end if;

    -- Verify the target account genuinely exists in Supabase auth.users
    select lower(email)
    into v_auth_email
    from auth.users
    where id = p_user_id
    limit 1;

    if not found then
        raise exception 'AUTH_USER_NOT_FOUND: user (%) must be provisioned in auth.users before bootstrap.', p_user_id
            using errcode = 'foreign_key_violation';
    end if;

    if v_auth_email is distinct from v_clean_email then
        raise exception 'AUTH_EMAIL_MISMATCH: provided email does not match auth.users record for (%).', p_user_id
            using errcode = 'check_violation';
    end if;

    -- Create platform user profile (`institution_id IS NULL`)
    insert into public.users (
        id,
        institution_id,
        user_scope,
        full_name,
        email_or_username,
        role,
        permissions,
        is_active
    )
    values (
        p_user_id,
        null,
        'platform',
        v_clean_name,
        v_clean_email,
        'platform_super_admin',
        '{}'::jsonb,
        true
    );

    -- Assign canonical platform_super_admin role
    insert into public.user_roles (
        user_id,
        role_code,
        role_scope,
        institution_id,
        granted_by,
        is_active
    )
    values (
        p_user_id,
        'platform_super_admin',
        'platform',
        null,
        null,
        true
    );

    -- Permanently seal bootstrap state (singleton row protected by immutability trigger)
    insert into private.platform_bootstrap_state (
        singleton_key,
        bootstrapped_user_id,
        bootstrapped_email,
        bootstrap_source,
        bootstrapped_at,
        sealed_at
    )
    values (
        true,
        p_user_id,
        v_clean_email,
        coalesce(nullif(trim(p_bootstrap_source), ''), 'server_runbook'),
        now(),
        now()
    );

    -- Record append-only central audit event
    insert into public.audit_logs (
        institution_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        reason,
        metadata_json
    )
    values (
        null,
        p_user_id,
        'platform_super_admin',
        'PLATFORM_SUPER_ADMIN_BOOTSTRAPPED',
        'users',
        p_user_id,
        'One-time server-side bootstrap of initial platform_super_admin',
        jsonb_build_object(
            'bootstrap_source', coalesce(nullif(trim(p_bootstrap_source), ''), 'server_runbook'),
            'sealed', true
        )
    );

    return p_user_id;
end;
$$;

-- Strictly unreachable from Flutter, PostgREST anon, or authenticated users!
revoke all on function private.bootstrap_first_platform_super_admin(uuid, text, text, text) from public, anon, authenticated;
grant execute on function private.bootstrap_first_platform_super_admin(uuid, text, text, text) to service_role;

-- ----------------------------------------------------------------------------
-- 2. Private Multi-Role RBAC & Single-Tenant Helper Functions
-- ----------------------------------------------------------------------------

create or replace function private.current_user_scope()
returns text
language sql
stable
security definer
set search_path = ''
as $$
    select u.user_scope
    from public.users u
    where u.id = (select auth.uid())
      and u.is_active = true
      and u.deleted_at is null
    limit 1;
$$;

-- Hardened: returns institution_id ONLY for active institution-scoped users (NULL for all platform users)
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

create or replace function private.has_platform_role(p_roles text[])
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
        where u.id = (select auth.uid())
          and u.user_scope = 'platform'
          and u.institution_id is null
          and u.is_active = true
          and u.deleted_at is null
          and ur.role_scope = 'platform'
          and ur.institution_id is null
          and ur.is_active = true
          and ur.role_code = any(p_roles)
    );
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

-- Updated backward-compatible alias: strictly checks platform_super_admin in user_roles
create or replace function private.is_platform_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select private.has_platform_role(array['platform_super_admin']);
$$;

-- Returns highest-hierarchy active role for the authenticated user (NULL if none active)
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

-- Computes effective permission: explicit deny > explicit allow > active role union
-- NEVER trusts legacy public.users.permissions JSONB!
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

-- Server-side Single-Tenant-Per-Account assertion: rejects any spoofed client institution_id
create or replace function private.assert_same_tenant(p_claimed_institution_id uuid default null)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_actual uuid;
begin
    v_actual := private.current_user_institution_id();
    if v_actual is null then
        raise exception 'TENANT_CONTEXT_REQUIRED: authenticated user is not bound to an active institution.'
            using errcode = 'insufficient_privilege';
    end if;

    if p_claimed_institution_id is not null and p_claimed_institution_id <> v_actual then
        raise exception 'TENANT_MISMATCH: client-supplied institution_id (%) does not match authenticated tenant (%).',
            p_claimed_institution_id, v_actual
            using errcode = 'insufficient_privilege';
    end if;

    return v_actual;
end;
$$;

-- Scoped rank helper (returns 0 for out-of-tenant users so no cross-tenant oracle exists)
create or replace function private.user_max_role_rank(p_user_id uuid)
returns smallint
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce(max(r.hierarchy_rank), 0)::smallint
    from public.users u
    join public.user_roles ur
      on ur.user_id = u.id
     and ur.role_scope = u.user_scope
     and ur.institution_id is not distinct from u.institution_id
     and ur.is_active = true
    join public.roles r
      on r.code = ur.role_code
    where u.id = p_user_id
      and (
          p_user_id = (select auth.uid())
          or private.has_platform_role(array['platform_super_admin'])
          or (
              u.user_scope = 'institution'
              and u.institution_id = private.current_user_institution_id()
          )
      );
$$;

-- Hardened Rev 5 Role-Scoped Identity Helpers:
-- Require active matching role in `public.user_roles` & matching tenant so
-- deleting/deactivating the last active role immediately revokes all helper access.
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
      and s.institution_id = (select private.current_user_institution_id())
      and s.deleted_at is null
      and (select private.has_institution_role(array['student']))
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
      and g.institution_id = (select private.current_user_institution_id())
      and g.is_active = true
      and g.deleted_at is null
      and sg.deleted_at is null
      and (select private.has_institution_role(array['guardian']));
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
      and g.institution_id = (select private.current_user_institution_id())
      and g.is_active = true
      and g.deleted_at is null
      and sg.deleted_at is null
      and sg.can_view_results = true
      and (select private.has_institution_role(array['guardian']));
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
      and g.institution_id = (select private.current_user_institution_id())
      and g.is_active = true
      and g.deleted_at is null
      and sg.deleted_at is null
      and sg.can_view_schedule = true
      and (select private.has_institution_role(array['guardian']));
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

revoke all on function private.current_user_scope() from public, anon;
grant execute on function private.current_user_scope() to authenticated, service_role;

revoke all on function private.current_user_institution_id() from public, anon;
grant execute on function private.current_user_institution_id() to authenticated, service_role;

revoke all on function private.has_platform_role(text[]) from public, anon;
grant execute on function private.has_platform_role(text[]) to authenticated, service_role;

revoke all on function private.has_institution_role(text[]) from public, anon;
grant execute on function private.has_institution_role(text[]) to authenticated, service_role;

revoke all on function private.is_platform_admin() from public, anon;
grant execute on function private.is_platform_admin() to authenticated, service_role;

revoke all on function private.current_user_role() from public, anon;
grant execute on function private.current_user_role() to authenticated, service_role;

revoke all on function private.current_user_has_permission(text) from public, anon;
grant execute on function private.current_user_has_permission(text) to authenticated, service_role;

revoke all on function private.assert_same_tenant(uuid) from public, anon;
grant execute on function private.assert_same_tenant(uuid) to authenticated, service_role;

revoke all on function private.user_max_role_rank(uuid) from public, anon;
grant execute on function private.user_max_role_rank(uuid) to authenticated, service_role;

revoke all on function private.current_student_id() from public, anon;
grant execute on function private.current_student_id() to authenticated, service_role;

revoke all on function private.guardian_student_ids() from public, anon;
grant execute on function private.guardian_student_ids() to authenticated, service_role;

revoke all on function private.guardian_student_ids_with_results() from public, anon;
grant execute on function private.guardian_student_ids_with_results() to authenticated, service_role;

revoke all on function private.guardian_student_ids_with_schedule() from public, anon;
grant execute on function private.guardian_student_ids_with_schedule() to authenticated, service_role;

revoke all on function private.teacher_assigned_class_ids() from public, anon;
grant execute on function private.teacher_assigned_class_ids() to authenticated, service_role;

revoke all on function private.teacher_assigned_subject_ids() from public, anon;
grant execute on function private.teacher_assigned_subject_ids() to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 3. Three-Layer Anti-Self-Escalation & Primary-Role Sync Triggers
--    NOTE: Anti-escalation triggers run SECURITY INVOKER so `current_user`
--    unforgeably identifies `authenticated` vs `postgres`/`service_role`.
-- ----------------------------------------------------------------------------

-- 3a. Protect privileged columns on `public.users`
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
    -- Trusted server/internal execution (`postgres`, `supabase_admin`, `service_role`,
    -- or SECURITY DEFINER `sync_user_primary_role`) bypasses actor checks while keeping table CHECKs.
    if current_user in ('postgres', 'supabase_admin', 'service_role') then
        return new;
    end if;

    v_actor_id := (select auth.uid());
    if v_actor_id is null then
        raise exception 'UNAUTHENTICATED_USER_MUTATION_FORBIDDEN'
            using errcode = 'insufficient_privilege';
    end if;

    if tg_op = 'INSERT' then
        -- Legacy permissions JSONB is frozen; permissions MUST go through user_permission_overrides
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

    -- tg_op = 'UPDATE'
    -- 1. These columns are ALWAYS immutable via direct authenticated UPDATE on public.users:
    --    - user_scope & institution_id (Single-Tenant-Per-Account invariant)
    --    - role (synchronized exclusively from public.user_roles)
    --    - permissions (legacy JSONB frozen to close RC-5)
    if new.user_scope is distinct from old.user_scope
       or new.institution_id is distinct from old.institution_id
       or new.role is distinct from old.role
       or new.permissions is distinct from old.permissions then
        raise exception 'PRIVILEGED_USER_COLUMN_IMMUTABLE: user_scope, institution_id, role, and permissions cannot be modified directly on public.users.'
            using errcode = 'insufficient_privilege';
    end if;

    -- 2. Self-update: allow safe profile fields only (full_name, phone, preferred_locale, last_login_at)
    if old.id = v_actor_id then
        if new.is_active is distinct from old.is_active
           or new.deleted_at is distinct from old.deleted_at
           or new.linked_student_id is distinct from old.linked_student_id then
            raise exception 'SELF_PRIVILEGE_MODIFICATION_FORBIDDEN: cannot alter is_active, deleted_at, or linked_student_id on your own account.'
                using errcode = 'insufficient_privilege';
        end if;
        return new;
    end if;

    -- 3. Updating another user: must be platform_super_admin OR higher-ranked same-tenant users.manage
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

drop trigger if exists trg_users_protect_privileged_columns on public.users;
create trigger trg_users_protect_privileged_columns
    before insert or update on public.users
    for each row execute function private.enforce_users_privileged_columns();

-- 3b. Enforce Single-Tenant-Per-Account, Role Consistency & Anti-Escalation on `public.user_roles`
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

drop trigger if exists trg_user_roles_anti_escalation on public.user_roles;
create trigger trg_user_roles_anti_escalation
    before insert or update or delete on public.user_roles
    for each row execute function private.enforce_user_roles_anti_escalation();

-- 3c. Synchronize `public.users.role` (representative primary role) from active `public.user_roles`
--     - Strictly matches target user's `user_scope` and `institution_id`
--     - Clears `public.users.role` to `NULL` when the last active role is deactivated or deleted
--     - Touches ONLY `role` and `updated_at` (never grants permissions or alters scope/tenant)
create or replace function private.sync_user_primary_role()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_uid uuid := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
    v_top_role text;
begin
    select ur.role_code
    into v_top_role
    from public.users u
    join public.user_roles ur
      on ur.user_id = u.id
     and ur.role_scope = u.user_scope
     and ur.institution_id is not distinct from u.institution_id
    join public.roles r
      on r.code = ur.role_code
     and r.scope = u.user_scope
    where u.id = v_uid
      and ur.is_active = true
    order by r.hierarchy_rank desc, r.code asc
    limit 1;

    -- Always synchronize, including setting `role = NULL` when 0 active roles remain!
    update public.users
    set role = v_top_role,
        updated_at = now()
    where id = v_uid
      and role is distinct from v_top_role;

    return null;
end;
$$;

drop trigger if exists trg_sync_user_primary_role on public.user_roles;
create trigger trg_sync_user_primary_role
    after insert or update or delete on public.user_roles
    for each row execute function private.sync_user_primary_role();

revoke all on function private.sync_user_primary_role() from public, anon, authenticated;

-- 3d. Enforce Single-Tenant-Per-Account & Anti-Escalation on `public.user_permission_overrides`
create or replace function private.enforce_user_perm_overrides_anti_escalation()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_actor_id uuid;
    v_target_user_id uuid;
    v_target_scope text;
    v_target_inst uuid;
    v_perm_rec record;
    v_user_rec record;
    v_actor_rank smallint;
    v_target_current_rank smallint;
begin
    -- 1. Always enforce data integrity & Single-Tenant-Per-Account
    if tg_op in ('INSERT', 'UPDATE') then
        if tg_op = 'UPDATE' then
            if new.user_id is distinct from old.user_id
               or new.permission_scope is distinct from old.permission_scope
               or new.institution_id is distinct from old.institution_id
               or new.permission_code is distinct from old.permission_code then
                raise exception 'OVERRIDE_IDENTITY_IMMUTABLE: user_id, permission_scope, institution_id, and permission_code cannot be reassigned.'
                    using errcode = 'check_violation';
            end if;
        end if;

        select p.code, p.scope
        into v_perm_rec
        from public.permissions p
        where p.code = new.permission_code;

        if not found then
            raise exception 'UNKNOWN_PERMISSION_CODE: permission (%) does not exist.', new.permission_code
                using errcode = 'foreign_key_violation';
        end if;

        if v_perm_rec.scope <> new.permission_scope then
            raise exception 'PERMISSION_SCOPE_MISMATCH: permission (%) belongs to scope (%), not (%).',
                new.permission_code, v_perm_rec.scope, new.permission_scope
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

        if v_user_rec.user_scope <> new.permission_scope
           or v_user_rec.institution_id is distinct from new.institution_id then
            raise exception 'SINGLE_TENANT_VIOLATION: permission override scope/institution_id must match target user (%).', new.user_id
                using errcode = 'check_violation';
        end if;
    end if;

    -- 2. Trusted server execution completes after integrity checks
    if current_user in ('postgres', 'supabase_admin', 'service_role') then
        return case when tg_op = 'DELETE' then old else new end;
    end if;

    -- 3. Authenticated direct-API anti-escalation checks
    v_actor_id := (select auth.uid());
    v_target_user_id := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
    v_target_scope := case when tg_op = 'DELETE' then old.permission_scope else new.permission_scope end;
    v_target_inst := case when tg_op = 'DELETE' then old.institution_id else new.institution_id end;

    if v_actor_id is null or v_actor_id = v_target_user_id then
        raise exception 'SELF_OVERRIDE_MODIFICATION_FORBIDDEN: users cannot modify their own permission overrides.'
            using errcode = 'insufficient_privilege';
    end if;

    if v_target_scope = 'platform' then
        if not private.has_platform_role(array['platform_super_admin']) then
            raise exception 'PLATFORM_OVERRIDE_FORBIDDEN: only platform_super_admin may manage platform overrides.'
                using errcode = 'insufficient_privilege';
        end if;
    else
        if not private.has_platform_role(array['platform_super_admin']) then
            if v_target_inst is distinct from private.current_user_institution_id()
               or not private.current_user_has_permission('users.manage') then
                raise exception 'TENANT_OVERRIDE_MANAGEMENT_FORBIDDEN'
                    using errcode = 'insufficient_privilege';
            end if;

            v_actor_rank := private.user_max_role_rank(v_actor_id);
            v_target_current_rank := private.user_max_role_rank(v_target_user_id);

            if v_target_current_rank >= v_actor_rank then
                raise exception 'SUPERIOR_OR_PEER_OVERRIDE_FORBIDDEN: cannot customize permissions of an equal or higher ranked account.'
                    using errcode = 'insufficient_privilege';
            end if;

            -- Grantor MUST hold a permission to grant an `allow` override for it
            if tg_op in ('INSERT', 'UPDATE') and new.effect = 'allow' then
                if not private.current_user_has_permission(new.permission_code) then
                    raise exception 'CANNOT_GRANT_UNHELD_PERMISSION: actor does not hold permission (%).', new.permission_code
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

drop trigger if exists trg_user_perm_overrides_anti_escalation on public.user_permission_overrides;
create trigger trg_user_perm_overrides_anti_escalation
    before insert or update or delete on public.user_permission_overrides
    for each row execute function private.enforce_user_perm_overrides_anti_escalation();

-- ----------------------------------------------------------------------------
-- 4. Enable RLS & Create Policies on the 5 New Stage A Tables
--    (Strict 1 policy per table+cmd for TO authenticated; zero anon access)
-- ----------------------------------------------------------------------------
alter table public.roles enable row level security;
alter table public.permissions enable row level security;
alter table public.role_permissions enable row level security;
alter table public.user_roles enable row level security;
alter table public.user_permission_overrides enable row level security;

-- Read-only system catalogs for authenticated users
drop policy if exists "rls_roles_select" on public.roles;
create policy "rls_roles_select" on public.roles
    for select to authenticated
    using ((select auth.uid()) is not null);

drop policy if exists "rls_permissions_select" on public.permissions;
create policy "rls_permissions_select" on public.permissions
    for select to authenticated
    using ((select auth.uid()) is not null);

drop policy if exists "rls_role_permissions_select" on public.role_permissions;
create policy "rls_role_permissions_select" on public.role_permissions
    for select to authenticated
    using ((select auth.uid()) is not null);

-- public.user_roles
drop policy if exists "rls_user_roles_select" on public.user_roles;
create policy "rls_user_roles_select" on public.user_roles
    for select to authenticated
    using (
        user_id = (select auth.uid())
        or (select private.has_platform_role(array['platform_super_admin']))
        or (
            role_scope = 'institution'
            and institution_id = (select private.current_user_institution_id())
            and (select private.current_user_has_permission('users.manage'))
        )
    );

drop policy if exists "rls_user_roles_insert" on public.user_roles;
create policy "rls_user_roles_insert" on public.user_roles
    for insert to authenticated
    with check (
        user_id <> (select auth.uid())
        and (
            (select private.has_platform_role(array['platform_super_admin']))
            or (
                role_scope = 'institution'
                and institution_id = (select private.current_user_institution_id())
                and (select private.current_user_has_permission('users.manage'))
            )
        )
    );

drop policy if exists "rls_user_roles_update" on public.user_roles;
create policy "rls_user_roles_update" on public.user_roles
    for update to authenticated
    using (
        user_id <> (select auth.uid())
        and (
            (select private.has_platform_role(array['platform_super_admin']))
            or (
                role_scope = 'institution'
                and institution_id = (select private.current_user_institution_id())
                and (select private.current_user_has_permission('users.manage'))
            )
        )
    )
    with check (
        user_id <> (select auth.uid())
        and (
            (select private.has_platform_role(array['platform_super_admin']))
            or (
                role_scope = 'institution'
                and institution_id = (select private.current_user_institution_id())
                and (select private.current_user_has_permission('users.manage'))
            )
        )
    );

drop policy if exists "rls_user_roles_delete" on public.user_roles;
create policy "rls_user_roles_delete" on public.user_roles
    for delete to authenticated
    using (
        user_id <> (select auth.uid())
        and (
            (select private.has_platform_role(array['platform_super_admin']))
            or (
                role_scope = 'institution'
                and institution_id = (select private.current_user_institution_id())
                and (select private.current_user_has_permission('users.manage'))
            )
        )
    );

-- public.user_permission_overrides
drop policy if exists "rls_user_perm_overrides_select" on public.user_permission_overrides;
create policy "rls_user_perm_overrides_select" on public.user_permission_overrides
    for select to authenticated
    using (
        user_id = (select auth.uid())
        or (select private.has_platform_role(array['platform_super_admin']))
        or (
            permission_scope = 'institution'
            and institution_id = (select private.current_user_institution_id())
            and (select private.current_user_has_permission('users.manage'))
        )
    );

drop policy if exists "rls_user_perm_overrides_insert" on public.user_permission_overrides;
create policy "rls_user_perm_overrides_insert" on public.user_permission_overrides
    for insert to authenticated
    with check (
        user_id <> (select auth.uid())
        and (
            (select private.has_platform_role(array['platform_super_admin']))
            or (
                permission_scope = 'institution'
                and institution_id = (select private.current_user_institution_id())
                and (select private.current_user_has_permission('users.manage'))
            )
        )
    );

drop policy if exists "rls_user_perm_overrides_update" on public.user_permission_overrides;
create policy "rls_user_perm_overrides_update" on public.user_permission_overrides
    for update to authenticated
    using (
        user_id <> (select auth.uid())
        and (
            (select private.has_platform_role(array['platform_super_admin']))
            or (
                permission_scope = 'institution'
                and institution_id = (select private.current_user_institution_id())
                and (select private.current_user_has_permission('users.manage'))
            )
        )
    )
    with check (
        user_id <> (select auth.uid())
        and (
            (select private.has_platform_role(array['platform_super_admin']))
            or (
                permission_scope = 'institution'
                and institution_id = (select private.current_user_institution_id())
                and (select private.current_user_has_permission('users.manage'))
            )
        )
    );

drop policy if exists "rls_user_perm_overrides_delete" on public.user_permission_overrides;
create policy "rls_user_perm_overrides_delete" on public.user_permission_overrides
    for delete to authenticated
    using (
        user_id <> (select auth.uid())
        and (
            (select private.has_platform_role(array['platform_super_admin']))
            or (
                permission_scope = 'institution'
                and institution_id = (select private.current_user_institution_id())
                and (select private.current_user_has_permission('users.manage'))
            )
        )
    );

-- ----------------------------------------------------------------------------
-- 5. In-Place `ALTER POLICY` Upgrades on Existing Rev 5 Tables (Zero Policy Gap)
--    - Enforces 4 Platform + 10 Institution Roles
--    - Removes default platform read access from ALL academic/student tables
--    - Closes RC-5 self-escalation on `public.users`
--    - Preserves 100% of Rev 5 Student/Guardian zero-leak policies
-- ----------------------------------------------------------------------------

-- Institutions (Platform roles read administrative metadata only)
alter policy "institutions_select_own" on public.institutions
    using (
        (select private.has_platform_role(array['platform_super_admin', 'billing_manager', 'support_agent', 'platform_ops_admin']))
        or id = (select private.current_user_institution_id())
    );

alter policy "rls_institutions_insert" on public.institutions
    with check (
        (select private.has_platform_role(array['platform_super_admin', 'platform_ops_admin']))
    );

alter policy "institutions_update_admin" on public.institutions
    using (
        (select private.has_platform_role(array['platform_super_admin', 'platform_ops_admin']))
        or (
            id = (select private.current_user_institution_id())
            and (select private.current_user_has_permission('institution.settings.manage'))
        )
    )
    with check (
        (select private.has_platform_role(array['platform_super_admin', 'platform_ops_admin']))
        or (
            id = (select private.current_user_institution_id())
            and (select private.current_user_has_permission('institution.settings.manage'))
        )
    );

-- Subscriptions
alter policy "rls_subscriptions_select" on public.subscriptions
    using (
        (select private.has_platform_role(array['platform_super_admin', 'billing_manager', 'support_agent', 'platform_ops_admin']))
        or (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_has_permission('institution.subscription.read'))
        )
    );

alter policy "rls_subscriptions_insert" on public.subscriptions
    with check (
        (select private.has_platform_role(array['platform_super_admin', 'billing_manager']))
    );

alter policy "rls_subscriptions_update" on public.subscriptions
    using (
        (select private.has_platform_role(array['platform_super_admin', 'billing_manager']))
    )
    with check (
        (select private.has_platform_role(array['platform_super_admin', 'billing_manager']))
    );

-- Users (closes RC-5 alongside trg_users_protect_privileged_columns)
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
                'teacher',
                'omr_operator',
                'answer_reviewer',
                'results_approver'
            ]))
        )
    );

alter policy "users_insert_admin" on public.users
    with check (
        (select private.has_platform_role(array['platform_super_admin']))
        or (
            user_scope = 'institution'
            and institution_id = (select private.current_user_institution_id())
            and (select private.current_user_has_permission('users.manage'))
            and role is distinct from 'institution_owner'
            and (
                role is distinct from 'institution_admin'
                or (select private.has_institution_role(array['institution_owner']))
            )
        )
    );

alter policy "users_update_self_or_admin" on public.users
    using (
        id = (select auth.uid())
        or (select private.has_platform_role(array['platform_super_admin']))
        or (
            user_scope = 'institution'
            and institution_id = (select private.current_user_institution_id())
            and (select private.current_user_has_permission('users.manage'))
            and role is distinct from 'institution_owner'
            and (
                role is distinct from 'institution_admin'
                or (select private.has_institution_role(array['institution_owner']))
            )
        )
    )
    with check (
        id = (select auth.uid())
        or (select private.has_platform_role(array['platform_super_admin']))
        or (
            user_scope = 'institution'
            and institution_id = (select private.current_user_institution_id())
            and (select private.current_user_has_permission('users.manage'))
            and role is distinct from 'institution_owner'
            and (
                role is distinct from 'institution_admin'
                or (select private.has_institution_role(array['institution_owner']))
            )
        )
    );

-- Academic Structure: ZERO default platform access & requires at least 1 active tenant role!
alter policy "rls_academic_years_select" on public.academic_years
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) is not null
    );

alter policy "rls_academic_years_insert" on public.academic_years
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    );

alter policy "rls_academic_years_update" on public.academic_years
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    );

alter policy "rls_terms_select" on public.terms
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) is not null
    );

alter policy "rls_terms_insert" on public.terms
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    );

alter policy "rls_terms_update" on public.terms
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    );

alter policy "academic_units_select_tenant" on public.academic_units
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) is not null
    );

alter policy "academic_units_insert_tenant" on public.academic_units
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    );

alter policy "academic_units_update_tenant" on public.academic_units
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    );

alter policy "rls_subjects_select" on public.subjects
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_role()) is not null
    );

alter policy "rls_subjects_insert" on public.subjects
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    );

alter policy "rls_subjects_update" on public.subjects
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('academic.structure.manage'))
    );

-- Students, Guardians & Teacher Assignments: ZERO default platform access!
alter policy "students_select_tenant" on public.students
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.has_institution_role(array[
                'institution_owner',
                'institution_admin',
                'academic_manager',
                'exam_manager',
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

alter policy "students_insert_tenant" on public.students
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('students.manage'))
    );

alter policy "students_update_tenant" on public.students
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('students.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('students.manage'))
    );

alter policy "rls_guardians_select" on public.guardians
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('guardians.manage'))
            or (
                user_id = (select auth.uid())
                and (select private.has_institution_role(array['guardian']))
            )
        )
    );

alter policy "rls_guardians_insert" on public.guardians
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('guardians.manage'))
    );

alter policy "rls_guardians_update" on public.guardians
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('guardians.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('guardians.manage'))
    );

alter policy "rls_student_guardians_select" on public.student_guardians
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('guardians.manage'))
            or student_id = (select private.current_student_id())
            or student_id in (select private.guardian_student_ids())
        )
    );

alter policy "rls_student_guardians_insert" on public.student_guardians
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('guardians.manage'))
    );

alter policy "rls_student_guardians_update" on public.student_guardians
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('guardians.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('guardians.manage'))
    );

alter policy "rls_student_guardians_delete" on public.student_guardians
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('guardians.manage'))
    );

alter policy "rls_teacher_assignments_select" on public.teacher_assignments
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('teachers.manage'))
            or (select private.current_user_has_permission('exams.unified.manage'))
            or (
                teacher_id = (select auth.uid())
                and (select private.has_institution_role(array['teacher']))
            )
        )
    );

alter policy "rls_teacher_assignments_insert" on public.teacher_assignments
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('teachers.manage'))
    );

alter policy "rls_teacher_assignments_update" on public.teacher_assignments
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('teachers.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('teachers.manage'))
    );

-- Question Banks, Questions, Options, Rubrics & Templates (preserving Stage D/E structure untouched)
alter policy "rls_essay_rubrics_select" on public.essay_rubric_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.has_institution_role(array[
            'institution_owner',
            'institution_admin',
            'academic_manager',
            'exam_manager',
            'teacher',
            'answer_reviewer',
            'results_approver'
        ]))
    );

alter policy "rls_essay_rubrics_insert" on public.essay_rubric_templates
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('academic.structure.manage'))
        )
    );

alter policy "rls_essay_rubrics_update" on public.essay_rubric_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('academic.structure.manage'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('academic.structure.manage'))
        )
    );

alter policy "rls_question_banks_select" on public.question_banks
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (
                scope_type = 'shared'
                and (select private.current_user_has_permission('qbank.shared.read'))
                and (
                    (select private.current_user_has_permission('exams.unified.manage'))
                    or (
                        (select private.has_institution_role(array['teacher']))
                        and subject_id in (select private.teacher_assigned_subject_ids())
                    )
                )
            )
            or (
                scope_type = 'private'
                and owner_teacher_id = (select auth.uid())
                and (select private.current_user_has_permission('qbank.private.manage'))
            )
        )
    );

alter policy "rls_question_banks_insert" on public.question_banks
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (
                (select private.current_user_has_permission('qbank.private.manage'))
                and scope_type = 'private'
                and owner_teacher_id = (select auth.uid())
                and subject_id in (select private.teacher_assigned_subject_ids())
            )
        )
    );

alter policy "rls_question_banks_update" on public.question_banks
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (
                scope_type = 'private'
                and owner_teacher_id = (select auth.uid())
                and (select private.current_user_has_permission('qbank.private.manage'))
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (
                scope_type = 'private'
                and owner_teacher_id = (select auth.uid())
                and (select private.current_user_has_permission('qbank.private.manage'))
            )
        )
    );

alter policy "rls_questions_select" on public.questions
    using (
        institution_id = (select private.current_user_institution_id())
        and exists(
            select 1
            from public.question_banks qb
            where qb.id = questions.question_bank_id
              and qb.institution_id = questions.institution_id
              and (
                  (select private.current_user_has_permission('qbank.shared.approve'))
                  or (
                      qb.scope_type = 'shared'
                      and questions.approval_status = 'approved'
                      and (select private.current_user_has_permission('qbank.shared.read'))
                      and (select private.current_user_has_permission('exams.unified.manage'))
                  )
                  or (
                      qb.scope_type = 'private'
                      and qb.owner_teacher_id = (select auth.uid())
                      and (select private.current_user_has_permission('qbank.private.manage'))
                  )
                  or (
                      qb.scope_type = 'shared'
                      and (select private.has_institution_role(array['teacher']))
                      and (select private.current_user_has_permission('qbank.shared.read'))
                      and qb.subject_id in (select private.teacher_assigned_subject_ids())
                      and (questions.approval_status = 'approved' or questions.author_teacher_id = (select auth.uid()))
                  )
              )
        )
    );

alter policy "rls_questions_insert" on public.questions
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (
                (select private.current_user_has_permission('qbank.private.manage'))
                and author_teacher_id = (select auth.uid())
                and subject_id in (select private.teacher_assigned_subject_ids())
                and approval_status in ('draft', 'submitted')
            )
        )
    );

alter policy "rls_questions_update" on public.questions
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (
                (select private.current_user_has_permission('qbank.private.manage'))
                and author_teacher_id = (select auth.uid())
                and approval_status in ('draft', 'submitted')
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (
                (select private.current_user_has_permission('qbank.private.manage'))
                and author_teacher_id = (select auth.uid())
                and approval_status in ('draft', 'submitted')
            )
        )
    );

alter policy "rls_question_options_insert" on public.question_options
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (select private.current_user_has_permission('qbank.private.manage'))
        )
    );

alter policy "rls_question_options_update" on public.question_options
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (select private.current_user_has_permission('qbank.private.manage'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (select private.current_user_has_permission('qbank.private.manage'))
        )
    );

alter policy "rls_paper_templates_select" on public.paper_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.has_institution_role(array[
            'institution_owner',
            'institution_admin',
            'academic_manager',
            'exam_manager',
            'teacher',
            'omr_operator',
            'answer_reviewer',
            'results_approver'
        ]))
    );

alter policy "rls_paper_templates_insert" on public.paper_templates
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    );

alter policy "rls_paper_templates_update" on public.paper_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    );

alter policy "rls_omr_sheet_templates_select" on public.omr_sheet_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.has_institution_role(array[
            'institution_owner',
            'institution_admin',
            'academic_manager',
            'exam_manager',
            'teacher',
            'omr_operator',
            'answer_reviewer',
            'results_approver'
        ]))
    );

alter policy "rls_omr_sheet_templates_insert" on public.omr_sheet_templates
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    );

alter policy "rls_omr_sheet_templates_update" on public.omr_sheet_templates
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('institution.settings.manage'))
        )
    );

-- Exams, Versions, Assignments, Tokens, Jobs, Zero-Leak Results & Sheets
alter policy "exams_select_tenant" on public.exams
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.has_institution_role(array[
                'institution_owner',
                'institution_admin',
                'academic_manager',
                'exam_manager',
                'omr_operator',
                'answer_reviewer',
                'results_approver'
            ]))
            or (
                (select private.has_institution_role(array['teacher']))
                and (
                    created_by = (select auth.uid())
                    or subject_id in (select private.teacher_assigned_subject_ids())
                )
            )
            or (
                (select private.has_institution_role(array['student', 'guardian']))
                and exists(
                    select 1
                    from public.student_exam_assignments sea
                    where sea.exam_id = exams.id
                      and sea.institution_id = exams.institution_id
                      and (
                          sea.student_id = (select private.current_student_id())
                          or sea.student_id in (select private.guardian_student_ids_with_schedule())
                      )
                )
            )
        )
    );

alter policy "exams_insert_tenant" on public.exams
    with check (
        institution_id = (select private.current_user_institution_id())
        and results_published_at is null
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (
                (select private.current_user_has_permission('exams.individual.manage'))
                and exam_mode = 'individual'
            )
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
                and created_by = (select auth.uid())
                and results_published_at is null
            )
        )
    );

alter policy "rls_exam_target_classes_select" on public.exam_target_classes
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.has_institution_role(array[
            'institution_owner',
            'institution_admin',
            'academic_manager',
            'exam_manager',
            'teacher',
            'omr_operator',
            'answer_reviewer',
            'results_approver'
        ]))
    );

alter policy "rls_exam_target_classes_insert" on public.exam_target_classes
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('exams.individual.manage'))
        )
    );

alter policy "rls_exam_versions_select" on public.exam_versions
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.has_institution_role(array[
            'institution_owner',
            'institution_admin',
            'academic_manager',
            'exam_manager',
            'teacher',
            'omr_operator',
            'answer_reviewer',
            'results_approver'
        ]))
    );

alter policy "rls_exam_versions_insert" on public.exam_versions
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('exams.individual.manage'))
        )
    );

alter policy "rls_exam_versions_update" on public.exam_versions
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('exams.individual.manage'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('exams.individual.manage'))
        )
    );

alter policy "rls_evq_select" on public.exam_version_questions
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.has_institution_role(array[
            'institution_owner',
            'institution_admin',
            'academic_manager',
            'exam_manager',
            'teacher',
            'omr_operator',
            'answer_reviewer',
            'results_approver'
        ]))
    );

alter policy "rls_evq_insert" on public.exam_version_questions
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('exams.individual.manage'))
        )
    );

alter policy "rls_sea_select" on public.student_exam_assignments
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.has_institution_role(array[
                'institution_owner',
                'institution_admin',
                'academic_manager',
                'exam_manager',
                'omr_operator',
                'answer_reviewer',
                'results_approver'
            ]))
            or (
                (select private.has_institution_role(array['teacher']))
                and exists(
                    select 1 from public.students s
                    where s.id = student_exam_assignments.student_id
                      and s.institution_id = student_exam_assignments.institution_id
                      and s.academic_unit_id in (select private.teacher_assigned_class_ids())
                )
            )
            or student_id = (select private.current_student_id())
            or student_id in (select private.guardian_student_ids_with_schedule())
        )
    );

alter policy "rls_sea_insert" on public.student_exam_assignments
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('exams.individual.manage'))
        )
    );

alter policy "rls_sea_update" on public.student_exam_assignments
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('omr.scan'))
            or (select private.current_user_has_permission('omr.review'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('omr.scan'))
            or (select private.current_user_has_permission('omr.review'))
        )
    );

alter policy "rls_assignment_tokens_select" on public.assignment_tokens
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('exams.unified.manage'))
            or (select private.current_user_has_permission('omr.scan'))
            or (select private.current_user_has_permission('omr.review'))
        )
    );

alter policy "rls_omr_jobs_select" on public.omr_processing_jobs
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.has_institution_role(array[
            'institution_owner',
            'institution_admin',
            'exam_manager',
            'teacher',
            'omr_operator',
            'answer_reviewer',
            'results_approver'
        ]))
    );

alter policy "rls_omr_jobs_update" on public.omr_processing_jobs
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('omr.review'))
            or (
                (select private.current_user_has_permission('omr.scan'))
                and operator_user_id = (select auth.uid())
            )
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('omr.review'))
            or (
                (select private.current_user_has_permission('omr.scan'))
                and operator_user_id = (select auth.uid())
            )
        )
    );

-- Zero-Leak Student/Guardian Results Policy preserved verbatim; staff supports Multi-Role + overrides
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

alter policy "rls_omr_conflicts_select" on public.omr_conflicts_queue
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('omr.review'))
            or (select private.current_user_has_permission('results.approve'))
        )
    );

alter policy "rls_announcements_select" on public.announcements
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_has_permission('institution.settings.manage'))
            or (
                is_published = true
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
                            'results_approver'
                        ]))
                    )
                    or (audience = 'teachers' and (select private.has_institution_role(array['teacher'])))
                    or (audience = 'students_guardians' and (select private.has_institution_role(array['student', 'guardian'])))
                )
            )
        )
    );

alter policy "rls_announcements_insert" on public.announcements
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('institution.settings.manage'))
    );

alter policy "rls_announcements_update" on public.announcements
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('institution.settings.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('institution.settings.manage'))
    );

alter policy "rls_audit_logs_select" on public.audit_logs
    using (
        (select private.has_platform_role(array['platform_super_admin', 'platform_ops_admin']))
        or (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_has_permission('audit.tenant.read'))
        )
    );

-- Legacy transitional tables (`submissions`, `question_bank`) aligned to 10-role model
alter policy "submissions_select_tenant" on public.submissions
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.has_institution_role(array[
            'institution_owner',
            'institution_admin',
            'exam_manager',
            'teacher',
            'omr_operator',
            'answer_reviewer',
            'results_approver'
        ]))
    );

alter policy "submissions_insert_tenant" on public.submissions
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('omr.scan'))
    );

alter policy "submissions_update_tenant" on public.submissions
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('omr.scan'))
            or (select private.current_user_has_permission('omr.review'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('omr.scan'))
            or (select private.current_user_has_permission('omr.review'))
        )
    );

alter policy "question_bank_select_staff" on public.question_bank
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.has_institution_role(array[
            'institution_owner',
            'institution_admin',
            'academic_manager',
            'teacher'
        ]))
    );

alter policy "question_bank_insert_staff" on public.question_bank
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (select private.current_user_has_permission('qbank.private.manage'))
        )
    );

alter policy "question_bank_update_staff" on public.question_bank
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (select private.current_user_has_permission('qbank.private.manage'))
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.shared.approve'))
            or (select private.current_user_has_permission('qbank.private.manage'))
        )
    );

-- Private Storage (`exam-sheets`) updated to 10-role model
alter policy "exam_sheets_select_tenant" on storage.objects
    using (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (select private.has_institution_role(array[
            'institution_owner',
            'institution_admin',
            'exam_manager',
            'teacher',
            'omr_operator',
            'answer_reviewer',
            'results_approver'
        ]))
    );

alter policy "exam_sheets_delete_admin" on storage.objects
    using (
        bucket_id = 'exam-sheets'
        and (storage.foldername(name))[1] = (select private.current_user_institution_id())::text
        and (select private.has_institution_role(array['institution_owner', 'institution_admin']))
        and (select private.current_user_has_permission('institution.settings.manage'))
    );
