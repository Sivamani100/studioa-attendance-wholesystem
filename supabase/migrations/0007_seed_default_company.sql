-- 0007_seed_default_company.sql
-- Idempotent seed for the primary organization, head office branch, flexible & fixed shifts, and default leave types.

do $$
declare
  v_org_id uuid;
  v_hq_branch_id uuid;
  v_eng_dept_id uuid;
  v_ops_dept_id uuid;
  v_flex_shift_id uuid;
  v_fixed_shift_id uuid;
begin
  select id into v_org_id from public.organizations where slug = 'default-company';
  if v_org_id is null then
    insert into public.organizations (
      name, slug, registered_address, contact_email, hr_contact_email, timezone,
      leave_year_start_month, financial_year_start_month, default_language, about_text
    ) values (
      'Gateway Attendance Enterprise',
      'default-company',
      'Head Office, Hyderabad, Telangana, India',
      'admin@company.example',
      'hr@company.example',
      'Asia/Kolkata',
      1,
      4,
      'en',
      'Centralized attendance, leave, and shift management system across all company branches.'
    )
    returning id into v_org_id;
  end if;

  select id into v_hq_branch_id from public.branches where org_id = v_org_id and code = 'HQ';
  if v_hq_branch_id is null then
    insert into public.branches (org_id, name, code, address, timezone, default_week_offs)
    values (v_org_id, 'Head Office (HQ)', 'HQ', 'HITEC City, Hyderabad', 'Asia/Kolkata', array[0]::smallint[])
    returning id into v_hq_branch_id;
  end if;

  if not exists (select 1 from public.locations where org_id = v_org_id and branch_id = v_hq_branch_id) then
    insert into public.locations (org_id, branch_id, name, address, latitude, longitude, radius_meters, is_active)
    values (v_org_id, v_hq_branch_id, 'HQ Main Campus', 'HITEC City, Hyderabad', 17.4435, 78.3772, 150, true);
  end if;

  select id into v_eng_dept_id from public.departments where org_id = v_org_id and code = 'ENG';
  if v_eng_dept_id is null then
    insert into public.departments (org_id, branch_id, name, code)
    values (v_org_id, v_hq_branch_id, 'Engineering', 'ENG')
    returning id into v_eng_dept_id;
  end if;

  select id into v_ops_dept_id from public.departments where org_id = v_org_id and code = 'OPS';
  if v_ops_dept_id is null then
    insert into public.departments (org_id, branch_id, name, code)
    values (v_org_id, v_hq_branch_id, 'Operations', 'OPS')
    returning id into v_ops_dept_id;
  end if;

  if not exists (select 1 from public.teams where org_id = v_org_id and name = 'Platform Core') then
    insert into public.teams (org_id, branch_id, department_id, name, max_concurrent_leave)
    values (v_org_id, v_hq_branch_id, v_eng_dept_id, 'Platform Core', 2);
  end if;

  if not exists (select 1 from public.teams where org_id = v_org_id and name = 'Branch Operations') then
    insert into public.teams (org_id, branch_id, department_id, name, max_concurrent_leave)
    values (v_org_id, v_hq_branch_id, v_ops_dept_id, 'Branch Operations', 3);
  end if;

  insert into public.designations (org_id, name, level)
  values
    (v_org_id, 'Staff Member', 1),
    (v_org_id, 'Senior Associate', 2),
    (v_org_id, 'Team Lead', 3),
    (v_org_id, 'Manager', 4),
    (v_org_id, 'HR Administrator', 5),
    (v_org_id, 'Director', 6)
  on conflict (org_id, name) do nothing;

  -- Flexible default shift (any 8h between 08:00 and 20:00) + Fixed fallback
  insert into public.shifts (
    org_id, name, shift_type, start_time, end_time, flex_window_start, flex_window_end,
    checkin_window_before_mins, checkin_window_after_mins, grace_minutes, break_minutes,
    full_day_minutes, half_day_minutes, overtime_threshold_minutes, is_default
  ) values (
    v_org_id, 'Flexible 8h (08:00-20:00)', 'flexible', '09:30', '18:30', '08:00', '20:00',
    60, 240, 30, 60, 480, 240, 540, true
  )
  on conflict (org_id, name) do nothing;

  select id into v_flex_shift_id from public.shifts where org_id = v_org_id and name = 'Flexible 8h (08:00-20:00)';

  insert into public.shifts (
    org_id, name, shift_type, start_time, end_time,
    checkin_window_before_mins, checkin_window_after_mins, grace_minutes, break_minutes,
    full_day_minutes, half_day_minutes, overtime_threshold_minutes, is_default
  ) values (
    v_org_id, 'Standard Fixed (09:30-17:30)', 'fixed', '09:30', '17:30',
    45, 180, 15, 45, 480, 240, 540, false
  )
  on conflict (org_id, name) do nothing;

  select id into v_fixed_shift_id from public.shifts where org_id = v_org_id and name = 'Standard Fixed (09:30-17:30)';

  if v_flex_shift_id is not null then
    -- Shorter Saturday rule (half-day / 4.5h)
    insert into public.shift_weekday_rules (org_id, shift_id, weekday, start_time, end_time, full_day_minutes, half_day_minutes, is_week_off)
    values
      (v_org_id, v_flex_shift_id, 0, null, null, null, null, true),
      (v_org_id, v_flex_shift_id, 6, '09:30', '14:00', 270, 150, false)
    on conflict (shift_id, weekday) do nothing;

    if not exists (
      select 1 from public.shift_assignments where org_id = v_org_id and scope_type = 'company'
    ) then
      insert into public.shift_assignments (org_id, scope_type, shift_id, effective_from, is_published, notes)
      values (v_org_id, 'company', v_flex_shift_id, date '2026-01-01', true, 'Company default flexible shift');
    end if;
  end if;

  -- Default leave types
  insert into public.leave_types (
    org_id, code, name, yearly_quota, accrual_frequency, carry_forward_limit,
    max_consecutive_days, min_notice_days, half_day_allowed, document_required, is_paid
  ) values
    (v_org_id, 'CL', 'Casual Leave', 12, 'yearly', 0, 3, 1, true, false, true),
    (v_org_id, 'SL', 'Sick Leave', 10, 'yearly', 0, 7, 0, true, true, true),
    (v_org_id, 'EL', 'Earned Leave', 15, 'monthly', 30, 15, 7, false, false, true),
    (v_org_id, 'UL', 'Unpaid Leave', 365, 'none', 0, 30, 0, true, false, false)
  on conflict (org_id, code) do nothing;

  -- Sample holidays
  insert into public.holidays (org_id, branch_id, holiday_date, name, is_optional)
  values
    (v_org_id, null, date '2027-01-01', 'New Year Day', false),
    (v_org_id, null, date '2027-01-14', 'Sankranti / Pongal', false),
    (v_org_id, null, date '2027-01-26', 'Republic Day', false),
    (v_org_id, null, date '2027-08-15', 'Independence Day', false),
    (v_org_id, null, date '2027-10-02', 'Gandhi Jayanti', false)
  on conflict do nothing;
end;
$$;
