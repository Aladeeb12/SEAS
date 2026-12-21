-- ============================================================================
-- SEAS OMR Commercial SaaS — Stage A Migration 01
-- Scope: Cloud Auth + Multi-Role RBAC Foundation ONLY
--   - ZERO Stage B (Billing/Subscriptions/Support/Platform Grants) changes
--   - ZERO Stage C (Bulk Excel Import / Student extended fields) changes
--   - ZERO Stage D (Hierarchical Question Bank / Academic Periods) changes
--   - ZERO Stage E (Physical Exam & OMR Templates — remains FROZEN) changes
--
-- PostgreSQL Target: 17.12 (Verified on Supabase project unoqmiqsuuzwowxpdvab)
-- Objects Created/Altered:
--   1. New public tables (5):
--        - public.roles
--        - public.permissions
--        - public.role_permissions
--        - public.user_roles
--        - public.user_permission_overrides
--   2. New unexposed private singleton table (1):
--        - private.platform_bootstrap_state (one-time super-admin bootstrap seal)
--   3. Evolved existing table (1):
--        - public.users (user_scope, employee_number, specialization, last_login_at,
--          14 canonical roles CHECK, strict Single-Tenant-Per-Account scope CHECK)
--   4. Canonical seed data:
--        - 4 Platform Roles + 10 Institution Roles (2 Admin + 6 Staff + 2 Portal) = 14 Roles
--        - 17 Platform Permissions + 26 Institution Permissions = 43 Permissions
--        - Default role_permissions matrix matching Rev 2 Sections 3 & 4.1
--   5. Covering B-Tree indexes on EVERY foreign key + PostgreSQL 17 Partial Unique Indexes
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. System Roles Catalog (`public.roles`) — 14 Canonical Roles
-- ----------------------------------------------------------------------------
create table if not exists public.roles (
    code text primary key,
    scope text not null
        check (scope in ('platform', 'institution')),
    role_tier text not null
        check (role_tier in ('platform', 'institution_admin', 'institution_staff', 'institution_portal')),
    name_ar text not null,
    name_en text not null,
    hierarchy_rank smallint not null
        check (hierarchy_rank between 1 and 100),
    is_system boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint roles_scope_tier_consistency_check check (
        (scope = 'platform' and role_tier = 'platform')
        or (scope = 'institution' and role_tier in ('institution_admin', 'institution_staff', 'institution_portal'))
    )
);

