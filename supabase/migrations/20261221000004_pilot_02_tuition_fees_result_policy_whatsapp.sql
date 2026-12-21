-- ============================================================================
-- SEAS OMR — Rapid School Pilot Migration 02
-- Scope:
--   1. Student Tuition Fees (STRICTLY SEPARATED from SEAS OMR SaaS Billing!)
--      - `public.fee_categories`
--      - `public.student_fee_accounts`
--      - `public.student_fee_charges`
--      - `public.student_fee_payments` (Yemen Cash & Bank Transfer + Maker-Checker)
--      - `public.student_fee_reversals` (Audited Reversals — Verified Payments Immutable)
--   2. Optional Result Access Policy (Fee-Based Result Hold)
--      - `public.result_access_policies`
--      - `public.student_result_holds`
--      (NEVER deletes/alters scores; NEVER blocks attendance/homework/materials)
--   3. WhatsApp Business Cloud API Readiness (Official Meta API ONLY)
--      - `public.whatsapp_institution_configs`
--      - `private.whatsapp_credentials` (Unexposed server-only secret storage)
--      - `public.whatsapp_message_templates`
--      - `public.whatsapp_recipient_consents`
--      - `public.whatsapp_message_logs`
--
-- PostgreSQL Target: 17.12
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Student Tuition Fees (Strictly Separated from SEAS OMR SaaS Subscriptions)
-- ----------------------------------------------------------------------------
create table if not exists public.fee_categories (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    code text not null,
    name_ar text not null,
    name_en text not null,
    category_type text not null default 'tuition'
        check (category_type in ('tuition', 'registration', 'books', 'transport', 'activities', 'custom')),
    default_amount numeric(12,2) not null default 0.00 check (default_amount >= 0),
    currency_code text not null default 'YER' check (char_length(currency_code) between 3 and 5),
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    unique (institution_id, id),
    unique (institution_id, code)
);

create index if not exists idx_fee_categories_inst on public.fee_categories(institution_id);
drop trigger if exists trg_fee_categories_updated_at on public.fee_categories;
create trigger trg_fee_categories_updated_at before update on public.fee_categories
    for each row execute function private.touch_updated_at();

create table if not exists public.student_fee_accounts (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    student_id uuid not null,
    academic_year_id uuid not null,
    currency_code text not null default 'YER' check (char_length(currency_code) between 3 and 5),
    total_charged numeric(12,2) not null default 0.00 check (total_charged >= 0),
    total_discounts numeric(12,2) not null default 0.00 check (total_discounts >= 0),
    total_paid numeric(12,2) not null default 0.00 check (total_paid >= 0),
    balance_due numeric(12,2) not null default 0.00,
    account_status text not null default 'clear'
        check (account_status in ('clear', 'partial', 'overdue', 'exempted')),
    is_exempted boolean not null default false,
    exemption_reason text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, id),
    unique (institution_id, student_id, academic_year_id),
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, academic_year_id)
        references public.academic_years (institution_id, id) on delete cascade
);

create index if not exists idx_student_fee_accounts_student on public.student_fee_accounts(institution_id, student_id);
create index if not exists idx_student_fee_accounts_year on public.student_fee_accounts(institution_id, academic_year_id);
create index if not exists idx_student_fee_accounts_status on public.student_fee_accounts(institution_id, account_status);

drop trigger if exists trg_student_fee_accounts_updated_at on public.student_fee_accounts;
create trigger trg_student_fee_accounts_updated_at before update on public.student_fee_accounts
    for each row execute function private.touch_updated_at();

create table if not exists public.student_fee_charges (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    account_id uuid not null,
    student_id uuid not null,
    fee_category_id uuid not null,
    description text not null,
    gross_amount numeric(12,2) not null check (gross_amount >= 0),
    discount_amount numeric(12,2) not null default 0.00 check (discount_amount >= 0 and discount_amount <= gross_amount),
    net_amount numeric(12,2) generated always as (gross_amount - discount_amount) stored,
    due_date date,
    installment_number smallint not null default 1 check (installment_number >= 1),
    created_by uuid,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    deleted_at timestamptz,
    foreign key (institution_id, account_id)
        references public.student_fee_accounts (institution_id, id) on delete cascade,
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, fee_category_id)
        references public.fee_categories (institution_id, id) on delete restrict,
    foreign key (institution_id, created_by)
        references public.users (institution_id, id) on delete set null (created_by)
);

create index if not exists idx_fee_charges_account on public.student_fee_charges(institution_id, account_id);
create index if not exists idx_fee_charges_student on public.student_fee_charges(institution_id, student_id);
create index if not exists idx_fee_charges_category on public.student_fee_charges(institution_id, fee_category_id);
create index if not exists idx_fee_charges_created_by on public.student_fee_charges(institution_id, created_by);

drop trigger if exists trg_student_fee_charges_updated_at on public.student_fee_charges;
create trigger trg_student_fee_charges_updated_at before update on public.student_fee_charges
    for each row execute function private.touch_updated_at();

