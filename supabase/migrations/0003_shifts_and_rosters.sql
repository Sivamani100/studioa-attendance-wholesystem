-- 0003_shifts_and_rosters.sql
-- Flexible, fixed, night, split, and rotating shifts, weekday rules, effective-dated assignments, and 6-tier precedence resolver.

create table public.shifts (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  name text not null,
  shift_type text not null default 'flexible'
    check (shift_type in ('fixed', 'flexible', 'night', 'split', 'rotating')),
  start_time time not null default '09:30',
  end_time time not null default '17:30',
  flex_window_start time,
  flex_window_end time,
  split_start_2 time,
  split_end_2 time,
  checkin_window_before_mins integer not null default 60 check (checkin_window_before_mins between 0 and 480),
  checkin_window_after_mins integer not null default 240 check (checkin_window_after_mins between 0 and 720),
  grace_minutes integer not null default 15 check (grace_minutes between 0 and 240),
  break_minutes integer not null default 60 check (break_minutes between 0 and 240),
  full_day_minutes integer not null default 480 check (full_day_minutes between 60 and 1440),
  half_day_minutes integer not null default 240 check (half_day_minutes between 30 and 720),
  overtime_threshold_minutes integer not null default 540 check (overtime_threshold_minutes >= full_day_minutes),
  is_default boolean not null default false,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (org_id, name)
);

create index shifts_org_id_idx on public.shifts (org_id);

create trigger shifts_set_updated_at
before update on public.shifts
for each row execute function private.set_updated_at();

create table public.shift_weekday_rules (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  shift_id uuid not null references public.shifts(id) on delete cascade,
  weekday smallint not null check (weekday between 0 and 6), -- 0=Sun..6=Sat
  start_time time,
  end_time time,
  full_day_minutes integer check (full_day_minutes between 60 and 1440),
  half_day_minutes integer check (half_day_minutes between 30 and 720),
  is_week_off boolean not null default false,
  created_at timestamptz not null default now(),
  unique (shift_id, weekday)
);

create index shift_weekday_rules_org_id_idx on public.shift_weekday_rules (org_id);
create index shift_weekday_rules_shift_id_idx on public.shift_weekday_rules (shift_id);

create table public.shift_assignments (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  scope_type text not null
    check (scope_type in ('person_date', 'roster', 'person', 'team', 'department', 'branch', 'company')),
  target_user_id uuid references public.profiles(id) on delete cascade,
  target_team_id uuid references public.teams(id) on delete cascade,
  target_department_id uuid references public.departments(id) on delete cascade,
  target_branch_id uuid references public.branches(id) on delete cascade,
  shift_id uuid not null references public.shifts(id) on delete cascade,
  effective_from date not null,
  effective_to date,
  is_published boolean not null default true,
  notes text,
  assigned_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (effective_to is null or effective_to >= effective_from),
  check (
    (scope_type in ('person_date', 'roster', 'person') and target_user_id is not null)
    or (scope_type = 'team' and target_team_id is not null)
    or (scope_type = 'department' and target_department_id is not null)
    or (scope_type = 'branch' and target_branch_id is not null)
    or (scope_type = 'company')
  )
);

create index shift_assignments_org_id_idx on public.shift_assignments (org_id);
create index shift_assignments_user_dates_idx on public.shift_assignments (target_user_id, effective_from, effective_to);
create index shift_assignments_team_dates_idx on public.shift_assignments (target_team_id, effective_from, effective_to);
create index shift_assignments_dept_dates_idx on public.shift_assignments (target_department_id, effective_from, effective_to);
create index shift_assignments_branch_dates_idx on public.shift_assignments (target_branch_id, effective_from, effective_to);
create index shift_assignments_shift_id_idx on public.shift_assignments (shift_id);

create trigger shift_assignments_set_updated_at
before update on public.shift_assignments
for each row execute function private.set_updated_at();

