-- Records lane rewire (Phase 7, after the timesheets, billing and schedule import lanes).
--
-- The records lane (20261222000100 to 20261222000700) was built before three other lanes reached main:
-- timesheets and kiosk (20261221000300), billing (20261223000100) and outside schedule imports
-- (20261224000100, 20261224000200). Migrations run in file-name order, so the billing and import files
-- run after ours and each restated three shared functions from a tree that did not have our lane (and
-- the import file from a tree that did not have billing either). The last definition wins, so before
-- this file the database had lost the records lane's write limits and admin home counts, billing's
-- write limits and admin home counts, and the retention, records, report-email and billing jobs.
--
-- This file restates each shared function once more as the union of every lane, and makes the retention
-- purge safe next to the new tables. Every function body is copied from the last definition of each lane
-- (no count, refusal, schedule or limit is changed); only the union is new.
--
-- 1. private.write_limits(): every row of every lane (62): the 51 earlier rows, slice 5e
--    (time_clock_settings, timesheet_review, time_clock_pin, time_clock_kiosk_admin; 20261221000300),
--    slice 7c (document_edit, document_upload; 20261222000300), billing (billing_config, invoice_edit,
--    invoice_issue, payment_record; 20261223000100) and lane 10 (schedule_import_admin; 20261224000100).
--
-- 2. public.admin_attention(uuid): every column of every lane (21), in the order the lanes were added:
--    the 15 counts up to 20261213000100, then the records counts (audit_destruction_pending,
--    qualifications_expiring_30d, documents_expiring_30d; 20261222000600), then billing
--    (overdue_invoices, unpriced_bookings; 20261223000100), then lane 10 (import_sources_failing;
--    20261224000100). Every count, null rule and refusal as its lane wrote it. New columns, so drop
--    and create; same grants.
--
-- 3. private.install_job_schedule(): every job of every lane (13): the eight up to 20261213000100, the
--    records jobs (rec-reports-retention 23 7 * * *, rec-reports-records 30 10 * * *,
--    rec-reports-report-emails 5 11 * * *; 20261222000600), rec-reports-billing 10 7 * * *
--    (20261223000100) and rec-reports-schedule-imports 37 * * * * (20261224000100). Run it again on the
--    hosted project after this migration. vercel.json keeps one daily backup per route (ADR-0007).
--
-- 4. Retention next to the new tables (private.retention_registry):
--    * bookings: a booking with a billing row (a charge in booking_charges or a line in invoice_lines,
--      live or void) is never purged: it waits ("blocked"). Billing owns those rows and the totals made
--      from them ("an invoice is made from a booking exactly once"); booking_charges would be deleted
--      with the booking (on delete cascade) and an invoice line would refuse the delete (no cascade), so
--      purging either kind of booking would lose money records or fail the whole batch every night.
--      Billing rows are not in the registry, so such a booking stays as long as its billing rows do.
--    * bookings imported from an outside schedule are purged like any other booking once past their keep
--      period: the import lock (bookings_00_import_lock) guards inserts and updates only, and a sync
--      only writes bookings that start after now inside its window (at most 31 days back), so a sync
--      never brings back or changes a purged past booking. An imported booking with a billing row waits
--      like any other.
--    * time punches: a punch inside the period of a timesheet that is not approved yet (open or
--      confirmed) waits. An approved timesheet keeps its own frozen totals, but an open or confirmed one
--      is still worked out from its punches, so purging them would change hours nobody approved.
--    Nothing references incidents, work orders, checklist runs, tasks, notices, the daily log or
--    headcounts from the new lanes, so their rows are unchanged.