create table if not exists public.student_fee_payments (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    account_id uuid not null,
    student_id uuid not null,
    amount numeric(12,2) not null check (amount > 0),
    currency_code text not null default 'YER' check (char_length(currency_code) between 3 and 5),
    payment_method text not null check (payment_method in ('cash', 'bank_transfer')),
    payment_status text not null default 'submitted'
        check (payment_status in ('pending', 'submitted', 'verified', 'rejected', 'reversed')),
    receipt_number text,
    bank_name text,
    transfer_reference text,
    proof_storage_path text,
    paid_at timestamptz not null default now(),
    collected_by uuid,
    recorded_by uuid not null,
    verified_by uuid,
    verified_at timestamptz,
    rejection_reason text,
    idempotency_key text,
    notes text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, id),
    foreign key (institution_id, account_id)
        references public.student_fee_accounts (institution_id, id) on delete cascade,
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, collected_by)
        references public.users (institution_id, id) on delete set null (collected_by),
    foreign key (institution_id, recorded_by)
        references public.users (institution_id, id) on delete restrict,
    foreign key (institution_id, verified_by)
        references public.users (institution_id, id) on delete set null (verified_by)
);

create unique index if not exists uq_fee_payments_inst_idempotency
    on public.student_fee_payments (institution_id, idempotency_key)
    where idempotency_key is not null;

create unique index if not exists uq_fee_payments_inst_receipt
    on public.student_fee_payments (institution_id, receipt_number)
    where receipt_number is not null;

create index if not exists idx_fee_payments_account on public.student_fee_payments(institution_id, account_id);
create index if not exists idx_fee_payments_student on public.student_fee_payments(institution_id, student_id);
create index if not exists idx_fee_payments_status on public.student_fee_payments(institution_id, payment_status);
create index if not exists idx_fee_payments_collected_by on public.student_fee_payments(institution_id, collected_by);
create index if not exists idx_fee_payments_recorded_by on public.student_fee_payments(institution_id, recorded_by);
create index if not exists idx_fee_payments_verified_by on public.student_fee_payments(institution_id, verified_by);

drop trigger if exists trg_student_fee_payments_updated_at on public.student_fee_payments;
create trigger trg_student_fee_payments_updated_at before update on public.student_fee_payments
    for each row execute function private.touch_updated_at();

create table if not exists public.student_fee_reversals (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    payment_id uuid not null,
    account_id uuid not null,
    reversed_amount numeric(12,2) not null check (reversed_amount > 0),
    reason text not null check (char_length(trim(reason)) >= 3),
    reversed_by uuid not null,
    created_at timestamptz not null default now(),
    foreign key (institution_id, payment_id)
        references public.student_fee_payments (institution_id, id) on delete restrict,
    foreign key (institution_id, account_id)
        references public.student_fee_accounts (institution_id, id) on delete cascade,
    foreign key (institution_id, reversed_by)
        references public.users (institution_id, id) on delete restrict
);

create index if not exists idx_fee_reversals_payment on public.student_fee_reversals(institution_id, payment_id);
create index if not exists idx_fee_reversals_account on public.student_fee_reversals(institution_id, account_id);
create index if not exists idx_fee_reversals_reversed_by on public.student_fee_reversals(institution_id, reversed_by);

-- ----------------------------------------------------------------------------
-- 2. Optional Result Access Policy (Fee-Based Result Hold)
--    NEVER alters or deletes student_exam_results; NEVER blocks attendance/homework!
-- ----------------------------------------------------------------------------
create table if not exists public.result_access_policies (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null unique references public.institutions(id) on delete cascade,
    policy_mode text not null default 'unrestricted'
        check (policy_mode in ('unrestricted', 'warning_banner', 'hold_specific_exams', 'custom_threshold')),
    min_arrears_amount numeric(12,2) not null default 0.00 check (min_arrears_amount >= 0),
    target_exam_ids uuid[] not null default '{}',
    banner_message_ar text not null default 'يرجى مراجعة الإدارة المالية لتسوية الرسوم الدراسية المستحقة.',
    banner_message_en text not null default 'Please contact school finance regarding outstanding tuition balance.',
    is_active boolean not null default false,
    updated_by uuid,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    foreign key (institution_id, updated_by)
        references public.users (institution_id, id) on delete set null (updated_by)
);

create index if not exists idx_result_access_policies_updated_by on public.result_access_policies(institution_id, updated_by);

drop trigger if exists trg_result_access_policies_updated_at on public.result_access_policies;
create trigger trg_result_access_policies_updated_at before update on public.result_access_policies
    for each row execute function private.touch_updated_at();

create table if not exists public.student_result_holds (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    student_id uuid not null,
    exam_id uuid,
    hold_status text not null default 'active'
        check (hold_status in ('active', 'exempted', 'released')),
    reason text not null check (char_length(trim(reason)) >= 3),
    created_by uuid not null,
    released_by uuid,
    released_at timestamptz,
    release_reason text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    foreign key (institution_id, student_id)
        references public.students (institution_id, id) on delete cascade,
    foreign key (institution_id, exam_id)
        references public.exams (institution_id, id) on delete cascade,
    foreign key (institution_id, created_by)
        references public.users (institution_id, id) on delete restrict,
    foreign key (institution_id, released_by)
        references public.users (institution_id, id) on delete set null (released_by)
);

