#!/usr/bin/env python3
"""
SEAS OMR — Isolated PostgreSQL 17 Full Migration, Regression, Rollback/Reapply
and Real Local HTTP-to-PostgreSQL RLS/Workflow Integration Suite.

Zero third-party dependencies (100% Python 3 stdlib using PostgreSQL v3 Wire Protocol).
NEVER connects to live Supabase; runs strictly against an isolated local/CI PostgreSQL 17 instance.

Environment variables (optional; defaults match GitHub Actions postgres:17 service):
  PGHOST     (default: 127.0.0.1)
  PGPORT     (default: 5432)
  PGUSER     (default: postgres)
  PGDATABASE (default: seas_ci_e2e)
"""

import http.server
import json
import os
import re
import socket
import socketserver
import struct
import sys
import threading
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SUPABASE_DIR = REPO_ROOT / 'supabase'

REV5_MIGRATIONS = [
    SUPABASE_DIR / 'migrations' / '20261215000001_init_seas_omr_core_schema.sql',
    SUPABASE_DIR / 'migrations' / '20261216000002_rbac_branding_qbank_portal.sql',
    SUPABASE_DIR / 'migrations' / '20261217000003_rev5_01_drop_anon_and_core_institutional.sql',
    SUPABASE_DIR / 'migrations' / '20261217000004_rev5_02_question_bank_rubrics_and_templates.sql',
    SUPABASE_DIR / 'migrations' / '20261217000005_rev5_03_exams_versions_attempts_tokens_omr.sql',
    SUPABASE_DIR / 'migrations' / '20261217000006_rev5_04_immutability_recompute_and_token_functions.sql',
    SUPABASE_DIR / 'migrations' / '20261217000007_rev5_05_rls_policies_and_storage.sql',
    SUPABASE_DIR / 'migrations' / '20261217000008_rev5_06_covering_composite_fk_indexes.sql',
]
STAGE_A_MIGRATIONS = [
    SUPABASE_DIR / 'migrations' / '20261221000001_stage_a_01_multi_role_rbac_tables_and_seed.sql',
    SUPABASE_DIR / 'migrations' / '20261221000002_stage_a_02_rbac_helpers_anti_escalation_and_rls.sql',
]
PILOT_MIGRATIONS = [
    SUPABASE_DIR / 'migrations' / '20261221000003_pilot_01_school_ops_core_tables.sql',
    SUPABASE_DIR / 'migrations' / '20261221000004_pilot_02_tuition_fees_result_policy_whatsapp.sql',
    SUPABASE_DIR / 'migrations' / '20261221000005_pilot_03_rls_triggers_and_storage.sql',
]
STAGE2_MIGRATIONS = [
    SUPABASE_DIR / 'migrations' / '20261222000001_stage2_01_identity_memberships_and_teachers.sql',
    SUPABASE_DIR / 'migrations' / '20261222000002_stage2_02_timetable_fees_and_qbank_integration.sql',
    SUPABASE_DIR / 'migrations' / '20261222000003_stage2_03_session_tenant_rls_and_functions.sql',
]
STAGE3_MIGRATIONS = [
    SUPABASE_DIR / 'migrations' / '20261223000001_stage3_01_functional_workflows_and_guards.sql',
]
REMEDIATION_MIGRATIONS = [
    SUPABASE_DIR / 'migrations' / '20261224000001_stage3_remediation_01_server_guards.sql',
]
REMEDIATION_ROLLBACK = (
    SUPABASE_DIR / 'migrations_rollback' / 'rollback_stage3_remediation_to_stage3.sql'
)
TRACK1_MIGRATIONS = [
    SUPABASE_DIR / 'migrations' / '20261228000001_stage3_p0_cloud_unblock.sql',
]
TRACK1_ROLLBACK = (
    SUPABASE_DIR / 'migrations_rollback' / 'rollback_p0_cloud_unblock.sql'
)

REV5_TEST = SUPABASE_DIR / 'tests' / 'verify_rev5_direct_api_invariants.sql'
STAGE_A_TEST = SUPABASE_DIR / 'tests' / 'verify_stage_a_rbac_and_isolation.sql'
PILOT_TEST = SUPABASE_DIR / 'tests' / 'verify_pilot_scenarios_1_to_9.sql'
STAGE2_TEST = SUPABASE_DIR / 'tests' / 'verify_stage2_identity_and_integration.sql'
STAGE3_TEST = SUPABASE_DIR / 'tests' / 'verify_stage3_functional_workflows.sql'
REMEDIATION_TEST = SUPABASE_DIR / 'tests' / 'verify_stage3_remediation.sql'
TRACK1_TEST = SUPABASE_DIR / 'tests' / 'verify_track1_p0_cloud_unblock.sql'


class PgError(RuntimeError):
    def __init__(self, message: str, sqlstate: str = ''):
        super().__init__(message)
        self.sqlstate = sqlstate


