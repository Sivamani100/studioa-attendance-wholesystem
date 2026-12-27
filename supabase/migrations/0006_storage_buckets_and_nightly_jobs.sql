-- 0006_storage_buckets_and_nightly_jobs.sql
-- Private Supabase Storage buckets with strict RLS, manual attendance audit trigger, and nightly absent job.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values
  ('profile-photos', 'profile-photos', false, 5242880, array['image/jpeg', 'image/png', 'image/webp']),
  ('face-enrollments', 'face-enrollments', false, 5242880, array['image/jpeg', 'image/png', 'image/webp']),
  ('attendance-captures', 'attendance-captures', false, 5242880, array['image/jpeg', 'image/png', 'image/webp']),
  ('leave-documents', 'leave-documents', false, 10485760, array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']),
  ('company-assets', 'company-assets', false, 10485760, array['image/jpeg', 'image/png', 'image/webp', 'image/svg+xml', 'application/pdf'])
on conflict (id) do nothing;

-- Path format: {org_id}/{user_id}/{filename}
-- Folder 1 = org_id, Folder 2 = user_id

create policy "Users upload own profile photos"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select private.current_org_id()::text)
    and (storage.foldername(name))[2] = (select auth.uid()::text)
  );

create policy "Active org members read profile photos"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'profile-photos'
    and (
      (storage.foldername(name))[2] = (select auth.uid()::text)
      or (select private.is_active_member(((storage.foldername(name))[1])::uuid))
    )
  );

create policy "Users upload own face enrollments"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'face-enrollments'
    and (storage.foldername(name))[1] = (select private.current_org_id()::text)
    and (storage.foldername(name))[2] = (select auth.uid()::text)
  );

create policy "Only user or authorized admins read face enrollments"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'face-enrollments'
    and (
      (storage.foldername(name))[2] = (select auth.uid()::text)
      or (select private.is_hr_or_admin(((storage.foldername(name))[1])::uuid))
      or (
        (select private.current_role()) = 'branch_admin'
        and exists (
          select 1 from public.profiles p
          where p.id::text = (storage.foldername(name))[2]
            and p.branch_id = (select private.current_branch_id())
        )
      )
    )
  );

create policy "Users upload own attendance captures"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'attendance-captures'
    and (storage.foldername(name))[1] = (select private.current_org_id()::text)
    and (storage.foldername(name))[2] = (select auth.uid()::text)
  );

create policy "Users and managers/admins/auditors read attendance captures"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'attendance-captures'
    and (
      (storage.foldername(name))[2] = (select auth.uid()::text)
      or (select private.is_hr_or_admin(((storage.foldername(name))[1])::uuid))
      or (select private.can_read_reports(((storage.foldername(name))[1])::uuid, (select private.current_branch_id())))
      or (select private.is_manager_of(((storage.foldername(name))[2])::uuid))
    )
  );

create policy "Users upload own leave documents"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'leave-documents'
    and (storage.foldername(name))[1] = (select private.current_org_id()::text)
    and (storage.foldername(name))[2] = (select auth.uid()::text)
  );

create policy "Users and managers/HR read leave documents"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'leave-documents'
    and (
      (storage.foldername(name))[2] = (select auth.uid()::text)
      or (select private.is_hr_or_admin(((storage.foldername(name))[1])::uuid))
      or (select private.is_manager_of(((storage.foldername(name))[2])::uuid))
    )
  );

create policy "Active members read company assets"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'company-assets'
    and (select private.is_active_member(((storage.foldername(name))[1])::uuid))
  );

create policy "HR or admins manage company assets"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'company-assets'
    and (select private.is_hr_or_admin(((storage.foldername(name))[1])::uuid))
  );

-- Audit manual attendance_days edits (including self-edits flagged with is_self_action)
create or replace function private.audit_manual_attendance_day()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := coalesce(new.last_updated_by, (select auth.uid()));
begin
  if new.is_manual = true then
    insert into public.audit_logs (
      org_id, actor_id, target_user_id, action, entity_type, entity_id,
      old_values, new_values, reason, is_self_action
    ) values (
      new.org_id,
      v_actor,
      new.user_id,
      case when tg_op = 'INSERT' then 'attendance.manual_insert' else 'attendance.manual_update' end,
      'attendance_day',
      new.id::text,
      case when tg_op = 'UPDATE' then jsonb_build_object('status', old.status, 'first_check_in_at', old.first_check_in_at, 'last_check_out_at', old.last_check_out_at) else null end,
      jsonb_build_object('status', new.status, 'first_check_in_at', new.first_check_in_at, 'last_check_out_at', new.last_check_out_at, 'work_date', new.work_date),
      new.manual_reason,
      (v_actor is not null and v_actor = new.user_id)
    );
  end if;
  return new;
end;
$$;

create trigger attendance_days_audit_manual
after insert or update on public.attendance_days
for each row execute function private.audit_manual_attendance_day();

-- Nightly absent & holiday/leave reconciliation job (run for yesterday IST)
create or replace function public.mark_nightly_absents(
  p_work_date date default ((now() at time zone 'Asia/Kolkata')::date - 1)
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inserted integer := 0;
  rec record;
  v_shift record;
  v_is_holiday boolean;
  v_has_leave boolean;
  v_status text;
begin
  for rec in
    select p.id as user_id, p.org_id, p.branch_id
    from public.profiles p
    where p.account_status = 'active'
      and (p.joining_date is null or p.joining_date <= p_work_date)
      and not exists (
        select 1 from public.attendance_days ad
        where ad.user_id = p.id and ad.work_date = p_work_date
      )
  loop
    select * into v_shift from public.resolve_user_shift(rec.user_id, p_work_date);

    select exists (
      select 1 from public.holidays h
      where h.org_id = rec.org_id
        and h.holiday_date = p_work_date
        and (h.branch_id is null or h.branch_id = rec.branch_id)
        and h.is_optional = false
    ) into v_is_holiday;

    select exists (
      select 1 from public.leave_requests lr
      where lr.user_id = rec.user_id
        and lr.status = 'approved'
        and lr.is_half_day = false
        and p_work_date between lr.start_date and lr.end_date
    ) into v_has_leave;

    if v_is_holiday then
      v_status := 'holiday';
    elsif coalesce(v_shift.is_week_off, false) then
      v_status := 'week_off';
    elsif v_has_leave then
      v_status := 'on_leave';
    else
      v_status := 'absent';
    end if;

    insert into public.attendance_days (org_id, user_id, work_date, shift_id, status)
    values (rec.org_id, rec.user_id, p_work_date, v_shift.shift_id, v_status)
    on conflict (user_id, work_date) do nothing;

    v_inserted := v_inserted + 1;
  end loop;

  delete from public.attendance_challenges
  where expires_at < now() - interval '24 hours';

  return v_inserted;
end;
$$;

revoke execute on function public.mark_nightly_absents(date) from PUBLIC, anon, authenticated;
grant execute on function public.mark_nightly_absents(date) to service_role;
