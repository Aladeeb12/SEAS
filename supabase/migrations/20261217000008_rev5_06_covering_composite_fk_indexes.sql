-- ============================================================================
-- SEAS OMR Enterprise v1.0 (Phase 2 Rev 5) — Migration 06
-- Add covering composite indexes for tenant-scoped FKs on pre-existing tables
-- (Eliminates all `unindexed_foreign_keys` performance advisories -> 0 warnings)
-- ============================================================================

create index if not exists idx_academic_units_inst_parent
    on public.academic_units(institution_id, parent_id);

create index if not exists idx_students_inst_academic_unit
    on public.students(institution_id, academic_unit_id);
