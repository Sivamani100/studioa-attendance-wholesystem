-- 0009_enterprise_scale_features.sql
-- Enterprise scale modules: WFH/On-Duty/Field visits, Overtime/Comp-off, Helpdesk, Documents,
-- Payroll month locks, Approval delegations, Notifications, scalable indexes, and aggregated RPCs.

-- 1. Remote work / On-Duty / Field Visit requests
create table public.remote_work_requests (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  request_type text not null check (request_type in ('wfh', 'on_duty', 'field_visit')),
  start_date date not null,
  end_date date not null,
  location_note text,
  client_or_site text,
  reason text not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  review_notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (end_date >= start_date)
);

create index remote_work_org_status_idx on public.remote_work_requests (org_id, status, start_date desc);
create index remote_work_user_idx on public.remote_work_requests (user_id, start_date desc);
create index remote_work_reviewed_by_idx on public.remote_work_requests (reviewed_by);

create trigger remote_work_set_updated_at
before update on public.remote_work_requests
for each row execute function private.set_updated_at();

-- 2. Overtime & Comp-Off claims
create table public.overtime_compoff_requests (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  work_date date not null,
  extra_minutes integer not null check (extra_minutes > 0),
  claim_type text not null check (claim_type in ('overtime_pay', 'comp_off')),
  comp_off_days numeric(4,2) not null default 0,
  expires_at date,
  reason text not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  review_notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index overtime_compoff_org_status_idx on public.overtime_compoff_requests (org_id, status, work_date desc);
create index overtime_compoff_user_idx on public.overtime_compoff_requests (user_id, work_date desc);
create index overtime_compoff_reviewed_by_idx on public.overtime_compoff_requests (reviewed_by);

create trigger overtime_compoff_set_updated_at
before update on public.overtime_compoff_requests
for each row execute function private.set_updated_at();

-- 3. Helpdesk tickets
create table public.helpdesk_tickets (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  ticket_no text not null,
  category text not null check (category in ('attendance', 'leave', 'device_kiosk', 'payroll', 'face_reset', 'other')),
  priority text not null default 'medium' check (priority in ('low', 'medium', 'high', 'urgent')),
  subject text not null,
  description text not null,
  assigned_to uuid references public.profiles(id) on delete set null,
  status text not null default 'open' check (status in ('open', 'in_progress', 'resolved', 'closed')),
  resolution_notes text,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (org_id, ticket_no)
);

create index helpdesk_org_status_idx on public.helpdesk_tickets (org_id, status, created_at desc);
create index helpdesk_user_idx on public.helpdesk_tickets (user_id);
create index helpdesk_assigned_to_idx on public.helpdesk_tickets (assigned_to);

create trigger helpdesk_set_updated_at
before update on public.helpdesk_tickets
for each row execute function private.set_updated_at();

-- 4. Employee documents vault
create table public.employee_documents (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  doc_type text not null check (doc_type in ('id_proof', 'medical_certificate', 'address_proof', 'offer_letter', 'other')),
  title text not null,
  file_path text not null,
  verification_status text not null default 'pending' check (verification_status in ('pending', 'verified', 'rejected')),
  verified_by uuid references public.profiles(id) on delete set null,
  verified_at timestamptz,
  rejection_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index employee_documents_org_status_idx on public.employee_documents (org_id, verification_status);
create index employee_documents_user_idx on public.employee_documents (user_id);
create index employee_documents_verified_by_idx on public.employee_documents (verified_by);

create trigger employee_documents_set_updated_at
before update on public.employee_documents
for each row execute function private.set_updated_at();

-- 5. Payroll periods & month locking
create table public.payroll_periods (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete cascade,
  month_year text not null check (month_year ~ '^\d{4}-\d{2}$'),
  status text not null default 'open' check (status in ('open', 'locked', 'exported')),
  locked_by uuid references public.profiles(id) on delete set null,
  locked_at timestamptz,
  exported_at timestamptz,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index payroll_periods_org_branch_month_uidx
  on public.payroll_periods (org_id, coalesce(branch_id, '00000000-0000-0000-0000-000000000000'::uuid), month_year);
create index payroll_periods_branch_idx on public.payroll_periods (branch_id);
create index payroll_periods_locked_by_idx on public.payroll_periods (locked_by);

create trigger payroll_periods_set_updated_at
before update on public.payroll_periods
for each row execute function private.set_updated_at();

-- Prevent silent edits to locked payroll months (except super_admin or service_role)
create or replace function private.guard_locked_payroll_month()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_month text;
  v_branch uuid;
  v_caller uuid := (select auth.uid());
  v_role text;
  v_locked boolean;
begin
  if v_caller is null then
    return new;
  end if;

  v_month := to_char(new.work_date, 'YYYY-MM');
  select branch_id into v_branch from public.profiles where id = new.user_id;
  select role into v_role from public.profiles where id = v_caller;

  select exists (
    select 1 from public.payroll_periods pp
    where pp.org_id = new.org_id
      and pp.month_year = v_month
      and pp.status in ('locked', 'exported')
      and (pp.branch_id is null or pp.branch_id = v_branch)
  ) into v_locked;

  if v_locked and coalesce(v_role, '') <> 'super_admin' then
    raise exception 'Payroll period % is locked. Unlock it before editing attendance.', v_month;
  end if;

  return new;
end;
$$;

create trigger attendance_days_guard_payroll_lock
before insert or update on public.attendance_days
for each row execute function private.guard_locked_payroll_month();

-- 6. Approval delegations
create table public.approval_delegations (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  delegator_id uuid not null references public.profiles(id) on delete cascade,
  delegate_id uuid not null references public.profiles(id) on delete cascade,
  scope text not null default 'all' check (scope in ('all', 'leave', 'attendance', 'onboarding')),
  start_date date not null,
  end_date date not null,
  is_active boolean not null default true,
  reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (delegator_id <> delegate_id),
  check (end_date >= start_date)
);

create index approval_delegations_org_idx on public.approval_delegations (org_id, is_active);
create index approval_delegations_delegator_idx on public.approval_delegations (delegator_id);
create index approval_delegations_delegate_idx on public.approval_delegations (delegate_id);

create trigger approval_delegations_set_updated_at
before update on public.approval_delegations
for each row execute function private.set_updated_at();

-- 7. Notifications (in-app alerts & reminders)
create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null default 'info' check (kind in ('info', 'approval', 'alert', 'reminder', 'policy')),
  title text not null,
  body text not null,
  link_href text,
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);

create index notifications_user_read_idx on public.notifications (user_id, is_read, created_at desc);
create index notifications_org_idx on public.notifications (org_id);

-- 8. Additional scale composite indexes on existing hot tables
create index if not exists profiles_org_branch_status_name_idx
  on public.profiles (org_id, branch_id, account_status, full_name);
create index if not exists attendance_days_org_date_status_user_idx
  on public.attendance_days (org_id, work_date desc, status, user_id);

-- 9. RLS for all new tables
alter table public.remote_work_requests enable row level security;
alter table public.overtime_compoff_requests enable row level security;
alter table public.helpdesk_tickets enable row level security;
alter table public.employee_documents enable row level security;
alter table public.payroll_periods enable row level security;
alter table public.approval_delegations enable row level security;
alter table public.notifications enable row level security;

create policy "View own or managed remote work"
  on public.remote_work_requests for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_manager_of(user_id)) or (select private.can_read_reports(org_id, (select private.current_branch_id()))));
