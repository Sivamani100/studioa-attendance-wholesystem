-- 0011_console_perf_rpc.sql
-- Consolidate sidebar badge counts into a single Postgres round-trip (SECURITY INVOKER).

create or replace function public.get_console_shell_counts(p_org_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  select jsonb_build_object(
    'active_staff', (select count(*) from public.profiles where org_id = p_org_id and account_status = 'active'),
    'pending_users', (select count(*) from public.profiles where org_id = p_org_id and account_status = 'pending'),
    'pending_leaves', (select count(*) from public.leave_requests where org_id = p_org_id and status = 'pending'),
    'pending_corrections', (select count(*) from public.attendance_correction_requests where org_id = p_org_id and status = 'pending'),
    'pending_remote', (select count(*) from public.remote_work_requests where org_id = p_org_id and status = 'pending'),
    'pending_overtime', (select count(*) from public.overtime_compoff_requests where org_id = p_org_id and status = 'pending'),
    'open_tickets', (select count(*) from public.helpdesk_tickets where org_id = p_org_id and status in ('open', 'in_progress')),
    'policies_count', (select count(*) from public.policies_announcements where org_id = p_org_id)
  ) into v_result;

  return coalesce(v_result, '{}'::jsonb);
end;
$$;
