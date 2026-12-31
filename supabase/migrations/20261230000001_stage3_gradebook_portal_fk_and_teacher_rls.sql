-- ============================================================================
-- SEAS OMR — Stage 3 Commercial Polish, Manual/Coursework Gradebook,
-- Portal PostgREST FK Fix & Strict Teacher Student-Notes RLS Isolation
-- Migration: 20261230000001_stage3_gradebook_portal_fk_and_teacher_rls.sql
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. Fix PostgREST HTTP 400 on `student_exam_assignments?select=...,exams(...)`
--    Adds explicit tenant-scoped composite FK from `student_exam_assignments`
--    directly to `public.exams(institution_id, id)` + covering index.
-- ----------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.student_exam_assignments'::regclass
      AND conname = 'fk_student_exam_assignments_exam_tenant'
  ) THEN
    ALTER TABLE public.student_exam_assignments
      ADD CONSTRAINT fk_student_exam_assignments_exam_tenant
      FOREIGN KEY (institution_id, exam_id)
      REFERENCES public.exams(institution_id, id)
      ON DELETE CASCADE;
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_student_exam_assignments_inst_exam
  ON public.student_exam_assignments (institution_id, exam_id);

-- ----------------------------------------------------------------------------
-- 2. Expand `exams_status_check` to support Teacher -> School print submission
--    (`draft` -> `submitted_to_school` -> `ready_for_print` -> `published` -> `archived`).
-- ----------------------------------------------------------------------------
ALTER TABLE public.exams DROP CONSTRAINT IF EXISTS exams_status_check;
ALTER TABLE public.exams
  ADD CONSTRAINT exams_status_check
  CHECK (status = ANY (ARRAY[
    'draft'::text,
    'submitted_to_school'::text,
    'ready_for_print'::text,
    'published'::text,
    'archived'::text
  ]));

-- ----------------------------------------------------------------------------
-- 3. Upgrade `private.teacher_assigned_class_ids()` so assigning a teacher
--    (e.g. Homeroom teacher "مربي صف") to a Grade (`class`) automatically covers
--    its child Sections (`section`) while keeping section-specific assignments
--    strictly isolated to that section only.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.teacher_assigned_class_ids()
RETURNS SETOF uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  WITH direct_units AS (
    SELECT DISTINCT ta.academic_unit_id AS unit_id, ta.institution_id
    FROM public.teacher_assignments ta
    LEFT JOIN public.teacher_profiles tp
      ON tp.id = ta.teacher_profile_id
     AND tp.institution_id = ta.institution_id
    WHERE ta.institution_id = (SELECT private.current_user_institution_id())
      AND ta.is_active = true
      AND ta.assignment_status = 'active'
      AND ta.deleted_at IS NULL
      AND (ta.teacher_id = (SELECT auth.uid()) OR tp.user_id = (SELECT auth.uid()))
      AND (SELECT private.has_institution_role(ARRAY['teacher']))
  )
  SELECT d.unit_id FROM direct_units d
  UNION
  SELECT child.id
  FROM public.academic_units child
  JOIN direct_units d
    ON child.institution_id = d.institution_id
   AND child.parent_id = d.unit_id
  WHERE child.deleted_at IS NULL;
$$;

REVOKE ALL ON FUNCTION private.teacher_assigned_class_ids() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION private.teacher_assigned_class_ids() TO authenticated;

-- ----------------------------------------------------------------------------
-- 4. Tighten `public.student_notes` RLS so Teachers ONLY read/create/update
--    notes for students enrolled in their assigned classes/sections.
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS rls_student_notes_select ON public.student_notes;
CREATE POLICY rls_student_notes_select ON public.student_notes
  FOR SELECT TO authenticated
  USING (
    institution_id = (SELECT private.current_user_institution_id())
    AND deleted_at IS NULL
    AND (
      (SELECT private.current_user_has_permission('notes.view_sensitive'))
      OR (
        privacy_level <> 'admin_only'
        AND (SELECT private.current_user_has_permission('students.manage'))
      )
      OR (
        privacy_level <> 'admin_only'
        AND (SELECT private.current_user_has_permission('notes.manage'))
        AND EXISTS (
          SELECT 1
          FROM public.students s
          WHERE s.id = student_notes.student_id
            AND s.institution_id = student_notes.institution_id
            AND s.academic_unit_id IN (SELECT private.teacher_assigned_class_ids())
        )
      )
      OR (
        privacy_level = 'student_and_guardian'
        AND student_id IN (SELECT private.current_user_student_ids())
      )
      OR (
        privacy_level = 'guardian_visible'
        AND (SELECT private.has_institution_role(ARRAY['guardian']))
        AND student_id IN (SELECT private.current_user_student_ids())
      )
    )
  );