create policy "Active users request remote work"
  on public.remote_work_requests for insert to authenticated
  with check ((select private.is_active_member(org_id)) and user_id = (select auth.uid()));
create policy "Users cancel or managers review remote work"
  on public.remote_work_requests for update to authenticated
  using (user_id = (select auth.uid()) or (select private.is_manager_of(user_id)))
  with check (user_id = (select auth.uid()) or (select private.is_manager_of(user_id)));

create policy "View own or managed overtime claims"
  on public.overtime_compoff_requests for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_manager_of(user_id)) or (select private.can_read_reports(org_id, (select private.current_branch_id()))));
create policy "Active users claim overtime"
  on public.overtime_compoff_requests for insert to authenticated
  with check ((select private.is_active_member(org_id)) and user_id = (select auth.uid()));
create policy "Users cancel or managers review overtime"
  on public.overtime_compoff_requests for update to authenticated
  using (user_id = (select auth.uid()) or (select private.is_manager_of(user_id)))
  with check (user_id = (select auth.uid()) or (select private.is_manager_of(user_id)));

create policy "View own or HR helpdesk tickets"
  on public.helpdesk_tickets for select to authenticated
  using (user_id = (select auth.uid()) or assigned_to = (select auth.uid()) or (select private.is_hr_or_admin(org_id)));
create policy "Active users create helpdesk tickets"
  on public.helpdesk_tickets for insert to authenticated
  with check ((select private.is_active_member(org_id)) and user_id = (select auth.uid()));
create policy "HR or assignee update helpdesk tickets"
  on public.helpdesk_tickets for update to authenticated
  using (user_id = (select auth.uid()) or assigned_to = (select auth.uid()) or (select private.is_hr_or_admin(org_id)))
  with check (user_id = (select auth.uid()) or assigned_to = (select auth.uid()) or (select private.is_hr_or_admin(org_id)));

create policy "View own or HR employee documents"
  on public.employee_documents for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_hr_or_admin(org_id)));
create policy "Active users upload own documents"
  on public.employee_documents for insert to authenticated
  with check ((select private.is_active_member(org_id)) and user_id = (select auth.uid()));
create policy "HR or admins verify documents"
  on public.employee_documents for update to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "Active members view payroll periods"
  on public.payroll_periods for select to authenticated
  using ((select private.is_active_member(org_id)));
