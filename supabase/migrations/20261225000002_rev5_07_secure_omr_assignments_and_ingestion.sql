-- ============================================================================
-- SEAS OMR Rev5.07 — Server-authoritative immutable versions, secure assignment
-- tokens, and question-level offline scan ingestion.
--
-- Only service_role can execute these public RPCs. Edge Functions authenticate
-- users, enforce effective permissions and tenant scope, and pass token hashes
-- only. Raw QR token values are never written to PostgreSQL.
-- ============================================================================

create or replace function public.omr_lock_exam_version_server(
    p_institution_id uuid,
    p_exam_id uuid,
    p_actor_id uuid,
    p_version_code text,
    p_questions jsonb,
    p_snapshot_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_exam public.exams;
    v_existing public.exam_versions;
    v_version_id uuid;
    v_item jsonb;
    v_order integer := 0;
    v_total numeric(6,2) := 0.00;
    v_question_type text;
    v_correct text;
    v_marks numeric(6,2);
    v_style text;
    v_options jsonb;
    v_existing_count integer := 0;
    v_matching_count integer := 0;
begin
    if p_institution_id is null or p_exam_id is null or p_actor_id is null then
        raise exception 'INVALID_EXAM_VERSION_IDENTITY';
    end if;
    if p_version_code is null or upper(trim(p_version_code)) not in ('A', 'B', 'C', 'D') then
        raise exception 'INVALID_VERSION_CODE';
    end if;
    if p_questions is null or jsonb_typeof(p_questions) is distinct from 'array'
       or jsonb_array_length(p_questions) < 1 or jsonb_array_length(p_questions) > 50 then
        raise exception 'INVALID_VERSION_QUESTIONS: expected 1..50 questions.';
    end if;
    if p_snapshot_hash is null or p_snapshot_hash !~ '^[a-f0-9]{64}$' then
        raise exception 'INVALID_SNAPSHOT_HASH';
    end if;

    select *
    into v_exam
    from public.exams
    where institution_id = p_institution_id
      and id = p_exam_id
      and deleted_at is null
    for update;

    if not found then
        raise exception 'EXAM_NOT_FOUND';
    end if;

    select *
    into v_existing
    from public.exam_versions
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and version_code = upper(trim(p_version_code))
    for update;

    for v_item in select value from jsonb_array_elements(p_questions) as q(value)
    loop
        v_order := v_order + 1;
        v_question_type := upper(trim(coalesce(v_item->>'section_type', '')));
        v_correct := upper(trim(coalesce(v_item->>'mapped_correct_option', '')));
        v_marks := nullif(v_item->>'marks', '')::numeric;
        v_style := upper(trim(coalesce(v_item->>'option_label_style_snapshot', '1234')));
        v_options := coalesce(v_item->'options_snapshot_json', '[]'::jsonb);

        if v_question_type not in ('MCQ', 'TRUE_FALSE') then
            raise exception 'UNSUPPORTED_OMR_QUESTION_TYPE: question %', v_order;
        end if;
        if v_marks is null or v_marks <= 0 then
            raise exception 'INVALID_QUESTION_MARKS: question %', v_order;
        end if;
        if v_question_type = 'TRUE_FALSE' then
            if v_correct not in ('T', 'F') then
                raise exception 'INVALID_TRUE_FALSE_ANSWER: question %', v_order;
            end if;
            v_style := 'ABCD';
        else
            if v_style not in ('ABCD', '1234') then
                raise exception 'INVALID_OPTION_LABEL_STYLE: question %', v_order;
            end if;
            if (v_style = 'ABCD' and v_correct not in ('A', 'B', 'C', 'D'))
               or (v_style = '1234' and v_correct not in ('1', '2', '3', '4')) then
                raise exception 'INVALID_MCQ_CORRECT_OPTION: question %', v_order;
            end if;
        end if;
        if jsonb_typeof(v_options) is distinct from 'array' then
            raise exception 'INVALID_QUESTION_OPTIONS: question %', v_order;
        end if;

        v_total := v_total + v_marks;
    end loop;

    if v_total <= 0 then
        raise exception 'INVALID_EXAM_TOTAL_MARKS';
    end if;

    -- Backward compatibility: an older server version may already be locked
    -- without snapshot_hash. Reuse it only when every ordered answer/type/mark
    -- matches the submitted key; never silently replace a different key.
    select *
    into v_existing
    from public.exam_versions
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and version_code = upper(trim(p_version_code))
    for update;

    if found then
        if v_existing.is_locked = true then
            if v_existing.snapshot_hash = p_snapshot_hash then
                return jsonb_build_object(
                    'status', 'already_locked',
                    'exam_version_id', v_existing.id,
                    'version_code', v_existing.version_code,
                    'question_count', v_order,
                    'total_marks', v_existing.version_total_marks,
                    'snapshot_hash', v_existing.snapshot_hash
                );
            end if;

            select count(*)
            into v_existing_count
            from public.exam_version_questions
            where institution_id = p_institution_id
              and exam_id = p_exam_id
              and exam_version_id = v_existing.id;

            select count(*)
            into v_matching_count
            from jsonb_array_elements(p_questions) with ordinality as incoming(item, ordinal)
            join public.exam_version_questions q
              on q.institution_id = p_institution_id
             and q.exam_id = p_exam_id
             and q.exam_version_id = v_existing.id
             and q.question_order = incoming.ordinal::integer
             and q.section_type = upper(trim(coalesce(incoming.item->>'section_type', '')))
             and q.mapped_correct_option = upper(trim(coalesce(incoming.item->>'mapped_correct_option', '')))
             and q.marks = nullif(incoming.item->>'marks', '')::numeric
             and q.option_label_style_snapshot = case
                   when upper(trim(coalesce(incoming.item->>'section_type', ''))) = 'TRUE_FALSE'
                     then 'ABCD'
                   else upper(trim(coalesce(incoming.item->>'option_label_style_snapshot', '1234')))
                 end
             and q.question_text_snapshot = coalesce(
                   nullif(trim(incoming.item->>'question_text_snapshot'), ''),
                   'سؤال ' || incoming.ordinal::text
                 )
             and q.options_snapshot_json = coalesce(
                   incoming.item->'options_snapshot_json',
                   '[]'::jsonb
                 );

            if v_existing_count = v_order
               and v_matching_count = v_order
               and v_existing.version_total_marks = v_total then
                update public.exam_versions
                set snapshot_hash = p_snapshot_hash,
                    updated_at = now()
                where institution_id = p_institution_id
                  and id = v_existing.id;

                return jsonb_build_object(
                    'status', 'already_locked',
                    'exam_version_id', v_existing.id,
                    'version_code', v_existing.version_code,
                    'question_count', v_order,
                    'total_marks', v_existing.version_total_marks,
                    'snapshot_hash', p_snapshot_hash,
                    'reconciled_existing_snapshot', true
                );
            end if;

            raise exception 'LOCKED_VERSION_IMMUTABLE: version % has a different question order, answer key or marks.',
                upper(trim(p_version_code)) using errcode = 'check_violation';
        end if;
        raise exception 'UNLOCKED_VERSION_CONFLICT: contact administrator before replacing an incomplete version.';
    end if;

    insert into public.exam_versions (
        institution_id, exam_id, version_code, version_total_marks,
        is_locked, locked_at, snapshot_hash
    )
    values (
        p_institution_id, p_exam_id, upper(trim(p_version_code)), v_total,
        false, null, null
    )
    returning id into v_version_id;

    v_order := 0;
    for v_item in select value from jsonb_array_elements(p_questions) as q(value)
    loop
        v_order := v_order + 1;
        v_question_type := upper(trim(v_item->>'section_type'));
        v_correct := upper(trim(v_item->>'mapped_correct_option'));
        v_marks := (v_item->>'marks')::numeric;
        v_style := upper(trim(coalesce(v_item->>'option_label_style_snapshot', '1234')));
        v_options := coalesce(v_item->'options_snapshot_json', '[]'::jsonb);

        insert into public.exam_version_questions (
            institution_id, exam_id, exam_version_id, question_order,
            section_type, source_question_id, contributor_teacher_id,
            question_text_snapshot, option_label_style_snapshot,
            options_snapshot_json, mapped_correct_option, marks, snapshot_hash
        )
        values (
            p_institution_id, p_exam_id, v_version_id, v_order,
            v_question_type, null, null,
            coalesce(nullif(trim(v_item->>'question_text_snapshot'), ''), 'سؤال ' || v_order::text),
            v_style, v_options, v_correct, v_marks,
            coalesce(nullif(v_item->>'snapshot_hash', ''), p_snapshot_hash || ':' || v_order::text)
        );
    end loop;

    update public.exam_versions
    set version_total_marks = v_total,
        snapshot_hash = p_snapshot_hash,
        is_locked = true,
        locked_at = now(),
        updated_at = now()
    where id = v_version_id
      and institution_id = p_institution_id;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action,
        entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id, p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'exam_manager'),
        'OMR_EXAM_VERSION_LOCKED', 'exam_versions', v_version_id,
        'Immutable OMR question snapshot created.',
        jsonb_build_object(
            'exam_id', p_exam_id,
            'version_code', upper(trim(p_version_code)),
            'question_count', v_order,
            'total_marks', v_total,
            'snapshot_hash', p_snapshot_hash
        )
    );

    return jsonb_build_object(
        'status', 'locked',
        'exam_version_id', v_version_id,
        'version_code', upper(trim(p_version_code)),
        'question_count', v_order,
        'total_marks', v_total,
        'snapshot_hash', p_snapshot_hash
    );
