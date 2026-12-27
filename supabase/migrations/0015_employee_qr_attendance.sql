-- 0015_employee_qr_attendance.sql
-- Unique non-guessable QR token per employee + 'qr_scan' attendance event source.

alter table public.profiles
  add column if not exists qr_token text;

update public.profiles
set qr_token = 'gw_' || replace(gen_random_uuid()::text, '-', '')
where qr_token is null;

alter table public.profiles
  alter column qr_token set default ('gw_' || replace(gen_random_uuid()::text, '-', '')),
  alter column qr_token set not null;

create unique index if not exists profiles_qr_token_uidx on public.profiles (qr_token);

do $$
declare
  c_name text;
begin
  select conname into c_name
  from pg_constraint
  where conrelid = 'public.attendance_events'::regclass
    and contype = 'c'
    and pg_get_constraintdef(oid) like '%source%';
  if c_name is not null then
    execute format('alter table public.attendance_events drop constraint %I', c_name);
  end if;
end $$;

alter table public.attendance_events
  add constraint attendance_events_source_check
  check (source in ('mobile', 'kiosk', 'manual', 'qr_scan'));
