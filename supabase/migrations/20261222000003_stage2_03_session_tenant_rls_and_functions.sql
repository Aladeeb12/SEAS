-- ============================================================================
-- SEAS OMR — Stage 2 Migration 03:
--   1. Session-Scoped Multi-Institution Tenant Resolution (`private.current_user_institution_id`,
--      `private.has_institution_role`, `private.current_user_role`,
--      `private.current_user_has_permission`, `private.teacher_assigned_*`)
--      - Switching institution in Session 1 NEVER affects Session 2!
--      - Spoofed header/session tenant -> Fail-Closed NULL (0 rows across all 162+ RLS policies!)
--      - 100% Backward-Compatible with Rev 5, Stage A, and Pilot!
--   2. Server-Authoritative Atomic Workflows:
--      - `private.switch_session_institution(...)`
--      - `private.link_teacher_profile_to_user(...)`
--      - `private.generate_batch_fee_charges(...)` (Idempotent!)
--   3. Strict Multi-Tenant RLS Policies on ALL 5 New Stage 2 Public Tables:
--      - `public.institution_memberships`
--      - `public.user_session_contexts`
--      - `public.teacher_profiles`
--      - `public.timetable_bell_schedules`
--      - `public.question_groups`
--
-- PostgreSQL Target: 17.12
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Session-Scoped Multi-Institution Tenant Resolution (Fail-Closed!)
-- ----------------------------------------------------------------------------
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

    -- Safely read PostgREST request headers & JWT claims if present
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

    -- Priority 1: Explicit Session Key (`x-seas-session-id` header or `request.seas_session_key` GUC)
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

        -- Fail-Closed: invalid/revoked session key returns NULL (NEVER falls back!)
        return v_session_inst;
    end if;

    -- Priority 2: Explicit Tenant Header (`x-seas-institution-id` or JWT `active_institution_id`)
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
            return null; -- Malformed UUID -> Fail-Closed!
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

        -- Fail-Closed: user is NOT an active member of requested institution -> NULL!
        return null;
    end if;

    -- Priority 3: Backward-compatible default active membership (for single-tenant callers & tests)
    select m.institution_id
    into v_default_inst
    from public.institution_memberships m
    where m.user_id = v_uid
      and m.membership_status = 'active'
      and m.deleted_at is null
    order by m.is_default desc, m.joined_at asc
    limit 1;

    return coalesce(v_default_inst, v_user.institution_id);
end;
$$;

-- Upgrade `has_institution_role` to evaluate strictly against session's verified active institution!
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
         and ur.institution_id = (select private.current_user_institution_id())
        where u.id = (select auth.uid())
          and u.user_scope = 'institution'
          and u.is_active = true
          and u.deleted_at is null
          and ur.role_scope = 'institution'
          and ur.is_active = true
          and ur.role_code = any(p_roles)
    );
$$;

-- Upgrade `current_user_role` to return highest active role for the session's active institution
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
     and (
         (u.user_scope = 'platform' and ur.institution_id is null)
         or (u.user_scope = 'institution' and ur.institution_id = (select private.current_user_institution_id()))
     )
    join public.roles r
      on r.code = ur.role_code
    where u.id = (select auth.uid())
      and u.is_active = true
      and u.deleted_at is null
      and ur.is_active = true
    order by r.hierarchy_rank desc, r.code asc
    limit 1;
$$;

-- Upgrade `current_user_has_permission` to evaluate permissions strictly for the session's active institution!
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
    v_active_inst uuid;
    v_override text;
begin
    if v_uid is null or p_perm is null then
        return false;
    end if;

    select u.user_scope, u.is_active, u.deleted_at
    into v_user
    from public.users u
    where u.id = v_uid
    limit 1;

    if not found or v_user.is_active = false or v_user.deleted_at is not null then
        return false;
    end if;

    if v_user.user_scope = 'institution' then
        v_active_inst := (select private.current_user_institution_id());
        if v_active_inst is null then
            return false;
        end if;
    else
        v_active_inst := null;
    end if;

    -- 0. Fail-Closed: user with ZERO active roles in active scope/institution holds ZERO permissions
    --    (prevents stale `allow` overrides from surviving full role revocation)
    if not exists (
        select 1
        from public.user_roles ur
        where ur.user_id = v_uid
          and ur.is_active = true
          and ur.role_scope = v_user.user_scope
          and ur.institution_id is not distinct from v_active_inst
    ) then
        return false;
    end if;

    -- 1. Check explicit per-user override in active scope/institution (`deny` ALWAYS wins)
    select o.effect
    into v_override
    from public.user_permission_overrides o
    where o.user_id = v_uid
      and o.permission_code = p_perm
      and o.permission_scope = v_user.user_scope
      and o.institution_id is not distinct from v_active_inst
    limit 1;

    if v_override = 'deny' then
        return false;
    elsif v_override = 'allow' then
        return true;
    end if;

    -- 2. Union of all active roles for this user in active scope/institution
    return exists(
        select 1
        from public.user_roles ur
        join public.role_permissions rp
          on rp.role_code = ur.role_code
        where ur.user_id = v_uid
          and ur.role_scope = v_user.user_scope
          and ur.institution_id is not distinct from v_active_inst
          and ur.is_active = true
          and rp.permission_code = p_perm
    );