class PgWireClient:
    """Minimal, zero-dependency PostgreSQL v3 Wire Protocol client (trust auth)."""

    def __init__(self, host: str, port: int, user: str, database: str):
        self.sock = socket.create_connection((host, port), timeout=300)
        params = (
            f"user\x00{user}\x00"
            f"database\x00{database}\x00"
            f"client_encoding\x00UTF8\x00\x00"
        ).encode('utf-8')
        startup = struct.pack('!II', len(params) + 8, 196608) + params
        self.sock.sendall(startup)
        self._drain_until_ready()

    def _recv_exact(self, n: int) -> bytes:
        chunks = []
        rem = n
        while rem > 0:
            b = self.sock.recv(rem)
            if not b:
                raise ConnectionError('Unexpected EOF from PostgreSQL server')
            chunks.append(b)
            rem -= len(b)
        return b''.join(chunks)

    def _read_msg(self):
        mtype = self._recv_exact(1)
        (mlen,) = struct.unpack('!I', self._recv_exact(4))
        body = self._recv_exact(mlen - 4)
        return mtype, body

    @staticmethod
    def _parse_err(body: bytes) -> dict:
        fields = {}
        idx = 0
        while idx < len(body) and body[idx] != 0:
            code = chr(body[idx])
            end = body.index(b'\x00', idx + 1)
            fields[code] = body[idx + 1 : end].decode('utf-8', errors='replace')
            idx = end + 1
        return fields

    def _drain_until_ready(self):
        err = None
        result_sets = []
        cur_cols = None
        cur_rows = []
        while True:
            mtype, body = self._read_msg()
            if mtype == b'R':
                (auth_type,) = struct.unpack('!I', body[:4])
                if auth_type != 0:
                    raise RuntimeError(f'Unsupported PostgreSQL auth type {auth_type}; use trust auth for isolated CI/local DB')
            elif mtype == b'T':
                if cur_cols is not None:
                    result_sets.append((cur_cols, cur_rows))
                (ncols,) = struct.unpack('!H', body[:2])
                cur_cols = []
                cur_rows = []
                pos = 2
                for _ in range(ncols):
                    end = body.index(b'\x00', pos)
                    cur_cols.append(body[pos:end].decode('utf-8', errors='replace'))
                    pos = end + 1 + 18
            elif mtype == b'D':
                (ncols,) = struct.unpack('!H', body[:2])
                pos = 2
                row = []
                for _ in range(ncols):
                    (clen,) = struct.unpack('!i', body[pos : pos + 4])
                    pos += 4
                    if clen == -1:
                        row.append(None)
                    else:
                        row.append(body[pos : pos + clen].decode('utf-8', errors='replace'))
                        pos += clen
                cur_rows.append(row)
            elif mtype == b'C':
                if cur_cols is not None:
                    result_sets.append((cur_cols, cur_rows))
                    cur_cols = None
                    cur_rows = []
            elif mtype == b'E':
                err = self._parse_err(body)
            elif mtype == b'Z':
                if err is not None:
                    msg = (
                        f"PostgreSQL {err.get('S', 'ERROR')} [{err.get('C', '')}]: {err.get('M', '')}"
                        + (f"\nDETAIL: {err['D']}" if 'D' in err else '')
                        + (f"\nHINT: {err['H']}" if 'H' in err else '')
                        + (f"\nWHERE: {err['W']}" if 'W' in err else '')
                    )
                    raise PgError(msg, sqlstate=err.get('C', ''))
                return result_sets

    def execute(self, sql: str):
        payload = sql.encode('utf-8') + b'\x00'
        self.sock.sendall(b'Q' + struct.pack('!I', len(payload) + 4) + payload)
        return self._drain_until_ready()

    def close(self):
        try:
            self.sock.sendall(b'X\x00\x00\x00\x04')
        except Exception:
            pass
        self.sock.close()


SUPABASE_PREREQ_TEMPLATE = """
do $$
begin
    if not exists (select 1 from pg_roles where rolname = 'anon') then
        create role anon nologin noinherit;
    end if;
    if not exists (select 1 from pg_roles where rolname = 'authenticated') then
        create role authenticated nologin noinherit;
    end if;
    if not exists (select 1 from pg_roles where rolname = 'service_role') then
        create role service_role nologin noinherit bypassrls;
    end if;
    if not exists (select 1 from pg_roles where rolname = 'supabase_admin') then
        create role supabase_admin nologin superuser;
    end if;
end $$;

grant anon, authenticated, service_role to postgres;

create schema if not exists extensions;
grant usage on schema extensions to public, anon, authenticated, service_role;
create extension if not exists "pgcrypto" with schema extensions;

alter database __DB_NAME__ set search_path to "$user", public, extensions;
set search_path to "$user", public, extensions;

grant usage on schema public to anon, authenticated, service_role;
alter default privileges in schema public
    grant select, insert, update, delete on tables to anon, authenticated, service_role;
alter default privileges in schema public
    grant usage, select on sequences to anon, authenticated, service_role;

create schema if not exists auth;
grant usage on schema auth to anon, authenticated, service_role;

create table if not exists auth.users (
    id uuid primary key,
    instance_id uuid,
    aud varchar(255),
    role varchar(255),
    email varchar(255),
    encrypted_password varchar(255),
    email_confirmed_at timestamptz,
    created_at timestamptz,
    updated_at timestamptz
);

create or replace function auth.uid()
returns uuid language sql stable as $$
  select nullif(
    coalesce(
      current_setting('request.jwt.claim.sub', true),
      (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
    ), ''
  )::uuid;
$$;

create or replace function auth.role()
returns text language sql stable as $$
  select nullif(
    coalesce(
      current_setting('request.jwt.claim.role', true),
      (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role')
    ), ''
  )::text;
$$;

grant execute on function auth.uid() to public, anon, authenticated, service_role;
grant execute on function auth.role() to public, anon, authenticated, service_role;

create schema if not exists storage;
grant usage on schema storage to anon, authenticated, service_role;

create table if not exists storage.buckets (
    id text primary key,
    name text not null,
    owner uuid,
    public boolean default false,
    file_size_limit bigint,
    allowed_mime_types text[],
    created_at timestamptz default now(),
    updated_at timestamptz default now()
);

create table if not exists storage.objects (
    id uuid primary key default gen_random_uuid(),
    bucket_id text references storage.buckets(id),
    name text,
    owner uuid,
    metadata jsonb,
    created_at timestamptz default now(),
    updated_at timestamptz default now()
);

alter table storage.objects enable row level security;
grant select, insert, update, delete on table storage.buckets to anon, authenticated, service_role;
grant select, insert, update, delete on table storage.objects to anon, authenticated, service_role;

create or replace function storage.foldername(name text)
returns text[] language plpgsql immutable as $$
declare _parts text[];
begin
    select string_to_array(name, '/') into _parts;
    return _parts[1 : array_length(_parts, 1) - 1];
end;
$$;

grant execute on function storage.foldername(text) to public, anon, authenticated, service_role;
"""

