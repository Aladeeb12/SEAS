-- ============================================================================
-- SEAS OMR — Atomic server-side review, approval, publication and correction bridge
-- Additive migration. Exposes a service-role-only public RPC surface so Edge
-- Functions can call the existing private transactional procedures safely.
-- No legacy tables or records are modified or removed by this migration.
-- ============================================================================

create or replace function public.omr_resolve_answer_sheet_review_server(
    p_institution_id uuid,
    p_sheet_id uuid,
    p_actor_id uuid,
    p_reason text,
    p_answers jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sheet public.answer_sheets;
    v_question public.exam_version_questions;
    v_item jsonb;
    v_question_order integer;
    v_detected_option text;
    v_mark_status text;
    v_fill_ratio numeric(4,3);
    v_confidence numeric(4,3);
    v_is_correct boolean;
    v_awarded_marks numeric(6,2);
    v_seen_orders integer[] := array[]::integer[];
    v_expected_count integer;
    v_saved_count integer;
    v_objective_score numeric(6,2);
    v_blank_count integer;
    v_double_mark_count integer;
    v_weak_mark_count integer;
begin
    if p_answers is null or jsonb_typeof(p_answers) is distinct from 'array' then
        raise exception 'INVALID_REVIEW_ANSWERS: answers must be a JSON array.'
            using errcode = 'invalid_parameter_value';
    end if;
    if jsonb_array_length(p_answers) = 0 then
        raise exception 'INVALID_REVIEW_ANSWERS: at least one reviewed answer is required.'
            using errcode = 'invalid_parameter_value';
    end if;

    select *
    into v_sheet
    from public.answer_sheets
    where id = p_sheet_id
      and institution_id = p_institution_id
      and deleted_at is null
    for update;

    if not found then
        raise exception 'ANSWER_SHEET_NOT_FOUND' using errcode = 'no_data_found';
    end if;

    if v_sheet.approval_status = 'approved' then
        raise exception 'ALREADY_APPROVED: use the audited post-approval correction action.'
            using errcode = 'check_violation';
    end if;

    for v_item in
        select value from jsonb_array_elements(p_answers) as item(value)
    loop
        v_question_order := nullif(v_item->>'question_order', '')::integer;
        if v_question_order is null or v_question_order < 1 then
            raise exception 'INVALID_QUESTION_ORDER';
        end if;
        if array_position(v_seen_orders, v_question_order) is not null then
            raise exception 'DUPLICATE_QUESTION_ORDER: %', v_question_order;
        end if;
        v_seen_orders := array_append(v_seen_orders, v_question_order);

        select *
        into v_question
        from public.exam_version_questions
        where institution_id = p_institution_id
          and exam_id = v_sheet.exam_id
          and exam_version_id = v_sheet.exam_version_id
          and question_order = v_question_order;

        if not found then
            raise exception 'QUESTION_NOT_IN_LOCKED_EXAM_VERSION: %', v_question_order;
        end if;

        if v_question.section_type not in ('TRUE_FALSE', 'MCQ')
           or v_question.mapped_correct_option is null then
            raise exception 'UNSUPPORTED_OR_UNCONFIGURED_OMR_QUESTION: %', v_question_order;
        end if;

        v_mark_status := lower(trim(coalesce(v_item->>'mark_status', '')));
        v_detected_option := nullif(upper(trim(coalesce(v_item->>'detected_option', ''))), '');
        v_fill_ratio := coalesce(nullif(v_item->>'fill_ratio', '')::numeric, 0.000);
        v_confidence := coalesce(nullif(v_item->>'confidence', '')::numeric, 1.000);

        if v_fill_ratio < 0 or v_fill_ratio > 1 or v_confidence < 0 or v_confidence > 1 then
            raise exception 'INVALID_OMR_CONFIDENCE_OR_FILL_RATIO: question %', v_question_order;
        end if;

        if v_mark_status = 'blank' then
            v_detected_option := null;
            v_is_correct := false;
            v_awarded_marks := 0.00;
        elsif v_mark_status = 'double_mark' then
            if v_detected_option is null then
                v_detected_option := 'MULTI';
            end if;
            v_is_correct := false;
            v_awarded_marks := 0.00;
        elsif v_mark_status in ('valid', 'manual_override', 'weak_mark') then
            if v_detected_option is null then
                raise exception 'DETECTED_OPTION_REQUIRED: question %', v_question_order;
            end if;

            if v_question.section_type = 'TRUE_FALSE' then
                if v_detected_option not in ('T', 'F') then
                    raise exception 'INVALID_TRUE_FALSE_OPTION: question %', v_question_order;
                end if;
            elsif v_question.option_label_style_snapshot = 'ABCD'
                  and v_detected_option not in ('A', 'B', 'C', 'D') then
                raise exception 'INVALID_MCQ_OPTION: question %', v_question_order;
            elsif v_question.option_label_style_snapshot = '1234'
                  and v_detected_option not in ('1', '2', '3', '4') then
                raise exception 'INVALID_MCQ_OPTION: question %', v_question_order;
            end if;

            v_is_correct := v_mark_status <> 'weak_mark'
                and v_detected_option = upper(v_question.mapped_correct_option);
            v_awarded_marks := case when v_is_correct then v_question.marks else 0.00 end;
        else
            raise exception 'UNRESOLVED_MARK_STATUS: question % must be valid, blank, double_mark, or manual_override.',
                v_question_order;
        end if;

        insert into public.omr_answers (
            institution_id, answer_sheet_id, question_order,
            detected_option, expected_option, fill_ratio, confidence,
            mark_status, is_correct, awarded_marks, reviewed_by, reviewed_at
        )
        values (
            p_institution_id, p_sheet_id, v_question_order,
            v_detected_option, v_question.mapped_correct_option, v_fill_ratio, v_confidence,
            v_mark_status, v_is_correct, v_awarded_marks, p_actor_id, now()
        )
        on conflict (institution_id, answer_sheet_id, question_order)
        do update set
            detected_option = excluded.detected_option,
            expected_option = excluded.expected_option,
            fill_ratio = excluded.fill_ratio,
            confidence = excluded.confidence,
            mark_status = excluded.mark_status,
            is_correct = excluded.is_correct,
            awarded_marks = excluded.awarded_marks,
            reviewed_by = excluded.reviewed_by,
            reviewed_at = excluded.reviewed_at,
            updated_at = now();
    end loop;

    select count(*)
    into v_expected_count
    from public.exam_version_questions
    where institution_id = p_institution_id
      and exam_id = v_sheet.exam_id
      and exam_version_id = v_sheet.exam_version_id
      and section_type in ('TRUE_FALSE', 'MCQ');

    select count(*),
           coalesce(sum(awarded_marks), 0.00),
           count(*) filter (where mark_status = 'blank'),
           count(*) filter (where mark_status = 'double_mark'),
           count(*) filter (where mark_status = 'weak_mark')
    into v_saved_count, v_objective_score, v_blank_count, v_double_mark_count, v_weak_mark_count
    from public.omr_answers
    where institution_id = p_institution_id
      and answer_sheet_id = p_sheet_id;

    if v_saved_count <> v_expected_count then
        raise exception 'INCOMPLETE_OMR_ANSWERS: expected %, found %.', v_expected_count, v_saved_count
            using errcode = 'check_violation';
    end if;

    if v_blank_count > 0 or v_double_mark_count > 0 or v_weak_mark_count > 0 then
        raise exception
            'UNRESOLVED_OMR_ANOMALIES_REMAIN: blanks %, double marks %, weak marks % must all be resolved before completing review.',
            v_blank_count, v_double_mark_count, v_weak_mark_count
            using errcode = 'check_violation';
    end if;

    update public.answer_sheets
    set objective_score = v_objective_score,
        final_score = least(total_marks, v_objective_score + essay_score),
        blank_count = v_blank_count,
        double_mark_count = v_double_mark_count,
        weak_mark_count = v_weak_mark_count,
        approval_status = 'reviewed',
        review_reason = nullif(trim(coalesce(p_reason, '')), ''),
        reviewed_by = p_actor_id,
        reviewed_at = now(),
        updated_at = now()
    where id = p_sheet_id
      and institution_id = p_institution_id;

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id,
        p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'answer_reviewer'),
        'OMR_SHEET_REVIEW_RESOLVED',
        'answer_sheets',
        p_sheet_id,
        nullif(trim(coalesce(p_reason, '')), ''),
        jsonb_build_object(
            'updated_question_orders', to_jsonb(v_seen_orders),
            'objective_score', v_objective_score,
            'final_score', least(v_sheet.total_marks, v_objective_score + v_sheet.essay_score),
            'blank_count', v_blank_count,
            'double_mark_count', v_double_mark_count
        )
    );

    return jsonb_build_object(
        'status', 'reviewed',
        'sheet_id', p_sheet_id,
        'objective_score', v_objective_score,
        'final_score', least(v_sheet.total_marks, v_objective_score + v_sheet.essay_score),
        'blank_count', v_blank_count,
        'double_mark_count', v_double_mark_count
    );