DROP POLICY IF EXISTS rls_student_notes_insert ON public.student_notes;
CREATE POLICY rls_student_notes_insert ON public.student_notes
  FOR INSERT TO authenticated
  WITH CHECK (
    institution_id = (SELECT private.current_user_institution_id())
    AND (SELECT private.current_user_has_permission('notes.manage'))
    AND author_user_id = (SELECT auth.uid())
    AND (
      (SELECT private.current_user_has_permission('notes.view_sensitive'))
      OR (SELECT private.current_user_has_permission('students.manage'))
      OR EXISTS (
        SELECT 1
        FROM public.students s
        WHERE s.id = student_notes.student_id
          AND s.institution_id = student_notes.institution_id
          AND s.academic_unit_id IN (SELECT private.teacher_assigned_class_ids())
      )
    )
  );

DROP POLICY IF EXISTS rls_student_notes_update ON public.student_notes;
CREATE POLICY rls_student_notes_update ON public.student_notes
  FOR UPDATE TO authenticated
  USING (
    institution_id = (SELECT private.current_user_institution_id())
    AND (
      (SELECT private.current_user_has_permission('notes.view_sensitive'))
      OR (
        (SELECT private.current_user_has_permission('notes.manage'))
        AND author_user_id = (SELECT auth.uid())
        AND (
          (SELECT private.current_user_has_permission('students.manage'))
          OR EXISTS (
            SELECT 1
            FROM public.students s
            WHERE s.id = student_notes.student_id
              AND s.institution_id = student_notes.institution_id
              AND s.academic_unit_id IN (SELECT private.teacher_assigned_class_ids())
          )
        )
      )
    )
  )
  WITH CHECK (
    institution_id = (SELECT private.current_user_institution_id())
    AND (
      (SELECT private.current_user_has_permission('notes.view_sensitive'))
      OR (
        (SELECT private.current_user_has_permission('notes.manage'))
        AND author_user_id = (SELECT auth.uid())
      )
    )
  );

-- ----------------------------------------------------------------------------
-- 5. Customizable Institutional Grading Schemes (`grading_schemes`)
--    Lets each school define custom column names & max marks for:
--    Homework (`واجبات`), Coursework/Monthly (`أعمال الشهر/الفصل`), Exam (`اختبار`).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.grading_schemes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  institution_id uuid NOT NULL REFERENCES public.institutions(id) ON DELETE CASCADE,
  academic_year_id uuid REFERENCES public.academic_years(id) ON DELETE SET NULL,
  term_id uuid REFERENCES public.terms(id) ON DELETE SET NULL,
  name text NOT NULL DEFAULT 'نظام التقييم المعتمد',
  homework_label text NOT NULL DEFAULT 'واجبات',
  homework_max numeric(6,2) NOT NULL DEFAULT 20.00 CHECK (homework_max >= 0),
  coursework_label text NOT NULL DEFAULT 'أعمال الفصل / الشهر',
  coursework_max numeric(6,2) NOT NULL DEFAULT 30.00 CHECK (coursework_max >= 0),
  exam_label text NOT NULL DEFAULT 'اختبار',
  exam_max numeric(6,2) NOT NULL DEFAULT 50.00 CHECK (exam_max >= 0),
  pass_percentage numeric(5,2) NOT NULL DEFAULT 50.00 CHECK (pass_percentage > 0 AND pass_percentage <= 100),
  is_default boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz
);

