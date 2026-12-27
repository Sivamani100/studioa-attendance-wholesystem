-- 0016_attendance_modes_config.sql
-- Super Admin toggleable attendance modes on organizations + trigger enforcing super_admin-only updates.

alter table public.organizations
  add column if not exists attendance_modes jsonb
  not null
  default '{"manual": true, "qr_scan": true, "gps_face": true, "kiosk": true}'::jsonb;

update public.organizations
set attendance_modes = jsonb_build_object(
  'manual', coalesce((attendance_modes->>'manual')::boolean, true),
  'qr_scan', coalesce((attendance_modes->>'qr_scan')::boolean, true),
  'gps_face', coalesce((attendance_modes->>'gps_face')::boolean, true),
  'kiosk', coalesce((attendance_modes->>'kiosk')::boolean, true)
);

alter table public.organizations
  drop constraint if exists organizations_attendance_modes_shape;

alter table public.organizations
  add constraint organizations_attendance_modes_shape
  check (
    jsonb_typeof(attendance_modes) = 'object'
    and jsonb_typeof(attendance_modes->'manual') = 'boolean'
    and jsonb_typeof(attendance_modes->'qr_scan') = 'boolean'
    and jsonb_typeof(attendance_modes->'gps_face') = 'boolean'
    and jsonb_typeof(attendance_modes->'kiosk') = 'boolean'
  );

create or replace function private.guard_attendance_modes_super_admin()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid;
  v_role text;
begin
  if new.attendance_modes is distinct from old.attendance_modes then
    v_uid := auth.uid();
    -- Allow direct SQL / service_role administration when auth.uid() is null
    if v_uid is not null then
      select p.role into v_role
      from public.profiles p
      where p.id = v_uid
        and p.org_id = new.id
        and p.account_status = 'active';

      if v_role is distinct from 'super_admin' then
        raise exception 'Only Super Admin can change enabled attendance modes.';
      end if;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists organizations_guard_attendance_modes on public.organizations;
create trigger organizations_guard_attendance_modes
before update on public.organizations
for each row execute function private.guard_attendance_modes_super_admin();