end;
$$;

create or replace function public.omr_approve_answer_sheet_server(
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
begin
    return private.approve_answer_sheet_atomic(p_institution_id, p_sheet_id, p_actor_id, p_reason);
end;
$$;

create or replace function public.omr_publish_exam_results_server(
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
begin
    return private.publish_exam_results_atomic(p_institution_id, p_exam_id, p_actor_id, p_reason);
end;
$$;

create or replace function public.omr_correct_approved_answer_sheet_server(
    p_institution_id uuid,
    p_sheet_id uuid,
    p_actor_id uuid,
    p_new_score numeric,
    p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sheet public.answer_sheets;
    v_result public.student_exam_results;
begin
    if p_reason is null or length(trim(p_reason)) < 4 then
        raise exception 'AUDITED_REASON_REQUIRED';
    end if;
    if p_new_score is null or p_new_score < 0 then
        raise exception 'INVALID_FINAL_SCORE';
    end if;

    select *
    into v_sheet
    from public.answer_sheets
    where id = p_sheet_id
      and institution_id = p_institution_id
      and deleted_at is null
    for update;

    if not found then
        raise exception 'ANSWER_SHEET_NOT_FOUND';
    end if;
    if v_sheet.approval_status <> 'approved' then
        raise exception 'POST_APPROVAL_CORRECTION_REQUIRES_APPROVED_SHEET'
            using errcode = 'check_violation';
    end if;
    if p_new_score > v_sheet.total_marks then
        raise exception 'SCORE_EXCEEDS_TOTAL_MARKS';
    end if;

    update public.answer_sheets
    set final_score = p_new_score,
        updated_at = now()
    where id = p_sheet_id
      and institution_id = p_institution_id;

    v_result := private.recompute_student_exam_result(
        p_institution_id, v_sheet.exam_id, v_sheet.student_id
    );

    insert into public.audit_logs (
        institution_id, actor_user_id, actor_role, action, entity_type, entity_id, reason, metadata_json
    )
    values (
        p_institution_id,
        p_actor_id,
        coalesce((select role from public.users where id = p_actor_id), 'results_approver'),
        'POST_APPROVAL_SCORE_CORRECTED',
        'answer_sheets',
        p_sheet_id,
        p_reason,
        jsonb_build_object(
            'previous_score', v_sheet.final_score,
            'new_score', p_new_score,
            'official_score', v_result.official_score
        )
    );

    return jsonb_build_object(
        'status', 'corrected',
        'sheet_id', p_sheet_id,
        'final_score', p_new_score,
        'official_score', v_result.official_score
    );
end;
$$;

revoke all on function public.omr_resolve_answer_sheet_review_server(uuid, uuid, uuid, text, jsonb)
    from public, anon, authenticated;
revoke all on function public.omr_approve_answer_sheet_server(uuid, uuid, uuid, text)
    from public, anon, authenticated;
revoke all on function public.omr_publish_exam_results_server(uuid, uuid, uuid, text)
    from public, anon, authenticated;
revoke all on function public.omr_correct_approved_answer_sheet_server(uuid, uuid, uuid, numeric, text)
    from public, anon, authenticated;

grant execute on function public.omr_resolve_answer_sheet_review_server(uuid, uuid, uuid, text, jsonb) to service_role;
grant execute on function public.omr_approve_answer_sheet_server(uuid, uuid, uuid, text) to service_role;
grant execute on function public.omr_publish_exam_results_server(uuid, uuid, uuid, text) to service_role;
grant execute on function public.omr_correct_approved_answer_sheet_server(uuid, uuid, uuid, numeric, text) to service_role;

comment on function public.omr_resolve_answer_sheet_review_server(uuid, uuid, uuid, text, jsonb)
    is 'Service-role-only, audited OMR per-question review; answer-sheet totals are recalculated atomically.';
comment on function public.omr_approve_answer_sheet_server(uuid, uuid, uuid, text)
    is 'Service-role-only entry point to the existing atomic answer-sheet approval procedure.';
comment on function public.omr_publish_exam_results_server(uuid, uuid, uuid, text)
    is 'Service-role-only entry point to the existing atomic exam-results publication procedure.';
comment on function public.omr_correct_approved_answer_sheet_server(uuid, uuid, uuid, numeric, text)
    is 'Service-role-only audited post-approval correction that recomputes the official student result.';
