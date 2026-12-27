-- Payroll file (Phase 7, the seam ADR-0009 left open): payroll_report as a file for a payroll
-- company. The app formats the rows (CSV or Excel, one line per person or one line per pay code);
-- the database hands them out, leaves hours that are not approved out unless they are asked for,
-- and writes the audit row in the same call, so no file exists without one.
--
--   payroll_export(p_organization_id, p_location_id, p_period_start, p_layout, p_format,
--                  p_include_unapproved) -> jsonb
--       Permission: exactly payroll_report's (time_clock admin at the location; null = every
--       location, time_clock admin at organization scope), checked inside it.
--       {"period_start": date, "period_end": date, "location_name": text or null, "rows": [...],
--        "left_out": n}. A row is one person at one location: names, employee_number, minutes and
--       the timesheet status and open punches (someone still clocked in: their hours are short).
--       left_out counts the rows held back because they are not approved.
--
-- Write limit: the existing report_export (30 per 10 minutes). No table, event or job. The audit
-- row says who took which period and how many rows, never a name or an hour.
create function public.payroll_export(p_organization_id uuid, p_location_id uuid, p_period_start date, p_layout text,
                                      p_format text, p_include_unapproved boolean default false)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_role text := current_setting('role', true);
  v_rows jsonb;
  v_n integer;
  v_left integer;
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_layout is null or p_layout not in ('people', 'pay_codes') then
    raise exception 'unknown payroll file' using errcode = 'invalid_parameter_value';
  end if;
  if p_format is null or p_format not in ('csv', 'xlsx') then
    raise exception 'unknown file type' using errcode = 'invalid_parameter_value';
  end if;
  -- payroll_report checks sign-in, the organization, the location, the permission and the period.
  select coalesce(jsonb_agg(jsonb_build_object(
           'location_name', r.location_name, 'first_name', r.first_name, 'last_name', r.last_name,
           'employee_number', r.employee_number, 'regular_minutes', r.regular_minutes,
           'overtime_minutes', r.overtime_minutes, 'worked_minutes', r.worked_minutes, 'status', r.status,
           'open_punches', r.open_punches)
           order by r.location_name, r.location_id, r.last_name, r.first_name, r.person_id)
           filter (where r.status = 'approved' or p_include_unapproved is true), '[]'::jsonb),
         count(*) filter (where r.status = 'approved' or p_include_unapproved is true),
         count(*) filter (where not (r.status = 'approved' or p_include_unapproved is true))
  into v_rows, v_n, v_left
  from public.payroll_report(p_organization_id, p_location_id, p_period_start) r;
  perform private.enforce_write_limit('report_export');
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (p_organization_id, p_location_id, v_uid,
          (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = p_organization_id),
          v_role, 'view', 'public', 'timesheets', coalesce(p_location_id, p_organization_id)::text,
          jsonb_build_object('exported', p_format, 'report', 'payroll', 'layout', p_layout, 'from', p_period_start,
                             'rows', v_n, 'left_out', v_left, 'include_unapproved', p_include_unapproved is true));
  return jsonb_build_object(
    'period_start', p_period_start, 'period_end', private.timesheet_period_end(p_organization_id, p_period_start),
    'location_name', (select l.name from public.locations l
                      where l.id = p_location_id and l.organization_id = p_organization_id),
    'rows', v_rows, 'left_out', v_left);
end;
$$;
revoke all on function public.payroll_export(uuid, uuid, date, text, text, boolean) from public, anon, authenticated, service_role;
grant execute on function public.payroll_export(uuid, uuid, date, text, text, boolean) to authenticated, service_role;