drop trigger if exists trg_roles_updated_at on public.roles;
create trigger trg_roles_updated_at before update on public.roles
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 2. System Permissions Catalog (`public.permissions`) — 43 Canonical Keys
-- ----------------------------------------------------------------------------
create table if not exists public.permissions (
    code text primary key,
    scope text not null
        check (scope in ('platform', 'institution')),
    module text not null,
    description_ar text not null,
    description_en text not null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

drop trigger if exists trg_permissions_updated_at on public.permissions;
create trigger trg_permissions_updated_at before update on public.permissions
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 3. Default Role <-> Permission Matrix (`public.role_permissions`)
-- ----------------------------------------------------------------------------
create table if not exists public.role_permissions (
    role_code text not null references public.roles(code) on delete cascade,
    permission_code text not null references public.permissions(code) on delete cascade,
    created_at timestamptz not null default now(),
    primary key (role_code, permission_code)
);

-- Covering B-Tree index for FK on permission_code (role_code covered by PK prefix)
create index if not exists idx_role_permissions_permission_code
    on public.role_permissions (permission_code);

-- ----------------------------------------------------------------------------
-- 4. Multi-Role User Assignments (`public.user_roles`)
--    - Supports multiple institution roles per user (Single-Tenant-Per-Account)
--    - Supports platform roles strictly when institution_id IS NULL
--    - Partial Unique Indexes (PG 17.12 native — zero COALESCE in UNIQUE)
-- ----------------------------------------------------------------------------
create table if not exists public.user_roles (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references public.users(id) on delete cascade,
    role_code text not null references public.roles(code) on delete restrict,
    role_scope text not null
        check (role_scope in ('platform', 'institution')),
    institution_id uuid references public.institutions(id) on delete cascade,
    granted_by uuid references public.users(id) on delete set null,
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint user_roles_scope_institution_check check (
        (role_scope = 'platform' and institution_id is null)
        or (role_scope = 'institution' and institution_id is not null)
    )
);

create unique index if not exists uq_user_roles_platform
    on public.user_roles (user_id, role_code)
    where role_scope = 'platform' and institution_id is null;

create unique index if not exists uq_user_roles_institution
    on public.user_roles (user_id, institution_id, role_code)
    where role_scope = 'institution' and institution_id is not null;

-- Covering B-Tree indexes on EVERY foreign key & lookup path
create index if not exists idx_user_roles_user_active
    on public.user_roles (user_id, is_active);

create index if not exists idx_user_roles_role_code
    on public.user_roles (role_code);

create index if not exists idx_user_roles_inst_role
    on public.user_roles (institution_id, role_code);

create index if not exists idx_user_roles_granted_by
    on public.user_roles (granted_by);

drop trigger if exists trg_user_roles_updated_at on public.user_roles;
create trigger trg_user_roles_updated_at before update on public.user_roles
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 5. Per-User Permission Customizations (`public.user_permission_overrides`)
--    - `deny` ALWAYS supersedes role grants; `allow` requires grantor to hold perm
-- ----------------------------------------------------------------------------
create table if not exists public.user_permission_overrides (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references public.users(id) on delete cascade,
    permission_code text not null references public.permissions(code) on delete cascade,
    permission_scope text not null
        check (permission_scope in ('platform', 'institution')),
    institution_id uuid references public.institutions(id) on delete cascade,
    effect text not null
        check (effect in ('allow', 'deny')),
    reason text,
    granted_by uuid references public.users(id) on delete set null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint user_perm_overrides_scope_institution_check check (
        (permission_scope = 'platform' and institution_id is null)
        or (permission_scope = 'institution' and institution_id is not null)
    )
);

create unique index if not exists uq_user_perm_overrides_platform
    on public.user_permission_overrides (user_id, permission_code)
    where permission_scope = 'platform' and institution_id is null;

create unique index if not exists uq_user_perm_overrides_institution
    on public.user_permission_overrides (user_id, institution_id, permission_code)
    where permission_scope = 'institution' and institution_id is not null;

-- Covering B-Tree indexes on EVERY foreign key & lookup path
create index if not exists idx_user_perm_overrides_user_perm
    on public.user_permission_overrides (user_id, permission_code);

create index if not exists idx_user_perm_overrides_perm_code
    on public.user_permission_overrides (permission_code);

create index if not exists idx_user_perm_overrides_inst_id
    on public.user_permission_overrides (institution_id);

create index if not exists idx_user_perm_overrides_granted_by
    on public.user_permission_overrides (granted_by);

drop trigger if exists trg_user_perm_overrides_updated_at on public.user_permission_overrides;
create trigger trg_user_perm_overrides_updated_at before update on public.user_permission_overrides
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 6. Unexposed Singleton Bootstrap Seal (`private.platform_bootstrap_state`)
--    - Lives strictly in `private` schema (invisible to PostgREST & Flutter)
--    - Allows AT MOST ONE row ever (singleton_key = true)
--    - Sealed permanently against UPDATE/DELETE in Migration 02
-- ----------------------------------------------------------------------------
create table if not exists private.platform_bootstrap_state (
    singleton_key boolean primary key default true
        check (singleton_key = true),
    bootstrapped_user_id uuid not null unique references public.users(id) on delete restrict,
    bootstrapped_email text not null,
    bootstrap_source text not null default 'server_runbook',
    bootstrapped_at timestamptz not null default now(),
    sealed_at timestamptz not null default now()
);

revoke all on table private.platform_bootstrap_state from public, anon, authenticated;
grant select, insert on table private.platform_bootstrap_state to service_role;

-- ----------------------------------------------------------------------------
-- 7. Evolve `public.users` for Dual-Scope SaaS & 14 Canonical Roles
--    (Preserves Single-Tenant-Per-Account & Composite FKs on (institution_id, id))
--    NOTE: `role` becomes nullable so removing/deactivating a user's last active
--    role cleanly sets `public.users.role = NULL` (zero stale role residue).
-- ----------------------------------------------------------------------------
alter table public.users
    alter column role drop default,
    alter column role drop not null;

alter table public.users
    add column if not exists user_scope text not null default 'institution'
        check (user_scope in ('platform', 'institution')),
    add column if not exists employee_number text,
    add column if not exists specialization text,
    add column if not exists last_login_at timestamptz;

-- Defensive legacy role normalization (safe no-op on empty live DB)
alter table public.users
    drop constraint if exists users_role_check;

alter table public.users
    drop constraint if exists users_institution_required_for_non_platform_check;

alter table public.users
    drop constraint if exists users_scope_institution_check;

update public.users
set user_scope = 'platform',
    institution_id = null,
    role = 'platform_super_admin'
where role = 'platform_admin';

update public.users
set user_scope = 'institution',
    role = 'omr_operator'
where role = 'exam_officer';

update public.users
set user_scope = 'platform',
    institution_id = null
where role in ('platform_super_admin', 'billing_manager', 'support_agent', 'platform_ops_admin');

alter table public.users
    add constraint users_role_check check (
        role is null
        or role in (
            -- 4 Platform Roles
            'platform_super_admin',
            'billing_manager',
            'support_agent',
            'platform_ops_admin',
            -- 10 Institution Roles (2 Admin + 6 Staff + 2 Portal)
            'institution_owner',
            'institution_admin',
            'academic_manager',
            'exam_manager',
            'teacher',
            'omr_operator',
            'answer_reviewer',
            'results_approver',
            'student',
            'guardian'
        )
    );

alter table public.users
    add constraint users_scope_institution_check check (
        (
            user_scope = 'platform'
            and institution_id is null
            and (
                role is null
                or role in ('platform_super_admin', 'billing_manager', 'support_agent', 'platform_ops_admin')
            )
        )
        or (
            user_scope = 'institution'
            and institution_id is not null
            and (
                role is null
                or role in (
                    'institution_owner',
                    'institution_admin',
                    'academic_manager',
                    'exam_manager',
                    'teacher',
                    'omr_operator',
                    'answer_reviewer',
                    'results_approver',
                    'student',
                    'guardian'
                )
            )
        )
    );

create unique index if not exists uq_users_inst_emp_no
    on public.users (institution_id, employee_number)
    where institution_id is not null
      and employee_number is not null
      and deleted_at is null;

-- ----------------------------------------------------------------------------
-- 8. Seed 14 Canonical Roles (`4 Platform` + `10 Institution`)
-- ----------------------------------------------------------------------------
insert into public.roles (code, scope, role_tier, name_ar, name_en, hierarchy_rank, is_system)
values
    -- 4 Platform Central Roles
    ('platform_super_admin', 'platform', 'platform', 'المشرف الأعلى للمنصة', 'Platform Super Admin', 100, true),
    ('platform_ops_admin',   'platform', 'platform', 'مدير عمليات المنصة', 'Platform Operations Admin', 80, true),
    ('billing_manager',      'platform', 'platform', 'مدير الاشتراكات والفوترة', 'Subscription & Billing Manager', 70, true),
    ('support_agent',        'platform', 'platform', 'مسؤول الدعم الفني', 'Support Agent', 60, true),

    -- 10 Institution Roles: Tier 1 — Administrative Leadership (2)
    ('institution_owner',    'institution', 'institution_admin', 'مالك المؤسسة', 'Institution Owner', 100, true),
    ('institution_admin',    'institution', 'institution_admin', 'مدير المؤسسة', 'Institution Admin', 90, true),

    -- 10 Institution Roles: Tier 2 — Operational & Academic Staff (6)
    ('academic_manager',     'institution', 'institution_staff', 'المدير الأكاديمي', 'Academic Manager', 75, true),
    ('exam_manager',         'institution', 'institution_staff', 'مدير الاختبارات', 'Exam Manager', 70, true),
    ('results_approver',     'institution', 'institution_staff', 'معتمد النتائج', 'Results Approver', 65, true),
    ('answer_reviewer',      'institution', 'institution_staff', 'مراجع الإجابات', 'Answer Reviewer', 60, true),
    ('omr_operator',         'institution', 'institution_staff', 'مشغّل التصحيح البصري', 'OMR Operator', 55, true),
    ('teacher',              'institution', 'institution_staff', 'معلم', 'Teacher', 50, true),

    -- 10 Institution Roles: Tier 3 — Student & Guardian Unified Portal (2)
    ('guardian',             'institution', 'institution_portal', 'ولي أمر', 'Guardian', 20, true),
    ('student',              'institution', 'institution_portal', 'طالب', 'Student', 10, true)
on conflict (code) do update set
    scope = excluded.scope,
    role_tier = excluded.role_tier,
    name_ar = excluded.name_ar,
    name_en = excluded.name_en,
    hierarchy_rank = excluded.hierarchy_rank,
    is_system = excluded.is_system;

-- ----------------------------------------------------------------------------
-- 9. Seed 43 Canonical Permissions (`17 Platform` + `26 Institution`)
-- ----------------------------------------------------------------------------
insert into public.permissions (code, scope, module, description_ar, description_en)
values
    -- Platform Scope Permissions (17)
    ('platform.institutions.read',      'platform', 'institutions',   'عرض البيانات الإدارية والعدادات للمؤسسات', 'Read institutional metadata and aggregate counters'),
    ('platform.institutions.create',    'platform', 'institutions',   'إنشاء مؤسسة جديدة وتعيين مالكها', 'Create a new institution and provision its owner'),
    ('platform.institutions.update',    'platform', 'institutions',   'تعديل البيانات الإدارية للمؤسسات', 'Update institutional administrative metadata'),
    ('platform.institutions.lifecycle', 'platform', 'institutions',   'تفعيل وتعليق وإلغاء تفعيل المؤسسات', 'Activate, suspend, and deactivate institutions'),
    ('platform.plans.manage',           'platform', 'subscriptions',  'إنشاء وتعديل خطط الاشتراك والأسعار', 'Create and manage subscription plans and pricing'),
    ('platform.subscriptions.read',     'platform', 'subscriptions',  'عرض حالة وسجل الاشتراكات', 'Read subscription status and event history'),
    ('platform.subscriptions.manage',   'platform', 'subscriptions',  'تجديد وترقية وتعليق وإلغاء الاشتراكات', 'Renew, upgrade, suspend, and cancel subscriptions'),
    ('platform.invoices.manage',        'platform', 'billing',        'إصدار وإدارة الفواتير والمستحقات', 'Issue and manage invoices and receivables'),
    ('platform.payments.record',        'platform', 'billing',        'توثيق المدفوعات وإيصالات السداد', 'Record payments and attach payment receipts'),
    ('platform.billing.reports',        'platform', 'billing',        'عرض وتصدير التقارير المالية والإيرادات', 'View and export platform financial and revenue reports'),
    ('platform.monitoring.read',        'platform', 'monitoring',     'مراقبة مؤشرات المنصة واستهلاك التخزين والخدمات', 'Monitor platform KPIs, storage usage, and service health'),
    ('platform.support.tickets.manage', 'platform', 'support',        'استقبال ومتابعة تذاكر الدعم الفني', 'Receive and resolve institutional support tickets'),
    ('platform.access_grants.request',  'platform', 'support',        'تقديم طلب وصول إداري مؤقت مرتبط بتذكرة دعم', 'Request ticket-linked temporary support access grant'),
    ('platform.access_grants.approve',  'platform', 'support',        'اعتماد تصاريح الوصول الإداري المؤقت بعد موافقة المالك', 'Approve platform access grants after owner consent'),
    ('platform.settings.manage',        'platform', 'settings',       'إدارة إعدادات الصيانة والإعلانات العامة للمنصة', 'Manage platform maintenance, notifications, and announcements'),
    ('platform.staff.manage',           'platform', 'staff',          'إدارة مستخدمي وأدوار فريق المنصة المركزي', 'Manage central platform staff accounts and roles'),
    ('platform.audit.read',             'platform', 'audit',          'الاطلاع على سجل التدقيق المركزي للمنصة', 'Read central platform audit logs'),

    -- Institution Scope Permissions (26)
    ('institution.settings.manage',     'institution', 'institution', 'إدارة إعدادات المؤسسة وشعارها وهويتها', 'Manage institution branding, logo, and settings'),
    ('institution.subscription.manage', 'institution', 'institution', 'إدارة اشتراك المؤسسة واعتماد تصاريح الدعم الحصرية للمالك', 'Manage subscription lifecycle and approve support access grants (Owner)'),
    ('institution.subscription.read',   'institution', 'institution', 'عرض حالة الاشتراك والفواتير وطلب التجديد', 'Read institution subscription status and invoices'),
    ('users.manage',                    'institution', 'rbac',        'إدارة مستخدمي المؤسسة وأدوارهم وصلاحياتهم ضمن السقف', 'Manage institution users, roles, and permission overrides'),
    ('academic.structure.manage',       'institution', 'academic',    'إدارة السنوات الدراسية والفترات والمراحل والمستويات والفصول والمواد', 'Manage academic years, periods, stages, levels, classes, and subjects'),
    ('students.manage',                 'institution', 'students',    'إدارة سجلات الطلاب وأرقام الجلوس والأرشفة ورموز QR', 'Manage student records, seating numbers, archiving, and QR IDs'),
    ('teachers.manage',                 'institution', 'teachers',    'إدارة المعلمين وإسناداتهم للمواد والفصول والسنوات', 'Manage teachers and subject/class/year assignments'),
    ('guardians.manage',                'institution', 'guardians',   'إدارة أولياء الأمور وربطهم بالطلاب وصلاحيات عرضهم', 'Manage guardians and student-guardian visibility links'),
    ('import.excel.execute',            'institution', 'import',      'تنفيذ الاستيراد الجماعي لقوالب Excel وCSV الخمسة', 'Execute bulk Excel (.xlsx) and CSV imports'),
    ('qbank.private.manage',            'institution', 'qbank',       'إنشاء وتعديل الأسئلة في البنك الخاص بالمعلم/الفصل', 'Create and edit questions in private teacher/class banks'),
    ('qbank.shared.read',               'institution', 'qbank',       'قراءة الأسئلة المشتركة المعتمدة في النطاق المسموح', 'Read approved shared question bank collections'),
    ('qbank.shared.submit',             'institution', 'qbank',       'إرسال الأسئلة للمراجعة والانضمام للبنك المشترك', 'Submit questions for shared bank review'),
    ('qbank.shared.approve',            'institution', 'qbank',       'مراجعة واعتماد أو رفض الأسئلة المشتركة', 'Review, approve, or reject shared question bank items'),
    ('exams.individual.manage',         'institution', 'exams',       'إنشاء وإدارة الاختبارات الفردية قبل النشر', 'Create and manage individual exams prior to publishing'),
    ('exams.unified.manage',            'institution', 'exams',       'إنشاء وإدارة الاختبارات الموحدة والفصول المستهدفة والنسخ', 'Create and manage unified exams, target classes, and versions'),
    ('omr.scan',                        'institution', 'omr',         'تشغيل التصحيح البصري عبر ماسح Windows أو كاميرا Android', 'Run OMR scanning via Windows scanner or Android camera'),
    ('omr.review',                      'institution', 'omr',         'مراجعة الإجابات الغامضة والمزدوجة وتعارضات المسح', 'Review ambiguous marks, double marks, and OMR conflicts'),
    ('essay.grade',                     'institution', 'omr',         'تصحيح الأسئلة المقالية يدوياً وفق سلم المستويات الأربعة', 'Grade optional essay questions using 4-level rubric'),
    ('results.approve',                 'institution', 'results',     'اعتماد النتائج النهائية أو إعادتها للمراجعة', 'Approve finalized exam results or return for review'),
    ('results.scoring_exclusion',       'institution', 'results',     'استثناء محاولة من احتساب الدرجة لسبب إداري موثّق', 'Exclude an attempt from score computation with audited reason'),
    ('results.publish',                 'institution', 'results',     'نشر نتائج الاختبار للطلاب وأولياء الأمور وإدارة استثناء النشر', 'Publish exam results and manage publish exclusions'),
    ('reports.view',                    'institution', 'reports',     'الاطلاع على التقارير والتحليلات ضمن النطاق المصرّح به', 'View exam and academic analytics within authorized scope'),
    ('reports.export',                  'institution', 'reports',     'تصدير التقارير وكشوف الدرجات بصيغتي Excel وPDF', 'Export gradebooks and reports to Excel and PDF'),
    ('audit.tenant.read',               'institution', 'audit',       'الاطلاع على سجل التدقيق المؤسسي وتصاريح الوصول الاستثنائي', 'Read institution audit logs and support access history'),
    ('portal.student.view',             'institution', 'portal',      'عرض النتائج المنشورة والجداول والإعلانات الخاصة بالطالب', 'View own published exam results, schedules, and announcements'),
    ('portal.guardian.view',            'institution', 'portal',      'عرض النتائج المنشورة والجداول والإعلانات للأبناء المرتبطين فقط', 'View linked students published results, schedules, and announcements')
on conflict (code) do update set
    scope = excluded.scope,
    module = excluded.module,
    description_ar = excluded.description_ar,
    description_en = excluded.description_en;

-- ----------------------------------------------------------------------------
-- 10. Seed Default Role <-> Permission Matrix (Exact Alignment with Rev 2)
-- ----------------------------------------------------------------------------
insert into public.role_permissions (role_code, permission_code)
values
    -- platform_super_admin (all 17 platform permissions; ZERO institution academic permissions)
    ('platform_super_admin', 'platform.institutions.read'),
    ('platform_super_admin', 'platform.institutions.create'),
    ('platform_super_admin', 'platform.institutions.update'),
    ('platform_super_admin', 'platform.institutions.lifecycle'),
    ('platform_super_admin', 'platform.plans.manage'),
    ('platform_super_admin', 'platform.subscriptions.read'),
    ('platform_super_admin', 'platform.subscriptions.manage'),
    ('platform_super_admin', 'platform.invoices.manage'),
    ('platform_super_admin', 'platform.payments.record'),
    ('platform_super_admin', 'platform.billing.reports'),
    ('platform_super_admin', 'platform.monitoring.read'),
    ('platform_super_admin', 'platform.support.tickets.manage'),
    ('platform_super_admin', 'platform.access_grants.request'),
    ('platform_super_admin', 'platform.access_grants.approve'),
    ('platform_super_admin', 'platform.settings.manage'),
    ('platform_super_admin', 'platform.staff.manage'),
    ('platform_super_admin', 'platform.audit.read'),

    -- platform_ops_admin
    ('platform_ops_admin', 'platform.institutions.read'),
    ('platform_ops_admin', 'platform.institutions.create'),
    ('platform_ops_admin', 'platform.institutions.update'),
    ('platform_ops_admin', 'platform.institutions.lifecycle'),
    ('platform_ops_admin', 'platform.subscriptions.read'),
    ('platform_ops_admin', 'platform.monitoring.read'),
    ('platform_ops_admin', 'platform.support.tickets.manage'),
    ('platform_ops_admin', 'platform.access_grants.request'),
    ('platform_ops_admin', 'platform.settings.manage'),
    ('platform_ops_admin', 'platform.audit.read'),

    -- billing_manager (STRICTLY NO access_grants, NO settings, NO staff.manage)
    ('billing_manager', 'platform.institutions.read'),
    ('billing_manager', 'platform.institutions.lifecycle'),
    ('billing_manager', 'platform.plans.manage'),
    ('billing_manager', 'platform.subscriptions.read'),
    ('billing_manager', 'platform.subscriptions.manage'),
    ('billing_manager', 'platform.invoices.manage'),
    ('billing_manager', 'platform.payments.record'),
    ('billing_manager', 'platform.billing.reports'),
    ('billing_manager', 'platform.monitoring.read'),
    ('billing_manager', 'platform.support.tickets.manage'),
    ('billing_manager', 'platform.audit.read'),

    -- support_agent (STRICTLY NO billing manage, NO lifecycle, NO access_grants.approve)
    ('support_agent', 'platform.institutions.read'),
    ('support_agent', 'platform.subscriptions.read'),
    ('support_agent', 'platform.monitoring.read'),
    ('support_agent', 'platform.support.tickets.manage'),
    ('support_agent', 'platform.access_grants.request'),
    ('support_agent', 'platform.audit.read'),

    -- 1. institution_owner (Full institutional governance + exclusive subscription/grants control)
    ('institution_owner', 'institution.settings.manage'),
    ('institution_owner', 'institution.subscription.manage'),
    ('institution_owner', 'institution.subscription.read'),
    ('institution_owner', 'users.manage'),
    ('institution_owner', 'academic.structure.manage'),
    ('institution_owner', 'students.manage'),
    ('institution_owner', 'teachers.manage'),
    ('institution_owner', 'guardians.manage'),
    ('institution_owner', 'import.excel.execute'),
    ('institution_owner', 'qbank.private.manage'),
    ('institution_owner', 'qbank.shared.read'),
    ('institution_owner', 'qbank.shared.submit'),
    ('institution_owner', 'qbank.shared.approve'),
    ('institution_owner', 'exams.individual.manage'),
    ('institution_owner', 'exams.unified.manage'),
    ('institution_owner', 'omr.scan'),
    ('institution_owner', 'omr.review'),
    ('institution_owner', 'essay.grade'),
    ('institution_owner', 'results.approve'),
    ('institution_owner', 'results.scoring_exclusion'),
    ('institution_owner', 'results.publish'),
    ('institution_owner', 'reports.view'),
    ('institution_owner', 'reports.export'),
    ('institution_owner', 'audit.tenant.read'),

    -- 2. institution_admin (Same as owner EXCEPT lacks institution.subscription.manage & owner-tier management)
    ('institution_admin', 'institution.settings.manage'),
    ('institution_admin', 'institution.subscription.read'),
    ('institution_admin', 'users.manage'),
    ('institution_admin', 'academic.structure.manage'),
    ('institution_admin', 'students.manage'),
    ('institution_admin', 'teachers.manage'),
    ('institution_admin', 'guardians.manage'),
    ('institution_admin', 'import.excel.execute'),
    ('institution_admin', 'qbank.private.manage'),
    ('institution_admin', 'qbank.shared.read'),
    ('institution_admin', 'qbank.shared.submit'),
    ('institution_admin', 'qbank.shared.approve'),
    ('institution_admin', 'exams.individual.manage'),
    ('institution_admin', 'exams.unified.manage'),
    ('institution_admin', 'omr.scan'),
    ('institution_admin', 'omr.review'),
    ('institution_admin', 'essay.grade'),
    ('institution_admin', 'results.approve'),
    ('institution_admin', 'results.scoring_exclusion'),
    ('institution_admin', 'results.publish'),
    ('institution_admin', 'reports.view'),
    ('institution_admin', 'reports.export'),
    ('institution_admin', 'audit.tenant.read'),

    -- 3. academic_manager
    ('academic_manager', 'academic.structure.manage'),
    ('academic_manager', 'students.manage'),
    ('academic_manager', 'teachers.manage'),
    ('academic_manager', 'guardians.manage'),
    ('academic_manager', 'import.excel.execute'),
    ('academic_manager', 'qbank.shared.read'),
    ('academic_manager', 'qbank.shared.submit'),
    ('academic_manager', 'qbank.shared.approve'),
    ('academic_manager', 'reports.view'),
    ('academic_manager', 'reports.export'),

    -- 4. exam_manager
    ('exam_manager', 'qbank.shared.read'),
    ('exam_manager', 'exams.individual.manage'),
    ('exam_manager', 'exams.unified.manage'),
    ('exam_manager', 'reports.view'),
    ('exam_manager', 'reports.export'),

    -- 5. teacher (Scoped by teacher_assignments in RLS)
    ('teacher', 'qbank.private.manage'),
    ('teacher', 'qbank.shared.read'),
    ('teacher', 'qbank.shared.submit'),
    ('teacher', 'exams.individual.manage'),
    ('teacher', 'reports.view'),

    -- 6. omr_operator (Scanning ONLY — separated from review, approval & publishing)
    ('omr_operator', 'omr.scan'),
    ('omr_operator', 'reports.view'),

    -- 7. answer_reviewer (Review & Essay grading ONLY — separated from scanning & approval)
    ('answer_reviewer', 'omr.review'),
    ('answer_reviewer', 'essay.grade'),
    ('answer_reviewer', 'reports.view'),

    -- 8. results_approver (Approval & scoring exclusions ONLY — separated from scanning & publishing)
    ('results_approver', 'results.approve'),
    ('results_approver', 'results.scoring_exclusion'),
    ('results_approver', 'reports.view'),
    ('results_approver', 'reports.export'),

    -- 9. student (Read-only own published portal)
    ('student', 'portal.student.view'),

    -- 10. guardian (Read-only linked children published portal)
    ('guardian', 'portal.guardian.view')
on conflict (role_code, permission_code) do nothing;

-- ----------------------------------------------------------------------------
-- 11. Defensive Backfill of `public.user_roles` from any pre-existing `public.users`
--     (Safe no-op on empty live DB; idempotent on populated dev DBs)
-- ----------------------------------------------------------------------------
insert into public.user_roles (user_id, role_code, role_scope, institution_id, is_active)
select
    u.id,
    u.role,
    u.user_scope,
    u.institution_id,
    u.is_active
from public.users u
where u.deleted_at is null
  and u.role is not null
  and not exists (
      select 1
      from public.user_roles ur
      where ur.user_id = u.id
        and ur.role_code = u.role
        and ur.role_scope = u.user_scope
        and ur.institution_id is not distinct from u.institution_id
  );