SNAPSHOT_SQL = """
select json_build_object(
    'tables', (
        select coalesce(json_agg(row_to_json(t) order by t.schema_name, t.table_name), '[]'::json)
        from (
            select n.nspname as schema_name, c.relname as table_name,
                   c.relrowsecurity as rls_enabled, c.relforcerowsecurity as rls_forced
            from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where c.relkind = 'r' and n.nspname in ('public', 'private')
        ) t
    ),
    'columns', (
        select coalesce(json_agg(row_to_json(col) order by col.schema_name, col.table_name, col.column_name), '[]'::json)
        from (
            select n.nspname as schema_name, c.relname as table_name, a.attname as column_name,
                   pg_catalog.format_type(a.atttypid, a.atttypmod) as data_type,
                   a.attnotnull as not_null, pg_get_expr(d.adbin, d.adrelid) as column_default
            from pg_attribute a
            join pg_class c on c.oid = a.attrelid
            join pg_namespace n on n.oid = c.relnamespace
            left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
            where c.relkind = 'r' and n.nspname in ('public', 'private')
              and a.attnum > 0 and not a.attisdropped
        ) col
    ),
    'constraints', (
        select coalesce(json_agg(row_to_json(con) order by con.schema_name, con.table_name, con.conname), '[]'::json)
        from (
            select n.nspname as schema_name, c.relname as table_name, k.conname, k.contype,
                   pg_get_constraintdef(k.oid, true) as condef
            from pg_constraint k
            join pg_class c on c.oid = k.conrelid
            join pg_namespace n on n.oid = c.relnamespace
            where n.nspname in ('public', 'private')
        ) con
    ),
    'indexes', (
        select coalesce(json_agg(row_to_json(idx) order by idx.schemaname, idx.tablename, idx.indexname), '[]'::json)
        from (
            select schemaname, tablename, indexname, indexdef
            from pg_indexes where schemaname in ('public', 'private')
        ) idx
    ),
    'functions', (
        select coalesce(json_agg(row_to_json(fn) order by fn.schema_name, fn.proname, fn.identity_args), '[]'::json)
        from (
            select n.nspname as schema_name, p.proname,
                   pg_get_function_identity_arguments(p.oid) as identity_args,
                   pg_get_function_result(p.oid) as result_type, l.lanname as language,
                   p.prosecdef as security_definer, p.provolatile as volatility, p.proconfig as config,
                   regexp_replace(trim(p.prosrc), '\\s+', ' ', 'g') as normalized_body,
                   has_function_privilege('public', p.oid, 'EXECUTE') as exec_public,
                   has_function_privilege('anon', p.oid, 'EXECUTE') as exec_anon,
                   has_function_privilege('authenticated', p.oid, 'EXECUTE') as exec_authenticated,
                   has_function_privilege('service_role', p.oid, 'EXECUTE') as exec_service_role
            from pg_proc p
            join pg_namespace n on n.oid = p.pronamespace
            join pg_language l on l.oid = p.prolang
            where n.nspname in ('public', 'private')
        ) fn
    ),
    'policies', (
        select coalesce(json_agg(row_to_json(pol) order by pol.schemaname, pol.tablename, pol.policyname), '[]'::json)
        from (
            select schemaname, tablename, policyname, permissive, roles::text as roles, cmd, qual, with_check
            from pg_policies
            where schemaname = 'public' or (schemaname = 'storage' and tablename = 'objects')
        ) pol
    ),
    'triggers', (
        select coalesce(json_agg(row_to_json(trg) order by trg.schema_name, trg.table_name, trg.tgname), '[]'::json)
        from (
            select n.nspname as schema_name, c.relname as table_name, t.tgname,
                   pg_get_triggerdef(t.oid, true) as tgdef
            from pg_trigger t
            join pg_class c on c.oid = t.tgrelid
            join pg_namespace n on n.oid = c.relnamespace
            where not t.tgisinternal and n.nspname in ('public', 'private', 'storage')
        ) trg
    )
)::text;
"""


def sql_lit(val) -> str:
    if val is None:
        return 'NULL'
    if isinstance(val, bool):
        return 'TRUE' if val else 'FALSE'
    if isinstance(val, (int, float)):
        return str(val)
    if isinstance(val, (dict, list)):
        s = json.dumps(val, ensure_ascii=False).replace("'", "''")
        return f"'{s}'::jsonb"
    s = str(val).replace("'", "''")
    return f"'{s}'"


def diff_snapshots(expected: dict, actual: dict) -> dict:
    diffs = {}
    for k in expected.keys():
        if expected[k] != actual.get(k):
            diffs[k] = {
                'expected_count': len(expected[k]),
                'actual_count': len(actual.get(k, [])),
            }
    return diffs


