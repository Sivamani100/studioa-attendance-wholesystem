-- 0010_rich_sample_data.sql
-- Comprehensive sample data across every table for testing, demos, and multi-branch scale.

do $$
declare
  v_org_id uuid;
  v_admin_id uuid;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;

  -- Branches
  v_hq_id uuid;
  v_blr_id uuid;
  v_mum_id uuid;
  v_che_id uuid;

  -- Departments
  v_eng_id uuid;
  v_ops_id uuid;
  v_hr_id uuid;
  v_fin_id uuid;
  v_sup_id uuid;
  v_sal_id uuid;

  -- Teams
  v_t_plat uuid;
  v_t_mob uuid;
  v_t_ops uuid;
  v_t_hr uuid;
  v_t_sup uuid;
  v_t_sal uuid;

  -- Designations
  v_d_staff uuid;
  v_d_sr uuid;
  v_d_lead uuid;
  v_d_mgr uuid;
  v_d_hr uuid;

  -- Locations
  v_loc_hq uuid;
  v_loc_blr uuid;
  v_loc_mum uuid;
  v_loc_che uuid;

  -- Shifts
  v_sh_flex uuid;
  v_sh_fixed uuid;
  v_sh_morn uuid;
  v_sh_eve uuid;
  v_sh_night uuid;
  v_sh_split uuid;

  -- Leave types
  v_lt_cl uuid;
  v_lt_sl uuid;
  v_lt_el uuid;
  v_lt_ul uuid;

  -- Sample user IDs
  u_hr uuid := '11111111-1111-4111-8111-111111110001';
  u_mgr1 uuid := '11111111-1111-4111-8111-111111110002';
  u_mgr2 uuid := '11111111-1111-4111-8111-111111110003';
  u_ba_blr uuid := '11111111-1111-4111-8111-111111110004';
  u_aud uuid := '11111111-1111-4111-8111-111111110005';
  u_emp1 uuid := '11111111-1111-4111-8111-111111110006';
  u_emp2 uuid := '11111111-1111-4111-8111-111111110007';
  u_emp3 uuid := '11111111-1111-4111-8111-111111110008';
  u_emp4 uuid := '11111111-1111-4111-8111-111111110009';
  u_emp5 uuid := '11111111-1111-4111-8111-111111110010';
  u_emp6 uuid := '11111111-1111-4111-8111-111111110011';
  u_emp7 uuid := '11111111-1111-4111-8111-111111110012';
  u_pend1 uuid := '11111111-1111-4111-8111-111111110013';
  u_pend2 uuid := '11111111-1111-4111-8111-111111110014';
  u_rej1 uuid := '11111111-1111-4111-8111-111111110015';

  v_kiosk1 uuid;
  v_kiosk2 uuid;
  v_pol1 uuid;
  v_pol2 uuid;
  v_enr_pend1 uuid;

  v_d integer;
  v_work_date date;
  v_emp uuid;
  v_active_emps uuid[];
  v_idx integer;
  v_status text;
  v_in_ts timestamptz;
  v_out_ts timestamptz;