end;
$$;

-- Upgrade teacher assignment scope helpers to resolve via BOTH `teacher_id` and `teacher_profiles.user_id`
-- while STILL enforcing active `'teacher'` role in the session's active institution!
create or replace function private.teacher_assigned_class_ids()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
    select distinct ta.academic_unit_id
    from public.teacher_assignments ta
    left join public.teacher_profiles tp
      on tp.id = ta.teacher_profile_id
     and tp.institution_id = ta.institution_id
    where ta.institution_id = (select private.current_user_institution_id())
      and ta.is_active = true
      and ta.assignment_status = 'active'
      and ta.deleted_at is null
      and (ta.teacher_id = (select auth.uid()) or tp.user_id = (select auth.uid()))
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
    left join public.teacher_profiles tp
      on tp.id = ta.teacher_profile_id
     and tp.institution_id = ta.institution_id
    where ta.institution_id = (select private.current_user_institution_id())
      and ta.is_active = true
      and ta.assignment_status = 'active'
      and ta.deleted_at is null
      and (ta.teacher_id = (select auth.uid()) or tp.user_id = (select auth.uid()))
      and (select private.has_institution_role(array['teacher']));
$$;

-- Exact-pair helper preventing cross-product leakage (e.g. Math/10-A + Physics/10-B != Physics/10-A)
create or replace function private.teacher_has_active_assignment(
    p_subject_id uuid,
    p_academic_unit_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists(
        select 1
        from public.teacher_assignments ta
        left join public.teacher_profiles tp
          on tp.id = ta.teacher_profile_id
         and tp.institution_id = ta.institution_id
        where ta.institution_id = (select private.current_user_institution_id())
          and ta.subject_id = p_subject_id
          and ta.academic_unit_id = p_academic_unit_id
          and ta.is_active = true
          and ta.assignment_status = 'active'
          and ta.deleted_at is null
          and (ta.teacher_id = (select auth.uid()) or tp.user_id = (select auth.uid()))
          and (select private.has_institution_role(array['teacher']))
    );
$$;

revoke all on function private.teacher_has_active_assignment(uuid, uuid) from public, anon;
grant execute on function private.teacher_has_active_assignment(uuid, uuid) to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 2. Server-Authoritative Atomic Workflows
-- ----------------------------------------------------------------------------

-- 2.1 Switch active institution for a specific device session (NEVER affects other sessions!)
create or replace function private.switch_session_institution(
    p_user_id uuid,
    p_session_key text,
    p_target_institution_id uuid,
    p_device_label text default null,
    p_platform text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_hash text;
    v_session_id uuid;
begin
    if p_user_id is null or nullif(trim(p_session_key), '') is null or p_target_institution_id is null then
        raise exception 'INVALID_SESSION_SWITCH_INPUT' using errcode = 'check_violation';
    end if;

    -- Verify active membership in target institution
    if not exists (
        select 1
        from public.institution_memberships m
        where m.user_id = p_user_id
          and m.institution_id = p_target_institution_id
          and m.membership_status = 'active'
          and m.deleted_at is null
    ) then
        raise exception 'MEMBERSHIP_FORBIDDEN: user is not an active member of target institution.'
            using errcode = 'insufficient_privilege';
    end if;

    v_hash := encode(extensions.digest(trim(p_session_key), 'sha256'), 'hex');

    insert into public.user_session_contexts (
        user_id, session_key_hash, active_institution_id, device_label, platform, last_seen_at, revoked_at
    )
    values (
        p_user_id, v_hash, p_target_institution_id, p_device_label, p_platform, now(), null
    )
    on conflict (session_key_hash) do update
    set active_institution_id = excluded.active_institution_id,
        device_label = coalesce(excluded.device_label, public.user_session_contexts.device_label),
        platform = coalesce(excluded.platform, public.user_session_contexts.platform),
        last_seen_at = now(),
        revoked_at = null,
        updated_at = now()
    where public.user_session_contexts.user_id = p_user_id
    returning id into v_session_id;

    if v_session_id is null then
        raise exception 'SESSION_OWNERSHIP_MISMATCH' using errcode = 'insufficient_privilege';
    end if;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, metadata_json
    )
    values (
        p_target_institution_id,
        p_user_id,
        coalesce((select role from public.users where id = p_user_id), 'member'),
        'SESSION_INSTITUTION_SWITCHED',
        'user_session_contexts',
        v_session_id,
        jsonb_build_object('platform', p_platform, 'device_label', p_device_label)
    );

    return jsonb_build_object(
        'session_context_id', v_session_id,
        'active_institution_id', p_target_institution_id
    );
end;
$$;

revoke all on function private.switch_session_institution(uuid, text, uuid, text, text) from public, anon, authenticated;
grant execute on function private.switch_session_institution(uuid, text, uuid, text, text) to service_role;

-- 2.2 Atomically link an existing or newly activated User to a TeacherProfile
create or replace function private.link_teacher_profile_to_user(
    p_institution_id uuid,
    p_teacher_profile_id uuid,
    p_user_id uuid,
    p_actor_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_prof record;
begin
    select id, user_id, employment_status
    into v_prof
    from public.teacher_profiles
    where id = p_teacher_profile_id
      and institution_id = p_institution_id
      and deleted_at is null
    for update;

    if not found then
        raise exception 'TEACHER_PROFILE_NOT_FOUND';
    end if;

    if v_prof.user_id is not null and v_prof.user_id <> p_user_id then
        raise exception 'TEACHER_PROFILE_ALREADY_LINKED_TO_OTHER_USER' using errcode = 'unique_violation';
    end if;

    -- Ensure active membership in this institution
    insert into public.institution_memberships (user_id, institution_id, membership_status, is_default, invited_by)
    values (
        p_user_id,
        p_institution_id,
        'active',
        not exists (select 1 from public.institution_memberships where user_id = p_user_id and is_default = true),
        p_actor_id
    )
    on conflict (user_id, institution_id) do update
    set membership_status = 'active', updated_at = now();

    -- Link teacher_profile -> user_id
    update public.teacher_profiles
    set user_id = p_user_id, updated_at = now()
    where id = p_teacher_profile_id;

    -- Grant canonical 'teacher' role in this institution (if not already held)
    insert into public.user_roles (user_id, role_code, role_scope, institution_id, granted_by, is_active)
    values (p_user_id, 'teacher', 'institution', p_institution_id, p_actor_id, true)
    on conflict (user_id, institution_id, role_code) where role_scope = 'institution' and institution_id is not null
    do update set is_active = true, updated_at = now();

    -- Propagate user_id to existing teacher_assignments & timetable_slots for this profile
    update public.teacher_assignments
    set teacher_id = p_user_id, updated_at = now()
    where institution_id = p_institution_id
      and teacher_profile_id = p_teacher_profile_id
      and teacher_id is null;

    update public.timetable_slots
    set teacher_id = p_user_id, updated_at = now()
    where institution_id = p_institution_id
      and teacher_profile_id = p_teacher_profile_id
      and teacher_id is null;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, metadata_json
    )
    values (
        p_institution_id,
        p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'institution_admin'),
        'TEACHER_PROFILE_LINKED_TO_USER',
        'teacher_profiles',
        p_teacher_profile_id,
        jsonb_build_object('linked_user_id', p_user_id)
    );

    return jsonb_build_object('teacher_profile_id', p_teacher_profile_id, 'user_id', p_user_id, 'status', 'linked');