create table public.shift_swap_requests (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  requester_id uuid not null references public.profiles(id) on delete cascade,
  target_user_id uuid references public.profiles(id) on delete set null,
  work_date date not null,
  requested_shift_id uuid not null references public.shifts(id) on delete cascade,
  reason text not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  rejection_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index shift_swap_requests_org_id_idx on public.shift_swap_requests (org_id);
create index shift_swap_requests_requester_idx on public.shift_swap_requests (requester_id);

create trigger shift_swap_requests_set_updated_at
before update on public.shift_swap_requests
for each row execute function private.set_updated_at();

-- 6-tier precedence shift resolver:
-- 1. person_date -> 2. roster -> 3. person -> 4. team/department -> 5. branch -> 6. company -> org default shift
create or replace function public.resolve_user_shift(p_user_id uuid, p_work_date date)
returns table (
  shift_id uuid,
  shift_name text,
  shift_type text,
  scope_type text,
  effective_start_time time,
  effective_end_time time,
  flex_window_start time,
  flex_window_end time,
  grace_minutes integer,
  break_minutes integer,
  full_day_minutes integer,
  half_day_minutes integer,
  overtime_threshold_minutes integer,
  is_week_off boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  with user_ctx as (
    select p.id, p.org_id, p.branch_id, p.department_id, p.team_id,
           b.default_week_offs,
           extract(dow from p_work_date)::smallint as dow
    from public.profiles p
    left join public.branches b on b.id = p.branch_id
    where p.id = p_user_id
  ),
  ranked_assignment as (
    select
      sa.shift_id,
      sa.scope_type,
      case sa.scope_type
        when 'person_date' then 1
        when 'roster' then 2
        when 'person' then 3
        when 'team' then 4
        when 'department' then 5
        when 'branch' then 6
        when 'company' then 7
        else 8
      end as priority,
      sa.effective_from,
      sa.created_at
    from public.shift_assignments sa
    cross join user_ctx uc
    where sa.org_id = uc.org_id
      and sa.is_published = true
      and sa.effective_from <= p_work_date
      and (sa.effective_to is null or sa.effective_to >= p_work_date)
      and (
        (sa.scope_type in ('person_date', 'roster', 'person') and sa.target_user_id = uc.id)
        or (sa.scope_type = 'team' and sa.target_team_id = uc.team_id)
        or (sa.scope_type = 'department' and sa.target_department_id = uc.department_id)
        or (sa.scope_type = 'branch' and sa.target_branch_id = uc.branch_id)
        or (sa.scope_type = 'company')
      )
    order by priority asc, sa.effective_from desc, sa.created_at desc
    limit 1
  ),
  chosen_shift as (
    select
      s.*,
      coalesce(ra.scope_type, 'company_default') as resolved_scope
    from user_ctx uc
    left join ranked_assignment ra on true
    join public.shifts s on s.id = coalesce(
      ra.shift_id,
      (
        select s2.id
        from public.shifts s2
        where s2.org_id = uc.org_id and s2.is_active = true
        order by s2.is_default desc, s2.created_at asc
        limit 1
      )
    )
  )
  select
    cs.id as shift_id,
    cs.name as shift_name,
    cs.shift_type,
    cs.resolved_scope as scope_type,
    coalesce(swr.start_time, cs.start_time) as effective_start_time,
    coalesce(swr.end_time, cs.end_time) as effective_end_time,
    cs.flex_window_start,
    cs.flex_window_end,
    cs.grace_minutes,
    cs.break_minutes,
    coalesce(swr.full_day_minutes, cs.full_day_minutes) as full_day_minutes,
    coalesce(swr.half_day_minutes, cs.half_day_minutes) as half_day_minutes,
    cs.overtime_threshold_minutes,
    coalesce(swr.is_week_off, (uc.dow = any(coalesce(uc.default_week_offs, array[0]::smallint[])))) as is_week_off
  from chosen_shift cs
  cross join user_ctx uc
  left join public.shift_weekday_rules swr
    on swr.shift_id = cs.id and swr.weekday = uc.dow;
$$;

grant execute on function public.resolve_user_shift(uuid, date) to authenticated;
