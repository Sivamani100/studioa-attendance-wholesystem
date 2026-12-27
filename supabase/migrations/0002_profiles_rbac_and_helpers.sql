-- 0002_profiles_rbac_and_helpers.sql
-- User profiles, RBAC roles, account states, employee-location assignments, immutable audit logs, and security helpers.

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  org_id uuid not null references public.organizations(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete set null,
  department_id uuid references public.departments(id) on delete set null,
  team_id uuid references public.teams(id) on delete set null,
  designation_id uuid references public.designations(id) on delete set null,
  manager_id uuid references public.profiles(id) on delete set null,
  employee_code text,
  full_name text not null,
  email text not null,
  phone text,
  emergency_contact_name text,
  emergency_contact_phone text,
  joining_date date,
  role text not null default 'employee'
    check (role in ('employee', 'manager', 'auditor', 'branch_admin', 'hr_admin', 'admin', 'super_admin')),
  account_status text not null default 'pending'
    check (account_status in ('pending', 'active', 'rejected', 'deactivated')),
  rejection_reason text,
  profile_photo_path text,
  preferred_language text not null default 'en' check (preferred_language in ('en', 'te', 'hi')),
  approved_by uuid references public.profiles(id) on delete set null,
  approved_at timestamptz,
  deactivated_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index profiles_org_employee_code_uidx
  on public.profiles (org_id, employee_code)
  where employee_code is not null;

create index profiles_org_id_idx on public.profiles (org_id);
create index profiles_branch_id_idx on public.profiles (branch_id);
create index profiles_department_id_idx on public.profiles (department_id);
create index profiles_team_id_idx on public.profiles (team_id);
create index profiles_designation_id_idx on public.profiles (designation_id);
create index profiles_manager_id_idx on public.profiles (manager_id);
create index profiles_org_status_idx on public.profiles (org_id, account_status);
create index profiles_org_role_idx on public.profiles (org_id, role);

create trigger profiles_set_updated_at
before update on public.profiles
for each row execute function private.set_updated_at();

-- Assigned geofenced locations per employee
create table public.employee_locations (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  location_id uuid not null references public.locations(id) on delete cascade,
  is_primary boolean not null default false,
  assigned_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (user_id, location_id)
);

create index employee_locations_org_id_idx on public.employee_locations (org_id);
create index employee_locations_user_id_idx on public.employee_locations (user_id);
create index employee_locations_location_id_idx on public.employee_locations (location_id);

-- Append-only immutable audit log
create table public.audit_logs (
  id bigint generated always as identity primary key,
  org_id uuid not null references public.organizations(id) on delete cascade,
  actor_id uuid references public.profiles(id) on delete set null,
  target_user_id uuid references public.profiles(id) on delete set null,
  action text not null,
  entity_type text not null,
  entity_id text,
  old_values jsonb,
  new_values jsonb,
  reason text,
  is_self_action boolean not null default false,
  ip_address text,
  created_at timestamptz not null default now()
);

create index audit_logs_org_created_idx on public.audit_logs (org_id, created_at desc);
create index audit_logs_actor_id_idx on public.audit_logs (actor_id);
create index audit_logs_target_user_id_idx on public.audit_logs (target_user_id);

create or replace function private.block_audit_log_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'audit_logs is append-only and cannot be modified or deleted';
end;
$$;

create trigger audit_logs_immutable
before update or delete on public.audit_logs
for each row execute function private.block_audit_log_mutation();

-- Private security helper functions (cached per-statement via SELECT in RLS policies)
create or replace function private.current_org_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select org_id from public.profiles where id = (select auth.uid());
$$;

create or replace function private.current_role()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select role from public.profiles where id = (select auth.uid());
$$;

create or replace function private.current_status()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select account_status from public.profiles where id = (select auth.uid());
$$;

create or replace function private.current_branch_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select branch_id from public.profiles where id = (select auth.uid());
$$;

create or replace function private.is_active_member(p_org_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles p
    where p.id = (select auth.uid())
      and p.org_id = p_org_id
      and p.account_status = 'active'
  );
$$;

create or replace function private.is_admin_role(p_org_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles p
    where p.id = (select auth.uid())
      and p.org_id = p_org_id
      and p.account_status = 'active'
      and p.role in ('admin', 'super_admin')
  );
$$;

create or replace function private.is_hr_or_admin(p_org_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles p
    where p.id = (select auth.uid())
      and p.org_id = p_org_id
      and p.account_status = 'active'
      and p.role in ('hr_admin', 'admin', 'super_admin')
  );
$$;

create or replace function private.can_manage_branch(p_org_id uuid, p_branch_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles p
    where p.id = (select auth.uid())
      and p.org_id = p_org_id
      and p.account_status = 'active'
      and (
        p.role in ('hr_admin', 'admin', 'super_admin')
        or (p.role = 'branch_admin' and p.branch_id is not distinct from p_branch_id)
      )
  );
$$;

create or replace function private.can_read_reports(p_org_id uuid, p_branch_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles p
    where p.id = (select auth.uid())
      and p.org_id = p_org_id
      and p.account_status = 'active'
      and (
        p.role in ('auditor', 'hr_admin', 'admin', 'super_admin')
        or (p.role = 'branch_admin' and p.branch_id is not distinct from p_branch_id)
      )
  );
$$;

create or replace function private.is_manager_of(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles target
    join public.profiles actor on actor.id = (select auth.uid())
    where target.id = p_user_id
      and target.org_id = actor.org_id
      and actor.account_status = 'active'
      and (
        target.manager_id = actor.id
        or actor.role in ('hr_admin', 'admin', 'super_admin')
        or (actor.role = 'branch_admin' and target.branch_id is not distinct from actor.branch_id)
      )
  );
$$;

grant execute on function
  private.current_org_id(),
  private.current_role(),
  private.current_status(),
  private.current_branch_id(),
  private.is_active_member(uuid),
  private.is_admin_role(uuid),
  private.is_hr_or_admin(uuid),
  private.can_manage_branch(uuid, uuid),
  private.can_read_reports(uuid, uuid),
  private.is_manager_of(uuid)
to authenticated;

-- Safety rule: never allow removing, demoting, or deactivating the last active admin/super_admin
create or replace function private.prevent_last_admin_removal()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  remaining_admins integer;
  was_admin boolean;
  still_admin boolean;
begin
  was_admin := (old.account_status = 'active' and old.role in ('admin', 'super_admin'));
  if not was_admin then
    return coalesce(new, old);
  end if;

  if tg_op = 'DELETE' then
    still_admin := false;
  else
    still_admin := (new.account_status = 'active' and new.role in ('admin', 'super_admin'));
  end if;

  if not still_admin then
    select count(*)
    into remaining_admins
    from public.profiles p
    where p.org_id = old.org_id
      and p.id <> old.id
      and p.account_status = 'active'
      and p.role in ('admin', 'super_admin');

    if remaining_admins = 0 then
      raise exception 'Safety rule violation: the last active admin cannot be removed, demoted, or deactivated';
    end if;
  end if;

  return coalesce(new, old);
end;
$$;

create trigger profiles_prevent_last_admin_removal
before update or delete on public.profiles
for each row execute function private.prevent_last_admin_removal();

-- Enforce personal vs HR/Admin field editing rules on profiles
create or replace function private.protect_profile_privileged_fields()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller_id uuid;
  caller_role text;
  caller_status text;
  caller_org uuid;
  caller_branch uuid;
begin
  caller_id := (select auth.uid());
  if caller_id is null then
    return new; -- service_role / migrations / bootstrap scripts
  end if;

  select role, account_status, org_id, branch_id
  into caller_role, caller_status, caller_org, caller_branch
  from public.profiles
  where id = caller_id;

  if caller_status <> 'active' or caller_org <> old.org_id then
    if caller_id = old.id then
      -- Pending/rejected users can only update personal fields & resubmit status to pending
      if new.role is distinct from old.role
        or new.org_id is distinct from old.org_id
        or new.branch_id is distinct from old.branch_id
        or new.department_id is distinct from old.department_id
        or new.team_id is distinct from old.team_id
        or new.designation_id is distinct from old.designation_id
        or new.manager_id is distinct from old.manager_id
        or new.employee_code is distinct from old.employee_code
        or new.joining_date is distinct from old.joining_date
        or new.approved_by is distinct from old.approved_by
        or new.approved_at is distinct from old.approved_at
        or new.deactivated_at is distinct from old.deactivated_at
        or new.rejection_reason is distinct from old.rejection_reason
        or (new.account_status is distinct from old.account_status and not (old.account_status = 'rejected' and new.account_status = 'pending')) then
        raise exception 'Not authorized to modify account status or job fields';
      end if;
      return new;
    end if;
    raise exception 'Not authorized';
  end if;

  -- Only admin / super_admin can change roles or promote/demote
  if new.role is distinct from old.role and caller_role not in ('admin', 'super_admin') then
    raise exception 'Only admins can promote or change user roles';
  end if;

  -- Org cannot be changed via client API
  if new.org_id is distinct from old.org_id then
    raise exception 'Cannot reassign organization';
  end if;

  -- Non-HR/Admin/BranchAdmin can only edit personal fields
  if caller_role not in ('super_admin', 'admin', 'hr_admin', 'branch_admin') then
    if new.branch_id is distinct from old.branch_id
      or new.department_id is distinct from old.department_id
      or new.team_id is distinct from old.team_id
      or new.designation_id is distinct from old.designation_id
      or new.manager_id is distinct from old.manager_id
      or new.employee_code is distinct from old.employee_code
      or new.joining_date is distinct from old.joining_date
      or new.account_status is distinct from old.account_status
      or new.rejection_reason is distinct from old.rejection_reason
      or new.approved_by is distinct from old.approved_by
      or new.approved_at is distinct from old.approved_at
      or new.deactivated_at is distinct from old.deactivated_at then
      raise exception 'Job and status fields can only be changed by HR or admins';
    end if;
  elsif caller_role = 'branch_admin' and old.branch_id is distinct from caller_branch then
    raise exception 'Branch admins can only manage staff in their own branch';
  end if;

  return new;
end;
$$;

create trigger profiles_protect_privileged_fields
before update on public.profiles
for each row execute function private.protect_profile_privileged_fields();

-- Custom Access Token Hook (can be enabled in Supabase Dashboard -> Auth -> Hooks)
create or replace function public.custom_access_token_hook(event jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  claims jsonb;
  v_role text;
  v_org_id uuid;
  v_status text;
  v_branch_id uuid;
begin
  select role, org_id, account_status, branch_id
  into v_role, v_org_id, v_status, v_branch_id
  from public.profiles
  where id = (event->>'user_id')::uuid;

  claims := event->'claims';
  if jsonb_typeof(claims->'app_metadata') is null then
    claims := jsonb_set(claims, '{app_metadata}', '{}'::jsonb);
  end if;

  if v_role is not null then
    claims := jsonb_set(claims, '{app_metadata, user_role}', to_jsonb(v_role));
    claims := jsonb_set(claims, '{app_metadata, org_id}', to_jsonb(v_org_id));
    claims := jsonb_set(claims, '{app_metadata, account_status}', to_jsonb(v_status));
    if v_branch_id is not null then
      claims := jsonb_set(claims, '{app_metadata, branch_id}', to_jsonb(v_branch_id));
    end if;
  end if;

  return jsonb_set(event, '{claims}', claims);
end;
$$;

grant usage on schema public to supabase_auth_admin;
grant execute on function public.custom_access_token_hook(jsonb) to supabase_auth_admin;
revoke execute on function public.custom_access_token_hook(jsonb) from authenticated, anon, public;
grant select on table public.profiles to supabase_auth_admin;
