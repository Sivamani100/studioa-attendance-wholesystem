-- 0014_fix_check_location_distance.sql
-- Include all active org locations (in addition to explicitly assigned employee_locations)
-- so newly added or edited pins in Admin Settings immediately recognize staff within their radius.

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
security invoker
set search_path = ''
as $$
  with target_profile as (
    select id, org_id
    from public.profiles
    where id = p_user_id
  ),
  distances as (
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
      (el.id is not null) as is_assigned
    from public.locations l
    join target_profile p on p.org_id = l.org_id
    left join public.employee_locations el
      on el.location_id = l.id
     and el.user_id = p.id
    where l.is_active = true
  )
  select
    location_id,
    location_name,
    address,
    latitude,
    longitude,
    radius_meters,
    distance_meters,
    (distance_meters <= radius_meters) as within_radius
  from distances
  order by
    (distance_meters <= radius_meters) desc,
    is_assigned desc,
    distance_meters asc;
$$;

revoke execute on function public.check_location_distance(uuid, double precision, double precision) from PUBLIC, anon;
grant execute on function public.check_location_distance(uuid, double precision, double precision) to authenticated, service_role;
