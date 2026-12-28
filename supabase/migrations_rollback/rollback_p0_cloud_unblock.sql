-- ============================================================================
-- SEAS OMR — Rollback: Track 1 P0 Cloud Unblock (`20261228000001`) -> `stage3_remediation_01`
-- Restores exact tables, columns, constraints, policies, and function bodies
-- for 0 schema diffs against `stage3_remediation_01` baseline.
-- ============================================================================

-- 1. Drop per-bucket tenant storage policies & new hardening triggers/functions
drop policy if exists "seas_hw_uploads_update_tenant" on storage.objects;
drop policy if exists "seas_hw_uploads_insert_tenant" on storage.objects;
drop policy if exists "seas_hw_uploads_select_tenant" on storage.objects;
drop policy if exists "seas_ann_attachments_update_tenant" on storage.objects;
drop policy if exists "seas_ann_attachments_insert_tenant" on storage.objects;
drop policy if exists "seas_ann_attachments_select_tenant" on storage.objects;
drop policy if exists "seas_fee_receipts_update_tenant" on storage.objects;
drop policy if exists "seas_fee_receipts_insert_tenant" on storage.objects;
drop policy if exists "seas_fee_receipts_select_tenant" on storage.objects;
drop policy if exists "seas_pilot_buckets_update_tenant" on storage.objects;
drop policy if exists "seas_pilot_buckets_insert_tenant" on storage.objects;
drop policy if exists "seas_pilot_buckets_select_tenant" on storage.objects;

drop trigger if exists trg_notifications_recipient_only_read on public.notifications;
drop function if exists private.guard_notifications_recipient_update();

drop trigger if exists trg_activation_tokens_anti_escalation on public.account_activation_tokens;
drop function if exists private.guard_activation_tokens_anti_escalation();

drop trigger if exists trg_submissions_approval_guard on public.submissions;
drop function if exists private.guard_submissions_approval_integrity();

-- Restore prior `rls_user_device_tokens_update`, `exams_update_tenant`, `question_bank_update_staff`
alter policy "rls_user_device_tokens_update" on public.user_device_tokens
    using (user_id = (select auth.uid()))
    with check (user_id = (select auth.uid()));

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

-- Restore exact Stage A-02 / Pilot-03 / Stage 2-03 helper functions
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

-- 2. Restore prior RLS policies & teacher role_permissions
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

alter policy "rls_att_history_select" on public.attendance_audit_history
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('attendance.approve'))
            or (select private.current_user_has_permission('institution.audit.read'))
        )
    );

alter policy "rls_activation_tokens_select" on public.account_activation_tokens
    using (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('students.manage'))
            or (select private.current_user_has_permission('institution.users.manage'))
        )
    );

alter policy "rls_activation_tokens_insert" on public.account_activation_tokens
    with check (
        institution_id = (select private.current_user_institution_id())
        and (
            (select private.current_user_has_permission('students.manage'))
            or (select private.current_user_has_permission('institution.users.manage'))
        )
    );

alter policy "rls_activation_tokens_update" on public.account_activation_tokens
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

delete from public.role_permissions
where role_code = 'teacher'
  and permission_code in ('omr.scan', 'omr.review');

-- 3. Drop `public.seas_svc_*` wrappers & new helper private functions
drop function if exists public.seas_svc_check_and_record_rate_limit(text, text, integer, integer);
drop function if exists public.seas_svc_verify_whatsapp_webhook_token(uuid, text);
drop function if exists public.seas_svc_get_whatsapp_credentials(uuid);
drop function if exists public.seas_svc_reverse_tuition_payment(uuid, uuid, uuid, text);
drop function if exists public.seas_svc_verify_tuition_payment(uuid, uuid, boolean, text);
drop function if exists public.seas_svc_correct_approved_score(uuid, uuid, uuid, numeric, text);
drop function if exists public.seas_svc_resolve_sheet_review(uuid, uuid, uuid, numeric, text);
drop function if exists public.seas_svc_publish_exam_results(uuid, uuid, uuid, text);
drop function if exists public.seas_svc_approve_answer_sheet(uuid, uuid, uuid, text);
drop function if exists public.seas_svc_recalculate_student_fee_account(uuid);
drop function if exists public.seas_svc_create_locked_exam_version(uuid, uuid, text, uuid[], uuid);
drop function if exists public.seas_svc_approve_attendance_session(uuid, uuid);

drop function if exists private.correct_approved_score_atomic(uuid, uuid, uuid, numeric, text);
drop function if exists private.resolve_sheet_review_atomic(uuid, uuid, uuid, numeric, text);

-- 4. Restore exact `stage3_01` / `stage3_remediation_01` private function bodies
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
                v_row.source_question_id::text || '|' || v_row.question_text_snapshot || '|'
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

-- 5. Restore column constraints & drop added columns/indexes
alter table public.question_groups
    alter column question_bank_id set not null,
    alter column academic_unit_id set not null;

alter table public.exam_versions
    drop column if exists questions_snapshot_json;

drop index if exists public.idx_submissions_inst_exam_approval;
alter table public.submissions
    drop constraint if exists submissions_approval_status_check,
    drop column if exists approved_at,
    drop column if exists approved_by,
    drop column if exists reviewed_at,
    drop column if exists reviewed_by,
    drop column if exists review_reason,
    drop column if exists approval_status;
