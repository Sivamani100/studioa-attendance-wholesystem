-- 0005_holidays_leave_policies_and_rls.sql
-- Holidays, leave types/balances/requests with overlap & balance integrity, policies/announcements, audit triggers, and full RLS.

create table public.holidays (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete cascade, -- null = all branches
  holiday_date date not null,
  name text not null,
  is_optional boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index holidays_org_branch_date_uidx
  on public.holidays (org_id, coalesce(branch_id, '00000000-0000-0000-0000-000000000000'::uuid), holiday_date);
create index holidays_org_date_idx on public.holidays (org_id, holiday_date);
create index holidays_branch_id_idx on public.holidays (branch_id);

create trigger holidays_set_updated_at
before update on public.holidays
for each row execute function private.set_updated_at();

create table public.leave_types (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  code text not null,
  name text not null,
  yearly_quota numeric(5,2) not null default 12,
  accrual_frequency text not null default 'yearly' check (accrual_frequency in ('yearly', 'monthly', 'none')),
  carry_forward_limit numeric(5,2) not null default 0,
  max_consecutive_days integer,
  min_notice_days integer not null default 0,
  half_day_allowed boolean not null default true,
  document_required boolean not null default false,
  is_paid boolean not null default true,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (org_id, code)
);

create index leave_types_org_id_idx on public.leave_types (org_id);

create trigger leave_types_set_updated_at
before update on public.leave_types
for each row execute function private.set_updated_at();

create table public.leave_balances (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  leave_type_id uuid not null references public.leave_types(id) on delete cascade,
  leave_year integer not null,
  credited numeric(6,2) not null default 0,
  carried_forward numeric(6,2) not null default 0,
  adjustments numeric(6,2) not null default 0,
  used_approved numeric(6,2) not null default 0,
  pending_reserved numeric(6,2) not null default 0,
  available_balance numeric(6,2) generated always as (
    credited + carried_forward + adjustments - used_approved - pending_reserved
  ) stored,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, leave_type_id, leave_year)
);

create index leave_balances_org_year_idx on public.leave_balances (org_id, leave_year);
create index leave_balances_user_idx on public.leave_balances (user_id, leave_year);
create index leave_balances_type_idx on public.leave_balances (leave_type_id);

create trigger leave_balances_set_updated_at
before update on public.leave_balances
for each row execute function private.set_updated_at();

create table public.leave_requests (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  leave_type_id uuid not null references public.leave_types(id) on delete restrict,
  start_date date not null,
  end_date date not null,
  is_half_day boolean not null default false,
  half_day_session text check (half_day_session in ('first_half', 'second_half')),
  working_days_count numeric(5,2) not null check (working_days_count > 0),
  reason text not null,
  document_path text,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  rejection_reason text,
  team_limit_overridden boolean not null default false,
  override_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (end_date >= start_date),
  check ((not is_half_day) or (start_date = end_date and half_day_session is not null))
);

-- Block overlapping active (pending/approved) leave requests at DB level using btree_gist
alter table public.leave_requests
  add constraint leave_requests_no_overlap
  exclude using gist (
    user_id with =,
    daterange(start_date, end_date, '[]') with &&
  )
  where (status in ('pending', 'approved'));

create index leave_requests_org_status_idx on public.leave_requests (org_id, status);
create index leave_requests_user_idx on public.leave_requests (user_id, start_date desc);
create index leave_requests_leave_type_idx on public.leave_requests (leave_type_id);
create index leave_requests_dates_idx on public.leave_requests (org_id, start_date, end_date);

create trigger leave_requests_set_updated_at
before update on public.leave_requests
for each row execute function private.set_updated_at();

-- Compute working days excluding holidays and week-offs
create or replace function public.calculate_leave_working_days(
  p_user_id uuid,
  p_start_date date,
  p_end_date date,
  p_is_half_day boolean default false
)
returns numeric
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org_id uuid;
  v_branch_id uuid;
  v_week_offs smallint[];
  v_count numeric := 0;
  d date;
  v_is_holiday boolean;
  v_dow smallint;
