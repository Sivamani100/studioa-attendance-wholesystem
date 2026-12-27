-- 0001_extensions_and_core_org.sql
-- Core extensions, private schema, organization, branches, departments, teams, designations, and geofenced locations.

create schema if not exists extensions;
create schema if not exists private;

grant usage on schema extensions to postgres, anon, authenticated, service_role;
grant usage on schema private to authenticated, service_role;

create extension if not exists postgis with schema extensions;
create extension if not exists vector with schema extensions;
create extension if not exists btree_gist with schema extensions;

-- Updated-at helper trigger
create or replace function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- Organizations (single-company by default, tenant-ready via org_id)
create table public.organizations (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  slug text not null unique,
  logo_path text,
  registered_address text,
  contact_email text,
  contact_phone text,
  hr_contact_email text,
  hr_contact_phone text,
  gstin text,
  timezone text not null default 'Asia/Kolkata',
  leave_year_start_month smallint not null default 1 check (leave_year_start_month between 1 and 12),
  financial_year_start_month smallint not null default 4 check (financial_year_start_month between 1 and 12),
  default_language text not null default 'en' check (default_language in ('en', 'te', 'hi')),
  about_text text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create trigger organizations_set_updated_at
before update on public.organizations
for each row execute function private.set_updated_at();

-- Branches
create table public.branches (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  name text not null,
  code text not null,
  address text,
  timezone text not null default 'Asia/Kolkata',
  default_week_offs smallint[] not null default array[0]::smallint[], -- 0=Sunday..6=Saturday
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (org_id, code)
);

create index branches_org_id_idx on public.branches (org_id);

create trigger branches_set_updated_at
before update on public.branches
for each row execute function private.set_updated_at();

-- Departments
create table public.departments (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete set null,
  name text not null,
  code text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index departments_org_id_idx on public.departments (org_id);
create index departments_branch_id_idx on public.departments (branch_id);

create trigger departments_set_updated_at
before update on public.departments
for each row execute function private.set_updated_at();

-- Teams
create table public.teams (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete set null,
  department_id uuid references public.departments(id) on delete set null,
  name text not null,
  max_concurrent_leave integer not null default 2 check (max_concurrent_leave >= 1),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index teams_org_id_idx on public.teams (org_id);
create index teams_branch_id_idx on public.teams (branch_id);
create index teams_department_id_idx on public.teams (department_id);

create trigger teams_set_updated_at
before update on public.teams
for each row execute function private.set_updated_at();

-- Designations
create table public.designations (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  name text not null,
  level integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (org_id, name)
);

create index designations_org_id_idx on public.designations (org_id);

create trigger designations_set_updated_at
before update on public.designations
for each row execute function private.set_updated_at();

-- Geofenced office locations
create table public.locations (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  branch_id uuid not null references public.branches(id) on delete cascade,
  name text not null,
  address text,
  latitude double precision not null check (latitude between -90 and 90),
  longitude double precision not null check (longitude between -180 and 180),
  geog extensions.geography(Point, 4326) not null,
  radius_meters integer not null default 120 check (radius_meters between 20 and 5000),
  office_ips inet[] not null default '{}'::inet[],
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index locations_org_id_idx on public.locations (org_id);
create index locations_branch_id_idx on public.locations (branch_id);
create index locations_geog_gist_idx on public.locations using gist (geog);

create or replace function private.sync_location_geog()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.geog = extensions.st_setsrid(extensions.st_makepoint(new.longitude, new.latitude), 4326)::extensions.geography;
  return new;
end;
$$;

create trigger locations_sync_geog
before insert or update of latitude, longitude on public.locations
for each row execute function private.sync_location_geog();

create trigger locations_set_updated_at
before update on public.locations
for each row execute function private.set_updated_at();
