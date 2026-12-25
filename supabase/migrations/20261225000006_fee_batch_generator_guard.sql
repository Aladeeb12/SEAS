-- SEAS OMR — Make batch tuition generation respect institution fee activation.
-- The row trigger remains the final defense, including concurrent disablement.
create or replace function private.generate_batch_fee_charges(
    p_institution_id uuid,
    p_academic_year_id uuid,
    p_fee_category_id uuid,
    p_target_unit_id uuid,
    p_description text,
    p_gross_amount numeric(12,2),
    p_discount_amount numeric(12,2),
    p_due_date date,
    p_installment_number smallint,
    p_batch_key text,
    p_actor_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_stu record;
    v_acct_id uuid;
    v_idem text;
    v_currency text;
    v_fees_enabled boolean;
    v_created integer := 0;
    v_skipped integer := 0;
begin
    select i.fees_enabled
      into v_fees_enabled
      from public.institutions i
     where i.id = p_institution_id
       and i.deleted_at is null;

    if not found then
        raise exception 'INSTITUTION_NOT_FOUND'
            using errcode = 'foreign_key_violation';
    end if;
    if not coalesce(v_fees_enabled, false) then
        raise exception 'FEES_DISABLED: enable institution fees before generating batch charges.'
            using errcode = 'check_violation';
    end if;

    select c.currency_code
      into v_currency
      from public.fee_categories c
     where c.id = p_fee_category_id
       and c.institution_id = p_institution_id
       and c.deleted_at is null;

    if not found then
        raise exception 'FEE_CATEGORY_NOT_FOUND';
    end if;

    for v_stu in
        select s.id
          from public.students s
         where s.institution_id = p_institution_id
           and s.enrollment_status = 'active'
           and s.deleted_at is null
           and (p_target_unit_id is null or s.academic_unit_id = p_target_unit_id)
    loop
        insert into public.student_fee_accounts (
            institution_id, student_id, academic_year_id, currency_code
        )
        values (p_institution_id, v_stu.id, p_academic_year_id, v_currency)
        on conflict (institution_id, student_id, academic_year_id) do nothing;

        select a.id
          into v_acct_id
          from public.student_fee_accounts a
         where a.institution_id = p_institution_id
           and a.student_id = v_stu.id
           and a.academic_year_id = p_academic_year_id;

        v_idem := trim(p_batch_key) || ':' || v_stu.id::text;

        if exists (
            select 1
              from public.student_fee_charges c
             where c.institution_id = p_institution_id
               and c.idempotency_key = v_idem
               and c.deleted_at is null
        ) then
            v_skipped := v_skipped + 1;
        else
            insert into public.student_fee_charges (
                institution_id, account_id, student_id, fee_category_id,
                description, gross_amount, discount_amount, due_date,
                installment_number, idempotency_key,
                target_scope, target_academic_unit_id, created_by
            )
            values (
                p_institution_id, v_acct_id, v_stu.id, p_fee_category_id,
                p_description, p_gross_amount, coalesce(p_discount_amount, 0), p_due_date,
                coalesce(p_installment_number, 1), v_idem,
                case when p_target_unit_id is null then 'all' else 'class' end,
                p_target_unit_id, p_actor_id
            );
            v_created := v_created + 1;
        end if;
    end loop;

    return jsonb_build_object(
        'created_count', v_created,
        'skipped_count', v_skipped,
        'skipped_duplicate_count', v_skipped
    );
end;
$$;

revoke all on function private.generate_batch_fee_charges(uuid, uuid, uuid, uuid, text, numeric, numeric, date, smallint, text, uuid)
    from public, anon, authenticated;
grant execute on function private.generate_batch_fee_charges(uuid, uuid, uuid, uuid, text, numeric, numeric, date, smallint, text, uuid)
    to service_role;
