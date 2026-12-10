begin;

-- Auth's admin createUser sets trusted app metadata before confirming the
-- email, within the same transaction as inserting the Auth user and profile.
-- Only the mobile signup endpoint sets this flag; user metadata is not trusted.
create function public.carcare_confirm_mobile_signup()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update carcare_private.portal_users as profile
  set status = 1,
      account_state = 'active',
      email_verification_state = 'verified',
      "updatedAt" = clock_timestamp()
  from carcare_private.user_links as link
  where link.auth_id = new.id
    and link.domain_id = new.id
    and profile."userID" = link.domain_id
    and lower(profile.email) = lower(new.email)
    and profile.status = 0
    and profile.account_state = 'pending_verification'
    and profile.email_verification_state = 'pending';
  return new;
end;
$$;

revoke all on function public.carcare_confirm_mobile_signup() from public, anon, authenticated;

create trigger carcare_confirm_mobile_signup
after update of email_confirmed_at on auth.users
for each row when (
  old.email_confirmed_at is null
  and new.email_confirmed_at is not null
  and new.raw_app_meta_data -> 'carcare_mobile_signup' = 'true'::jsonb
)
execute function public.carcare_confirm_mobile_signup();

-- Reject signup before creating an Auth user if this migration is not deployed.
create function public.carcare_mobile_signup_ready()
returns boolean language sql stable set search_path = '' as $$ select true; $$;

revoke all on function public.carcare_mobile_signup_ready() from public, anon, authenticated;
grant execute on function public.carcare_mobile_signup_ready() to service_role;

commit;