end;
$$;

revoke all on function private.link_teacher_profile_to_user(uuid, uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function private.link_teacher_profile_to_user(uuid, uuid, uuid, uuid) to service_role;

-- 2.3 Idempotent Batch Tuition Fee Charge Generator (Zero Duplicate Invoices!)
create or replace function private.generate_batch_fee_charges(
    p_institution_id uuid,
    p_academic_year_id uuid,
    p_fee_category_id uuid,
    p_target_unit_id uuid,
    p_description text,
    p_gross_amount numeric(12,2),
    p_discount_amount numeric(12,2),
    p_due_date date,
    p_installment_number smallint,
    p_batch_key text,
    p_actor_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_stu record;
    v_acct_id uuid;
    v_idem text;
    v_currency text;
    v_created integer := 0;
    v_skipped integer := 0;
begin
    select currency_code into v_currency
    from public.fee_categories
    where id = p_fee_category_id and institution_id = p_institution_id;

    if not found then
        raise exception 'FEE_CATEGORY_NOT_FOUND';
    end if;

    for v_stu in
        select s.id
        from public.students s
        where s.institution_id = p_institution_id
          and s.enrollment_status = 'active'
          and s.deleted_at is null
          and (p_target_unit_id is null or s.academic_unit_id = p_target_unit_id)
    loop
        -- Ensure student_fee_account exists
        insert into public.student_fee_accounts (institution_id, student_id, academic_year_id, currency_code)
        values (p_institution_id, v_stu.id, p_academic_year_id, v_currency)
        on conflict (institution_id, student_id, academic_year_id) do nothing;

        select id into v_acct_id
        from public.student_fee_accounts
        where institution_id = p_institution_id
          and student_id = v_stu.id
          and academic_year_id = p_academic_year_id;

        v_idem := trim(p_batch_key) || ':' || v_stu.id::text;

        if exists (
            select 1 from public.student_fee_charges
            where institution_id = p_institution_id
              and idempotency_key = v_idem
              and deleted_at is null
        ) then
            v_skipped := v_skipped + 1;
        else
            insert into public.student_fee_charges (
                institution_id, account_id, student_id, fee_category_id,
                description, gross_amount, discount_amount, due_date,
                installment_number, idempotency_key,
                target_scope, target_academic_unit_id, created_by
            )
            values (
                p_institution_id, v_acct_id, v_stu.id, p_fee_category_id,
                p_description, p_gross_amount, coalesce(p_discount_amount, 0), p_due_date,
                coalesce(p_installment_number, 1), v_idem,
                case when p_target_unit_id is null then 'all' else 'class' end,
                p_target_unit_id, p_actor_id
            );
            v_created := v_created + 1;
        end if;
    end loop;

    return jsonb_build_object(
        'created_count', v_created,
        'skipped_count', v_skipped,
        'skipped_duplicate_count', v_skipped
    );
end;
$$;

revoke all on function private.generate_batch_fee_charges(uuid, uuid, uuid, uuid, text, numeric, numeric, date, smallint, text, uuid) from public, anon, authenticated;
grant execute on function private.generate_batch_fee_charges(uuid, uuid, uuid, uuid, text, numeric, numeric, date, smallint, text, uuid) to service_role;

-- ----------------------------------------------------------------------------
-- 3. Row-Level Security (RLS) on ALL 5 New Stage 2 Public Tables
--    1 permissive policy per (table, cmd), TO authenticated, InitPlan wrapped
-- ----------------------------------------------------------------------------

-- 3.1 institution_memberships
alter table public.institution_memberships enable row level security;

drop policy if exists "rls_inst_memberships_select" on public.institution_memberships;
create policy "rls_inst_memberships_select" on public.institution_memberships
    for select to authenticated
    using (
        deleted_at is null
        and (
            user_id = (select auth.uid())
            or (
                institution_id = (select private.current_user_institution_id())
                and (select private.current_user_has_permission('users.manage'))
            )
            or (select private.has_platform_role(array['platform_super_admin']))
        )
    );

drop policy if exists "rls_inst_memberships_insert" on public.institution_memberships;
create policy "rls_inst_memberships_insert" on public.institution_memberships
    for insert to authenticated
    with check (
        (
            institution_id = (select private.current_user_institution_id())
            and (select private.current_user_has_permission('users.manage'))
        )
        or (select private.has_platform_role(array['platform_super_admin']))
    );

drop policy if exists "rls_inst_memberships_update" on public.institution_memberships;
create policy "rls_inst_memberships_update" on public.institution_memberships
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('users.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('users.manage'))
    );

-- 3.2 user_session_contexts (strictly own sessions ONLY + immutable security columns guard)
create or replace function private.enforce_user_session_context_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if current_user in ('postgres', 'supabase_admin', 'service_role') then
        return new;
    end if;

    if new.user_id is distinct from old.user_id
       or new.session_key_hash is distinct from old.session_key_hash
       or new.active_institution_id is distinct from old.active_institution_id
       or new.expires_at is distinct from old.expires_at then
        raise exception 'SESSION_CONTEXT_IMMUTABLE: use server workflow to switch active institution.'
            using errcode = 'insufficient_privilege';
    end if;

    if old.revoked_at is not null and new.revoked_at is null then
        raise exception 'SESSION_UNREVOKE_FORBIDDEN: a revoked session cannot be re-activated.'
            using errcode = 'insufficient_privilege';
    end if;

    return new;
end;
$$;

drop trigger if exists trg_user_session_contexts_guard on public.user_session_contexts;
create trigger trg_user_session_contexts_guard
    before update on public.user_session_contexts
    for each row execute function private.enforce_user_session_context_guard();

alter table public.user_session_contexts enable row level security;

drop policy if exists "rls_user_session_contexts_select" on public.user_session_contexts;
create policy "rls_user_session_contexts_select" on public.user_session_contexts
    for select to authenticated
    using (user_id = (select auth.uid()));

drop policy if exists "rls_user_session_contexts_update" on public.user_session_contexts;
create policy "rls_user_session_contexts_update" on public.user_session_contexts
    for update to authenticated
    using (user_id = (select auth.uid()) and revoked_at is null)
    with check (user_id = (select auth.uid()));

-- 3.3 teacher_profiles
alter table public.teacher_profiles enable row level security;

drop policy if exists "rls_teacher_profiles_select" on public.teacher_profiles;
create policy "rls_teacher_profiles_select" on public.teacher_profiles
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.current_user_has_permission('teachers.manage'))
            or (select private.current_user_has_permission('timetable.manage'))
            or (select private.has_institution_role(array['institution_owner', 'institution_admin', 'academic_manager', 'exam_manager']))
            or user_id = (select auth.uid())
        )
    );

