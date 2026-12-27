-- 0004_face_consent_and_attendance.sql
-- DPDP consent records, pgvector face enrollments, liveness challenges, geofenced check-in/out events, daily summaries, and kiosks.

create table public.user_consents (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  consent_type text not null check (consent_type in ('face_and_location')),
  policy_version text not null default 'v1.0',
  accepted_at timestamptz not null default now(),
  ip_address text,
  user_agent text
);

create index user_consents_org_id_idx on public.user_consents (org_id);
create index user_consents_user_id_idx on public.user_consents (user_id);

create table public.face_enrollments (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'active', 'superseded', 'rejected')),
  straight_photo_path text not null,
  left_photo_path text not null,
  right_photo_path text not null,
  embedding extensions.vector(512),
  quality_metadata jsonb not null default '{}'::jsonb,
  duplicate_warning_user_ids uuid[] not null default '{}'::uuid[],
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  rejection_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index face_enrollments_org_id_idx on public.face_enrollments (org_id);
create index face_enrollments_user_id_idx on public.face_enrollments (user_id);
create index face_enrollments_status_idx on public.face_enrollments (org_id, status);
create index face_enrollments_embedding_hnsw_idx
  on public.face_enrollments
  using hnsw (embedding extensions.vector_cosine_ops);

create trigger face_enrollments_set_updated_at
before update on public.face_enrollments
for each row execute function private.set_updated_at();