def run_http_pg_integration(host: str, port: int, user: str, db: str):
    """Spins up a real localhost HTTP gateway backed directly by PostgreSQL 17 with RLS."""
    print('=== Phase 2: Real Local HTTP-to-PostgreSQL 17 RLS & Workflow Tests ===', flush=True)

    def exec_pg(sql: str):
        c = PgWireClient(host, port, user, db)
        try:
            return c.execute(sql)
        finally:
            c.close()

    # Seed isolated 2-institution fixture in committed state (dropped with DB at end / re-run)
    inst_a = '55550001-0000-4000-8000-000000000001'
    inst_b = '55550002-0000-4000-8000-000000000002'
    owner_a = '55550010-0000-4000-8000-000000000010'
    owner_b = '55550011-0000-4000-8000-000000000011'
    teach_a = '55550012-0000-4000-8000-000000000012'
    stu_u_a = '55550013-0000-4000-8000-000000000013'
    grd_u_a = '55550014-0000-4000-8000-000000000014'
    year_a = '55550020-0000-4000-8000-000000000020'
    term_a = '55550021-0000-4000-8000-000000000021'
    unit_a = '55550022-0000-4000-8000-000000000022'
    subj_a = '55550023-0000-4000-8000-000000000023'
    stu_a = '55550030-0000-4000-8000-000000000030'
    stu_b = '55550031-0000-4000-8000-000000000031'
    grd_a = '55550032-0000-4000-8000-000000000032'
    cat_a = '55550040-0000-4000-8000-000000000040'
    acct_a = '55550041-0000-4000-8000-000000000041'
    pay_a = '55550042-0000-4000-8000-000000000042'
    qb_a = '55550050-0000-4000-8000-000000000050'
    q1_a = '55550051-0000-4000-8000-000000000051'
    q2_a = '55550052-0000-4000-8000-000000000052'
    exam_a = '55550060-0000-4000-8000-000000000060'

    exec_pg(f"""
    begin;
    insert into public.institutions (id, code, name, is_active) values
        ('{inst_a}', 'http-a', 'HTTP School A', true),
        ('{inst_b}', 'http-b', 'HTTP School B', true);
    insert into auth.users (id, email) values
        ('{owner_a}', 'http-own-a@seas.test'),
        ('{owner_b}', 'http-own-b@seas.test'),
        ('{teach_a}', 'http-tea-a@seas.test'),
        ('{stu_u_a}', 'http-stu-a@seas.test'),
        ('{grd_u_a}', 'http-grd-a@seas.test');
    insert into public.users (id, institution_id, user_scope, full_name, email_or_username, role, is_active) values
        ('{owner_a}', '{inst_a}', 'institution', 'Owner A (Multi)', 'http-own-a@seas.test', 'institution_owner', true),
        ('{owner_b}', '{inst_b}', 'institution', 'Owner B', 'http-own-b@seas.test', 'institution_owner', true),
        ('{teach_a}', '{inst_a}', 'institution', 'Teacher A', 'http-tea-a@seas.test', 'teacher', true),
        ('{stu_u_a}', '{inst_a}', 'institution', 'Student A', 'http-stu-a@seas.test', 'student', true),
        ('{grd_u_a}', '{inst_a}', 'institution', 'Guardian A', 'http-grd-a@seas.test', 'guardian', true);
    insert into public.institution_memberships (user_id, institution_id, membership_status, is_default) values
        ('{owner_a}', '{inst_a}', 'active', true),
        ('{owner_a}', '{inst_b}', 'active', false),
        ('{owner_b}', '{inst_b}', 'active', true),
        ('{teach_a}', '{inst_a}', 'active', true),
        ('{stu_u_a}', '{inst_a}', 'active', true),
        ('{grd_u_a}', '{inst_a}', 'active', true)
    on conflict (user_id, institution_id) do nothing;
    insert into public.user_roles (user_id, role_code, role_scope, institution_id, is_active) values
        ('{owner_a}', 'institution_owner', 'institution', '{inst_a}', true),
        ('{owner_a}', 'institution_owner', 'institution', '{inst_b}', true),
        ('{owner_b}', 'institution_owner', 'institution', '{inst_b}', true),
        ('{teach_a}', 'teacher', 'institution', '{inst_a}', true),
        ('{stu_u_a}', 'student', 'institution', '{inst_a}', true),
        ('{grd_u_a}', 'guardian', 'institution', '{inst_a}', true);
    insert into public.user_session_contexts (user_id, session_key_hash, active_institution_id, platform) values
        ('{owner_a}', encode(extensions.digest('sess-a', 'sha256'), 'hex'), '{inst_a}', 'windows'),
        ('{owner_a}', encode(extensions.digest('sess-b', 'sha256'), 'hex'), '{inst_b}', 'android'),
        ('{owner_b}', encode(extensions.digest('sess-xb', 'sha256'), 'hex'), '{inst_b}', 'windows'),
        ('{teach_a}', encode(extensions.digest('sess-t', 'sha256'), 'hex'), '{inst_a}', 'android'),
        ('{stu_u_a}', encode(extensions.digest('sess-s', 'sha256'), 'hex'), '{inst_a}', 'android'),
        ('{grd_u_a}', encode(extensions.digest('sess-g', 'sha256'), 'hex'), '{inst_a}', 'android');

    insert into public.academic_years (id, institution_id, name, start_date, end_date, is_current)
        values ('{year_a}', '{inst_a}', '2026-2027', '2026-09-01', '2027-06-30', true);
    insert into public.terms (id, institution_id, academic_year_id, name, term_order, is_current)
        values ('{term_a}', '{inst_a}', '{year_a}', 'Term 1', 1, true);
    insert into public.academic_units (id, institution_id, academic_year_id, name, unit_level)
        values ('{unit_a}', '{inst_a}', '{year_a}', '10-A', 'section');
    insert into public.subjects (id, institution_id, code, name)
        values ('{subj_a}', '{inst_a}', 'PHY10', 'Physics');

    insert into public.students (id, institution_id, academic_year_id, academic_unit_id, user_id, academic_number, seating_number, full_name) values
        ('{stu_a}', '{inst_a}', '{year_a}', '{unit_a}', '{stu_u_a}', '2026501', 'S-501', 'Student Alpha'),
        ('{stu_b}', '{inst_b}', null, null, null, '2026502', 'S-502', 'Student Beta');
    insert into public.guardians (id, institution_id, user_id, full_name)
        values ('{grd_a}', '{inst_a}', '{grd_u_a}', 'Guardian Alpha');
    insert into public.student_guardians (institution_id, student_id, guardian_id, relationship_type, can_view_results, can_view_schedule, can_receive_announcements)
        values ('{inst_a}', '{stu_a}', '{grd_a}', 'father', false, true, true);

    insert into public.student_notes (institution_id, student_id, author_user_id, note_type, privacy_level, title, body) values
        ('{inst_a}', '{stu_a}', '{teach_a}', 'behavioral', 'staff_only', 'Private Staff Note', 'Secret'),
        ('{inst_a}', '{stu_a}', '{owner_a}', 'general', 'admin_only', 'Private Admin Note', 'Top Secret'),
        ('{inst_a}', '{stu_a}', '{teach_a}', 'educational', 'student_and_guardian', 'Public Encouragement', 'Great job');

    insert into public.fee_categories (id, institution_id, code, name_ar, name_en, default_amount, currency_code)
        values ('{cat_a}', '{inst_a}', 'HTTP-REG', 'تسجيل', 'Reg', 100.00, 'USD');
    insert into public.question_banks (id, institution_id, subject_id, name, owner_teacher_id)
        values ('{qb_a}', '{inst_a}', '{subj_a}', 'Physics Bank', '{teach_a}');
    insert into public.questions (id, institution_id, question_bank_id, subject_id, author_teacher_id, question_type, question_text, correct_answer, max_marks, approval_status) values
        ('{q1_a}', '{inst_a}', '{qb_a}', '{subj_a}', '{teach_a}', 'MCQ', 'Q1', '1', 5.0, 'approved'),
        ('{q2_a}', '{inst_a}', '{qb_a}', '{subj_a}', '{teach_a}', 'TRUE_FALSE', 'Q2', 'T', 5.0, 'approved');
    insert into public.exams (id, institution_id, academic_year_id, term_id, subject_id, created_by, title, subject_name, question_count, total_marks, answer_key, status)
        values ('{exam_a}', '{inst_a}', '{year_a}', '{term_a}', '{subj_a}', '{teach_a}', 'Unpublished Exam', 'Physics', 2, 10.0, '{{}}'::jsonb, 'draft');
    insert into public.student_exam_results (institution_id, exam_id, student_id, scoring_policy_used, approved_attempts_count, official_score, official_total_marks, official_percentage)
        values ('{inst_a}', '{exam_a}', '{stu_a}', 'HIGHEST_APPROVED', 1, 9.0, 10.0, 90.0);
    commit;
    """)

    state = {'fail_next_charges_503': True}
    ident_re = re.compile(r'^[a-z_][a-z0-9_]*$')

    class LocalSupabaseHandler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format, *args):
            pass

        def _send_json(self, code: int, obj):
            data = json.dumps(obj, ensure_ascii=False).encode('utf-8')
            self.send_response(code)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def _ctx_prefix(self) -> tuple[str, str, str, str]:
            auth = self.headers.get('Authorization', '')
            uid = auth.replace('Bearer ', '').strip()
            sess_key = self.headers.get('x-seas-session-id', '')
            inst_hdr = self.headers.get('x-seas-institution-id', '')
            hdr_json = json.dumps({
                'x-seas-session-id': sess_key,
                'x-seas-institution-id': inst_hdr,
            }).replace("'", "''")
            claims_json = json.dumps({'sub': uid, 'role': 'authenticated'}).replace("'", "''")
            prefix = (
                "begin;\n"
                "set local role authenticated;\n"
                f"select set_config('request.jwt.claims', '{claims_json}', true);\n"
                f"select set_config('request.headers', '{hdr_json}', true);\n"
            )
            return uid, sess_key, inst_hdr, prefix

        def do_GET(self):
            parsed = urllib.parse.urlparse(self.path)
            if not parsed.path.startswith('/rest/v1/'):
                return self._send_json(404, {'error': 'NOT_FOUND'})
            table = parsed.path.split('/rest/v1/')[1]
            if not ident_re.match(table):
                return self._send_json(400, {'error': 'INVALID_TABLE'})
            _, _, _, prefix = self._ctx_prefix()
            qs = urllib.parse.parse_qs(parsed.query)
            where = []
            if 'updated_at_gt' in qs:
                where.append(f"updated_at > {sql_lit(qs['updated_at_gt'][0])}::timestamptz")
            where_sql = f"where {' and '.join(where)}" if where else ''
            sql = (
                prefix
                + f"select coalesce(json_agg(row_to_json(t)), '[]'::json)::text from (select * from public.{table} {where_sql}) t;\n"
                + "commit;"
            )
            try:
                rsets = exec_pg(sql)
                rows = json.loads(rsets[-1][1][0][0])
                return self._send_json(200, rows)
            except PgError as e:
                code = 403 if e.sqlstate == '42501' else 400
                return self._send_json(code, {'code': e.sqlstate, 'error': str(e)})

        def do_POST(self):
            length = int(self.headers.get('Content-Length', '0'))
            body_raw = self.rfile.read(length).decode('utf-8') if length > 0 else '{}'
            payload = json.loads(body_raw)
            parsed = urllib.parse.urlparse(self.path)
            uid, _, inst_hdr, prefix = self._ctx_prefix()

            if parsed.path.startswith('/rest/v1/'):
                table = parsed.path.split('/rest/v1/')[1]
                if not ident_re.match(table):
                    return self._send_json(400, {'error': 'INVALID_TABLE'})
                if table == 'student_fee_charges' and state['fail_next_charges_503']:
                    state['fail_next_charges_503'] = False
                    return self._send_json(503, {'error': 'SIMULATED_TRANSIENT_503'})
                rows = payload if isinstance(payload, list) else [payload]
                stmts = [prefix]
                for row in rows:
                    cols = list(row.keys())
                    for col in cols:
                        if not ident_re.match(col):
                            return self._send_json(400, {'error': f'INVALID_COL:{col}'})
                    col_list = ', '.join(cols)
                    val_list = ', '.join(sql_lit(row[c]) for c in cols)
                    upd = ', '.join(f"{c} = excluded.{c}" for c in cols if c != 'id')
                    stmts.append(
                        f"insert into public.{table} ({col_list}) values ({val_list}) "
                        f"on conflict (id) do update set {upd};"
                    )
                stmts.append('commit;')
                try:
                    exec_pg('\n'.join(stmts))
                    return self._send_json(201, {'inserted': len(rows)})
                except PgError as e:
                    code = 403 if e.sqlstate == '42501' else (409 if e.sqlstate == '23505' else 400)
                    return self._send_json(code, {'code': e.sqlstate, 'error': str(e)})

            if parsed.path == '/functions/v1/tuition-reverse-payment':
                target_inst = payload.get('institution_id') or inst_hdr
                try:
                    rsets = exec_pg(
                        prefix
                        + f"select (private.current_user_institution_id() = {sql_lit(target_inst)}::uuid and private.current_user_has_permission('fees.payments.approve'))::text;\n"
                        + "commit;"
                    )
                    allowed = rsets[-1][1][0][0] in ('t', 'true')
                except PgError as e:
                    return self._send_json(403, {'error': str(e)})
                if not allowed:
                    return self._send_json(403, {'error': 'FORBIDDEN: Missing fees.payments.approve or tenant mismatch'})
                try:
                    rsets = exec_pg(
                        f"select private.reverse_tuition_payment_atomic("
                        f"{sql_lit(target_inst)}::uuid, {sql_lit(payload['payment_id'])}::uuid, "
                        f"{sql_lit(uid)}::uuid, {sql_lit(payload['reason'])})::text;"
                    )
                    return self._send_json(200, json.loads(rsets[-1][1][0][0]))
                except PgError as e:
                    code = 400 if e.sqlstate in ('23514', '22023', '23503') else 500
                    return self._send_json(code, {'code': e.sqlstate, 'error': str(e)})

            if parsed.path == '/functions/v1/exam-create-version':
                target_inst = payload.get('institution_id') or inst_hdr
                q_arr = 'ARRAY[' + ','.join(f"{sql_lit(q)}::uuid" for q in payload['question_ids']) + ']::uuid[]'
                try:
                    rsets = exec_pg(
                        f"select private.create_locked_exam_version("
                        f"{sql_lit(target_inst)}::uuid, {sql_lit(payload['exam_id'])}::uuid, "
                        f"{sql_lit(payload['version_code'])}, {q_arr}, {sql_lit(uid)}::uuid)::text;"
                    )
                    return self._send_json(201, json.loads(rsets[-1][1][0][0]))
                except PgError as e:
                    return self._send_json(400, {'code': e.sqlstate, 'error': str(e)})

            if parsed.path == '/functions/v1/verify-exam-snapshot':
                target_inst = payload.get('institution_id') or inst_hdr
                try:
                    rsets = exec_pg(
                        f"select private.verify_exam_version_snapshot("
                        f"{sql_lit(target_inst)}::uuid, {sql_lit(payload['exam_version_id'])}::uuid)::text;"
                    )
                    return self._send_json(200, json.loads(rsets[-1][1][0][0]))
                except PgError as e:
                    return self._send_json(400, {'code': e.sqlstate, 'error': str(e)})

            return self._send_json(404, {'error': 'UNKNOWN_ROUTE'})

        def do_PATCH(self):
            length = int(self.headers.get('Content-Length', '0'))
            body = json.loads(self.rfile.read(length).decode('utf-8')) if length > 0 else {}
            parsed = urllib.parse.urlparse(self.path)
            if not parsed.path.startswith('/rest/v1/'):
                return self._send_json(404, {'error': 'NOT_FOUND'})
            table = parsed.path.split('/rest/v1/')[1]
            _, _, _, prefix = self._ctx_prefix()
            qs = urllib.parse.parse_qs(parsed.query)
            set_sql = ', '.join(f"{k} = {sql_lit(v)}" for k, v in body.items())
            where_sql = ' and '.join(f"{k} = {sql_lit(v[0])}" for k, v in qs.items())
            try:
                rsets = exec_pg(
                    prefix
                    + f"with u as (update public.{table} set {set_sql} where {where_sql} returning 1) select count(*)::text from u;\ncommit;"
                )
                cnt = int(rsets[-1][1][0][0])
                return self._send_json(200, {'updated_count': cnt})
            except PgError as e:
                code = 403 if e.sqlstate == '42501' else 400
                return self._send_json(code, {'code': e.sqlstate, 'error': str(e)})

    class ReusableServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
        daemon_threads = True

    srv = ReusableServer(('127.0.0.1', 0), LocalSupabaseHandler)
    http_port = srv.server_address[1]
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()

    def req(method: str, path: str, token: str, session_id: str, inst_id: str, body=None):
        url = f'http://127.0.0.1:{http_port}{path}'
        data = json.dumps(body).encode('utf-8') if body is not None else None
        r = urllib.request.Request(
            url,
            data=data,
            method=method,
            headers={
                'Authorization': f'Bearer {token}',
                'x-seas-session-id': session_id,
                'x-seas-institution-id': inst_id,
                'Content-Type': 'application/json',
            },
        )
        try:
            with urllib.request.urlopen(r, timeout=15) as resp:
                return resp.status, json.loads(resp.read().decode('utf-8'))
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read().decode('utf-8'))

    try:
        # HTTP_01: Multi-institution session switch isolation
        st_a, rows_a = req('GET', '/rest/v1/students', owner_a, 'sess-a', inst_a)
        assert st_a == 200 and len(rows_a) == 1 and rows_a[0]['id'] == stu_a, f'HTTP_01a failed: {st_a} {rows_a}'
        st_b, rows_b = req('GET', '/rest/v1/students', owner_a, 'sess-b', inst_b)
        assert st_b == 200 and len(rows_b) == 1 and rows_b[0]['id'] == stu_b, f'HTTP_01b failed: {st_b} {rows_b}'
        print('  [PASS] HTTP_01: 2-tenant RLS & multi-institution session switch isolation', flush=True)

        # HTTP_02: 50-row fee charge push + transient 503 retry + idempotent re-send + cross-tenant 403
        st_ac, _ = req('POST', '/rest/v1/student_fee_accounts', owner_a, 'sess-a', inst_a, {
            'id': acct_a, 'institution_id': inst_a, 'student_id': stu_a,
            'academic_year_id': year_a, 'currency_code': 'USD',
        })
        assert st_ac == 201, f'HTTP_02a account push failed: {st_ac}'
        charges = [
            {
                'id': f'55550100-0000-4000-8000-{i:012d}',
                'institution_id': inst_a, 'account_id': acct_a, 'student_id': stu_a,
                'fee_category_id': cat_a, 'description': f'Tuition #{i}',
                'gross_amount': 10.0, 'discount_amount': 0.0,
                'idempotency_key': f'http-batch:{i}', 'target_scope': 'all', 'target_academic_unit_id': None,
            }
            for i in range(1, 51)
        ]
        # 1st attempt hits simulated transient 503
        st_503, _ = req('POST', '/rest/v1/student_fee_charges', owner_a, 'sess-a', inst_a, charges)
        assert st_503 == 503, f'HTTP_02b expected 503, got {st_503}'
        # 2nd attempt (retry) succeeds 201
        st_ok, _ = req('POST', '/rest/v1/student_fee_charges', owner_a, 'sess-a', inst_a, charges)
        assert st_ok == 201, f'HTTP_02c retry failed: {st_ok}'
        # 3rd attempt (idempotent re-send) creates 0 duplicates
        st_idem, _ = req('POST', '/rest/v1/student_fee_charges', owner_a, 'sess-a', inst_a, charges)
        assert st_idem == 201
        cnt_rows = exec_pg(f"select count(*) from public.student_fee_charges where institution_id = '{inst_a}';")
        assert int(cnt_rows[-1][1][0][0]) == 50, f'HTTP_02d expected 50 rows, got {cnt_rows}'
        # Cross-tenant Inst B owner attempting to push charge into Inst A -> 403!
        st_x, _ = req('POST', '/rest/v1/student_fee_charges', owner_b, 'sess-xb', inst_b, [charges[0]])
        assert st_x == 403, f'HTTP_02e cross-tenant push expected 403, got {st_x}'
        print('  [PASS] HTTP_02: 50-row fee charge HTTP push, 503 retry, idempotency & cross-tenant 403', flush=True)

        # HTTP_03: Server-authoritative payment reversal (unauth 403, cross-tenant 403, auth 200, double-reversal 400)
        exec_pg(f"""
            insert into public.student_fee_payments (
                id, institution_id, account_id, student_id, amount, currency_code,
                payment_method, payment_status, receipt_number, recorded_by, verified_by, verified_at
            ) values (
                '{pay_a}', '{inst_a}', '{acct_a}', '{stu_a}', 100.00, 'USD',
                'cash', 'verified', 'HTTP-REC-1', '{owner_a}', '{owner_a}', now()
            );
            select private.recalculate_student_fee_account('{acct_a}');
        """)
        st_t, _ = req('POST', '/functions/v1/tuition-reverse-payment', teach_a, 'sess-t', inst_a, {
            'institution_id': inst_a, 'payment_id': pay_a, 'reason': 'unauthorized teacher',
        })
        assert st_t == 403, f'HTTP_03a teacher expected 403, got {st_t}'
        st_xt, _ = req('POST', '/functions/v1/tuition-reverse-payment', owner_b, 'sess-xb', inst_b, {
            'institution_id': inst_a, 'payment_id': pay_a, 'reason': 'cross tenant',
        })
        assert st_xt == 403, f'HTTP_03b cross-tenant expected 403, got {st_xt}'
        st_rev1, rev1 = req('POST', '/functions/v1/tuition-reverse-payment', owner_a, 'sess-a', inst_a, {
            'institution_id': inst_a, 'payment_id': pay_a, 'reason': 'verified mistake',
        })
        assert st_rev1 == 200, f'HTTP_03c authorized reversal failed: {st_rev1} {rev1}'
        st_rev2, rev2 = req('POST', '/functions/v1/tuition-reverse-payment', owner_a, 'sess-a', inst_a, {
            'institution_id': inst_a, 'payment_id': pay_a, 'reason': 'double reversal',
        })
        assert st_rev2 == 400, f'HTTP_03d double reversal expected 400, got {st_rev2} {rev2}'
        print('  [PASS] HTTP_03: Tuition reversal HTTP auth/cross-tenant 403, 1st 200 & double-reversal 400', flush=True)

        # HTTP_04: Locked Exam Version Snapshot creation + SHA-256 verification + tamper block
        st_ver, ver_body = req('POST', '/functions/v1/exam-create-version', owner_a, 'sess-a', inst_a, {
            'institution_id': inst_a, 'exam_id': exam_a, 'version_code': 'A',
            'question_ids': [q1_a, q2_a],
        })
        assert st_ver == 201 and ver_body.get('exam_version_id'), f'HTTP_04a failed: {st_ver} {ver_body}'
        ver_id = ver_body['exam_version_id']
        st_chk, chk_body = req('POST', '/functions/v1/verify-exam-snapshot', owner_a, 'sess-a', inst_a, {
            'institution_id': inst_a, 'exam_version_id': ver_id,
        })
        assert st_chk == 200 and chk_body.get('valid') is True and chk_body.get('checked') == 2
        st_tamp, tamp_body = req(
            'PATCH', f'/rest/v1/exam_version_questions?exam_version_id={ver_id}',
            owner_a, 'sess-a', inst_a, {'question_text_snapshot': 'HACKED'},
        )
        assert st_tamp in (400, 403) or tamp_body.get('updated_count') == 0, (
            f'HTTP_04c locked snapshot tamper must be blocked or affect 0 rows, got {st_tamp} {tamp_body}'
        )
        st_chk2, chk_body2 = req('POST', '/functions/v1/verify-exam-snapshot', owner_a, 'sess-a', inst_a, {
            'institution_id': inst_a, 'exam_version_id': ver_id,
        })
        assert st_chk2 == 200 and chk_body2.get('valid') is True, f'HTTP_04d snapshot compromised: {chk_body2}'
        print('  [PASS] HTTP_04: Locked exam version HTTP creation, SHA-256 verify & tamper block', flush=True)

        # HTTP_05: Student/Guardian RLS (can_view_results=false, unpublished exam, private notes)
        st_gr, gr_rows = req('GET', '/rest/v1/student_exam_results', grd_u_a, 'sess-g', inst_a)
        assert st_gr == 200 and gr_rows == [], f'HTTP_05a guardian can_view_results=false leaked: {gr_rows}'
        st_sr, sr_rows = req('GET', '/rest/v1/student_exam_results', stu_u_a, 'sess-s', inst_a)
        assert st_sr == 200 and sr_rows == [], f'HTTP_05b unpublished exam leaked to student: {sr_rows}'
        st_gn, gn_rows = req('GET', '/rest/v1/student_notes', grd_u_a, 'sess-g', inst_a)
        assert st_gn == 200 and len(gn_rows) == 1 and gn_rows[0]['privacy_level'] == 'student_and_guardian', (
            f'HTTP_05c private notes leaked to guardian: {gn_rows}'
        )
        st_sn, sn_rows = req('GET', '/rest/v1/student_notes', stu_u_a, 'sess-s', inst_a)
        assert st_sn == 200 and len(sn_rows) == 1 and sn_rows[0]['privacy_level'] == 'student_and_guardian', (
            f'HTTP_05d private notes leaked to student: {sn_rows}'
        )
        print('  [PASS] HTTP_05: Student/Guardian RLS (can_view_results=false, draft exam & private notes)', flush=True)

        # HTTP_06: Multi-device convergence over HTTP (Device 1 POST -> Device 2 watermark GET)
        stu_new = '55550039-0000-4000-8000-000000000039'
        st_d1, _ = req('POST', '/rest/v1/students', owner_a, 'sess-a', inst_a, {
            'id': stu_new, 'institution_id': inst_a, 'academic_year_id': year_a,
            'academic_unit_id': unit_a, 'academic_number': '2026599', 'full_name': 'Device 1 Student',
        })
        assert st_d1 == 201, f'HTTP_06a Device 1 push failed: {st_d1}'
        st_d2, d2_rows = req(
            'GET', '/rest/v1/students?updated_at_gt=1970-01-01T00:00:00Z',
            owner_a, 'sess-a', inst_a,
        )
        assert st_d2 == 200 and any(r['id'] == stu_new for r in d2_rows), f'HTTP_06b Device 2 pull missed student: {d2_rows}'
        print('  [PASS] HTTP_06: Two-device HTTP push & incremental watermark pull convergence', flush=True)
    finally:
        srv.shutdown()
        srv.server_close()


