-- ============================================================================
-- SEAS OMR — Stage 3 Acceptance Remediation 01: Server Guards
-- Additive and backward compatible with Rev 5, Stage A, Pilot, Stage 2, Stage 3.
--
-- Scope:
--   1. One reversal row per payment (second line of defence against double reversal,
--      on top of the `payment_status = 'verified'` guard under `FOR UPDATE`).
--   2. `private.verify_exam_version_snapshot()` recomputes every `snapshot_hash`
--      of a locked exam version with the exact formula used by
--      `private.create_locked_exam_version()` and reports mismatches.
--
-- PostgreSQL Target: 17.12
-- ============================================================================

-- 1. At most one reversal per payment (tenant-scoped).
create unique index if not exists uq_fee_reversals_inst_payment
    on public.student_fee_reversals (institution_id, payment_id);

-- 2. Snapshot integrity verification (read-only, service_role only).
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