create policy "HR or admins insert payroll periods"
  on public.payroll_periods for insert to authenticated
  with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins update payroll periods"
  on public.payroll_periods for update to authenticated
  using ((select private.is_hr_or_admin(org_id)))
  with check ((select private.is_hr_or_admin(org_id)));

create policy "View own or org delegations"
  on public.approval_delegations for select to authenticated
  using (delegator_id = (select auth.uid()) or delegate_id = (select auth.uid()) or (select private.is_hr_or_admin(org_id)));
create policy "Managers or admins manage delegations"
  on public.approval_delegations for insert to authenticated
  with check ((select private.is_active_member(org_id)) and (delegator_id = (select auth.uid()) or (select private.is_hr_or_admin(org_id))));
create policy "Managers or admins update delegations"
  on public.approval_delegations for update to authenticated
  using (delegator_id = (select auth.uid()) or (select private.is_hr_or_admin(org_id)))
  with check (delegator_id = (select auth.uid()) or (select private.is_hr_or_admin(org_id)));

create policy "Users view own notifications"
  on public.notifications for select to authenticated
  using (user_id = (select auth.uid()));
create policy "HR or admins insert notifications"
  on public.notifications for insert to authenticated
  with check ((select private.is_hr_or_admin(org_id)) or user_id = (select auth.uid()));
create policy "Users mark own notifications read"
  on public.notifications for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

-- 10. Server-aggregated scalable RPCs (SECURITY INVOKER)
create or replace function public.get_attendance_trend(
  p_org_id uuid,
  p_days integer default 14,
  p_end_date date default ((now() at time zone 'Asia/Kolkata')::date)
)
returns table (
  work_date date,
  present_count integer,
  late_count integer,
  half_day_count integer,
  leave_or_absent_count integer
)
language sql
stable
security invoker
set search_path = ''
as $$
  with series as (
    select generate_series(p_end_date - (p_days - 1), p_end_date, interval '1 day')::date as d
  )
  select
    s.d as work_date,
    count(ad.id) filter (where ad.status = 'present')::integer as present_count,
    count(ad.id) filter (where ad.status = 'late')::integer as late_count,
    count(ad.id) filter (where ad.status in ('half_day', 'incomplete'))::integer as half_day_count,
    count(ad.id) filter (where ad.status in ('on_leave', 'absent'))::integer as leave_or_absent_count
  from series s
  left join public.attendance_days ad
    on ad.work_date = s.d and ad.org_id = p_org_id
  group by s.d
  order by s.d asc;
$$;

revoke execute on function public.get_attendance_trend(uuid, integer, date) from PUBLIC, anon;
grant execute on function public.get_attendance_trend(uuid, integer, date) to authenticated;

create or replace function public.get_monthly_payroll_summary(
  p_org_id uuid,
  p_month_year text
)
returns table (
  user_id uuid,
  employee_code text,
  full_name text,
  branch_name text,
  department_name text,
  present_days integer,
  late_days integer,
  half_days integer,
  paid_leave_days numeric,
  unpaid_or_absent_days numeric,
  overtime_hours numeric,
  payable_days numeric
)
language sql
stable
security invoker
set search_path = ''
as $$
  with bounds as (
    select
      to_date(p_month_year || '-01', 'YYYY-MM-DD') as start_d,
      (to_date(p_month_year || '-01', 'YYYY-MM-DD') + interval '1 month - 1 day')::date as end_d
  )
  select
    p.id as user_id,
    p.employee_code,
    p.full_name,
    coalesce(b.name, 'Unassigned') as branch_name,
    coalesce(d.name, 'General') as department_name,
    count(ad.id) filter (where ad.status = 'present')::integer as present_days,
    count(ad.id) filter (where ad.status = 'late')::integer as late_days,
    count(ad.id) filter (where ad.status = 'half_day')::integer as half_days,
    coalesce(count(ad.id) filter (where ad.status = 'on_leave'), 0)::numeric as paid_leave_days,
    coalesce(count(ad.id) filter (where ad.status in ('absent', 'incomplete')), 0)::numeric as unpaid_or_absent_days,
    round(coalesce(sum(ad.overtime_minutes), 0) / 60.0, 2) as overtime_hours,
    (
      count(ad.id) filter (where ad.status in ('present', 'late', 'holiday', 'week_off', 'on_leave'))
      + count(ad.id) filter (where ad.status = 'half_day') * 0.5
    )::numeric as payable_days
  from public.profiles p
  cross join bounds
  left join public.branches b on b.id = p.branch_id
  left join public.departments d on d.id = p.department_id
  left join public.attendance_days ad
    on ad.user_id = p.id
    and ad.work_date between bounds.start_d and bounds.end_d
  where p.org_id = p_org_id
    and p.account_status = 'active'
  group by p.id, p.employee_code, p.full_name, b.name, d.name
  order by p.full_name asc;
$$;

revoke execute on function public.get_monthly_payroll_summary(uuid, text) from PUBLIC, anon;
grant execute on function public.get_monthly_payroll_summary(uuid, text) to authenticated;