begin
  select id into v_org_id from public.organizations where slug = 'default-company';
  select id into v_admin_id from public.profiles where email = 'mallipurapusiva@gmail.com' limit 1;
  if v_admin_id is null then
    select id into v_admin_id from public.profiles where org_id = v_org_id limit 1;
  end if;

  -- Branches
  select id into v_hq_id from public.branches where org_id = v_org_id and code = 'HQ';
  insert into public.branches (org_id, name, code, address, timezone, default_week_offs)
  values
    (v_org_id, 'Bengaluru Tech Park', 'BLR', 'Outer Ring Road, Bellandur, Bengaluru', 'Asia/Kolkata', array[0]::smallint[]),
    (v_org_id, 'Mumbai BKC Hub', 'MUM', 'Bandra Kurla Complex, Mumbai', 'Asia/Kolkata', array[0]::smallint[]),
    (v_org_id, 'Chennai OMR Tower', 'CHE', 'Taramani IT Corridor, Chennai', 'Asia/Kolkata', array[0]::smallint[])
  on conflict (org_id, code) do nothing;

  select id into v_blr_id from public.branches where org_id = v_org_id and code = 'BLR';
  select id into v_mum_id from public.branches where org_id = v_org_id and code = 'MUM';
  select id into v_che_id from public.branches where org_id = v_org_id and code = 'CHE';

  -- Departments
  select id into v_eng_id from public.departments where org_id = v_org_id and code = 'ENG';
  select id into v_ops_id from public.departments where org_id = v_org_id and code = 'OPS';
  if not exists (select 1 from public.departments where org_id = v_org_id and code = 'HR') then
    insert into public.departments (org_id, branch_id, name, code) values (v_org_id, v_hq_id, 'Human Resources', 'HR');
  end if;
  if not exists (select 1 from public.departments where org_id = v_org_id and code = 'FIN') then
    insert into public.departments (org_id, branch_id, name, code) values (v_org_id, v_mum_id, 'Finance & Payroll', 'FIN');
  end if;
  if not exists (select 1 from public.departments where org_id = v_org_id and code = 'SUP') then
    insert into public.departments (org_id, branch_id, name, code) values (v_org_id, v_blr_id, 'Customer Support', 'SUP');
  end if;
  if not exists (select 1 from public.departments where org_id = v_org_id and code = 'SAL') then
    insert into public.departments (org_id, branch_id, name, code) values (v_org_id, v_che_id, 'Field Sales', 'SAL');
  end if;

  select id into v_hr_id from public.departments where org_id = v_org_id and code = 'HR';
  select id into v_fin_id from public.departments where org_id = v_org_id and code = 'FIN';
  select id into v_sup_id from public.departments where org_id = v_org_id and code = 'SUP';
  select id into v_sal_id from public.departments where org_id = v_org_id and code = 'SAL';

  -- Teams
  select id into v_t_plat from public.teams where org_id = v_org_id and name = 'Platform Core';
  select id into v_t_ops from public.teams where org_id = v_org_id and name = 'Branch Operations';
  if not exists (select 1 from public.teams where org_id = v_org_id and name = 'Mobile & Kiosk') then
    insert into public.teams (org_id, branch_id, department_id, name, max_concurrent_leave) values (v_org_id, v_blr_id, v_eng_id, 'Mobile & Kiosk', 2);
  end if;
  if not exists (select 1 from public.teams where org_id = v_org_id and name = 'People Ops') then
    insert into public.teams (org_id, branch_id, department_id, name, max_concurrent_leave) values (v_org_id, v_hq_id, v_hr_id, 'People Ops', 1);
  end if;
  if not exists (select 1 from public.teams where org_id = v_org_id and name = 'Enterprise Support') then
    insert into public.teams (org_id, branch_id, department_id, name, max_concurrent_leave) values (v_org_id, v_blr_id, v_sup_id, 'Enterprise Support', 2);
  end if;
  if not exists (select 1 from public.teams where org_id = v_org_id and name = 'Field Growth') then
    insert into public.teams (org_id, branch_id, department_id, name, max_concurrent_leave) values (v_org_id, v_che_id, v_sal_id, 'Field Growth', 2);
  end if;

  select id into v_t_mob from public.teams where org_id = v_org_id and name = 'Mobile & Kiosk';
  select id into v_t_hr from public.teams where org_id = v_org_id and name = 'People Ops';
  select id into v_t_sup from public.teams where org_id = v_org_id and name = 'Enterprise Support';
  select id into v_t_sal from public.teams where org_id = v_org_id and name = 'Field Growth';

  select id into v_d_staff from public.designations where org_id = v_org_id and name = 'Staff Member';
  select id into v_d_sr from public.designations where org_id = v_org_id and name = 'Senior Associate';
  select id into v_d_lead from public.designations where org_id = v_org_id and name = 'Team Lead';
  select id into v_d_mgr from public.designations where org_id = v_org_id and name = 'Manager';
  select id into v_d_hr from public.designations where org_id = v_org_id and name = 'HR Administrator';

  -- Locations
  select id into v_loc_hq from public.locations where org_id = v_org_id and name = 'HQ Main Campus';
  if not exists (select 1 from public.locations where org_id = v_org_id and name = 'Bengaluru Campus') then
    insert into public.locations (org_id, branch_id, name, address, latitude, longitude, radius_meters, is_active)
    values (v_org_id, v_blr_id, 'Bengaluru Campus', 'Bellandur ORR, Bengaluru', 12.9279, 77.6762, 150, true);
  end if;
  if not exists (select 1 from public.locations where org_id = v_org_id and name = 'Mumbai BKC Center') then
    insert into public.locations (org_id, branch_id, name, address, latitude, longitude, radius_meters, is_active)
    values (v_org_id, v_mum_id, 'Mumbai BKC Center', 'G Block BKC, Mumbai', 19.0653, 72.8680, 120, true);
  end if;
  if not exists (select 1 from public.locations where org_id = v_org_id and name = 'Chennai OMR Tower') then
    insert into public.locations (org_id, branch_id, name, address, latitude, longitude, radius_meters, is_active)
    values (v_org_id, v_che_id, 'Chennai OMR Tower', 'Taramani, Chennai', 12.9866, 80.2432, 140, true);
  end if;

  select id into v_loc_blr from public.locations where org_id = v_org_id and name = 'Bengaluru Campus';
  select id into v_loc_mum from public.locations where org_id = v_org_id and name = 'Mumbai BKC Center';
  select id into v_loc_che from public.locations where org_id = v_org_id and name = 'Chennai OMR Tower';

  -- Shifts (Morning, Evening, Night, Split in addition to Flexible & Standard Fixed)
  insert into public.shifts (org_id, name, shift_type, start_time, end_time, split_start_2, split_end_2, grace_minutes, full_day_minutes, half_day_minutes, overtime_threshold_minutes)
  values
    (v_org_id, 'Morning Shift (08:00-16:00)', 'fixed', '08:00', '16:00', null, null, 15, 480, 240, 520),
    (v_org_id, 'Evening Shift (14:00-22:00)', 'fixed', '14:00', '22:00', null, null, 15, 480, 240, 520),
    (v_org_id, 'Night Support (22:00-06:00)', 'night', '22:00', '06:00', null, null, 15, 480, 240, 540),
    (v_org_id, 'Split Field Shift (07:00-20:00)', 'split', '07:00', '11:00', '16:00', '20:00', 15, 480, 240, 540)
  on conflict (org_id, name) do nothing;

  select id into v_sh_flex from public.shifts where org_id = v_org_id and name = 'Flexible 8h (08:00-20:00)';
  select id into v_sh_fixed from public.shifts where org_id = v_org_id and name = 'Standard Fixed (09:30-17:30)';
  select id into v_sh_morn from public.shifts where org_id = v_org_id and name = 'Morning Shift (08:00-16:00)';
  select id into v_sh_eve from public.shifts where org_id = v_org_id and name = 'Evening Shift (14:00-22:00)';
  select id into v_sh_night from public.shifts where org_id = v_org_id and name = 'Night Support (22:00-06:00)';
  select id into v_sh_split from public.shifts where org_id = v_org_id and name = 'Split Field Shift (07:00-20:00)';

  select id into v_lt_cl from public.leave_types where org_id = v_org_id and code = 'CL';
  select id into v_lt_sl from public.leave_types where org_id = v_org_id and code = 'SL';
  select id into v_lt_el from public.leave_types where org_id = v_org_id and code = 'EL';
  select id into v_lt_ul from public.leave_types where org_id = v_org_id and code = 'UL';

  -- Sample Auth Users (password: DemoPass@123!)
  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, email_change, email_change_token_new, recovery_token
  )
  select
    '00000000-0000-0000-0000-000000000000'::uuid,
    u.uid,
    'authenticated',
    'authenticated',
    u.email,
    extensions.crypt('DemoPass@123!', extensions.gen_salt('bf')),
    now(),
    jsonb_build_object('provider', 'email', 'providers', array['email'], 'org_id', v_org_id, 'user_role', u.role),
    jsonb_build_object('full_name', u.full_name, 'email', u.email),
    now() - interval '30 days',
    now(),
    '', '', '', ''
  from (values
    (u_hr, 'ananya.hr@gateway.example', 'Ananya Rao', 'hr_admin'),
    (u_mgr1, 'rohan.lead@gateway.example', 'Rohan Verma', 'manager'),
    (u_mgr2, 'deepika.ops@gateway.example', 'Deepika Menon', 'manager'),
    (u_ba_blr, 'karthik.blr@gateway.example', 'Karthik Nair', 'branch_admin'),
    (u_aud, 'meera.audit@gateway.example', 'Meera Iyer', 'auditor'),
    (u_emp1, 'aarav.sharma@gateway.example', 'Aarav Sharma', 'employee'),
    (u_emp2, 'priya.reddy@gateway.example', 'Priya Reddy', 'employee'),
    (u_emp3, 'vikram.joshi@gateway.example', 'Vikram Joshi', 'employee'),
    (u_emp4, 'sneha.patel@gateway.example', 'Sneha Patel', 'employee'),
    (u_emp5, 'arjun.kulkarni@gateway.example', 'Arjun Kulkarni', 'employee'),
    (u_emp6, 'divya.krishnan@gateway.example', 'Divya Krishnan', 'employee'),
    (u_emp7, 'nikhil.das@gateway.example', 'Nikhil Das', 'employee'),
    (u_pend1, 'rahul.new@gateway.example', 'Rahul Deshmukh', 'employee'),
    (u_pend2, 'pooja.new@gateway.example', 'Pooja Varma', 'employee'),
    (u_rej1, 'kiran.retry@gateway.example', 'Kiran Babu', 'employee')
  ) as u(uid, email, full_name, role)
  on conflict (id) do nothing;

  insert into auth.identities (
    id, user_id, identity_data, provider, provider_id, last_sign_in_at, created_at, updated_at
  )
  select
    u.uid,
    u.uid,
    jsonb_build_object('sub', u.uid::text, 'email', u.email),
    'email',
    u.uid::text,
    now(),
    now(),
    now()
  from (values
    (u_hr, 'ananya.hr@gateway.example'),
    (u_mgr1, 'rohan.lead@gateway.example'),
    (u_mgr2, 'deepika.ops@gateway.example'),
    (u_ba_blr, 'karthik.blr@gateway.example'),
    (u_aud, 'meera.audit@gateway.example'),
    (u_emp1, 'aarav.sharma@gateway.example'),
    (u_emp2, 'priya.reddy@gateway.example'),
    (u_emp3, 'vikram.joshi@gateway.example'),
    (u_emp4, 'sneha.patel@gateway.example'),
    (u_emp5, 'arjun.kulkarni@gateway.example'),
    (u_emp6, 'divya.krishnan@gateway.example'),
    (u_emp7, 'nikhil.das@gateway.example'),
    (u_pend1, 'rahul.new@gateway.example'),
    (u_pend2, 'pooja.new@gateway.example'),
    (u_rej1, 'kiran.retry@gateway.example')
  ) as u(uid, email)
  on conflict (provider_id, provider) do nothing;

  -- Profiles
  insert into public.profiles (
    id, org_id, branch_id, department_id, team_id, designation_id, manager_id,
    employee_code, full_name, email, phone, joining_date, role, account_status, rejection_reason, approved_by, approved_at
  ) values
    (u_hr, v_org_id, v_hq_id, v_hr_id, v_t_hr, v_d_hr, v_admin_id, 'EMP-1001', 'Ananya Rao', 'ananya.hr@gateway.example', '+919849010001', v_today - 365, 'hr_admin', 'active', null, v_admin_id, now() - interval '30 days'),
    (u_mgr1, v_org_id, v_hq_id, v_eng_id, v_t_plat, v_d_mgr, v_admin_id, 'EMP-1002', 'Rohan Verma', 'rohan.lead@gateway.example', '+919849010002', v_today - 300, 'manager', 'active', null, v_admin_id, now() - interval '30 days'),
    (u_mgr2, v_org_id, v_hq_id, v_ops_id, v_t_ops, v_d_mgr, v_admin_id, 'EMP-1003', 'Deepika Menon', 'deepika.ops@gateway.example', '+919849010003', v_today - 280, 'manager', 'active', null, v_admin_id, now() - interval '30 days'),
    (u_ba_blr, v_org_id, v_blr_id, v_eng_id, v_t_mob, v_d_lead, v_admin_id, 'EMP-1004', 'Karthik Nair', 'karthik.blr@gateway.example', '+919849010004', v_today - 240, 'branch_admin', 'active', null, v_admin_id, now() - interval '30 days'),
    (u_aud, v_org_id, v_mum_id, v_fin_id, v_t_hr, v_d_sr, v_admin_id, 'EMP-1005', 'Meera Iyer', 'meera.audit@gateway.example', '+919849010005', v_today - 210, 'auditor', 'active', null, v_admin_id, now() - interval '30 days'),
    (u_emp1, v_org_id, v_hq_id, v_eng_id, v_t_plat, v_d_sr, u_mgr1, 'EMP-1006', 'Aarav Sharma', 'aarav.sharma@gateway.example', '+919849010006', v_today - 180, 'employee', 'active', null, u_hr, now() - interval '25 days'),
    (u_emp2, v_org_id, v_hq_id, v_ops_id, v_t_ops, v_d_staff, u_mgr2, 'EMP-1007', 'Priya Reddy', 'priya.reddy@gateway.example', '+919849010007', v_today - 150, 'employee', 'active', null, u_hr, now() - interval '25 days'),
    (u_emp3, v_org_id, v_blr_id, v_eng_id, v_t_mob, v_d_sr, u_ba_blr, 'EMP-1008', 'Vikram Joshi', 'vikram.joshi@gateway.example', '+919849010008', v_today - 120, 'employee', 'active', null, u_hr, now() - interval '20 days'),
    (u_emp4, v_org_id, v_blr_id, v_sup_id, v_t_sup, v_d_staff, u_ba_blr, 'EMP-1009', 'Sneha Patel', 'sneha.patel@gateway.example', '+919849010009', v_today - 90, 'employee', 'active', null, u_hr, now() - interval '20 days'),
    (u_emp5, v_org_id, v_mum_id, v_fin_id, v_t_hr, v_d_sr, u_hr, 'EMP-1010', 'Arjun Kulkarni', 'arjun.kulkarni@gateway.example', '+919849010010', v_today - 75, 'employee', 'active', null, u_hr, now() - interval '15 days'),
    (u_emp6, v_org_id, v_che_id, v_sal_id, v_t_sal, v_d_staff, u_mgr2, 'EMP-1011', 'Divya Krishnan', 'divya.krishnan@gateway.example', '+919849010011', v_today - 60, 'employee', 'active', null, u_hr, now() - interval '15 days'),
    (u_emp7, v_org_id, v_che_id, v_sup_id, v_t_sup, v_d_staff, u_ba_blr, 'EMP-1012', 'Nikhil Das', 'nikhil.das@gateway.example', '+919849010012', v_today - 45, 'employee', 'active', null, u_hr, now() - interval '10 days'),
    (u_pend1, v_org_id, v_hq_id, v_eng_id, v_t_plat, v_d_staff, u_mgr1, 'EMP-1013', 'Rahul Deshmukh', 'rahul.new@gateway.example', '+919849010013', v_today, 'employee', 'pending', null, null, null),
    (u_pend2, v_org_id, v_blr_id, v_sup_id, v_t_sup, v_d_staff, u_ba_blr, 'EMP-1014', 'Pooja Varma', 'pooja.new@gateway.example', '+919849010014', v_today, 'employee', 'pending', null, null, null),
    (u_rej1, v_org_id, v_hq_id, v_ops_id, v_t_ops, v_d_staff, u_mgr2, 'EMP-1015', 'Kiran Babu', 'kiran.retry@gateway.example', '+919849010015', v_today - 3, 'employee', 'rejected', 'Face capture was blurry in low light. Please recapture near a window.', null, null)
  on conflict (id) do nothing;

  -- Assign locations
  insert into public.employee_locations (org_id, user_id, location_id, is_primary, assigned_by)
  values
    (v_org_id, u_hr, v_loc_hq, true, v_admin_id),
    (v_org_id, u_mgr1, v_loc_hq, true, v_admin_id),
    (v_org_id, u_mgr2, v_loc_hq, true, v_admin_id),
    (v_org_id, u_emp1, v_loc_hq, true, v_admin_id),
    (v_org_id, u_emp2, v_loc_hq, true, v_admin_id),
    (v_org_id, u_ba_blr, v_loc_blr, true, v_admin_id),
    (v_org_id, u_emp3, v_loc_blr, true, v_admin_id),
    (v_org_id, u_emp4, v_loc_blr, true, v_admin_id),
    (v_org_id, u_aud, v_loc_mum, true, v_admin_id),
    (v_org_id, u_emp5, v_loc_mum, true, v_admin_id),
    (v_org_id, u_emp6, v_loc_che, true, v_admin_id),
    (v_org_id, u_emp7, v_loc_che, true, v_admin_id)
  on conflict (user_id, location_id) do nothing;

  -- Shift assignments across Flexible, Fixed, Morning, Evening, Night, Split
  if not exists (select 1 from public.shift_assignments where org_id = v_org_id and scope_type = 'person') then
    insert into public.shift_assignments (org_id, scope_type, target_user_id, shift_id, effective_from, assigned_by, notes) values
      (v_org_id, 'person', u_emp1, v_sh_flex, v_today - 30, v_admin_id, 'Engineering flexible'),
      (v_org_id, 'person', u_emp2, v_sh_fixed, v_today - 30, v_admin_id, 'Operations fixed'),
      (v_org_id, 'person', u_emp3, v_sh_morn, v_today - 30, v_admin_id, 'Early morning shift'),
      (v_org_id, 'person', u_emp4, v_sh_eve, v_today - 30, v_admin_id, 'Support evening shift'),
      (v_org_id, 'person', u_emp6, v_sh_split, v_today - 30, v_admin_id, 'Field split shift'),
      (v_org_id, 'person', u_emp7, v_sh_night, v_today - 30, v_admin_id, 'Night support shift');
  end if;

  -- Consents & Face Enrollments
  insert into public.user_consents (org_id, user_id, consent_type, policy_version, accepted_at)
  select v_org_id, id, 'face_and_location', 'v1.0', now() - interval '15 days'
  from public.profiles where org_id = v_org_id
  on conflict do nothing;

  if not exists (select 1 from public.face_enrollments where org_id = v_org_id) then
    insert into public.face_enrollments (org_id, user_id, status, straight_photo_path, left_photo_path, right_photo_path, reviewed_by, reviewed_at)
    values
      (v_org_id, u_emp1, 'active', v_org_id || '/' || u_emp1 || '/straight.jpg', v_org_id || '/' || u_emp1 || '/left.jpg', v_org_id || '/' || u_emp1 || '/right.jpg', u_hr, now() - interval '14 days'),
      (v_org_id, u_emp2, 'active', v_org_id || '/' || u_emp2 || '/straight.jpg', v_org_id || '/' || u_emp2 || '/left.jpg', v_org_id || '/' || u_emp2 || '/right.jpg', u_hr, now() - interval '14 days'),
      (v_org_id, u_pend1, 'pending', v_org_id || '/' || u_pend1 || '/straight.jpg', v_org_id || '/' || u_pend1 || '/left.jpg', v_org_id || '/' || u_pend1 || '/right.jpg', null, null),
      (v_org_id, u_pend2, 'pending', v_org_id || '/' || u_pend2 || '/straight.jpg', v_org_id || '/' || u_pend2 || '/left.jpg', v_org_id || '/' || u_pend2 || '/right.jpg', null, null)
    returning id into v_enr_pend1;
  end if;

  -- 14 days of realistic attendance_days + events for active staff
  v_active_emps := array[v_admin_id, u_hr, u_mgr1, u_mgr2, u_ba_blr, u_aud, u_emp1, u_emp2, u_emp3, u_emp4, u_emp5, u_emp6, u_emp7];

  for d_offset in 0..13 loop
    v_work_date := v_today - d_offset;
    v_idx := 0;
    foreach v_emp in array v_active_emps loop
      v_idx := v_idx + 1;
      -- Leave some unmarked today for Realistic Roll-Call (last 3 employees unmarked today)
      if d_offset = 0 and v_idx >= 11 then
        continue;
      end if;

      if extract(dow from v_work_date) = 0 then
        v_status := 'week_off';
        v_in_ts := null;
        v_out_ts := null;
      elsif d_offset = 0 then
        if v_idx <= 7 then v_status := 'present';
        elsif v_idx <= 9 then v_status := 'late';
        else v_status := 'incomplete';
        end if;
        v_in_ts := (v_work_date::timestamp + time '09:20' + (v_idx * interval '4 minutes')) at time zone 'Asia/Kolkata';
        v_out_ts := case when v_status = 'incomplete' then null else (v_work_date::timestamp + time '18:10') at time zone 'Asia/Kolkata' end;
      else
        if (v_idx + d_offset) % 13 = 0 then
          v_status := 'on_leave';
          v_in_ts := null; v_out_ts := null;
        elsif (v_idx + d_offset) % 11 = 0 then
          v_status := 'half_day';
          v_in_ts := (v_work_date::timestamp + time '09:30') at time zone 'Asia/Kolkata';
          v_out_ts := (v_work_date::timestamp + time '14:00') at time zone 'Asia/Kolkata';
        elsif (v_idx + d_offset) % 6 = 0 then
          v_status := 'late';
          v_in_ts := (v_work_date::timestamp + time '10:15') at time zone 'Asia/Kolkata';
          v_out_ts := (v_work_date::timestamp + time '18:30') at time zone 'Asia/Kolkata';
        elsif (v_idx + d_offset) % 17 = 0 then
          v_status := 'absent';
          v_in_ts := null; v_out_ts := null;
        else
          v_status := 'present';
          v_in_ts := (v_work_date::timestamp + time '09:15' + ((v_idx % 4) * interval '3 minutes')) at time zone 'Asia/Kolkata';
          v_out_ts := (v_work_date::timestamp + time '18:20' + ((v_idx % 3) * interval '15 minutes')) at time zone 'Asia/Kolkata';
        end if;
      end if;

      insert into public.attendance_days (
        org_id, user_id, work_date, shift_id, first_check_in_at, last_check_out_at,
        worked_minutes, overtime_minutes, late_minutes, status, is_manual, manual_reason
      ) values (
        v_org_id, v_emp, v_work_date, v_sh_flex, v_in_ts, v_out_ts,
        case when v_in_ts is not null and v_out_ts is not null then greatest(0, extract(epoch from (v_out_ts - v_in_ts))::int / 60) else 0 end,
        case when v_idx % 5 = 0 and v_status = 'present' then 45 else 0 end,
        case when v_status = 'late' then 25 else 0 end,
        v_status,
        (v_idx = 4 and d_offset = 2),
        case when (v_idx = 4 and d_offset = 2) then 'Biometric kiosk offline during power cut' else null end
      )
      on conflict (user_id, work_date) do nothing;

      if v_in_ts is not null and d_offset <= 2 then
        insert into public.attendance_events (
          org_id, user_id, work_date, event_type, source, recorded_at, location_id,
          distance_meters, liveness_passed, face_match_score, face_provider, is_manual, manual_reason, marked_by
        ) values (
          v_org_id, v_emp, v_work_date, 'check_in',
          case when v_idx % 4 = 0 then 'kiosk' else 'mobile' end,
          v_in_ts, v_loc_hq, 24.5, true, 0.89, 'insightface-buffalo_l', false, null, v_emp
        );
      end if;
    end loop;
  end loop;

  -- Leave balances & requests
  insert into public.leave_balances (org_id, user_id, leave_type_id, leave_year, credited, carried_forward, adjustments, used_approved)
  select v_org_id, p.id, lt.id, extract(year from v_today)::int, lt.yearly_quota,
         case when lt.code = 'EL' then 4 else 0 end, 0,
         case when lt.code = 'CL' then 2 else 1 end
  from public.profiles p
  cross join public.leave_types lt
  where p.org_id = v_org_id and p.account_status = 'active' and lt.org_id = v_org_id
  on conflict (user_id, leave_type_id, leave_year) do nothing;

  if not exists (select 1 from public.leave_requests where org_id = v_org_id) then
    insert into public.leave_requests (org_id, user_id, leave_type_id, start_date, end_date, is_half_day, working_days_count, reason, status, reviewed_by, reviewed_at)
    values
      (v_org_id, u_emp1, v_lt_cl, v_today + 3, v_today + 4, false, 2, 'Family function in hometown', 'pending', null, null),
      (v_org_id, u_emp3, v_lt_sl, v_today + 1, v_today + 1, false, 1, 'Dental appointment', 'pending', null, null),
      (v_org_id, u_emp5, v_lt_el, v_today - 5, v_today - 4, false, 2, 'Annual travel', 'approved', u_hr, now() - interval '6 days'),
      (v_org_id, u_emp6, v_lt_cl, v_today + 10, v_today + 11, false, 2, 'Personal work', 'rejected', u_mgr2, now() - interval '1 day');
  end if;

  -- Corrections, shift swaps, kiosk devices, policies, remote work, overtime, helpdesk, docs, payroll, delegations, notifications
  if not exists (select 1 from public.attendance_correction_requests where org_id = v_org_id) then
    insert into public.attendance_correction_requests (org_id, user_id, work_date, request_type, requested_check_in_at, requested_check_out_at, reason, status)
    values
      (v_org_id, u_emp2, v_today - 1, 'missed_checkout', (v_today - 1)::timestamp + time '09:30', (v_today - 1)::timestamp + time '18:15', 'Forgot to tap check-out before boarding cab', 'pending'),
      (v_org_id, u_emp4, v_today - 2, 'face_fallback', (v_today - 2)::timestamp + time '14:00', (v_today - 2)::timestamp + time '22:00', 'Phone front camera foggy in rain (3 attempts failed)', 'pending');
  end if;

  if not exists (select 1 from public.kiosk_devices where org_id = v_org_id) then
    insert into public.kiosk_devices (org_id, branch_id, location_id, name, device_code, is_active, is_locked, registered_by, last_seen_at)
    values
      (v_org_id, v_hq_id, v_loc_hq, 'HQ Lobby Tablet 1', 'KIOSK-HQ-01', true, true, v_admin_id, now() - interval '5 minutes'),
      (v_org_id, v_blr_id, v_loc_blr, 'BLR Reception Desk', 'KIOSK-BLR-01', true, true, u_ba_blr, now() - interval '12 minutes')
    returning id into v_kiosk1;
  end if;

  if not exists (select 1 from public.policies_announcements where org_id = v_org_id) then
    insert into public.policies_announcements (org_id, branch_id, kind, title, body_markdown, requires_ack, published_by)
    values
      (v_org_id, null, 'policy', 'Biometric & Location Privacy Policy (DPDP)', 'Face captures are used strictly for attendance verification and stored securely. No background GPS tracking is performed.', true, v_admin_id),
      (v_org_id, null, 'announcement', 'Year-End Month Closing Schedule', 'All attendance corrections and leave approvals must be submitted before the 28th for smooth payroll processing.', false, u_hr);
  end if;

  if not exists (select 1 from public.remote_work_requests where org_id = v_org_id) then
    insert into public.remote_work_requests (org_id, user_id, request_type, start_date, end_date, location_note, client_or_site, reason, status, reviewed_by, reviewed_at)
    values
      (v_org_id, u_emp1, 'wfh', v_today + 2, v_today + 2, 'Hyderabad Home', null, 'Deep architecture sprint focus day', 'pending', null, null),
      (v_org_id, u_emp6, 'field_visit', v_today, v_today, 'Guindy Industrial Estate', 'Tidel Client Site', 'Enterprise client onboarding visit', 'approved', u_mgr2, now() - interval '4 hours'),
      (v_org_id, u_emp3, 'on_duty', v_today + 5, v_today + 6, 'Bengaluru Expo', 'Cloud Summit', 'Representing company booth', 'pending', null, null);
  end if;

  if not exists (select 1 from public.overtime_compoff_requests where org_id = v_org_id) then
    insert into public.overtime_compoff_requests (org_id, user_id, work_date, extra_minutes, claim_type, comp_off_days, expires_at, reason, status)
    values
      (v_org_id, u_emp1, v_today - 3, 180, 'comp_off', 0.5, v_today + 60, 'Production release support window', 'pending'),
      (v_org_id, u_emp7, v_today - 7, 240, 'overtime_pay', 0, null, 'Weekend night shift incident bridge', 'approved');
  end if;

  if not exists (select 1 from public.helpdesk_tickets where org_id = v_org_id) then
    insert into public.helpdesk_tickets (org_id, user_id, ticket_no, category, priority, subject, description, assigned_to, status)
    values
      (v_org_id, u_emp4, 'TKT-1041', 'face_reset', 'high', 'Request face re-enrolment after glasses change', 'Updated prescription frames; verification takes 2 tries.', u_hr, 'open'),
      (v_org_id, u_emp2, 'TKT-1042', 'device_kiosk', 'medium', 'HQ Lobby Kiosk glare at 9 AM', 'Morning sunlight hits front camera angle at Gate 1.', v_admin_id, 'in_progress'),
      (v_org_id, u_emp5, 'TKT-1043', 'payroll', 'low', 'Confirm EL carry-forward count', 'Checking carried-forward balance from last cycle.', u_hr, 'resolved');
  end if;

  if not exists (select 1 from public.employee_documents where org_id = v_org_id) then
    insert into public.employee_documents (org_id, user_id, doc_type, title, file_path, verification_status, verified_by, verified_at)
    values
      (v_org_id, u_emp1, 'id_proof', 'Aadhaar Masked ID', v_org_id || '/' || u_emp1 || '/id.pdf', 'verified', u_hr, now() - interval '10 days'),
      (v_org_id, u_emp3, 'medical_certificate', 'Dental Prescription Note', v_org_id || '/' || u_emp3 || '/med.pdf', 'pending', null, null);
  end if;

  insert into public.payroll_periods (org_id, branch_id, month_year, status, locked_by, locked_at, notes)
  values
    (v_org_id, null, to_char(v_today - interval '1 month', 'YYYY-MM'), 'locked', v_admin_id, now() - interval '18 days', 'Previous month closed & exported'),
    (v_org_id, null, to_char(v_today, 'YYYY-MM'), 'open', null, null, 'Current active attendance cycle')
  on conflict do nothing;

  if not exists (select 1 from public.approval_delegations where org_id = v_org_id) then
    insert into public.approval_delegations (org_id, delegator_id, delegate_id, scope, start_date, end_date, is_active, reason)
    values
      (v_org_id, u_mgr1, u_hr, 'leave', v_today + 7, v_today + 12, true, 'Planned annual travel delegation');
  end if;

  if not exists (select 1 from public.shift_swap_requests where org_id = v_org_id) then
    insert into public.shift_swap_requests (org_id, requester_id, target_user_id, work_date, requested_shift_id, reason, status)
    values
      (v_org_id, u_emp4, u_emp3, v_today + 4, v_sh_morn, 'Need morning slot for family medical visit', 'pending');
  end if;

  if not exists (select 1 from public.notifications where org_id = v_org_id) then
    insert into public.notifications (org_id, user_id, kind, title, body, link_href)
    values
      (v_org_id, v_admin_id, 'approval', '2 New Staff Registrations Waiting', 'Rahul Deshmukh and Pooja Varma completed live 3-angle face capture.', '/approvals'),
      (v_org_id, v_admin_id, 'alert', '2 Pending Attendance Corrections', 'Review missed check-out and 3x face fallback requests.', '/approvals'),
      (v_org_id, v_admin_id, 'info', '1 Open Helpdesk Ticket', 'TKT-1041 requires face re-enrolment review.', '/helpdesk');
  end if;

  -- Sample audit log including self-action flag example
  insert into public.audit_logs (org_id, actor_id, target_user_id, action, entity_type, entity_id, new_values, reason, is_self_action)
  values
    (v_org_id, u_hr, u_emp1, 'user.approve', 'profile', u_emp1::text, jsonb_build_object('status', 'active'), 'Verified 3-angle face photos & assigned HQ', false),
    (v_org_id, u_mgr2, u_mgr2, 'attendance.manual_update', 'attendance_day', 'sample-self', jsonb_build_object('status', 'present'), 'Marked own check-in after network drop', true);
end;
$$;