-- ===========================================================================
-- 1. Write limits: the union of every lane
-- ===========================================================================
create or replace function private.write_limits()
returns table (action text, max_hits integer, window_seconds integer)
language sql
immutable
set search_path = ''
as $$
  values
    ('task_create',     60,   600),   -- create_task: 60 per 10 minutes
    ('task_comment',    60,   600),   -- add_task_comment: 60 per 10 minutes
    ('task_transition', 120,  600),   -- start/complete/reopen/assign/cancel: 120 per 10 minutes
    ('message_send',    30,   600),   -- send_message: 30 per 10 minutes
    ('notice_publish',  20,   3600),  -- publish_notice: 20 per hour
    ('notice_critical', 5,    86400), -- publish_notice of a critical notice: 5 per day (on top of the above)
    ('push_save',       10,   3600),  -- save_push_subscription: 10 per hour
    -- Phase 3 (20261113000100)
    ('staffing_config', 120,  600),   -- positions, qualifications, person qualifications, templates: 120 per 10 minutes
    ('shift_edit',      300,  600),   -- create_schedule/create/update/assign/cancel shift, apply template: 300 per 10 minutes
    ('schedule_publish', 20,  3600),  -- publish_schedule: 20 per hour
    ('shift_exchange',  30,   600),   -- request/respond/cancel swap, drop, claim: 30 per 10 minutes
    ('shift_decide',    120,  600),   -- decide_shift_swap, decide_shift_claim: 120 per 10 minutes
    ('availability_edit', 60, 600),   -- add/remove availability: 60 per 10 minutes
    ('time_off_request', 20,  3600),  -- request_time_off, cancel_time_off: 20 per hour
    ('time_off_decide', 120,  600),   -- decide_time_off: 120 per 10 minutes
    -- Phase 4a (20261208000100)
    ('module_switch',   30,   600),   -- set_location_module: 30 per 10 minutes
    ('form_edit',       120,  600),   -- save_form_template, save_form_draft, archive_form_template: 120 per 10 minutes
    ('form_publish',    30,   3600),  -- publish_form_draft: 30 per hour
    ('checklist_config', 120, 600),   -- save / archive checklist assignments: 120 per 10 minutes
    ('checklist_submit', 120, 600),   -- submit_checklist_run: 120 per 10 minutes
    -- Phase 4a review fixes (20261208000200)
    ('checklist_adhoc', 30,   600),   -- submit_checklist_run on the spot: 30 per 10 minutes (on top of checklist_submit)
    -- Phase 4b (20261209000100)
    ('incident_config', 120,  600),   -- save / reorder / archive incident choices: 120 per 10 minutes
    ('incident_submit', 20,   600),   -- submit_incident, submit_accident: 20 per 10 minutes
    ('accident_submit', 10,   600),   -- submit_accident: 10 per 10 minutes (on top of incident_submit)
    ('incident_review', 120,  600),   -- transition_incident: 120 per 10 minutes
    ('incident_note',   60,   600),   -- add_incident_note: 60 per 10 minutes
    -- Phase 4b review fixes (20261209000200): below the location event caps (M2)
    ('incident_hourly', 6,    3600),  -- submit_incident: 6 per hour (on top of incident_submit)
    ('accident_hourly', 3,    3600),  -- submit_accident: 3 per hour (on top of incident_submit and accident_submit)
    -- Phase 4c (20261210000100)
    ('daily_log_config', 120, 600),   -- save / archive daily log categories: 120 per 10 minutes
    ('daily_log_post',  60,   600),   -- post_daily_log_entry: 60 per 10 minutes
    ('handoff_post',    6,    3600),  -- post_daily_log_entry of a handoff: 6 per hour (below the location cap of 20)
    ('handoff_read',    300,  600),   -- mark_handoff_read (first read only): 300 per 10 minutes
    ('headcount_config', 120, 600),   -- save / archive counting points: 120 per 10 minutes
    ('headcount_record', 60,  600),   -- record_headcount: 60 per 10 minutes
    ('starter_apply',   10,   3600),  -- apply_starter_checklists: 10 per hour
    -- Phase 5a (20261211000100)
    ('booking_edit',    120,  600),   -- create_booking, update_booking, cancel_booking: 120 per 10 minutes
    ('booking_series',  10,   3600),  -- create_booking_series, cancel_booking_series: 10 per hour
    ('facility_config', 120,  600),   -- save / archive booking task templates and coverage rules: 120 per 10 minutes
    -- Phase 5a review fixes (20261211000200, L5): booked occurrences, not calls
    ('booking_volume',  1000, 3600),  -- bookings written by create_booking (1) and create_booking_series (each one): 1,000 per hour
    -- Phase 5b (20261212000100)
    ('equipment_config', 120, 600),   -- asset categories, save_asset, set_asset_status, archive_asset: 120 per 10 minutes
    ('maintenance_report', 10, 3600), -- report_maintenance_problem: 10 per hour (below the location cap of 30)
    ('maintenance_triage', 120, 600), -- decline / accept requests, create / update / cancel work orders: 120 per 10 minutes
    ('work_order_update', 60, 600),   -- add_work_order_update: 60 per 10 minutes
    ('maintenance_config', 120, 600), -- save / archive maintenance plans: 120 per 10 minutes
    -- Phase 5c (20261213000100)
    ('time_clock_punch', 20,  3600),  -- clock_in, clock_out, kiosk_clock_in, kiosk_clock_out (a replay is free): 20 per hour
    ('time_clock_fix',  120,  600),   -- admin_fix_punch, admin_add_punch: 120 per 10 minutes
    -- Slice 4d (20261214000100)
    ('photo_add',       30,   600),   -- begin_incident_photo, begin_work_order_photo (a replay is free): 30 per 10 minutes
    ('photo_remove',    30,   600),   -- remove_incident_photo, remove_work_order_photo: 30 per 10 minutes
    ('report_export',   30,   600),   -- record_incident_export (a PDF): 30 per 10 minutes
    -- Function review fixes (20261221000200)
    ('profile_edit',    30,   600),   -- update_own_profile: 30 per 10 minutes
    ('person_create',   60,   600),   -- create_person_with_assignment: 60 per 10 minutes
    -- Slice 5e (20261221000300)
    ('time_clock_settings', 30, 600), -- set_time_clock_settings, set_time_clock_location_settings: 30 per 10 minutes
    ('timesheet_review', 600, 600),   -- confirm, approve, approve_timesheets (once a call), reopen: 600 per 10 minutes
    ('time_clock_pin',  10,   3600),  -- set_my_time_clock_pin: 10 per hour
    ('time_clock_kiosk_admin', 30, 3600), -- create / revoke / unlock a kiosk, clear_time_clock_pin: 30 per hour
    -- Slice 7c (20261222000300)
    ('document_edit',   60,   600),   -- create_document (a replay is free), update_document, archive_document: 60 per 10 minutes
    ('document_upload', 30,   600),   -- begin_document_version (a replay is free): 30 per 10 minutes
    -- Billing (20261223000100)
    ('billing_config',  120,  600),   -- settings, customers, rate cards, booking and series customers, prices, contracts: 120 per 10 minutes
    ('invoice_edit',    300,  600),   -- make, edit and delete draft invoices and their lines, contract invoice now (a replay is free): 300 per 10 minutes
    ('invoice_issue',   60,   600),   -- issue_invoice, void_invoice: 60 per 10 minutes
    ('payment_record',  60,   600),   -- record_payment, reverse_payment (a replay is free): 60 per 10 minutes
    -- Lane 10 (20261224000100)
    ('schedule_import_admin', 120, 600) -- every schedule import RPC of a person (sources, links, rules, waivers, start_import_run): 120 per 10 minutes