begin
  select p.org_id, p.branch_id, coalesce(b.default_week_offs, array[0]::smallint[])
  into v_org_id, v_branch_id, v_week_offs
  from public.profiles p
  left join public.branches b on b.id = p.branch_id
  where p.id = p_user_id;

  if v_org_id is null then
    return 0;
  end if;

  if p_is_half_day then
    return 0.5;
  end if;

  d := p_start_date;
  while d <= p_end_date loop
    v_dow := extract(dow from d)::smallint;
    select exists (
      select 1 from public.holidays h
      where h.org_id = v_org_id
        and h.holiday_date = d
        and (h.branch_id is null or h.branch_id = v_branch_id)
        and h.is_optional = false
    ) into v_is_holiday;

    if not v_is_holiday and not (v_dow = any(v_week_offs)) then
      v_count := v_count + 1;
    end if;

    d := d + 1;
  end loop;

  return v_count;
end;
$$;

grant execute on function public.calculate_leave_working_days(uuid, date, date, boolean) to authenticated;

-- Check team max concurrent leave threshold
create or replace function public.check_team_leave_overlap(
  p_user_id uuid,
  p_start_date date,
  p_end_date date
)
returns table (
  team_id uuid,
  team_name text,
  max_concurrent_leave integer,
  concurrent_approved_or_pending integer,
  exceeds_limit boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  with emp as (
    select p.team_id, p.org_id
    from public.profiles p
    where p.id = p_user_id
  )
  select
    t.id as team_id,
    t.name as team_name,
    t.max_concurrent_leave,
    (
      select count(distinct lr.user_id)::integer
      from public.leave_requests lr
      join public.profiles p2 on p2.id = lr.user_id
      where p2.team_id = t.id
        and lr.user_id <> p_user_id
        and lr.status in ('approved', 'pending')
        and daterange(lr.start_date, lr.end_date, '[]') && daterange(p_start_date, p_end_date, '[]')
    ) as concurrent_approved_or_pending,
    (
      select count(distinct lr.user_id)::integer
      from public.leave_requests lr
      join public.profiles p2 on p2.id = lr.user_id
      where p2.team_id = t.id
        and lr.user_id <> p_user_id
        and lr.status in ('approved', 'pending')
        and daterange(lr.start_date, lr.end_date, '[]') && daterange(p_start_date, p_end_date, '[]')
    ) >= t.max_concurrent_leave as exceeds_limit
  from emp e
  join public.teams t on t.id = e.team_id;
$$;

grant execute on function public.check_team_leave_overlap(uuid, date, date) to authenticated;

-- Sync leave_balances and log self-approval in audit_logs
create or replace function private.sync_leave_balance_and_audit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_year integer;
  v_caller uuid := (select auth.uid());
begin
  v_year := extract(year from new.start_date)::integer;

  insert into public.leave_balances (org_id, user_id, leave_type_id, leave_year, credited)
  select
    new.org_id,
    new.user_id,
    new.leave_type_id,
    v_year,
    coalesce((select lt.yearly_quota from public.leave_types lt where lt.id = new.leave_type_id), 0)
  on conflict (user_id, leave_type_id, leave_year) do nothing;

  if tg_op = 'INSERT' and new.status = 'pending' then
    update public.leave_balances
    set pending_reserved = pending_reserved + new.working_days_count
    where user_id = new.user_id and leave_type_id = new.leave_type_id and leave_year = v_year;
  elsif tg_op = 'UPDATE' and old.status is distinct from new.status then
    if old.status = 'pending' and new.status = 'approved' then
      update public.leave_balances
      set pending_reserved = greatest(0, pending_reserved - old.working_days_count),
          used_approved = used_approved + new.working_days_count
      where user_id = new.user_id and leave_type_id = new.leave_type_id and leave_year = v_year;

      -- Flag self-approval in audit_logs
      insert into public.audit_logs (
        org_id, actor_id, target_user_id, action, entity_type, entity_id,
        old_values, new_values, reason, is_self_action
      ) values (
        new.org_id, coalesce(new.reviewed_by, v_caller), new.user_id,
        'leave.approve', 'leave_request', new.id::text,
        jsonb_build_object('status', old.status),
        jsonb_build_object('status', new.status, 'team_limit_overridden', new.team_limit_overridden),
        new.override_reason,
        (coalesce(new.reviewed_by, v_caller) = new.user_id)
      );
    elsif old.status = 'pending' and new.status in ('rejected', 'cancelled') then
      update public.leave_balances
      set pending_reserved = greatest(0, pending_reserved - old.working_days_count)
      where user_id = new.user_id and leave_type_id = new.leave_type_id and leave_year = v_year;
    elsif old.status = 'approved' and new.status = 'cancelled' then
      update public.leave_balances
      set used_approved = greatest(0, used_approved - old.working_days_count)
      where user_id = new.user_id and leave_type_id = new.leave_type_id and leave_year = v_year;
    end if;
  end if;

  return new;
end;
$$;

create trigger leave_requests_sync_balance
after insert or update on public.leave_requests
for each row execute function private.sync_leave_balance_and_audit();

-- Policies and announcements with read/accept tracking
create table public.policies_announcements (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete cascade, -- null = company-wide
  kind text not null default 'announcement' check (kind in ('policy', 'announcement')),
  title text not null,
  body_markdown text not null,
  requires_ack boolean not null default false,
  is_published boolean not null default true,
  published_at timestamptz not null default now(),
  published_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index policies_announcements_org_idx on public.policies_announcements (org_id, published_at desc);
create index policies_announcements_branch_idx on public.policies_announcements (branch_id);

create trigger policies_announcements_set_updated_at
before update on public.policies_announcements
for each row execute function private.set_updated_at();

create table public.policy_acknowledgements (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  policy_id uuid not null references public.policies_announcements(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  read_at timestamptz not null default now(),
  accepted_at timestamptz,
  unique (policy_id, user_id)
);

create index policy_ack_org_idx on public.policy_acknowledgements (org_id);
create index policy_ack_policy_idx on public.policy_acknowledgements (policy_id);
create index policy_ack_user_idx on public.policy_acknowledgements (user_id);

-- ==========================================
-- ROW LEVEL SECURITY (ALL PUBLIC TABLES)
-- ==========================================

alter table public.organizations enable row level security;
alter table public.branches enable row level security;
alter table public.departments enable row level security;
alter table public.teams enable row level security;
alter table public.designations enable row level security;
alter table public.locations enable row level security;
alter table public.profiles enable row level security;
alter table public.employee_locations enable row level security;
alter table public.audit_logs enable row level security;
alter table public.shifts enable row level security;
alter table public.shift_weekday_rules enable row level security;
alter table public.shift_assignments enable row level security;
alter table public.shift_swap_requests enable row level security;
alter table public.user_consents enable row level security;
alter table public.face_enrollments enable row level security;
alter table public.face_reenrollment_requests enable row level security;
alter table public.profile_photo_requests enable row level security;
alter table public.kiosk_devices enable row level security;
alter table public.attendance_challenges enable row level security;
alter table public.attendance_events enable row level security;
alter table public.attendance_days enable row level security;
alter table public.attendance_correction_requests enable row level security;
alter table public.holidays enable row level security;
alter table public.leave_types enable row level security;
alter table public.leave_balances enable row level security;
alter table public.leave_requests enable row level security;
alter table public.policies_announcements enable row level security;
alter table public.policy_acknowledgements enable row level security;

-- Organizations
create policy "Active org members can view organization"
  on public.organizations for select to authenticated
  using (id = (select private.current_org_id()));

create policy "Admins can update organization"
  on public.organizations for update to authenticated
  using ((select private.is_admin_role(id)))
  with check ((select private.is_admin_role(id)));

-- Reference org tables: branches, departments, teams, designations, locations
create policy "Org members can view branches"
  on public.branches for select to authenticated
  using (org_id = (select private.current_org_id()));

create policy "HR or admins can manage branches"
  on public.branches for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "Org members can view departments"
  on public.departments for select to authenticated
  using (org_id = (select private.current_org_id()));

create policy "HR or admins can manage departments"
  on public.departments for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "Org members can view teams"
  on public.teams for select to authenticated
  using (org_id = (select private.current_org_id()));

create policy "HR or admins can manage teams"
  on public.teams for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "Org members can view designations"
  on public.designations for select to authenticated
  using (org_id = (select private.current_org_id()));

create policy "HR or admins can manage designations"
  on public.designations for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "Active org members can view locations"
  on public.locations for select to authenticated
  using ((select private.is_active_member(org_id)));

create policy "Branch admins and HR/Admins can manage locations"
  on public.locations for all to authenticated
  using ((select private.can_manage_branch(org_id, branch_id)))
  with check ((select private.can_manage_branch(org_id, branch_id)));

-- Profiles
create policy "Users can view own profile and active members view directory"
  on public.profiles for select to authenticated
  using (
    id = (select auth.uid())
    or ((select private.is_active_member(org_id)) and account_status = 'active')
    or (select private.can_manage_branch(org_id, branch_id))
  );

create policy "Users can update own profile"
  on public.profiles for update to authenticated
  using (
    id = (select auth.uid())
    or (select private.can_manage_branch(org_id, branch_id))
  )
  with check (
    id = (select auth.uid())
    or (select private.can_manage_branch(org_id, branch_id))
  );

-- Employee locations
create policy "View own or managed employee locations"
  on public.employee_locations for select to authenticated
  using (
    user_id = (select auth.uid())
    or (select private.is_hr_or_admin(org_id))
    or (select private.is_manager_of(user_id))
  );

create policy "HR or branch admins can assign locations"
  on public.employee_locations for all to authenticated
  using ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id)))
  with check ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id)));