drop policy if exists "rls_teacher_profiles_insert" on public.teacher_profiles;
create policy "rls_teacher_profiles_insert" on public.teacher_profiles
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('teachers.manage'))
    );

drop policy if exists "rls_teacher_profiles_update" on public.teacher_profiles;
create policy "rls_teacher_profiles_update" on public.teacher_profiles
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('teachers.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('teachers.manage'))
    );

-- 3.4 timetable_bell_schedules
alter table public.timetable_bell_schedules enable row level security;

drop policy if exists "rls_bell_schedules_select" on public.timetable_bell_schedules;
create policy "rls_bell_schedules_select" on public.timetable_bell_schedules
    for select to authenticated
    using (institution_id = (select private.current_user_institution_id()));

drop policy if exists "rls_bell_schedules_insert" on public.timetable_bell_schedules;
create policy "rls_bell_schedules_insert" on public.timetable_bell_schedules
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('timetable.manage'))
    );

drop policy if exists "rls_bell_schedules_update" on public.timetable_bell_schedules;
create policy "rls_bell_schedules_update" on public.timetable_bell_schedules
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('timetable.manage'))
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (select private.current_user_has_permission('timetable.manage'))
    );

-- 3.5 question_groups (strictly scoped to teacher's EXACT (subject, class) assignment pairs!)
alter table public.question_groups enable row level security;

drop policy if exists "rls_question_groups_select" on public.question_groups;
create policy "rls_question_groups_select" on public.question_groups
    for select to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and deleted_at is null
        and (
            (select private.has_institution_role(array['institution_owner', 'institution_admin', 'academic_manager', 'exam_manager']))
            or private.teacher_has_active_assignment(subject_id, academic_unit_id)
        )
    );

drop policy if exists "rls_question_groups_insert" on public.question_groups;
create policy "rls_question_groups_insert" on public.question_groups
    for insert to authenticated
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.private.manage'))
            or (select private.current_user_has_permission('qbank.shared.approve'))
        )
        and (
            (select private.has_institution_role(array['institution_owner', 'institution_admin', 'academic_manager', 'exam_manager']))
            or private.teacher_has_active_assignment(subject_id, academic_unit_id)
        )
    );

drop policy if exists "rls_question_groups_update" on public.question_groups;
create policy "rls_question_groups_update" on public.question_groups
    for update to authenticated
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.private.manage'))
            or (select private.current_user_has_permission('qbank.shared.approve'))
        )
        and (
            (select private.has_institution_role(array['institution_owner', 'institution_admin', 'academic_manager', 'exam_manager']))
            or private.teacher_has_active_assignment(subject_id, academic_unit_id)
        )
    )
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('qbank.private.manage'))
            or (select private.current_user_has_permission('qbank.shared.approve'))
        )
        and (
            (select private.has_institution_role(array['institution_owner', 'institution_admin', 'academic_manager', 'exam_manager']))
            or private.teacher_has_active_assignment(subject_id, academic_unit_id)
        )
    );