$$;

-- ===========================================================================
-- 2. Admin home: the union of every lane's counts
-- ===========================================================================
drop function public.admin_attention(uuid);
create function public.admin_attention(p_location_id uuid)
returns table (
  overdue_tasks bigint, uncovered_shifts_48h bigint, missed_checklists_today bigint, open_checklists_now bigint,
  incidents_waiting bigint, accidents_waiting bigint, pending_time_off bigint, pending_swaps_and_claims bigint,
  handoffs_unread_by_me bigint, over_capacity_today bigint, coverage_gaps_48h bigint, open_urgent_requests bigint,
  overdue_work_orders bigint, no_shows_today bigint, open_punches_over_16h bigint,
  audit_destruction_pending bigint, qualifications_expiring_30d bigint, documents_expiring_30d bigint,
  overdue_invoices bigint, unpriced_bookings bigint, import_sources_failing bigint)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_org uuid;
  v_me uuid;
  v_day_start timestamptz;
  v_day_end timestamptz;
  v_now timestamptz := now();
  v_org_today date;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'locations_spaces', 'none') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_org := v_l.organization_id;
  v_me := public.current_person_id(v_org);
  if v_me is not null and v_me not in (select private.my_person_ids()) then
    v_me := null;
  end if;
  v_org_today := private.organization_today(v_org);
  v_day_start := date_trunc('day', v_now at time zone v_l.timezone) at time zone v_l.timezone;
  v_day_end := (date_trunc('day', v_now at time zone v_l.timezone) + interval '1 day') at time zone v_l.timezone;

  return query select
    case when public.has_permission(v_org, v_l.id, 'tasks', 'admin') then
      (select count(*) from public.tasks t
       where t.organization_id = v_org and t.location_id = v_l.id and t.status in ('open', 'in_progress')
         and t.due_at < v_now) end,
    case when public.has_permission(v_org, v_l.id, 'staff_schedule', 'edit') then
      (select count(*) from public.shifts s
       join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
       where s.organization_id = v_org and s.location_id = v_l.id and s.starts_at > v_now
         and s.starts_at <= v_now + interval '48 hours' and s.assigned_person_id is null
         and s.status = 'scheduled' and sc.status = 'published') end,
    case when public.has_permission(v_org, v_l.id, 'checklists', 'admin') then
      (select count(*) from public.checklist_runs r
       where r.organization_id = v_org and r.location_id = v_l.id and r.due_at >= v_day_start and r.due_at < v_day_end
         and r.status = 'missed') end,
    case when public.has_permission(v_org, v_l.id, 'checklists', 'admin') then
      (select count(*) from public.checklist_runs r
       where r.organization_id = v_org and r.location_id = v_l.id
         and r.due_at >= v_now - make_interval(mins => private.checklist_late_minutes())
         and r.due_at <= v_now + interval '1440 minutes'
         and r.opens_at <= v_now and r.status = 'open') end,
    case when public.has_permission(v_org, v_l.id, 'incidents', 'admin') then
      (select count(*) from public.incidents i
       where i.organization_id = v_org and i.location_id = v_l.id and i.kind = 'incident' and i.status = 'submitted') end,
    case when public.has_permission(v_org, v_l.id, 'accidents', 'admin') then
      (select count(*) from public.incidents i
       where i.organization_id = v_org and i.location_id = v_l.id and i.kind = 'accident' and i.status = 'submitted') end,
    case when public.has_permission(v_org, v_l.id, 'availability_time_off', 'admin') then
      (select count(*) from public.time_off_requests r
       where r.organization_id = v_org and r.status = 'pending' and r.person_id is distinct from v_me
         and exists (select 1 from public.role_assignments ra
                     where ra.organization_id = v_org and ra.person_id = r.person_id and ra.location_id = v_l.id)) end,
    case when public.has_permission(v_org, v_l.id, 'shift_swaps', 'admin') then
      (select count(*) from public.shift_swaps w
       where w.location_id = v_l.id and w.organization_id = v_org and w.status in ('requested', 'accepted')
         and ((w.kind = 'drop' and w.status = 'requested') or (w.kind = 'swap' and w.status = 'accepted')))
      + (select count(*) from public.shift_claims c
         where c.location_id = v_l.id and c.organization_id = v_org and c.status = 'requested') end,
    case when v_me is not null and public.has_permission(v_org, v_l.id, 'daily_log', 'view') then
      (select count(*) from public.daily_log_entries e
       where e.organization_id = v_org and e.location_id = v_l.id and e.is_handoff
         and e.created_at > v_now - interval '24 hours' and e.author_person_id <> v_me
         and not exists (select 1 from public.daily_log_reads r where r.entry_id = e.id and r.person_id = v_me)) end,
    case when public.has_permission(v_org, v_l.id, 'headcounts', 'view') then
      (select count(*) from public.headcounts h
       where h.organization_id = v_org and h.location_id = v_l.id and h.counted_at >= v_day_start
         and h.counted_at < v_day_end and h.over_capacity) end,
    case when public.has_permission(v_org, v_l.id, 'facility_schedule', 'admin') then
      (select count(*) from private.location_coverage_gaps(v_org, v_l.id, v_now, v_now + interval '48 hours') g
       where g.start_at > v_now and g.start_at <= v_now + interval '48 hours') end,
    case when public.has_permission(v_org, v_l.id, 'maintenance', 'admin') then
      (select count(*) from public.maintenance_requests r
       where r.organization_id = v_org and r.location_id = v_l.id and r.status = 'new' and r.urgency = 'urgent') end,
    case when public.has_permission(v_org, v_l.id, 'maintenance', 'admin') then
      (select count(*) from public.work_orders w
       where w.organization_id = v_org and w.location_id = v_l.id and w.status in ('open', 'in_progress', 'on_hold')
         and w.due_on < (v_now at time zone v_l.timezone)::date) end,
    case when public.has_permission(v_org, v_l.id, 'time_clock', 'admin') then
      (select count(*) from private.time_clock_rows(v_org, v_l.id, v_day_start, v_day_end, v_now) r
       where r.no_show) end,
    case when public.has_permission(v_org, v_l.id, 'time_clock', 'admin') then
      (select count(*) from public.time_punches p
       where p.organization_id = v_org and p.location_id = v_l.id and p.clock_out_at is null
         and p.clock_in_at < v_now - make_interval(hours => private.time_clock_missed_out_hours())) end,
    -- Phase 7 (records lane): audit log deletions waiting for approval (organization-wide; the same
    -- count at every location), qualifications and documents running out in the next 30 days.
    case when public.has_permission(v_org, null, 'audit_log', 'admin') then
      (select count(*) from public.audit_destructions d
       where d.organization_id = v_org and d.status = 'pending') end,
    case when public.has_permission(v_org, v_l.id, 'certifications', 'admin') then
      (select count(*) from public.person_qualifications x
       join public.qualifications q on q.id = x.qualification_id and q.organization_id = x.organization_id
       join public.people p on p.id = x.person_id and p.organization_id = x.organization_id
       where x.organization_id = v_org
         and x.expires_on between v_org_today and v_org_today + 30
         and q.archived_at is null and p.archived_at is null
         and private.person_is_active_member(v_org, x.person_id)
         and exists (select 1 from public.role_assignments ra
                     where ra.organization_id = v_org and ra.person_id = x.person_id and ra.location_id = v_l.id)) end,
    case when public.has_permission(v_org, v_l.id, 'documents', 'admin') then
      (select count(*) from public.documents d
       where d.organization_id = v_org and d.location_id = v_l.id and d.archived_at is null
         and d.expires_on <= private.document_today(v_org, v_l.id) + 30) end,
    -- Billing (20261223000100, as written there): issued invoices past their due day, and confirmed
    -- bookings with a charge but no price and no live invoice line (billing view at the location).
    case when public.has_permission(v_org, v_l.id, 'billing', 'view') then
      (select count(*) from public.invoices i
       where i.organization_id = v_org and i.location_id = v_l.id and i.status in ('issued', 'partially_paid')
         and i.due_on < (v_now at time zone v_l.timezone)::date) end,
    case when public.has_permission(v_org, v_l.id, 'billing', 'view') then
      (select count(*) from public.booking_charges c
       join public.bookings b on b.id = c.booking_id and b.organization_id = c.organization_id
       where c.organization_id = v_org and c.location_id = v_l.id and c.amount_cents is null and b.status = 'confirmed'
         and not exists (select 1 from public.invoice_lines l where l.booking_id = c.booking_id and l.live)) end,
    -- Lane 10 (20261224000100, as written there): sources that failed, were refused or went stale
    -- (facility_schedule admin at the location).
    case when public.has_permission(v_org, v_l.id, 'facility_schedule', 'admin') then
      (select count(*) from public.schedule_import_sources s
       where s.organization_id = v_org and s.location_id = v_l.id and s.status <> 'archived'
         and (s.last_status in ('failed', 'refused') or private.import_source_stale(s.provider, s.last_synced_at))) end;