CREATE INDEX IF NOT EXISTS idx_grading_schemes_inst_updated
  ON public.grading_schemes (institution_id, updated_at);

ALTER TABLE public.grading_schemes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS rls_grading_schemes_select ON public.grading_schemes;
CREATE POLICY rls_grading_schemes_select ON public.grading_schemes
  FOR SELECT TO authenticated
  USING (
    institution_id = (SELECT private.current_user_institution_id())
    AND deleted_at IS NULL
  );

DROP POLICY IF EXISTS rls_grading_schemes_manage ON public.grading_schemes;
CREATE POLICY rls_grading_schemes_manage ON public.grading_schemes
  FOR ALL TO authenticated
  USING (
    institution_id = (SELECT private.current_user_institution_id())
    AND (
      (SELECT private.current_user_has_permission('academic.structure.manage'))
      OR (SELECT private.current_user_has_permission('institution.settings.manage'))
      OR (SELECT private.current_user_has_permission('exams.unified.manage'))
    )
  )
  WITH CHECK (
    institution_id = (SELECT private.current_user_institution_id())
    AND (
      (SELECT private.current_user_has_permission('academic.structure.manage'))
      OR (SELECT private.current_user_has_permission('institution.settings.manage'))
      OR (SELECT private.current_user_has_permission('exams.unified.manage'))
    )
  );