-- Audit logs (read-only for auditors, HR, admins; inserts by active staff/admins for authorized actions, immutable via trigger)
create policy "Auditors HR and admins can view audit logs"
  on public.audit_logs for select to authenticated
  using ((select private.can_read_reports(org_id, (select private.current_branch_id()))));

create policy "Active org members can append audit logs"
  on public.audit_logs for insert to authenticated
  with check ((select private.is_active_member(org_id)) and actor_id = (select auth.uid()));

-- Shifts, weekday rules, assignments, swaps
create policy "Active members view shifts"
  on public.shifts for select to authenticated
  using ((select private.is_active_member(org_id)));

create policy "HR or admins manage shifts"
  on public.shifts for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "Active members view shift weekday rules"
  on public.shift_weekday_rules for select to authenticated
  using ((select private.is_active_member(org_id)));

create policy "HR or admins manage shift weekday rules"
  on public.shift_weekday_rules for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "Active members view shift assignments"
  on public.shift_assignments for select to authenticated
  using ((select private.is_active_member(org_id)));

create policy "HR or admins manage shift assignments"
  on public.shift_assignments for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "Users view own or managed shift swaps"
  on public.shift_swap_requests for select to authenticated
  using (
    requester_id = (select auth.uid())
    or target_user_id = (select auth.uid())
    or (select private.is_manager_of(requester_id))
  );