end;
$$;


create or replace function public.omr_issue_assignment_tokens_server(
    p_institution_id uuid,
    p_exam_id uuid,
    p_exam_version_id uuid,
    p_actor_id uuid,
    p_attempt_number smallint,
    p_expires_at timestamptz,
    p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_exam public.exams;
    v_version public.exam_versions;
    v_item jsonb;
    v_student public.students;
    v_assignment public.student_exam_assignments;
    v_token public.assignment_tokens;
    v_student_id uuid;
    v_token_hash text;
    v_token_hint text;
    v_revision integer;
    v_results jsonb := '[]'::jsonb;
    v_count integer := 0;
begin
    if p_institution_id is null or p_exam_id is null or p_exam_version_id is null
       or p_actor_id is null then
        raise exception 'INVALID_ASSIGNMENT_IDENTITY';
    end if;
    if p_attempt_number is null or p_attempt_number < 1 or p_attempt_number > 10 then
        raise exception 'INVALID_ATTEMPT_NUMBER';
    end if;
    if p_expires_at is null or p_expires_at <= now() or p_expires_at > now() + interval '90 days' then
        raise exception 'INVALID_TOKEN_EXPIRATION: expiry must be within 90 days.';
    end if;
    if p_items is null or jsonb_typeof(p_items) is distinct from 'array'
       or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 500 then
        raise exception 'INVALID_ASSIGNMENT_ITEMS: expected 1..500 students.';
    end if;

    select *
    into v_exam
    from public.exams
    where institution_id = p_institution_id and id = p_exam_id and deleted_at is null
    for update;
    if not found then
        raise exception 'EXAM_NOT_FOUND';
    end if;
    if p_attempt_number > v_exam.max_attempts then
        raise exception 'ATTEMPT_LIMIT_EXCEEDED: maximum attempts is %.', v_exam.max_attempts;
    end if;

    select *
    into v_version
    from public.exam_versions
    where institution_id = p_institution_id
      and exam_id = p_exam_id
      and id = p_exam_version_id
      and is_locked = true
    for share;
    if not found then
        raise exception 'LOCKED_EXAM_VERSION_NOT_FOUND';
    end if;

    for v_item in select value from jsonb_array_elements(p_items) as x(value)
    loop
        v_count := v_count + 1;
        v_student_id := nullif(v_item->>'student_id', '')::uuid;
        v_token_hash := lower(trim(coalesce(v_item->>'token_hash', '')));
        v_token_hint := trim(coalesce(v_item->>'token_hint', ''));

        if v_student_id is null then
            raise exception 'INVALID_STUDENT_ID: item %', v_count;
        end if;
        if v_token_hash !~ '^[a-f0-9]{64}$' then
            raise exception 'INVALID_TOKEN_HASH: item %', v_count;
        end if;
        if v_token_hint = '' or length(v_token_hint) > 32 then
            raise exception 'INVALID_TOKEN_HINT: item %', v_count;
        end if;

        select *
        into v_student
        from public.students
        where institution_id = p_institution_id
          and id = v_student_id
          and deleted_at is null;
        if not found then
            raise exception 'STUDENT_NOT_FOUND_OR_DELETED: %', v_student_id;
        end if;

        if exists (
            select 1
            from public.exam_target_classes tc
            where tc.institution_id = p_institution_id
              and tc.exam_id = p_exam_id
        ) then
            if not exists (
                select 1
                from public.exam_target_classes tc
                where tc.institution_id = p_institution_id
                  and tc.exam_id = p_exam_id
                  and tc.academic_unit_id = v_student.academic_unit_id
            ) then
                raise exception 'STUDENT_OUTSIDE_EXAM_TARGET_CLASSES: %', v_student_id;
            end if;
        elsif v_exam.academic_unit_id is not null
           and v_student.academic_unit_id is distinct from v_exam.academic_unit_id then
            raise exception 'STUDENT_OUTSIDE_EXAM_ACADEMIC_UNIT: %', v_student_id;
        end if;

        select *
        into v_assignment
        from public.student_exam_assignments
        where institution_id = p_institution_id
          and exam_id = p_exam_id
          and student_id = v_student_id
          and attempt_number = p_attempt_number
        for update;

        if found then
            if v_assignment.assignment_status = 'cancelled' then
                raise exception 'ASSIGNMENT_CANCELLED: a cancelled assignment cannot be reissued.';
            end if;
            if v_assignment.exam_version_id <> p_exam_version_id then
                raise exception 'ATTEMPT_ALREADY_ASSIGNED_TO_ANOTHER_EXAM_VERSION: %', v_student_id;
            end if;
            if exists (
                select 1 from public.answer_sheets s
                where s.institution_id = p_institution_id
                  and s.assignment_id = v_assignment.id
                  and s.deleted_at is null
            ) then
                raise exception 'ATTEMPT_ALREADY_SCANNED: cannot reissue a token for a submitted sheet (%).', v_assignment.id
                    using errcode = 'check_violation';
            end if;
            update public.assignment_tokens
            set token_state = 'revoked',
                revoked_at = now(),
                revoked_by = p_actor_id,
                revocation_reason = 'TOKEN_ROTATED_FOR_REPRINT'
            where institution_id = p_institution_id
              and assignment_id = v_assignment.id
              and token_state = 'active';
        else
            insert into public.student_exam_assignments (
                institution_id, exam_id, exam_version_id, student_id,
                attempt_number, assignment_status, created_by
            )
            values (
                p_institution_id, p_exam_id, p_exam_version_id, v_student_id,
                p_attempt_number, 'assigned', p_actor_id
            )
            returning * into v_assignment;
        end if;

        select coalesce(max(token_revision), 0) + 1
        into v_revision
        from public.assignment_tokens
        where institution_id = p_institution_id
          and assignment_id = v_assignment.id;

        insert into public.assignment_tokens (
            institution_id, assignment_id, token_revision, token_hash,
            token_hint, token_state, token_expires_at
        )
        values (
            p_institution_id, v_assignment.id, v_revision, v_token_hash,
            v_token_hint, 'active', p_expires_at
        )
        returning * into v_token;

        update public.student_exam_assignments
        set assignment_status = 'printed',
            printed_at = coalesce(printed_at, now()),
            updated_at = now()
        where institution_id = p_institution_id
          and id = v_assignment.id;

        v_results := v_results || jsonb_build_array(jsonb_build_object(
            'student_id', v_student_id,
            'assignment_id', v_assignment.id,
            'attempt_number', v_assignment.attempt_number,
            'exam_version_id', v_version.id,
            'version_code', v_version.version_code,
            'token_id', v_token.id,
            'token_hash', v_token.token_hash,
            'token_hint', v_token.token_hint,
            'token_revision', v_token.token_revision,
            'token_expires_at', v_token.token_expires_at,
            'assignment_status', 'printed'
        ));
    end loop;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action,
        entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id, p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'exam_manager'),
        'OMR_ASSIGNMENT_TOKENS_ISSUED', 'exams', p_exam_id,
        'Opaque QR assignment tokens issued; only SHA-256 digests were persisted.',
        jsonb_build_object(
            'exam_version_id', p_exam_version_id,
            'attempt_number', p_attempt_number,
            'issued_count', v_count,
            'expires_at', p_expires_at
        )
    );

    return jsonb_build_object('status', 'issued', 'assignments', v_results);