-- ----------------------------------------------------------------------------
-- 6. Unified Student Subject Grades (`student_subject_grades`)
--    Supports Manual Grade Upload + Customizable Coursework + OMR Exam Sync
--    for Official Student Report Cards (`المادة | واجبات | أعمال | اختبار`).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.student_subject_grades (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  institution_id uuid NOT NULL REFERENCES public.institutions(id) ON DELETE CASCADE,
  academic_year_id uuid NOT NULL,
  term_id uuid,
  academic_unit_id uuid NOT NULL,
  subject_id uuid NOT NULL,
  student_id uuid NOT NULL,
  teacher_id uuid,
  homework_score numeric(6,2) NOT NULL DEFAULT 0.00 CHECK (homework_score >= 0),
  homework_max numeric(6,2) NOT NULL DEFAULT 20.00 CHECK (homework_max >= 0),
  coursework_score numeric(6,2) NOT NULL DEFAULT 0.00 CHECK (coursework_score >= 0),
  coursework_max numeric(6,2) NOT NULL DEFAULT 30.00 CHECK (coursework_max >= 0),
  exam_score numeric(6,2) NOT NULL DEFAULT 0.00 CHECK (exam_score >= 0),
  exam_max numeric(6,2) NOT NULL DEFAULT 50.00 CHECK (exam_max >= 0),
  exam_source text NOT NULL DEFAULT 'manual' CHECK (exam_source = ANY (ARRAY['manual'::text, 'omr'::text])),
  linked_exam_id uuid,
  total_score numeric(7,2) NOT NULL DEFAULT 0.00 CHECK (total_score >= 0),
  max_total_score numeric(7,2) NOT NULL DEFAULT 100.00 CHECK (max_total_score > 0),
  approval_status text NOT NULL DEFAULT 'approved' CHECK (approval_status = ANY (ARRAY['draft'::text, 'approved'::text])),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz,
  CONSTRAINT fk_subject_grades_year_tenant
    FOREIGN KEY (institution_id, academic_year_id)
    REFERENCES public.academic_years(institution_id, id) ON DELETE CASCADE,
  CONSTRAINT fk_subject_grades_student_tenant
    FOREIGN KEY (institution_id, student_id)
    REFERENCES public.students(institution_id, id) ON DELETE CASCADE,
  CONSTRAINT fk_subject_grades_subject_tenant
    FOREIGN KEY (institution_id, subject_id)
    REFERENCES public.subjects(institution_id, id) ON DELETE CASCADE
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_student_subject_grades_term_scope
  ON public.student_subject_grades (
    institution_id,
    academic_year_id,
    COALESCE(term_id, '00000000-0000-0000-0000-000000000000'::uuid),
    subject_id,
    student_id
  )
  WHERE deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_student_subject_grades_inst_updated
  ON public.student_subject_grades (institution_id, updated_at);
CREATE INDEX IF NOT EXISTS idx_student_subject_grades_unit_subject
  ON public.student_subject_grades (institution_id, academic_unit_id, subject_id);
CREATE INDEX IF NOT EXISTS idx_student_subject_grades_student
  ON public.student_subject_grades (institution_id, student_id);

ALTER TABLE public.student_subject_grades ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS rls_student_subject_grades_select ON public.student_subject_grades;
CREATE POLICY rls_student_subject_grades_select ON public.student_subject_grades
  FOR SELECT TO authenticated
  USING (
    institution_id = (SELECT private.current_user_institution_id())
    AND deleted_at IS NULL
    AND (
      (SELECT private.current_user_has_permission('results.approve'))
      OR (SELECT private.current_user_has_permission('results.publish'))
      OR (SELECT private.current_user_has_permission('exams.unified.manage'))
      OR (SELECT private.current_user_has_permission('academic.structure.manage'))
      OR (
        (SELECT private.has_institution_role(ARRAY['teacher']))
        AND academic_unit_id IN (SELECT private.teacher_assigned_class_ids())
        AND subject_id IN (SELECT private.teacher_assigned_subject_ids())
      )
      OR (
        approval_status = 'approved'
        AND (
          student_id = (SELECT private.current_student_id())
          OR student_id IN (SELECT private.guardian_student_ids_with_results())
        )
        AND NOT (SELECT private.student_result_is_held(institution_id, linked_exam_id, student_id))
      )
    )
  );

DROP POLICY IF EXISTS rls_student_subject_grades_insert ON public.student_subject_grades;
CREATE POLICY rls_student_subject_grades_insert ON public.student_subject_grades
  FOR INSERT TO authenticated
  WITH CHECK (
    institution_id = (SELECT private.current_user_institution_id())
    AND (
      (SELECT private.current_user_has_permission('results.approve'))
      OR (SELECT private.current_user_has_permission('results.publish'))
      OR (SELECT private.current_user_has_permission('exams.unified.manage'))
      OR (SELECT private.current_user_has_permission('academic.structure.manage'))
      OR (
        (SELECT private.has_institution_role(ARRAY['teacher']))
        AND academic_unit_id IN (SELECT private.teacher_assigned_class_ids())
        AND subject_id IN (SELECT private.teacher_assigned_subject_ids())
      )
    )
  );

DROP POLICY IF EXISTS rls_student_subject_grades_update ON public.student_subject_grades;
CREATE POLICY rls_student_subject_grades_update ON public.student_subject_grades
  FOR UPDATE TO authenticated
  USING (
    institution_id = (SELECT private.current_user_institution_id())
    AND (
      (SELECT private.current_user_has_permission('results.approve'))
      OR (SELECT private.current_user_has_permission('results.publish'))
      OR (SELECT private.current_user_has_permission('exams.unified.manage'))
      OR (SELECT private.current_user_has_permission('academic.structure.manage'))
      OR (
        (SELECT private.has_institution_role(ARRAY['teacher']))
        AND academic_unit_id IN (SELECT private.teacher_assigned_class_ids())
        AND subject_id IN (SELECT private.teacher_assigned_subject_ids())
      )
    )
  )
  WITH CHECK (
    institution_id = (SELECT private.current_user_institution_id())
    AND (
      (SELECT private.current_user_has_permission('results.approve'))
      OR (SELECT private.current_user_has_permission('results.publish'))
      OR (SELECT private.current_user_has_permission('exams.unified.manage'))
      OR (SELECT private.current_user_has_permission('academic.structure.manage'))
      OR (
        (SELECT private.has_institution_role(ARRAY['teacher']))
        AND academic_unit_id IN (SELECT private.teacher_assigned_class_ids())
        AND subject_id IN (SELECT private.teacher_assigned_subject_ids())
      )
    )
  );

NOTIFY pgrst, 'reload schema';

COMMIT;