create policy "Active members request shift swaps"
  on public.shift_swap_requests for insert to authenticated
  with check ((select private.is_active_member(org_id)) and requester_id = (select auth.uid()));

create policy "Requesters or managers update shift swaps"
  on public.shift_swap_requests for update to authenticated
  using (requester_id = (select auth.uid()) or (select private.is_manager_of(requester_id)))
  with check (requester_id = (select auth.uid()) or (select private.is_manager_of(requester_id)));

-- Consents
create policy "Users view own consents and admins view org consents"
  on public.user_consents for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_hr_or_admin(org_id)));

create policy "Users record own consent"
  on public.user_consents for insert to authenticated
  with check (user_id = (select auth.uid()) and org_id = (select private.current_org_id()));

-- Face enrollments (strictly user own + HR/Admin/BranchAdmin)
create policy "Users view own face enrollments and authorized admins view"
  on public.face_enrollments for select to authenticated
  using (
    user_id = (select auth.uid())
    or (select private.is_hr_or_admin(org_id))
    or (
      (select private.current_role()) = 'branch_admin'
      and exists (
        select 1 from public.profiles p
        where p.id = face_enrollments.user_id and p.branch_id = (select private.current_branch_id())
      )
    )
  );

create policy "Users insert own face enrollment"
  on public.face_enrollments for insert to authenticated
  with check (user_id = (select auth.uid()) and org_id = (select private.current_org_id()));

create policy "Authorized admins review face enrollments"
  on public.face_enrollments for update to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

-- Face re-enrollment & profile photo requests
create policy "View own or admin face reenrollment requests"
  on public.face_reenrollment_requests for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_hr_or_admin(org_id)));

create policy "Active users create face reenrollment requests"
  on public.face_reenrollment_requests for insert to authenticated
  with check ((select private.is_active_member(org_id)) and user_id = (select auth.uid()));

create policy "Admins review face reenrollment requests"
  on public.face_reenrollment_requests for update to authenticated
  using ((select private.is_hr_or_admin(org_id)) or user_id = (select auth.uid()))
  with check ((select private.is_hr_or_admin(org_id)) or user_id = (select auth.uid()));

create policy "View own or admin profile photo requests"
  on public.profile_photo_requests for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_hr_or_admin(org_id)));

create policy "Users submit profile photo requests"
  on public.profile_photo_requests for insert to authenticated
  with check (user_id = (select auth.uid()) and org_id = (select private.current_org_id()));

create policy "Admins review profile photo requests"
  on public.profile_photo_requests for update to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

-- Kiosk devices
create policy "Active members view org kiosks"
  on public.kiosk_devices for select to authenticated
  using ((select private.is_active_member(org_id)));

