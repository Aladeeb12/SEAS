-- Rollback of Stage 3 Acceptance Remediation 01 -> Stage 3 baseline.
drop function if exists private.verify_exam_version_snapshot(uuid, uuid);
drop index if exists public.uq_fee_reversals_inst_payment;