end;
$$;


create or replace function public.omr_ingest_assignment_scan_server(
    p_institution_id uuid,
    p_sheet_id uuid,
    p_assignment_id uuid,
    p_token_hash text,
    p_actor_id uuid,
    p_actor_role text,
    p_source_type text,
    p_device_id text,
    p_device_platform text,
    p_confidence_score numeric,
    p_answers jsonb,
    p_annotated_image_path text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_existing public.answer_sheets;
    v_assignment public.student_exam_assignments;
    v_token public.assignment_tokens;
    v_exam_version public.exam_versions;
    v_question public.exam_version_questions;
    v_item jsonb;
    v_ratio record;
    v_order integer;
    v_type text;
    v_flag text;
    v_status text;
    v_detected text;
    v_max_fill numeric(4,3);
    v_is_correct boolean;
    v_awarded numeric(6,2);
    v_score numeric(6,2) := 0.00;
    v_blank integer := 0;
    v_double integer := 0;
    v_weak integer := 0;
    v_manual integer := 0;
    v_expected_count integer := 0;
    v_received_count integer := 0;
    v_seen integer[] := array[]::integer[];
    v_approval text;
    v_review_reason text;
    v_conflict_id uuid;
    v_answer_rows jsonb := '[]'::jsonb;
begin
    if p_institution_id is null or p_sheet_id is null or p_assignment_id is null or p_actor_id is null then
        raise exception 'INVALID_SCAN_IDENTITY';
    end if;
    if p_token_hash is null or lower(trim(p_token_hash)) !~ '^[a-f0-9]{64}$' then
        raise exception 'INVALID_TOKEN_HASH';
    end if;
    if p_source_type not in ('windows_scanner_batch', 'android_camera_capture') then
        raise exception 'INVALID_SCAN_SOURCE_TYPE';
    end if;
    if p_device_platform not in ('windows', 'android') then
        raise exception 'INVALID_DEVICE_PLATFORM';
    end if;
    if nullif(trim(coalesce(p_device_id, '')), '') is null or length(p_device_id) > 160 then
        raise exception 'INVALID_DEVICE_ID';
    end if;
    if p_confidence_score is null or p_confidence_score < 0 or p_confidence_score > 1 then
        raise exception 'INVALID_CONFIDENCE_SCORE';
    end if;
    if p_answers is null or jsonb_typeof(p_answers) is distinct from 'array'
       or jsonb_array_length(p_answers) < 1 or jsonb_array_length(p_answers) > 50 then
        raise exception 'INVALID_SCAN_ANSWERS';
    end if;

    -- Lock parent assignment first, then the submitted token. This serializes
    -- duplicate scans and reissue operations even when the scan is retried.
    select *
    into v_assignment
    from public.student_exam_assignments
    where institution_id = p_institution_id
      and id = p_assignment_id
    for update;

    if not found then
        raise exception 'ASSIGNMENT_NOT_FOUND';
    end if;

    select *
    into v_token
    from public.assignment_tokens
    where institution_id = p_institution_id
      and assignment_id = p_assignment_id
      and token_hash = lower(trim(p_token_hash))
    for update;

    if not found then
        insert into public.omr_conflicts_queue (
            institution_id, exam_id, assignment_id, conflict_type,
            submitted_by, device_id, device_platform, payload_summary_json
        )
        values (
            p_institution_id, v_assignment.exam_id, v_assignment.id, 'UNRECOGNIZED_QR',
            p_actor_id, p_device_id, p_device_platform,
            jsonb_build_object('assignment_id', p_assignment_id, 'sheet_id', p_sheet_id)
        )
        returning id into v_conflict_id;
        return jsonb_build_object('status', 'quarantined', 'reason_code', 'UNRECOGNIZED_QR', 'conflict_id', v_conflict_id);
    end if;

    -- A consumed token is replay-safe only for the exact original sheet and assignment.
    -- A different hash, sheet ID or assignment cannot use idempotency to bypass token validation.
    select *
    into v_existing
    from public.answer_sheets
    where institution_id = p_institution_id
      and (id = p_sheet_id or idempotency_key = p_sheet_id)
    for update;

    if found then
        if v_existing.id <> p_sheet_id
           or v_existing.assignment_id <> p_assignment_id
           or v_existing.token_id <> v_token.id
           or v_token.token_state <> 'consumed'
           or v_token.consumed_by_sheet_id <> p_sheet_id then
            raise exception 'SCAN_IDEMPOTENCY_KEY_REUSE_MISMATCH';
        end if;
        return jsonb_build_object(
            'status', 'idempotent_ok',
            'answer_sheet_id', v_existing.id,
            'approval_status', v_existing.approval_status,
            'final_score', v_existing.final_score,
            'total_marks', v_existing.total_marks
        );
    end if;

    if v_assignment.assignment_status = 'cancelled' then
        raise exception 'ASSIGNMENT_CANCELLED';
    end if;

    if v_token.token_state = 'revoked' then
        insert into public.omr_conflicts_queue (
            institution_id, exam_id, assignment_id, token_id, conflict_type,
            submitted_by, device_id, device_platform, payload_summary_json
        )
        values (
            p_institution_id, v_assignment.exam_id, v_assignment.id, v_token.id,
            'REVOKED_TOKEN_QUARANTINED', p_actor_id, p_device_id, p_device_platform,
            jsonb_build_object('token_hint', v_token.token_hint, 'sheet_id', p_sheet_id)
        )
        returning id into v_conflict_id;
        return jsonb_build_object('status', 'quarantined', 'reason_code', 'REVOKED_TOKEN_QUARANTINED', 'conflict_id', v_conflict_id);
    end if;

    if v_token.token_state = 'consumed' then
        insert into public.omr_conflicts_queue (
            institution_id, exam_id, assignment_id, token_id, conflict_type,
            submitted_by, device_id, device_platform, payload_summary_json
        )
        values (
            p_institution_id, v_assignment.exam_id, v_assignment.id, v_token.id,
            'DUPLICATE_SCAN_CONFLICT', p_actor_id, p_device_id, p_device_platform,
            jsonb_build_object(
                'token_hint', v_token.token_hint,
                'existing_sheet_id', v_token.consumed_by_sheet_id,
                'incoming_sheet_id', p_sheet_id
            )
        )
        returning id into v_conflict_id;
        return jsonb_build_object('status', 'conflict', 'reason_code', 'DUPLICATE_SCAN_CONFLICT', 'conflict_id', v_conflict_id);
    end if;

    if v_assignment.exam_id is null then
        raise exception 'ASSIGNMENT_EXAM_MISSING';
    end if;

    select *
    into v_exam_version
    from public.exam_versions
    where institution_id = p_institution_id
      and exam_id = v_assignment.exam_id
      and id = v_assignment.exam_version_id
      and is_locked = true;
    if not found then
        raise exception 'ASSIGNMENT_VERSION_NOT_LOCKED';
    end if;

    select count(*)
    into v_expected_count
    from public.exam_version_questions
    where institution_id = p_institution_id
      and exam_id = v_assignment.exam_id
      and exam_version_id = v_assignment.exam_version_id
      and section_type in ('MCQ', 'TRUE_FALSE');

    if v_expected_count = 0 or jsonb_array_length(p_answers) <> v_expected_count then
        raise exception 'SCAN_QUESTION_COUNT_MISMATCH: expected %, received %.',
            v_expected_count, jsonb_array_length(p_answers)
            using errcode = 'check_violation';
    end if;

    for v_item in select value from jsonb_array_elements(p_answers) as a(value)
    loop
        v_received_count := v_received_count + 1;
        v_order := nullif(v_item->>'q', '')::integer;
        if v_order is null or v_order < 1 or array_position(v_seen, v_order) is not null then
            raise exception 'INVALID_OR_DUPLICATE_QUESTION_ORDER';
        end if;
        v_seen := array_append(v_seen, v_order);

        select *
        into v_question
        from public.exam_version_questions
        where institution_id = p_institution_id
          and exam_id = v_assignment.exam_id
          and exam_version_id = v_assignment.exam_version_id
          and question_order = v_order;
        if not found then
            raise exception 'QUESTION_NOT_IN_LOCKED_EXAM_VERSION: %', v_order;
        end if;

        v_type := upper(trim(coalesce(v_item->>'type', '')));
        if v_type <> v_question.section_type then
            raise exception 'QUESTION_TYPE_MISMATCH: %', v_order;
        end if;
        v_flag := upper(trim(coalesce(v_item->>'flag', '')));
        v_detected := upper(trim(coalesce(v_item->>'detected', '')));
        v_max_fill := 0.000;

        if jsonb_typeof(coalesce(v_item->'fill_ratios', '{}'::jsonb)) is distinct from 'object' then
            raise exception 'INVALID_FILL_RATIOS: question %', v_order;
        end if;
        for v_ratio in
            select key, value
            from jsonb_each(coalesce(v_item->'fill_ratios', '{}'::jsonb))
        loop
            if jsonb_typeof(v_ratio.value) is distinct from 'number'
               or (v_ratio.value #>> '{}')::numeric < 0
               or (v_ratio.value #>> '{}')::numeric > 1 then
                raise exception 'INVALID_FILL_RATIO: question %', v_order;
            end if;
            v_max_fill := greatest(v_max_fill, (v_ratio.value #>> '{}')::numeric);
        end loop;

        if v_flag = 'BLANK' then
            v_status := 'blank';
            v_detected := null;
            v_blank := v_blank + 1;
            v_is_correct := false;
            v_awarded := 0.00;
        elsif v_flag = 'DOUBLE_MARK' then
            v_status := 'double_mark';
            v_detected := 'MULTI';
            v_double := v_double + 1;
            v_is_correct := false;
            v_awarded := 0.00;
        elsif v_flag in ('OK', 'MANUAL_OVERRIDE', 'WEAK_MARK') then
            v_status := case
                when v_flag = 'MANUAL_OVERRIDE' then 'manual_override'
                when v_flag = 'WEAK_MARK' then 'weak_mark'
                else 'valid'
            end;
            if v_detected = '' or v_detected = 'BLANK' or v_detected = 'MULTI' then
                raise exception 'INVALID_DETECTED_OPTION: question %', v_order;
            end if;
            if v_question.section_type = 'TRUE_FALSE' and v_detected not in ('T', 'F') then
                raise exception 'INVALID_TRUE_FALSE_OPTION: question %', v_order;
            end if;
            if v_question.section_type = 'MCQ' and v_question.option_label_style_snapshot = '1234'
               and v_detected not in ('1', '2', '3', '4') then
                raise exception 'INVALID_MCQ_OPTION: question %', v_order;
            end if;
            if v_question.section_type = 'MCQ' and v_question.option_label_style_snapshot = 'ABCD'
               and v_detected not in ('A', 'B', 'C', 'D') then
                raise exception 'INVALID_MCQ_OPTION: question %', v_order;
            end if;
            v_is_correct := v_flag <> 'WEAK_MARK'
                and v_detected = upper(v_question.mapped_correct_option);
            v_awarded := case when v_is_correct then v_question.marks else 0.00 end;
            if v_flag = 'MANUAL_OVERRIDE' then
                v_manual := v_manual + 1;
            elsif v_flag = 'WEAK_MARK' then
                v_weak := v_weak + 1;
            end if;
        else
            raise exception 'INVALID_OMR_ANSWER_FLAG: question %', v_order;
        end if;

        v_score := v_score + v_awarded;
        -- Stage question rows until the parent answer_sheets row exists.
        -- omr_answers.answer_sheet_id is a foreign key to answer_sheets(id).
        v_answer_rows := v_answer_rows || jsonb_build_array(jsonb_build_object(
            'question_order', v_order,
            'detected_option', v_detected,
            'expected_option', v_question.mapped_correct_option,
            'fill_ratio', v_max_fill,
            'confidence', p_confidence_score,
            'mark_status', v_status,
            'is_correct', v_is_correct,
            'awarded_marks', v_awarded,
            'reviewed_by', case when v_status = 'manual_override' then p_actor_id else null end,
            'reviewed_at', case when v_status = 'manual_override' then now() else null end
        ));
    end loop;

    if v_received_count <> v_expected_count then
        raise exception 'INCOMPLETE_SCAN_ANSWER_SET';
    end if;

    if v_token.token_expires_at <= now() then
        v_approval := 'pending_review';
        v_review_reason := 'EXPIRED_TOKEN_USED';
    elsif p_confidence_score < 0.850 then
        v_approval := 'pending_review';
        v_review_reason := 'LOW_OMR_CONFIDENCE';
    elsif v_blank > 0 or v_double > 0 or v_weak > 0 then
        v_approval := 'pending_review';
        v_review_reason := 'BLANK_DOUBLE_OR_WEAK_MARKS_REQUIRE_HUMAN_REVIEW';
    elsif v_manual > 0 then
        v_approval := 'reviewed';
        v_review_reason := 'MANUAL_OVERRIDES_APPLIED';
    else
        v_approval := 'auto_graded';
        v_review_reason := null;
    end if;

    insert into public.answer_sheets (
        id, institution_id, exam_id, exam_version_id, student_id, attempt_number,
        assignment_id, token_id, idempotency_key, source_type, device_id,
        device_platform, scanned_by, objective_score, essay_score, final_score,
        total_marks, confidence_score, blank_count, double_mark_count, weak_mark_count,
        approval_status, review_reason, annotated_image_path
    )
    values (
        p_sheet_id, p_institution_id, v_assignment.exam_id, v_assignment.exam_version_id,
        v_assignment.student_id, v_assignment.attempt_number,
        v_assignment.id, v_token.id, p_sheet_id, p_source_type, p_device_id,
        p_device_platform, p_actor_id, v_score, 0.00, v_score,
        v_exam_version.version_total_marks, p_confidence_score, v_blank, v_double, v_weak,
        v_approval, v_review_reason, p_annotated_image_path
    );

    -- Insert child answers only after the parent sheet has been created.
    insert into public.omr_answers (
        institution_id, answer_sheet_id, question_order,
        detected_option, expected_option, fill_ratio, confidence,
        mark_status, is_correct, awarded_marks,
        reviewed_by, reviewed_at
    )
    select
        p_institution_id,
        p_sheet_id,
        (a.value->>'question_order')::integer,
        a.value->>'detected_option',
        a.value->>'expected_option',
        (a.value->>'fill_ratio')::numeric,
        (a.value->>'confidence')::numeric,
        a.value->>'mark_status',
        (a.value->>'is_correct')::boolean,
        (a.value->>'awarded_marks')::numeric,
        nullif(a.value->>'reviewed_by', '')::uuid,
        nullif(a.value->>'reviewed_at', '')::timestamptz
    from jsonb_array_elements(v_answer_rows) as a(value);

    update public.assignment_tokens
    set token_state = 'consumed',
        consumed_at = now(),
        consumed_by_sheet_id = p_sheet_id
    where institution_id = p_institution_id and id = v_token.id;

    update public.student_exam_assignments
    set assignment_status = 'graded',
        updated_at = now()
    where institution_id = p_institution_id and id = v_assignment.id;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action,
        entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id, p_actor_id, p_actor_role, 'OMR_ASSIGNMENT_SCAN_INGESTED',
        'answer_sheets', p_sheet_id, 'Scan accepted against a locked exam version and a valid assignment token.',
        jsonb_build_object(
            'exam_id', v_assignment.exam_id,
            'student_id', v_assignment.student_id,
            'assignment_id', v_assignment.id,
            'exam_version_id', v_assignment.exam_version_id,
            'attempt_number', v_assignment.attempt_number,
            'token_hint', v_token.token_hint,
            'objective_score', v_score,
            'total_marks', v_exam_version.version_total_marks,
            'approval_status', v_approval,
            'blank_count', v_blank,
            'double_mark_count', v_double,
            'weak_mark_count', v_weak,
            'manual_override_count', v_manual
        )
    );

    return jsonb_build_object(
        'status', 'accepted',
        'answer_sheet_id', p_sheet_id,
        'assignment_id', v_assignment.id,
        'approval_status', v_approval,
        'final_score', v_score,
        'total_marks', v_exam_version.version_total_marks,
        'blank_count', v_blank,
        'double_mark_count', v_double,
        'weak_mark_count', v_weak
    );
end;
$$;

revoke all on function public.omr_lock_exam_version_server(uuid, uuid, uuid, text, jsonb, text)
    from public, anon, authenticated;
revoke all on function public.omr_issue_assignment_tokens_server(uuid, uuid, uuid, uuid, smallint, timestamptz, jsonb)
    from public, anon, authenticated;
revoke all on function public.omr_ingest_assignment_scan_server(uuid, uuid, uuid, text, uuid, text, text, text, text, numeric, jsonb, text)
    from public, anon, authenticated;

grant execute on function public.omr_lock_exam_version_server(uuid, uuid, uuid, text, jsonb, text)
    to service_role;
grant execute on function public.omr_issue_assignment_tokens_server(uuid, uuid, uuid, uuid, smallint, timestamptz, jsonb)
    to service_role;
grant execute on function public.omr_ingest_assignment_scan_server(uuid, uuid, uuid, text, uuid, text, text, text, text, numeric, jsonb, text)
    to service_role;

comment on function public.omr_lock_exam_version_server(uuid, uuid, uuid, text, jsonb, text)
    is 'Creates an immutable MCQ/TRUE_FALSE version snapshot; service-role only.';
comment on function public.omr_issue_assignment_tokens_server(uuid, uuid, uuid, uuid, smallint, timestamptz, jsonb)
    is 'Creates student exam assignments and persists SHA-256 hashes only for opaque QR tokens; service-role only.';
comment on function public.omr_ingest_assignment_scan_server(uuid, uuid, uuid, text, uuid, text, text, text, text, numeric, jsonb, text)
    is 'Validates and consumes a secure assignment QR then writes individual OMR answers and server-computed score atomically; service-role only.';