create table public.face_reenrollment_requests (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  enrollment_id uuid not null references public.face_enrollments(id) on delete cascade,
  reason text not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  rejection_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index face_reenrollment_org_id_idx on public.face_reenrollment_requests (org_id);
create index face_reenrollment_user_id_idx on public.face_reenrollment_requests (user_id);
create index face_reenrollment_enrollment_idx on public.face_reenrollment_requests (enrollment_id);

create trigger face_reenrollment_set_updated_at
before update on public.face_reenrollment_requests
for each row execute function private.set_updated_at();

create table public.profile_photo_requests (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  photo_path text not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  rejection_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index profile_photo_requests_org_id_idx on public.profile_photo_requests (org_id);
create index profile_photo_requests_user_id_idx on public.profile_photo_requests (user_id);

create trigger profile_photo_requests_set_updated_at
before update on public.profile_photo_requests
for each row execute function private.set_updated_at();

create table public.kiosk_devices (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  branch_id uuid not null references public.branches(id) on delete cascade,
  location_id uuid not null references public.locations(id) on delete cascade,
  name text not null,
  device_code text not null,
  is_active boolean not null default true,
  is_locked boolean not null default true,
  registered_by uuid references public.profiles(id) on delete set null,
  last_seen_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (org_id, device_code)
);

create index kiosk_devices_org_id_idx on public.kiosk_devices (org_id);
create index kiosk_devices_branch_id_idx on public.kiosk_devices (branch_id);
create index kiosk_devices_location_id_idx on public.kiosk_devices (location_id);

create trigger kiosk_devices_set_updated_at
before update on public.kiosk_devices
for each row execute function private.set_updated_at();

create table public.attendance_challenges (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  location_id uuid not null references public.locations(id) on delete cascade,
  event_type text not null check (event_type in ('check_in', 'check_out')),
  challenge_type text not null check (challenge_type in ('blink', 'turn_left', 'turn_right')),
  nonce text not null,
  gps_lat double precision,
  gps_lng double precision,
  gps_accuracy_m double precision,
  distance_meters double precision,
  expires_at timestamptz not null default (now() + interval '60 seconds'),
  used_at timestamptz,
  created_at timestamptz not null default now()
);

create index attendance_challenges_user_idx on public.attendance_challenges (user_id, created_at desc);
create index attendance_challenges_org_idx on public.attendance_challenges (org_id);
create index attendance_challenges_location_idx on public.attendance_challenges (location_id);

create table public.attendance_events (
  id bigint generated always as identity primary key,
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  work_date date not null,
  event_type text not null check (event_type in ('check_in', 'check_out')),
  source text not null default 'mobile' check (source in ('mobile', 'kiosk', 'manual')),
  recorded_at timestamptz not null default now(),
  location_id uuid references public.locations(id) on delete set null,
  kiosk_device_id uuid references public.kiosk_devices(id) on delete set null,
  gps_lat double precision,
  gps_lng double precision,
  gps_accuracy_m double precision,
  distance_meters double precision,
  challenge_id uuid references public.attendance_challenges(id) on delete set null,
  liveness_passed boolean not null default false,
  face_match_score double precision,
  face_provider text,
  capture_photo_path text,
  is_manual boolean not null default false,
  manual_reason text,
  marked_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  check ((not is_manual) or (manual_reason is not null and length(trim(manual_reason)) > 0))
);

create index attendance_events_org_date_idx on public.attendance_events (org_id, work_date desc);
create index attendance_events_user_date_idx on public.attendance_events (user_id, work_date desc);
create index attendance_events_location_idx on public.attendance_events (location_id);
create index attendance_events_kiosk_idx on public.attendance_events (kiosk_device_id);
create index attendance_events_challenge_idx on public.attendance_events (challenge_id);

create table public.attendance_days (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  work_date date not null,
  shift_id uuid references public.shifts(id) on delete set null,
  first_check_in_at timestamptz,
  last_check_out_at timestamptz,
  worked_minutes integer not null default 0,
  overtime_minutes integer not null default 0,
  late_minutes integer not null default 0,
  status text not null check (status in ('present', 'late', 'half_day', 'incomplete', 'absent', 'on_leave', 'holiday', 'week_off')),
  is_extra_work boolean not null default false,
  is_manual boolean not null default false,
  manual_reason text,
  last_updated_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, work_date)
);

create index attendance_days_org_date_idx on public.attendance_days (org_id, work_date desc);
create index attendance_days_user_date_idx on public.attendance_days (user_id, work_date desc);
create index attendance_days_org_status_date_idx on public.attendance_days (org_id, status, work_date desc);
create index attendance_days_shift_idx on public.attendance_days (shift_id);

create trigger attendance_days_set_updated_at
before update on public.attendance_days
for each row execute function private.set_updated_at();

create table public.attendance_correction_requests (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  work_date date not null,
  request_type text not null check (request_type in ('missed_checkout', 'face_fallback', 'manual_checkin', 'other')),
  requested_check_in_at timestamptz,
  requested_check_out_at timestamptz,
  reason text not null,
  attachment_path text,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  review_notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index attendance_corrections_org_status_idx on public.attendance_correction_requests (org_id, status);
create index attendance_corrections_user_idx on public.attendance_correction_requests (user_id, work_date desc);

create trigger attendance_corrections_set_updated_at
before update on public.attendance_correction_requests
for each row execute function private.set_updated_at();

-- Vector similarity search for duplicate face warning & verification
create or replace function public.match_similar_faces(
  p_org_id uuid,
  p_embedding extensions.vector(512),
  p_exclude_user_id uuid default null,
  p_threshold float default 0.72,
  p_limit int default 5
)
returns table (
  enrollment_id uuid,
  user_id uuid,
  full_name text,
  employee_code text,
  similarity float
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    fe.id as enrollment_id,
    fe.user_id,
    p.full_name,
    p.employee_code,
    (1 - (fe.embedding operator(extensions.<=>) p_embedding))::float as similarity
  from public.face_enrollments fe
  join public.profiles p on p.id = fe.user_id
  where fe.org_id = p_org_id
    and fe.status = 'active'
    and fe.embedding is not null
    and (p_exclude_user_id is null or fe.user_id <> p_exclude_user_id)
    and (1 - (fe.embedding operator(extensions.<=>) p_embedding)) >= p_threshold
  order by fe.embedding operator(extensions.<=>) p_embedding asc
  limit least(p_limit, 20);
$$;

revoke execute on function public.match_similar_faces(uuid, extensions.vector(512), uuid, float, int) from PUBLIC, anon, authenticated;
grant execute on function public.match_similar_faces(uuid, extensions.vector(512), uuid, float, int) to service_role;

-- PostGIS geofence distance check for assigned locations of a user
create or replace function public.check_location_distance(
  p_user_id uuid,
  p_lat double precision,
  p_lng double precision
)
returns table (
  location_id uuid,
  location_name text,
  address text,
  latitude double precision,
  longitude double precision,
  radius_meters integer,
  distance_meters double precision,
  within_radius boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    l.id as location_id,
    l.name as location_name,
    l.address,
    l.latitude,
    l.longitude,
    l.radius_meters,
    extensions.st_distance(
      l.geog,
      extensions.st_setsrid(extensions.st_makepoint(p_lng, p_lat), 4326)::extensions.geography
    ) as distance_meters,
    extensions.st_distance(
      l.geog,
      extensions.st_setsrid(extensions.st_makepoint(p_lng, p_lat), 4326)::extensions.geography
    ) <= l.radius_meters as within_radius
  from public.employee_locations el
  join public.locations l on l.id = el.location_id
  where el.user_id = p_user_id
    and l.is_active = true
  order by distance_meters asc;
$$;

grant execute on function public.check_location_distance(uuid, double precision, double precision) to authenticated, service_role;
