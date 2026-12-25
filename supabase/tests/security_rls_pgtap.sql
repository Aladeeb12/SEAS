-- SEAS OMR — pgTAP RLS and Guardian Isolation Policy Invariants
-- Metadata/policy checks complement verify_rev5_direct_api_invariants.sql,
-- which exercises actual multi-student rows under SET ROLE authenticated.
begin;

create extension if not exists pgtap with schema extensions;

select extensions.plan(9);

select extensions.ok(
    coalesce((select c.relrowsecurity from pg_class c where c.oid = to_regclass('public.students')), false),
    'RLS is enabled on public.students'
);

select extensions.ok(
    coalesce((select c.relrowsecurity from pg_class c where c.oid = to_regclass('public.student_guardians')), false),
    'RLS is enabled on public.student_guardians'
);

select extensions.ok(
    coalesce((select c.relrowsecurity from pg_class c where c.oid = to_regclass('public.student_exam_results')), false),
    'RLS is enabled on public.student_exam_results'
);

select extensions.ok(
    exists (
        select 1
          from pg_policies p
         where p.schemaname = 'public'
           and p.tablename = 'students'
           and p.policyname = 'students_select_tenant'
    ),
    'students SELECT policy exists'
);

select extensions.ok(
    exists (
        select 1
          from pg_policies p
         where p.schemaname = 'public'
           and p.tablename = 'students'
           and p.policyname = 'students_select_tenant'
           and coalesce(p.qual, '') ilike '%guardian_student_ids%'
    ),
    'students SELECT policy scopes guardians through linked-student helper'
);

select extensions.ok(
    exists (
        select 1
          from pg_policies p
         where p.schemaname = 'public'
           and p.tablename = 'student_exam_results'
           and p.policyname = 'rls_student_exam_results_select'
    ),
    'student results SELECT policy exists'
);

select extensions.ok(
    exists (
        select 1
          from pg_policies p
         where p.schemaname = 'public'
           and p.tablename = 'student_exam_results'
           and p.policyname = 'rls_student_exam_results_select'
           and coalesce(p.qual, '') ilike '%guardian_student_ids_with_results%'
    ),
    'student results policy uses the can_view_results-scoped guardian helper'
);

select extensions.ok(
    to_regprocedure('private.guardian_student_ids()') is not null
    and to_regprocedure('private.guardian_student_ids_with_results()') is not null,
    'guardian isolation helper functions exist'
);

select extensions.ok(
    has_function_privilege('authenticated', 'private.guardian_student_ids()', 'EXECUTE')
    and has_function_privilege('authenticated', 'private.guardian_student_ids_with_results()', 'EXECUTE'),
    'authenticated can invoke only the explicitly granted guardian helper functions'
);

select * from extensions.finish();

rollback;
