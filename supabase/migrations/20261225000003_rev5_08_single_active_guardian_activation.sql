-- ============================================================================
-- SEAS OMR Rev5.08 — One outstanding Guardian activation token per Guardian.
-- Prevents concurrent issuance and stale codes for one of several linked
-- students from becoming alternate routes to the same Guardian account.
-- ============================================================================

with ranked_active_guardian_tokens as (
    select
        id,
        row_number() over (
            partition by institution_id, guardian_id
            order by created_at desc, id desc
        ) as token_rank
    from public.account_activation_tokens
    where target_role = 'guardian'
      and guardian_id is not null
      and consumed_at is null
      and revoked_at is null
)
update public.account_activation_tokens as token
set revoked_at = now(),
    updated_at = now()
from ranked_active_guardian_tokens as ranked
where token.id = ranked.id
  and ranked.token_rank > 1;

create unique index if not exists uq_guardian_active_activation_token
    on public.account_activation_tokens (institution_id, guardian_id)
    where target_role = 'guardian'
      and guardian_id is not null
      and consumed_at is null
      and revoked_at is null;

comment on index public.uq_guardian_active_activation_token is
    'Allows at most one outstanding one-time activation code per Guardian, irrespective of how many students are linked.';