end;
$$;

revoke all on function public.admin_attention(uuid) from public, anon, authenticated;
grant execute on function public.admin_attention(uuid) to authenticated, service_role;

-- ===========================================================================
-- 3. Job schedule (ADR-0007): the union of every lane's jobs (thirteen)
-- ===========================================================================
create or replace function private.install_job_schedule()
returns text
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_url text;
  v_secret text;
  v_job record;
  v_jobs constant jsonb := jsonb_build_array(
    jsonb_build_object('name', 'rec-reports-drain-outbox',          'schedule', '*/5 * * * *',  'path', '/api/cron/drain-outbox'),
    jsonb_build_object('name', 'rec-reports-deliver-notifications', 'schedule', '1-59/5 * * * *', 'path', '/api/cron/deliver-notifications'),
    jsonb_build_object('name', 'rec-reports-task-overdue',          'schedule', '2-59/15 * * * *', 'path', '/api/cron/task-overdue'),
    jsonb_build_object('name', 'rec-reports-uncovered-shifts',      'schedule', '7-59/15 * * * *', 'path', '/api/cron/uncovered-shifts'),
    jsonb_build_object('name', 'rec-reports-checklists',            'schedule', '4-59/15 * * * *', 'path', '/api/cron/checklists'),
    jsonb_build_object('name', 'rec-reports-coverage',              'schedule', '9-59/15 * * * *', 'path', '/api/cron/coverage'),
    jsonb_build_object('name', 'rec-reports-maintenance',           'schedule', '11 * * * *',      'path', '/api/cron/maintenance'),
    jsonb_build_object('name', 'rec-reports-time-clock',            'schedule', '13-59/15 * * * *', 'path', '/api/cron/time-clock'),
    jsonb_build_object('name', 'rec-reports-retention',             'schedule', '23 7 * * *',       'path', '/api/cron/retention'),
    jsonb_build_object('name', 'rec-reports-records',               'schedule', '30 10 * * *',      'path', '/api/cron/records'),
    jsonb_build_object('name', 'rec-reports-report-emails',         'schedule', '5 11 * * *',       'path', '/api/cron/report-emails'),
    jsonb_build_object('name', 'rec-reports-billing',               'schedule', '10 7 * * *',       'path', '/api/cron/billing'),
    jsonb_build_object('name', 'rec-reports-schedule-imports',      'schedule', '37 * * * *',      'path', '/api/cron/schedule-imports')
  );
  v_names text[] := array[]::text[];
