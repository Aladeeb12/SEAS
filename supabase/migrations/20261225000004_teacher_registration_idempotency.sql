-- SEAS OMR — Idempotent teacher registration requests.
-- A client must reuse the same key when retrying the same create operation.
-- This is additive and preserves every existing teacher profile.
alter table public.teacher_profiles
    add column if not exists client_request_key text;

do $$
begin
    alter table public.teacher_profiles
        add constraint teacher_profiles_client_request_key_length
        check (client_request_key is null or char_length(trim(client_request_key)) between 8 and 128);
exception when duplicate_object then null;
end $$;

create unique index if not exists uq_teacher_profiles_inst_request_key
    on public.teacher_profiles(institution_id, client_request_key)
    where client_request_key is not null and deleted_at is null;

comment on column public.teacher_profiles.client_request_key is
    'Client-generated idempotency key for teacher profile creation retries; unique within institution.';
