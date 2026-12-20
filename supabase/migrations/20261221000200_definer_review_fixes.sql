-- Function review fixes (Dec 20, 2026).
--
-- A review of the 139 public SECURITY DEFINER functions that `authenticated`
-- can call through /rpc (Supabase advisor lint 0029) found no high findings.
-- This migration fixes what it did find. Same signatures, so grants stay.
--
-- M1  Restricted data needs two-step sign-in (aal2). The aal2 rule follows a
--     role's rank (>= 80), so a lower-rank person given an `accidents` = `admin`
--     override could read injury details and accident photos with a password
--     only. get_accident_details, open_incident_photo (accidents),
--     remove_incident_photo (accidents) and record_incident_export (accidents)
--     now refuse at aal1 with the same 42501 `not allowed`, and write nothing.
--     person_effective_level is unchanged (managers keep module admin at aal1).
-- L1  finish_incident_photo / finish_work_order_photo locked the row before the
--     uploader check (a lock-wait existence signal). Now check, then lock.
-- L2  update_own_profile: write limit `profile_edit` (30 per 10 minutes).
-- L3  create_person_with_assignment: write limit `person_create` (60 per 10 minutes).

CREATE OR REPLACE FUNCTION public.get_accident_details(p_incident_id uuid)
 RETURNS TABLE(id uuid, incident_id uuid, injured_name text, injured_age smallint, is_minor boolean, guardian_name text, guardian_phone text, body_parts text[], injury_types text[], treatment_level text, ems_called boolean, aed_used boolean, care_refused boolean, description text, is_staff_injury boolean, employee_person_id uuid, reported_to_supervisor_at timestamp with time zone, lost_time boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
#variable_conflict use_column
declare
  v_uid uuid := (select auth.uid());
  v_i public.incidents%rowtype;
  v_role text := current_setting('role', true);
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.incidents i where i.id = p_incident_id;
  if not found or v_i.kind <> 'accident'
     or public.has_permission(v_i.organization_id, v_i.location_id, 'accidents', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not private.session_is_aal2() then
    -- M1 (20261221000200): Restricted data needs two-step sign-in, whatever the role's rank.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (v_i.organization_id, v_i.location_id, v_uid,
          (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = v_i.organization_id),
          v_role, 'view', 'public', 'incidents', v_i.id::text,
          jsonb_build_object('kind', 'accident', 'viewed', 'incident_sensitive_details'));
  return query
  select d.id, d.incident_id, d.injured_name, d.injured_age, d.is_minor, d.guardian_name, d.guardian_phone,
         d.body_parts, d.injury_types, d.treatment_level, d.ems_called, d.aed_used, d.care_refused,
         d.description, d.is_staff_injury, d.employee_person_id, d.reported_to_supervisor_at, d.lost_time
  from public.incident_sensitive_details d
  where d.incident_id = v_i.id and d.organization_id = v_i.organization_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.open_incident_photo(p_photo_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid uuid := (select auth.uid());
  v_p public.incident_photos%rowtype;
  v_role text := current_setting('role', true);
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.incident_photos p where p.id = p_photo_id;
  if not found or v_p.status <> 'ready' then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not private.can_read_incident_photo_row(v_p.organization_id, v_p.location_id, v_p.incident_id, v_p.incident_kind,
                                             v_p.uploaded_by_person_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from private.photo_object_info('incident-photos', v_p.storage_path) o
                 where o.byte_size = v_p.byte_size and o.etag is not distinct from v_p.object_etag) then
    raise exception 'this photo has changed since it was added' using errcode = 'invalid_parameter_value';
  end if;
  if v_p.incident_kind = 'incident' then
    if not private.can_read_incident_id(v_p.incident_id) then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    return v_p.storage_path;
  end if;
  if public.has_permission(v_p.organization_id, v_p.location_id, 'accidents', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not private.session_is_aal2() then
    -- M1 (20261221000200): Restricted data needs two-step sign-in, whatever the role's rank.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (v_p.organization_id, v_p.location_id, v_uid,
          (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = v_p.organization_id),
          v_role, 'view', 'public', 'incidents', v_p.incident_id::text,
          jsonb_build_object('kind', 'accident', 'viewed', 'incident_photo', 'photo_id', v_p.id));
  delete from private.incident_photo_view_grants g where g.expires_at <= now();
  insert into private.incident_photo_view_grants (user_id, photo_id, expires_at)
  values (v_uid, v_p.id, now() + private.accident_photo_view_window())
  on conflict (user_id, photo_id) do update set expires_at = excluded.expires_at;
  return v_p.storage_path;
end;
$function$;

CREATE OR REPLACE FUNCTION public.remove_incident_photo(p_photo_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_p public.incident_photos%rowtype;
  v_me uuid;
  v_role text := current_setting('role', true);
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.incident_photos p where p.id = p_photo_id;
  if not found
     or public.has_permission(v_p.organization_id, v_p.location_id, private.incident_module(v_p.incident_kind), 'admin')
        is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_p.incident_kind = 'accident' and not private.session_is_aal2() then
    -- M1 (20261221000200): Restricted data needs two-step sign-in, whatever the role's rank.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_p.organization_id);
  if v_p.status = 'removed' then
    if v_p.removed_by_person_id is distinct from v_me then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    return v_p.storage_path;
  end if;
  if v_me is null then
    -- A platform admin with no person here cannot be recorded as the remover.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('photo_remove');
  update public.incident_photos set status = 'removed', removed_at = now(), removed_by_person_id = v_me
  where id = v_p.id and status <> 'removed';
  if v_p.incident_kind = 'accident' then
    -- Deleting the file needs a read pass (a DELETE sees the row it deletes); like an open, it is audited.
    if v_role is null or v_role = 'none' then
      v_role := session_user;
    end if;
    insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                  table_schema, table_name, row_id, new_row)
    values (v_p.organization_id, v_p.location_id, (select auth.uid()), v_me, v_role, 'view', 'public', 'incidents',
            v_p.incident_id::text, jsonb_build_object('kind', 'accident', 'viewed', 'incident_photo', 'photo_id', v_p.id));
    insert into private.incident_photo_view_grants (user_id, photo_id, expires_at)
    values ((select auth.uid()), v_p.id, now() + private.accident_photo_view_window())
    on conflict (user_id, photo_id) do update set expires_at = excluded.expires_at;
  end if;
  return v_p.storage_path;
end;
$function$;

CREATE OR REPLACE FUNCTION public.record_incident_export(p_incident_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid uuid := (select auth.uid());
  v_i public.incidents%rowtype;
  v_role text := current_setting('role', true);
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.incidents i where i.id = p_incident_id;
  if not found
     or public.has_permission(v_i.organization_id, v_i.location_id, private.incident_module(v_i.kind), 'admin')
        is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_i.kind = 'accident' and not private.session_is_aal2() then
    -- M1 (20261221000200): Restricted data needs two-step sign-in, whatever the role's rank.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('report_export');
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (v_i.organization_id, v_i.location_id, v_uid,
          (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = v_i.organization_id),
          v_role, 'view', 'public', 'incidents', v_i.id::text,
          jsonb_build_object('kind', v_i.kind, 'exported', 'pdf'));
end;
$function$;

CREATE OR REPLACE FUNCTION public.finish_incident_photo(p_photo_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_p public.incident_photos%rowtype;
  v_size bigint;
  v_mime text;
  v_etag text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  -- L1 (20261221000200): check the uploader first, then lock and read again.
  select * into v_p from public.incident_photos p where p.id = p_photo_id;
  if not found or v_p.uploaded_by_person_id not in (select private.my_person_ids())
     or v_p.status = 'removed' then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.incident_photos p where p.id = p_photo_id for update;
  if not found or v_p.status = 'removed' then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_p.status = 'ready' then
    return;
  end if;
  if v_p.created_at <= now() - private.photo_upload_window() then
    raise exception 'this upload took too long; add the photo again' using errcode = 'invalid_parameter_value';
  end if;
  if not private.can_add_incident_photo(v_p.incident_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select o.byte_size, o.mime_type, o.etag into v_size, v_mime, v_etag
  from private.photo_object_info('incident-photos', v_p.storage_path) o;
  if v_size is null then
    raise exception 'the photo did not arrive' using errcode = 'invalid_parameter_value';
  end if;
  if v_mime is distinct from 'image/jpeg' or v_size < 1 or v_size > private.max_photo_bytes() then
    raise exception 'a photo must be a JPEG of at most 2 MB' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_etag) > 200 then
    v_etag := null;
  end if;
  update public.incident_photos set status = 'ready', ready_at = now(), byte_size = v_size::integer, object_etag = v_etag
  where id = v_p.id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.finish_work_order_photo(p_photo_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_p public.work_order_photos%rowtype;
  v_size bigint;
  v_mime text;
  v_etag text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  -- L1 (20261221000200): check the uploader first, then lock and read again.
  select * into v_p from public.work_order_photos p where p.id = p_photo_id;
  if not found or v_p.uploaded_by_person_id not in (select private.my_person_ids())
     or v_p.status = 'removed' then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.work_order_photos p where p.id = p_photo_id for update;
  if not found or v_p.status = 'removed' then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_p.status = 'ready' then
    return;
  end if;
  if v_p.created_at <= now() - private.photo_upload_window() then
    raise exception 'this upload took too long; add the photo again' using errcode = 'invalid_parameter_value';
  end if;
  if not private.can_add_work_order_photo(v_p.work_order_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select o.byte_size, o.mime_type, o.etag into v_size, v_mime, v_etag
  from private.photo_object_info('work-order-photos', v_p.storage_path) o;
  if v_size is null then
    raise exception 'the photo did not arrive' using errcode = 'invalid_parameter_value';
  end if;
  if v_mime is distinct from 'image/jpeg' or v_size < 1 or v_size > private.max_photo_bytes() then
    raise exception 'a photo must be a JPEG of at most 2 MB' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_etag) > 200 then
    v_etag := null;
  end if;
  update public.work_order_photos set status = 'ready', ready_at = now(), byte_size = v_size::integer, object_etag = v_etag
  where id = v_p.id;
end;
$function$;

CREATE OR REPLACE FUNCTION private.write_limits()
 RETURNS TABLE(action text, max_hits integer, window_seconds integer)
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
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
    ('time_clock_punch', 20,  3600),  -- clock_in, clock_out (a replay is free): 20 per hour
    ('time_clock_fix',  120,  600),   -- admin_fix_punch, admin_add_punch: 120 per 10 minutes
    -- Slice 4d (20261214000100)
    ('photo_add',       30,   600),   -- begin_incident_photo, begin_work_order_photo (a replay is free): 30 per 10 minutes
    ('photo_remove',    30,   600),   -- remove_incident_photo, remove_work_order_photo: 30 per 10 minutes
    ('report_export',   30,   600),   -- record_incident_export (a PDF): 30 per 10 minutes
    -- Function review fixes (20261221000200)
    ('profile_edit',    30,   600),   -- update_own_profile: 30 per 10 minutes
    ('person_create',   60,   600)    -- create_person_with_assignment: 60 per 10 minutes
$function$;

CREATE OR REPLACE FUNCTION public.update_own_profile(p_organization_id uuid, p_preferred_name text, p_phone text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_person_id uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;

  select m.person_id into v_person_id
  from private.my_assignments() m
  where m.organization_id = p_organization_id
  limit 1;

  if v_person_id is null then
    raise exception 'not a member of this organization' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('profile_edit');  -- L2 (20261221000200)

  update public.people
  set preferred_name = nullif(btrim(p_preferred_name), ''),
      phone = nullif(btrim(p_phone), '')
  where id = v_person_id
    and organization_id = p_organization_id;

  return v_person_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.create_person_with_assignment(p_organization_id uuid, p_first_name text, p_last_name text, p_role_id uuid, p_location_id uuid, p_preferred_name text DEFAULT NULL::text, p_email text DEFAULT NULL::text, p_phone text DEFAULT NULL::text, p_employee_number text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_person_id uuid := gen_random_uuid();
begin
  if p_organization_id is null or p_role_id is null then
    raise exception 'organization and role are required' using errcode = 'invalid_parameter_value';
  end if;
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if not private.can_create_person(p_organization_id) then
    raise exception 'not allowed to add people here' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('person_create');  -- L3 (20261221000200)

  insert into public.people (id, organization_id, first_name, last_name, preferred_name, email, phone, employee_number)
  values (
    v_person_id, p_organization_id,
    btrim(p_first_name), btrim(p_last_name),
    nullif(btrim(p_preferred_name), ''),
    nullif(btrim(p_email), ''),
    nullif(btrim(p_phone), ''),
    nullif(btrim(p_employee_number), ''));

  if not private.can_grant_role(p_organization_id, v_person_id, p_role_id, p_location_id) then
    raise exception 'not allowed to give that role in that scope' using errcode = 'insufficient_privilege';
  end if;

  insert into public.role_assignments (organization_id, person_id, role_id, location_id)
  values (p_organization_id, v_person_id, p_role_id, p_location_id);

  return v_person_id;
end;
$function$;