create index if not exists idx_result_holds_student on public.student_result_holds(institution_id, student_id, hold_status);
create index if not exists idx_result_holds_exam on public.student_result_holds(institution_id, exam_id);
create index if not exists idx_result_holds_created_by on public.student_result_holds(institution_id, created_by);
create index if not exists idx_result_holds_released_by on public.student_result_holds(institution_id, released_by);

drop trigger if exists trg_student_result_holds_updated_at on public.student_result_holds;
create trigger trg_student_result_holds_updated_at before update on public.student_result_holds
    for each row execute function private.touch_updated_at();

-- ----------------------------------------------------------------------------
-- 3. WhatsApp Business Cloud API Readiness (Official Meta API ONLY)
--    Server-side credentials stored strictly in `private.whatsapp_credentials`!
-- ----------------------------------------------------------------------------
create table if not exists public.whatsapp_institution_configs (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null unique references public.institutions(id) on delete cascade,
    provider_mode text not null default 'disabled'
        check (provider_mode in ('disabled', 'meta_cloud_api', 'mock_testing')),
    phone_number_id text,
    waba_id text,
    display_phone text,
    is_enabled boolean not null default false,
    daily_rate_limit integer not null default 500 check (daily_rate_limit between 1 and 100000),
    updated_by uuid,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    foreign key (institution_id, updated_by)
        references public.users (institution_id, id) on delete set null (updated_by)
);

create index if not exists idx_wa_configs_updated_by on public.whatsapp_institution_configs(institution_id, updated_by);

drop trigger if exists trg_wa_configs_updated_at on public.whatsapp_institution_configs;
create trigger trg_wa_configs_updated_at before update on public.whatsapp_institution_configs
    for each row execute function private.touch_updated_at();

-- Unexposed server-only credentials table (ZERO PostgREST / Flutter visibility!)
create table if not exists private.whatsapp_credentials (
    institution_id uuid primary key references public.institutions(id) on delete cascade,
    access_token_encrypted text not null,
    app_secret_encrypted text,
    webhook_verify_token_hash text not null,
    updated_at timestamptz not null default now()
);

revoke all on table private.whatsapp_credentials from public, anon, authenticated;
grant select, insert, update, delete on table private.whatsapp_credentials to service_role;

create table if not exists public.whatsapp_message_templates (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    template_name text not null,
    language_code text not null default 'ar',
    event_type text not null,
    body_preview text not null,
    meta_approval_status text not null default 'draft'
        check (meta_approval_status in ('draft', 'pending', 'approved', 'rejected')),
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, template_name, language_code)
);

create index if not exists idx_wa_templates_inst on public.whatsapp_message_templates(institution_id, event_type);
drop trigger if exists trg_wa_templates_updated_at on public.whatsapp_message_templates;
create trigger trg_wa_templates_updated_at before update on public.whatsapp_message_templates
    for each row execute function private.touch_updated_at();

create table if not exists public.whatsapp_recipient_consents (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    guardian_id uuid not null,
    phone_e164 text not null,
    is_opted_in boolean not null default false,
    opted_in_at timestamptz,
    opted_out_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (institution_id, guardian_id),
    foreign key (institution_id, guardian_id)
        references public.guardians (institution_id, id) on delete cascade
);

create index if not exists idx_wa_consents_inst on public.whatsapp_recipient_consents(institution_id, is_opted_in);
drop trigger if exists trg_wa_consents_updated_at on public.whatsapp_recipient_consents;
create trigger trg_wa_consents_updated_at before update on public.whatsapp_recipient_consents
    for each row execute function private.touch_updated_at();

create table if not exists public.whatsapp_message_logs (
    id uuid primary key default gen_random_uuid(),
    institution_id uuid not null references public.institutions(id) on delete cascade,
    notification_id uuid,
    template_name text not null,
    recipient_phone_masked text not null,
    provider_mode text not null check (provider_mode in ('meta_cloud_api', 'mock_testing')),
    status text not null default 'queued'
        check (status in ('queued', 'sent', 'delivered', 'read', 'failed', 'mock_logged')),
    meta_message_id text,
    error_message text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    foreign key (institution_id, notification_id)
        references public.notifications (institution_id, id) on delete set null (notification_id)
);

create index if not exists idx_wa_logs_inst_created on public.whatsapp_message_logs(institution_id, created_at desc);
create index if not exists idx_wa_logs_notif on public.whatsapp_message_logs(institution_id, notification_id);
drop trigger if exists trg_wa_logs_updated_at on public.whatsapp_message_logs;
create trigger trg_wa_logs_updated_at before update on public.whatsapp_message_logs
    for each row execute function private.touch_updated_at();