begin
  if to_regprocedure('cron.schedule(text,text,text)') is null then
    raise exception 'turn on the pg_cron extension first (Database, Extensions)' using errcode = '55000';
  end if;
  if to_regprocedure('net.http_get(text,jsonb,jsonb,integer)') is null then
    raise exception 'turn on the pg_net extension first (Database, Extensions)' using errcode = '55000';
  end if;
  if to_regclass('vault.decrypted_secrets') is null then
    raise exception 'Supabase Vault is not available in this database' using errcode = '55000';
  end if;

  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_url using 'rec_reports_app_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_secret using 'rec_reports_cron_secret';

  if v_url is null or v_url !~ '^https://[A-Za-z0-9.-]+$' then
    raise exception 'store the Vault secret rec_reports_app_url as https://<host>, with no path or trailing slash'
      using errcode = '22023';
  end if;
  if v_secret is null or length(v_secret) < 32 then
    raise exception 'store the Vault secret rec_reports_cron_secret (at least 32 characters, same as CRON_SECRET in Vercel)'
      using errcode = '22023';
  end if;

  for v_job in select j->>'name' as name, j->>'schedule' as schedule, j->>'path' as path
               from jsonb_array_elements(v_jobs) j
  loop
    -- Replace a job of the same name, if any.
    execute 'select cron.unschedule(jobid) from cron.job where jobname = $1' using v_job.name;
    execute 'select cron.schedule($1, $2, $3)'
      using v_job.name, v_job.schedule, format(
        $cmd$select net.http_get(
  url := (select decrypted_secret from vault.decrypted_secrets where name = 'rec_reports_app_url' limit 1) || %L,
  headers := jsonb_build_object('Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'rec_reports_cron_secret' limit 1)),
  timeout_milliseconds := 60000)$cmd$, v_job.path);
    v_names := v_names || v_job.name;
  end loop;

  return format('scheduled %s jobs: %s', cardinality(v_names), array_to_string(v_names, ', '));
end;
$$;

comment on function private.install_job_schedule() is
  'ADR-0007: schedules the /api/cron/* routes with Supabase Cron + pg_net. Run once in the SQL Editor; safe to repeat.';

-- Owner only (postgres, as in the SQL Editor). No API role may run it.
revoke all on function private.install_job_schedule() from public, anon, authenticated, service_role;

-- ===========================================================================
-- 4. Retention next to billing, imports and timesheets
-- ===========================================================================
-- A booking with any billing row waits (see the header). The purge repeats blocked_sql in its DELETE,
-- so a charge added between the read and the delete also keeps the booking.
update private.retention_registry
set blocked_sql = $s$(exists (select 1 from public.booking_charges c where c.booking_id = x.id)
                     or exists (select 1 from public.invoice_lines l where l.booking_id = x.id))$s$
where record_type = 'bookings';

-- A punch inside an open or confirmed timesheet's period (the location's local day of its clock-in, as
-- the timesheet functions count it) waits.
update private.retention_registry
set blocked_sql = $s$exists (select 1 from public.timesheets t
                            join public.locations l on l.id = t.location_id and l.organization_id = t.organization_id
                            where t.organization_id = x.organization_id and t.location_id = x.location_id
                              and t.person_id = x.person_id and t.status <> 'approved'
                              and (x.clock_in_at at time zone l.timezone)::date between t.period_start and t.period_end)$s$
where record_type = 'time_punches';

do $$
begin
  if (select count(*) from private.retention_registry
      where record_type in ('bookings', 'time_punches') and blocked_sql <> 'false') <> 2 then
    raise exception 'retention registry rows for bookings and time_punches not found';
  end if;
end;
$$;
