-- 0017_security_and_digital_modes.sql
-- Adds office_qr & strict_dynamic_qr mode controls, single-use dynamic QR replay lock, and 'office_qr' source.

alter table public.organizations
  drop constraint if exists organizations_attendance_modes_shape;

alter table public.organizations
  alter column attendance_modes
  set default '{"manual": true, "qr_scan": true, "gps_face": true, "kiosk": true, "office_qr": true, "strict_dynamic_qr": false}'::jsonb;

update public.organizations
set attendance_modes = jsonb_build_object(
  'manual', coalesce((attendance_modes->>'manual')::boolean, true),
  'qr_scan', coalesce((attendance_modes->>'qr_scan')::boolean, true),
  'gps_face', coalesce((attendance_modes->>'gps_face')::boolean, true),
  'kiosk', coalesce((attendance_modes->>'kiosk')::boolean, true),
  'office_qr', coalesce((attendance_modes->>'office_qr')::boolean, true),
  'strict_dynamic_qr', coalesce((attendance_modes->>'strict_dynamic_qr')::boolean, false)
);

alter table public.organizations
  add constraint organizations_attendance_modes_shape
  check (
    jsonb_typeof(attendance_modes) = 'object'
    and jsonb_typeof(attendance_modes->'manual') = 'boolean'
    and jsonb_typeof(attendance_modes->'qr_scan') = 'boolean'
    and jsonb_typeof(attendance_modes->'gps_face') = 'boolean'
    and jsonb_typeof(attendance_modes->'kiosk') = 'boolean'
    and jsonb_typeof(attendance_modes->'office_qr') = 'boolean'
    and jsonb_typeof(attendance_modes->'strict_dynamic_qr') = 'boolean'
  );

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
  check (source in ('mobile', 'kiosk', 'manual', 'qr_scan', 'office_qr'));

-- Single-use anti-replay ledger for short-lived HMAC-signed QR payloads
create table if not exists public.qr_consumed_tokens (
  token_hash text primary key,
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid references public.profiles(id) on delete cascade,
  mode text not null check (mode in ('employee', 'office')),
  consumed_at timestamptz not null default now(),
  expires_at timestamptz not null
);

create index if not exists qr_consumed_tokens_exp_idx on public.qr_consumed_tokens (expires_at);

alter table public.qr_consumed_tokens enable row level security;

drop policy if exists "Admins can view consumed qr tokens" on public.qr_consumed_tokens;
create policy "Admins can view consumed qr tokens"
  on public.qr_consumed_tokens for select
  using (private.is_admin_role(org_id));