def main():
    host = os.environ.get('PGHOST', '127.0.0.1')
    port = int(os.environ.get('PGPORT', '5432'))
    user = os.environ.get('PGUSER', 'postgres')
    db = os.environ.get('PGDATABASE', 'seas_ci_e2e')

    def ex(sql: str, database: str = db):
        c = PgWireClient(host, port, user, database)
        try:
            return c.execute(sql)
        finally:
            c.close()

    def exf(path: Path):
        return ex(path.read_text(encoding='utf-8'))

    def snap() -> dict:
        r = ex(SNAPSHOT_SQL)
        return json.loads(r[-1][1][0][0])

    print(f'=== SEAS OMR PostgreSQL 17 Full E2E Suite ({host}:{port}/{db}) ===', flush=True)
    ex(f'drop database if exists {db} with (force);', database='postgres')
    ex(f'create database {db} with strategy = file_copy;', database='postgres')
    ex(SUPABASE_PREREQ_TEMPLATE.replace('__DB_NAME__', db))

    # 1. Apply Rev 5 (8) + verify baseline
    for m in REV5_MIGRATIONS:
        exf(m)
    exf(REV5_TEST)
    print('  [PASS] Rev 5 migrations (8) + direct API invariants (10/10)', flush=True)

    # 2. Apply Stage A (2) + Pilot (3) + Stage 2 (3) + Stage 3 (1)
    for m in STAGE_A_MIGRATIONS + PILOT_MIGRATIONS + STAGE2_MIGRATIONS + STAGE3_MIGRATIONS:
        exf(m)
    s3_baseline = snap()

    # 3. Apply Remediation (1) + run full regression stack (Stage A..Remediation)
    for m in REMEDIATION_MIGRATIONS:
        exf(m)
    rem_first = snap()
    print(f"  Applied all 18 migrations: tables={len(rem_first['tables'])}, functions={len(rem_first['functions'])}, policies={len(rem_first['policies'])}", flush=True)

    exf(STAGE_A_TEST)
    print('  [PASS] Stage A regression (12/12)', flush=True)
    exf(PILOT_TEST)
    print('  [PASS] Pilot scenarios 1..9 regression', flush=True)
    exf(STAGE2_TEST)
    print('  [PASS] Stage 2 identity & integration regression', flush=True)
    exf(STAGE3_TEST)
    print('  [PASS] Stage 3 functional workflows suite', flush=True)
    exf(REMEDIATION_TEST)
    print('  [PASS] Stage 3 remediation suite (R_01..R_03)', flush=True)

    # 4. Rollback -> 0 diffs vs Stage 3 baseline
    exf(REMEDIATION_ROLLBACK)
    after_rb = snap()
    rb_diffs = diff_snapshots(s3_baseline, after_rb)
    if rb_diffs:
        raise RuntimeError(f'Rollback schema mismatch vs Stage 3 baseline: {json.dumps(rb_diffs)}')
    print('  [PASS] Rollback to Stage 3 baseline: 0 schema diffs', flush=True)

    # 5. Reapply -> 0 diffs vs 1st apply + re-run Remediation suite
    for m in REMEDIATION_MIGRATIONS:
        exf(m)
    rem_second = snap()
    reapply_diffs = diff_snapshots(rem_first, rem_second)
    if reapply_diffs:
        raise RuntimeError(f'Reapply schema mismatch: {json.dumps(reapply_diffs)}')
    print('  [PASS] Reapply remediation migration: 0 schema diffs', flush=True)
    exf(REMEDIATION_TEST)
    print('  [PASS] Post-reapply remediation suite (R_01..R_03)', flush=True)

    # 5b. Apply Track 1 P0 Cloud Unblock Migration -> Run Suite -> Rollback (0 diffs) -> Reapply (0 diffs)
    for m in TRACK1_MIGRATIONS:
        exf(m)
    t1_first = snap()
    print(f"  Applied Track 1 migration (19 total): tables={len(t1_first['tables'])}, functions={len(t1_first['functions'])}, policies={len(t1_first['policies'])}", flush=True)

    exf(STAGE_A_TEST)
    print('  [PASS] Stage A regression after Track 1 (12/12)', flush=True)
    exf(PILOT_TEST)
    print('  [PASS] Pilot regression after Track 1', flush=True)
    exf(TRACK1_TEST)
    print('  [PASS] Track 1 P0 Cloud Unblock suite (T1_01..T1_04)', flush=True)

    exf(TRACK1_ROLLBACK)
    after_t1_rb = snap()
    t1_rb_diffs = diff_snapshots(rem_second, after_t1_rb)
    if t1_rb_diffs:
        raise RuntimeError(f'Track 1 Rollback schema mismatch vs Remediation baseline: {json.dumps(t1_rb_diffs)}')
    print('  [PASS] Rollback Track 1 -> Remediation baseline: 0 schema diffs', flush=True)

    for m in TRACK1_MIGRATIONS:
        exf(m)
    t1_second = snap()
    t1_reapply_diffs = diff_snapshots(t1_first, t1_second)
    if t1_reapply_diffs:
        raise RuntimeError(f'Track 1 Reapply schema mismatch: {json.dumps(t1_reapply_diffs)}')
    print('  [PASS] Reapply Track 1 migration: 0 schema diffs', flush=True)
    exf(TRACK1_TEST)
    print('  [PASS] Post-reapply Track 1 suite (T1_01..T1_04)', flush=True)

    # 6. Real Local HTTP-to-PostgreSQL RLS & Workflow Tests
    run_http_pg_integration(host, port, user, db)

    print('=== ALL POSTGRESQL 17 + LOCAL HTTP INTEGRATION CHECKS PASSED ===', flush=True)


if __name__ == '__main__':
    try:
        main()
    except Exception:
        import traceback
        traceback.print_exc(file=sys.stdout)
        sys.stdout.flush()
        sys.exit(1)
