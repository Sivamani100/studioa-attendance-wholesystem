-- 0008_hardening_advisors_fixes.sql
-- Fix all security and performance advisor findings:
-- 1. Convert public RPCs to SECURITY INVOKER and revoke EXECUTE from anon/PUBLIC.
-- 2. Add covering indexes for all remaining foreign keys.
-- 3. Split FOR ALL policies into FOR INSERT / UPDATE / DELETE to eliminate multiple permissive SELECT policies.

-- 1. Convert public RPCs to SECURITY INVOKER & revoke anon
revoke execute on function public.calculate_leave_working_days(uuid, date, date, boolean) from PUBLIC, anon;
revoke execute on function public.check_location_distance(uuid, double precision, double precision) from PUBLIC, anon;
revoke execute on function public.check_team_leave_overlap(uuid, date, date) from PUBLIC, anon;
revoke execute on function public.resolve_user_shift(uuid, date) from PUBLIC, anon;

alter function public.calculate_leave_working_days(uuid, date, date, boolean) security invoker;
alter function public.check_location_distance(uuid, double precision, double precision) security invoker;
alter function public.check_team_leave_overlap(uuid, date, date) security invoker;
alter function public.resolve_user_shift(uuid, date) security invoker;

-- 2. Covering indexes for all foreign keys
create index if not exists attendance_corrections_reviewed_by_idx on public.attendance_correction_requests (reviewed_by);
create index if not exists attendance_days_last_updated_by_idx on public.attendance_days (last_updated_by);
create index if not exists attendance_events_marked_by_idx on public.attendance_events (marked_by);
create index if not exists employee_locations_assigned_by_idx on public.employee_locations (assigned_by);
create index if not exists face_enrollments_reviewed_by_idx on public.face_enrollments (reviewed_by);
create index if not exists face_reenrollment_reviewed_by_idx on public.face_reenrollment_requests (reviewed_by);
create index if not exists kiosk_devices_registered_by_idx on public.kiosk_devices (registered_by);
create index if not exists leave_requests_reviewed_by_idx on public.leave_requests (reviewed_by);
create index if not exists policies_announcements_published_by_idx on public.policies_announcements (published_by);
create index if not exists profile_photo_requests_reviewed_by_idx on public.profile_photo_requests (reviewed_by);
create index if not exists profiles_approved_by_idx on public.profiles (approved_by);
create index if not exists shift_assignments_assigned_by_idx on public.shift_assignments (assigned_by);
create index if not exists shift_swap_requests_shift_idx on public.shift_swap_requests (requested_shift_id);
create index if not exists shift_swap_requests_reviewed_by_idx on public.shift_swap_requests (reviewed_by);
create index if not exists shift_swap_requests_target_user_idx on public.shift_swap_requests (target_user_id);

-- 3. Replace FOR ALL policies with INSERT / UPDATE / DELETE policies so SELECT has a single policy per table

drop policy if exists "HR or admins can manage branches" on public.branches;
create policy "HR or admins can insert branches" on public.branches for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins can update branches" on public.branches for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins can delete branches" on public.branches for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "HR or admins can manage departments" on public.departments;
create policy "HR or admins can insert departments" on public.departments for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins can update departments" on public.departments for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins can delete departments" on public.departments for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "HR or admins can manage teams" on public.teams;
create policy "HR or admins can insert teams" on public.teams for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins can update teams" on public.teams for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins can delete teams" on public.teams for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "HR or admins can manage designations" on public.designations;
create policy "HR or admins can insert designations" on public.designations for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins can update designations" on public.designations for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins can delete designations" on public.designations for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "Branch admins and HR/Admins can manage locations" on public.locations;
create policy "Branch admins and HR/Admins can insert locations" on public.locations for insert to authenticated with check ((select private.can_manage_branch(org_id, branch_id)));
create policy "Branch admins and HR/Admins can update locations" on public.locations for update to authenticated using ((select private.can_manage_branch(org_id, branch_id))) with check ((select private.can_manage_branch(org_id, branch_id)));
create policy "Branch admins and HR/Admins can delete locations" on public.locations for delete to authenticated using ((select private.can_manage_branch(org_id, branch_id)));

drop policy if exists "HR or branch admins can assign locations" on public.employee_locations;
create policy "HR or branch admins can insert employee locations" on public.employee_locations for insert to authenticated with check ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id)));
create policy "HR or branch admins can update employee locations" on public.employee_locations for update to authenticated using ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id))) with check ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id)));
create policy "HR or branch admins can delete employee locations" on public.employee_locations for delete to authenticated using ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id)));

drop policy if exists "HR or admins manage shifts" on public.shifts;
create policy "HR or admins insert shifts" on public.shifts for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins update shifts" on public.shifts for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins delete shifts" on public.shifts for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "HR or admins manage shift weekday rules" on public.shift_weekday_rules;
create policy "HR or admins insert shift weekday rules" on public.shift_weekday_rules for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins update shift weekday rules" on public.shift_weekday_rules for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins delete shift weekday rules" on public.shift_weekday_rules for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "HR or admins manage shift assignments" on public.shift_assignments;
create policy "HR or admins insert shift assignments" on public.shift_assignments for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins update shift assignments" on public.shift_assignments for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins delete shift assignments" on public.shift_assignments for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "Branch and org admins manage kiosks" on public.kiosk_devices;
create policy "Branch and org admins insert kiosks" on public.kiosk_devices for insert to authenticated with check ((select private.can_manage_branch(org_id, branch_id)));
create policy "Branch and org admins update kiosks" on public.kiosk_devices for update to authenticated using ((select private.can_manage_branch(org_id, branch_id))) with check ((select private.can_manage_branch(org_id, branch_id)));
create policy "Branch and org admins delete kiosks" on public.kiosk_devices for delete to authenticated using ((select private.can_manage_branch(org_id, branch_id)));

drop policy if exists "Managers HR and admins manage manual attendance days" on public.attendance_days;
create policy "Managers HR and admins insert attendance days" on public.attendance_days for insert to authenticated with check ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id)));
create policy "Managers HR and admins update attendance days" on public.attendance_days for update to authenticated using ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id))) with check ((select private.is_hr_or_admin(org_id)) or (select private.is_manager_of(user_id)));
create policy "Managers HR and admins delete attendance days" on public.attendance_days for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "HR or admins manage holidays" on public.holidays;
create policy "HR or admins insert holidays" on public.holidays for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins update holidays" on public.holidays for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins delete holidays" on public.holidays for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "HR or admins manage leave types" on public.leave_types;
create policy "HR or admins insert leave types" on public.leave_types for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins update leave types" on public.leave_types for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins delete leave types" on public.leave_types for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "HR or admins manage leave balances" on public.leave_balances;
create policy "HR or admins insert leave balances" on public.leave_balances for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins update leave balances" on public.leave_balances for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins delete leave balances" on public.leave_balances for delete to authenticated using ((select private.is_hr_or_admin(org_id)));

drop policy if exists "HR or admins manage policies" on public.policies_announcements;
create policy "HR or admins insert policies" on public.policies_announcements for insert to authenticated with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins update policies" on public.policies_announcements for update to authenticated using ((select private.is_hr_or_admin(org_id))) with check ((select private.is_hr_or_admin(org_id)));
create policy "HR or admins delete policies" on public.policies_announcements for delete to authenticated using ((select private.is_hr_or_admin(org_id)));