create policy "Branch and org admins manage kiosks"
  on public.kiosk_devices for all to authenticated
  using ((select private.can_manage_branch(org_id, branch_id)))
  with check ((select private.can_manage_branch(org_id, branch_id)));

-- Attendance challenges (read own; created & consumed via Edge Functions / service_role)
create policy "Users view own attendance challenges"
  on public.attendance_challenges for select to authenticated
  using (user_id = (select auth.uid()));

-- Attendance events & days (read own, team if manager, branch/org if admin/auditor; writes by Edge Functions or admins)
create policy "View attendance events based on role"
  on public.attendance_events for select to authenticated
  using (
    user_id = (select auth.uid())
    or (select private.is_manager_of(user_id))
    or (select private.can_read_reports(org_id, (select p.branch_id from public.profiles p where p.id = attendance_events.user_id)))
  );

create policy "HR or admins insert manual attendance events"
  on public.attendance_events for insert to authenticated
  with check (
    is_manual = true
    and marked_by = (select auth.uid())
    and (
      (select private.is_hr_or_admin(org_id))
      or (select private.is_manager_of(user_id))
    )
  );

create policy "View attendance days based on role"
  on public.attendance_days for select to authenticated
  using (
    user_id = (select auth.uid())
    or (select private.is_manager_of(user_id))
    or (select private.can_read_reports(org_id, (select p.branch_id from public.profiles p where p.id = attendance_days.user_id)))
  );

create policy "Managers HR and admins manage manual attendance days"
  on public.attendance_days for all to authenticated
  using ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id)))
  with check ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id)));

-- Attendance corrections
create policy "View own or managed attendance corrections"
  on public.attendance_correction_requests for select to authenticated
  using (
    user_id = (select auth.uid())
    or (select private.is_manager_of(user_id))
    or (select private.is_hr_or_admin(org_id))
  );

create policy "Active users submit attendance corrections"
  on public.attendance_correction_requests for insert to authenticated
  with check ((select private.is_active_member(org_id)) and user_id = (select auth.uid()));

create policy "Users cancel or managers review attendance corrections"
  on public.attendance_correction_requests for update to authenticated
  using (user_id = (select auth.uid()) or (select private.is_manager_of(user_id)) or (select private.is_hr_or_admin(org_id)))
  with check (user_id = (select auth.uid()) or (select private.is_manager_of(user_id)) or (select private.is_hr_or_admin(org_id)));

-- Holidays & Leave
create policy "Active members view holidays"
  on public.holidays for select to authenticated
  using ((select private.is_active_member(org_id)));

create policy "HR or admins manage holidays"
  on public.holidays for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "Active members view leave types"
  on public.leave_types for select to authenticated
  using ((select private.is_active_member(org_id)));

create policy "HR or admins manage leave types"
  on public.leave_types for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "View own or managed leave balances"
  on public.leave_balances for select to authenticated
  using (
    user_id = (select auth.uid())
    or (select private.is_manager_of(user_id))
    or (select private.can_read_reports(org_id, (select private.current_branch_id())))
  );

create policy "HR or admins manage leave balances"
  on public.leave_balances for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "View own or managed leave requests"
  on public.leave_requests for select to authenticated
  using (
    user_id = (select auth.uid())
    or (select private.is_manager_of(user_id))
    or (select private.can_read_reports(org_id, (select private.current_branch_id())))
  );

create policy "Active users apply for own leave"
  on public.leave_requests for insert to authenticated
  with check ((select private.is_active_member(org_id)) and user_id = (select auth.uid()));

create policy "Users cancel pending leave or managers review"
  on public.leave_requests for update to authenticated
  using (user_id = (select auth.uid()) or (select private.is_manager_of(user_id)))
  with check (user_id = (select auth.uid()) or (select private.is_manager_of(user_id)));

-- Policies & announcements
create policy "Active members view published policies"
  on public.policies_announcements for select to authenticated
  using (
    (select private.is_active_member(org_id))
    and (is_published = true or (select private.is_hr_or_admin(org_id)))
  );

create policy "HR or admins manage policies"
  on public.policies_announcements for all to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "View own or org policy acknowledgements"
  on public.policy_acknowledgements for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_hr_or_admin(org_id)));

create policy "Active users acknowledge policies"
  on public.policy_acknowledgements for insert to authenticated
  with check ((select private.is_active_member(org_id)) and user_id = (select auth.uid()));

create policy "Users update own policy acknowledgement"
  on public.policy_acknowledgements for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));
