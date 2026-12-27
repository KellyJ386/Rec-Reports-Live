-- Phase 15, piece 4: quick setup. Gate: a new organization is set up with no developer help.
--
--   create_customer_organization   a platform admin (two-step session) starts a new customer: the
--                                  organization (its triggers add the settings, space kinds and
--                                  category lists), its first location and its first admin, who is
--                                  then invited from the screen like anyone else.
--   checklist library              the starter checklists grow from 6 to 18 (private.starter_checklist_*);
--                                  they still arrive as drafts for the admin to read and publish.
--   apply_quick_setup              an organization admin picks what the building has, sees the list and
--                                  presses once: spaces, job titles, positions, checklists, readings,
--                                  counting points and the modules to switch off, in one transaction.
--                                  What is there already (by name, or by starter) is left as it is, so
--                                  a second press adds nothing.
--
-- No new table and no event. Every row is written with the same checks as the screens: the existing
-- functions are called where there is one (save_position, save_headcount_point,
-- apply_starter_checklists, apply_starter_reading_types, set_location_module), so their rules and
-- write limits hold too; spaces and job titles have none and are inserted here. Write limit
-- quick_setup (10 an hour) for both functions.

-- ===========================================================================
-- The checklist library
-- ===========================================================================
-- HOT SPOT: the six of 20261210000100 as written there, then the twelve of Phase 15.
create or replace function private.starter_checklist_keys()
returns text[] language sql immutable set search_path = ''
as $$ select array['pool_opening', 'pool_closing', 'gym_opening', 'gym_closing', 'fitness_floor_walk', 'building_close',
                   'restroom_check', 'locker_room_check', 'front_desk_open', 'front_desk_close',
                   'weight_room_check', 'studio_check', 'court_changeover', 'field_inspection',
                   'playground_inspection', 'room_turnover', 'aed_first_aid_check', 'fire_safety_walk'] $$;
create or replace function private.starter_checklist_name(p_key text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case p_key
    when 'pool_opening' then 'Pool opening'
    when 'pool_closing' then 'Pool closing'
    when 'gym_opening' then 'Gym opening'
    when 'gym_closing' then 'Gym closing'
    when 'fitness_floor_walk' then 'Fitness floor walk'
    when 'building_close' then 'Building close'
    when 'restroom_check' then 'Restroom check'
    when 'locker_room_check' then 'Locker room check'
    when 'front_desk_open' then 'Front desk opening'
    when 'front_desk_close' then 'Front desk closing'
    when 'weight_room_check' then 'Weight room check'
    when 'studio_check' then 'Studio check'
    when 'court_changeover' then 'Court changeover'
    when 'field_inspection' then 'Field inspection'
    when 'playground_inspection' then 'Playground inspection'
    when 'room_turnover' then 'Room turnover'
    when 'aed_first_aid_check' then 'AED and first aid check'
    when 'fire_safety_walk' then 'Fire safety walk'
  end
$function$;
create or replace function private.starter_checklist_fields(p_key text)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case p_key
    when 'pool_opening' then jsonb_build_array(
      jsonb_build_object('key', 'aed_ready', 'label', 'AED present and green light on', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'rescue_equipment', 'label', 'Rescue tube, backboard and first aid kit in place', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'pool_chemistry', 'label', 'Pool chemistry within range', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'free_chlorine', 'label', 'Free chlorine (ppm)', 'type', 'number', 'min', 0, 'max', 20),
      jsonb_build_object('key', 'ph', 'label', 'pH', 'type', 'number', 'min', 0, 'max', 14),
      jsonb_build_object('key', 'main_drain_visible', 'label', 'Main drain visible from the deck', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'deck_clear', 'label', 'Deck clear and dry', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'emergency_exits', 'label', 'Emergency exits clear', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'emergency_phone', 'label', 'Emergency phone works', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'pool_closing' then jsonb_build_array(
      jsonb_build_object('key', 'guests_out', 'label', 'Everyone out of the water and off the deck', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'pool_chemistry', 'label', 'Pool chemistry within range', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'equipment_stored', 'label', 'Lane lines and toys put away', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'first_aid_restocked', 'label', 'First aid kit restocked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'doors_locked', 'label', 'Doors and gates locked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'lights_off', 'label', 'Pool lights off', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'gym_opening' then jsonb_build_array(
      jsonb_build_object('key', 'aed_ready', 'label', 'AED present and green light on', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'floor_clear', 'label', 'Floor clean and dry', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'equipment_safe', 'label', 'Hoops, nets and equipment safe', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'emergency_exits', 'label', 'Emergency exits clear', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'lights_hvac_on', 'label', 'Lights and HVAC on', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'gym_closing' then jsonb_build_array(
      jsonb_build_object('key', 'guests_out', 'label', 'Everyone out of the gym', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'equipment_stored', 'label', 'Equipment put away', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'floor_clear', 'label', 'Floor clear, no spills', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'lights_hvac_off', 'label', 'Lights and HVAC off', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'doors_locked', 'label', 'Doors locked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'fitness_floor_walk' then jsonb_build_array(
      jsonb_build_object('key', 'machines_working', 'label', 'Machines working, broken ones signed out of order', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'cleaning_supplies', 'label', 'Wipes and spray stocked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'walkways_clear', 'label', 'Walkways clear, weights racked', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'aed_ready', 'label', 'AED present and green light on', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'emergency_exits', 'label', 'Emergency exits clear', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'building_close' then jsonb_build_array(
      jsonb_build_object('key', 'building_empty', 'label', 'Building empty: rooms, locker rooms, restrooms', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'emergency_exits', 'label', 'Emergency exits clear', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'lights_hvac_off', 'label', 'Lights and HVAC off', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'doors_locked', 'label', 'All doors locked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'alarm_set', 'label', 'Alarm set', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'restroom_check' then jsonb_build_array(
      jsonb_build_object('key', 'clean', 'label', 'Clean and dry', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'stocked', 'label', 'Soap, paper and bins stocked', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'working', 'label', 'Toilets, sinks and dryers work', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'accessible_clear', 'label', 'Accessible stall clear', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'locker_room_check' then jsonb_build_array(
      jsonb_build_object('key', 'floors_dry', 'label', 'Floors clean and dry', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'showers_work', 'label', 'Showers and drains work', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'lockers_ok', 'label', 'Lockers and benches safe', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'lost_items', 'label', 'Left items taken to lost and found', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'front_desk_open' then jsonb_build_array(
      jsonb_build_object('key', 'radios', 'label', 'Radios charged and tested', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'first_aid', 'label', 'First aid kit in place and stocked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'emergency_numbers', 'label', 'Emergency numbers and action plan at the desk', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'handoff_read', 'label', 'Last handoff read', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'entrance_clear', 'label', 'Entrance clear and doors work', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'front_desk_close' then jsonb_build_array(
      jsonb_build_object('key', 'building_empty', 'label', 'Building checked, everyone out', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'handoff_written', 'label', 'Handoff written for the next shift', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'equipment_back', 'label', 'Lent equipment back or noted', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'desk_secured', 'label', 'Desk, keys and cash locked away', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'weight_room_check' then jsonb_build_array(
      jsonb_build_object('key', 'machines_ok', 'label', 'Machines, cables and pins safe', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'weights_racked', 'label', 'Weights put away, floor clear', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'wipes_stocked', 'label', 'Wipes and spray stocked', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'out_of_order', 'label', 'Broken machines tagged out of order', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'studio_check' then jsonb_build_array(
      jsonb_build_object('key', 'floor_clean', 'label', 'Floor clean and dry', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'sound_works', 'label', 'Sound system works', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'mats_stored', 'label', 'Mats and equipment put away', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'court_changeover' then jsonb_build_array(
      jsonb_build_object('key', 'setup_right', 'label', 'Nets, goals and lines set for the next booking', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'floor_dry', 'label', 'Floor dry, no loose items', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'scoreboard', 'label', 'Scoreboard works', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'field_inspection' then jsonb_build_array(
      jsonb_build_object('key', 'surface_safe', 'label', 'No holes, ruts or standing water', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'goals_anchored', 'label', 'Goals anchored, nets in place', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'fence_gates', 'label', 'Fences, gates and bleachers safe', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'trash_glass', 'label', 'No glass or sharp objects', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'lights', 'label', 'Lights work', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'playground_inspection' then jsonb_build_array(
      jsonb_build_object('key', 'surfacing', 'label', 'Safety surfacing deep enough and even', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'equipment_sound', 'label', 'No loose, broken or sharp parts', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'entanglement', 'label', 'No ropes or strings attached', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'area_clean', 'label', 'Area clean, no glass', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'room_turnover' then jsonb_build_array(
      jsonb_build_object('key', 'cleaned', 'label', 'Room cleaned', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'layout', 'label', 'Tables and chairs set for the next booking', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'damage', 'label', 'No damage found', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'av_works', 'label', 'Screen and sound work', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'aed_first_aid_check' then jsonb_build_array(
      jsonb_build_object('key', 'aed_light', 'label', 'AED status light is green', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'pads_date', 'label', 'AED pads and battery in date', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'kit_stocked', 'label', 'First aid kit full and in date', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'eye_wash', 'label', 'Eye wash station works', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'fire_safety_walk' then jsonb_build_array(
      jsonb_build_object('key', 'exits_clear', 'label', 'Exits clear and unlocked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'exit_signs', 'label', 'Exit signs lit', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'extinguishers', 'label', 'Extinguishers in place, gauge in the green', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'panels_clear', 'label', 'Electrical panels and alarm pulls clear', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
  end
$function$;

-- ===========================================================================
-- A new customer
-- ===========================================================================
create function public.create_customer_organization(
  p_name text, p_location_name text, p_timezone text, p_admin_first_name text, p_admin_last_name text, p_admin_email text)
returns table (organization_id uuid, location_id uuid, person_id uuid)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text := btrim(p_name);
  v_location text := btrim(p_location_name);
  v_first text := btrim(p_admin_first_name);
  v_last text := btrim(p_admin_last_name);
  v_email text := lower(btrim(p_admin_email));
  v_base text;
  v_slug text;
  v_try integer := 1;
  v_org uuid;
  v_loc uuid;
  v_person uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if public.is_platform_admin() is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('quick_setup');
  if v_name is null or char_length(v_name) not between 1 and 200 then
    raise exception 'the organization needs a name of 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if v_location is null or char_length(v_location) not between 1 and 200 then
    raise exception 'the location needs a name of 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_timezone is null or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = p_timezone) then
    raise exception 'choose a time zone from the list' using errcode = 'invalid_parameter_value';
  end if;
  if v_first is null or char_length(v_first) not between 1 and 100 or v_last is null or char_length(v_last) not between 1 and 100 then
    raise exception 'the first admin needs a first and a last name' using errcode = 'invalid_parameter_value';
  end if;
  if v_email is null or char_length(v_email) > 254 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$' then
    raise exception 'the first admin needs an email address' using errcode = 'invalid_parameter_value';
  end if;
  -- One at a time, so a double press meets the first one's name.
  perform pg_advisory_xact_lock(hashtextextended('create_customer_organization', 0));
  if exists (select 1 from public.organizations o where lower(btrim(o.name)) = lower(v_name)) then
    raise exception 'an organization with that name already exists' using errcode = 'invalid_parameter_value';
  end if;
  v_base := coalesce(nullif(btrim(left(btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '-', 'g'), '-'), 50), '-'), ''), 'customer');
  v_slug := v_base;
  while exists (select 1 from public.organizations o where o.slug = v_slug) loop
    v_try := v_try + 1;
    if v_try > 100 then
      raise exception 'an organization with that name already exists' using errcode = 'invalid_parameter_value';
    end if;
    v_slug := v_base || '-' || v_try;
  end loop;

  insert into public.organizations (name, slug) values (v_name, v_slug) returning id into v_org;
  update public.organization_settings s set default_timezone = p_timezone where s.organization_id = v_org;
  insert into public.locations (organization_id, name, timezone) values (v_org, v_location, p_timezone) returning id into v_loc;
  insert into public.people (organization_id, first_name, last_name, email) values (v_org, v_first, v_last, v_email)
  returning id into v_person;
  insert into public.role_assignments (organization_id, person_id, role_id, location_id)
  select v_org, v_person, r.id, null from public.roles r where r.organization_id is null and r.key = 'admin';
  if not found then
    raise exception 'the admin role is missing' using errcode = 'invalid_parameter_value';
  end if;
  return query select v_org, v_loc, v_person;
end;
$$;

-- ===========================================================================
-- Quick setup of a location
-- ===========================================================================
-- p_plan: {"spaces": [{"kind": "pool", "name": "Main pool", "count": true}], "job_titles": ["Lifeguard"],
--          "positions": ["Lifeguard"], "checklists": ["pool_opening"], "readings": ["pool_ph"],
--          "modules_off": ["billing"]}. Every key is optional; "count": also make a counting point.
-- Returns one row per kind of thing with how many were added and how many were there already.
create function public.apply_quick_setup(p_location_id uuid, p_plan jsonb)
returns table (item text, added integer, kept integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_key text;
  v_e jsonb;
  v_name text;
  v_names text[];
  v_kind uuid;
  v_space uuid;
  v_ids uuid[];
  v_n integer;
  v_added integer;
  v_kept integer;
  v_points integer := 0;
  v_points_kept integer := 0;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  -- Job titles belong to the whole organization and only its admin turns a module off.
  if not found or public.has_role(v_l.organization_id, null, 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('quick_setup');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_plan is null or jsonb_typeof(p_plan) <> 'object' or pg_column_size(p_plan) > 20000
     or exists (select 1 from jsonb_each(p_plan) e
                where e.key not in ('spaces', 'job_titles', 'positions', 'checklists', 'readings', 'modules_off')
                   or jsonb_typeof(e.value) <> 'array' or jsonb_array_length(e.value) > 30)
     or exists (select 1 from jsonb_each(p_plan) e cross join lateral jsonb_array_elements(e.value) x
                where jsonb_typeof(x) <> case when e.key = 'spaces' then 'object' else 'string' end) then
    raise exception 'that setup list is not valid' using errcode = 'invalid_parameter_value';
  end if;
  -- The same question the spaces screen asks: a lowered level (user_permissions) counts here too.
  if jsonb_array_length(coalesce(p_plan -> 'spaces', '[]'::jsonb)) > 0
     and public.has_permission(v_l.organization_id, v_l.id, 'locations_spaces', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  -- Two admins pressing at once: the second one finds what the first one made.
  perform pg_advisory_xact_lock(hashtextextended('quick_setup:' || v_l.organization_id::text, 0));

  -- Spaces (and a counting point for the ones people are counted in)
  v_added := 0; v_kept := 0;
  for v_e in select x from jsonb_array_elements(coalesce(p_plan -> 'spaces', '[]'::jsonb)) x loop
    v_name := btrim(v_e ->> 'name');
    if v_name is null or char_length(v_name) not between 1 and 200 then
      raise exception 'a space needs a name of 1 to 200 characters' using errcode = 'invalid_parameter_value';
    end if;
    select k.id into v_kind from public.space_kinds k
    where k.organization_id = v_l.organization_id and k.key = v_e ->> 'kind' and k.archived_at is null;
    if not found then
      raise exception 'unknown kind of space' using errcode = 'invalid_parameter_value';
    end if;
    select s.id into v_space from public.spaces s
    where s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.parent_space_id is null
      and s.archived_at is null and lower(btrim(s.name)) = lower(v_name);
    if found then
      v_kept := v_kept + 1;
    else
      insert into public.spaces (organization_id, location_id, space_kind_id, name, sort_order)
      values (v_l.organization_id, v_l.id, v_kind, v_name, (v_added + v_kept + 1) * 10)
      returning id into v_space;
      v_added := v_added + 1;
    end if;
    if v_e -> 'count' = 'true'::jsonb then
      if exists (select 1 from public.headcount_points p
                 where p.location_id = v_l.id and p.organization_id = v_l.organization_id and p.archived_at is null
                   and (p.space_id = v_space or lower(p.label) = lower(left(v_name, 100)))) then
        v_points_kept := v_points_kept + 1;
      else
        perform public.save_headcount_point(v_l.id, v_space, left(v_name, 100));
        v_points := v_points + 1;
      end if;
    end if;
  end loop;
  return query select 'spaces'::text, v_added, v_kept;
  return query select 'headcount_points'::text, v_points, v_points_kept;

  -- Job titles
  select coalesce(array_agg(btrim(x)), '{}') into v_names from jsonb_array_elements_text(coalesce(p_plan -> 'job_titles', '[]'::jsonb)) x;
  v_added := 0; v_kept := 0;
  foreach v_name in array v_names loop
    if char_length(v_name) not between 1 and 100 then
      raise exception 'a job title needs 1 to 100 characters' using errcode = 'invalid_parameter_value';
    end if;
    insert into public.job_titles (organization_id, name) values (v_l.organization_id, v_name)
    on conflict (organization_id, lower(name)) where archived_at is null do nothing;
    if found then v_added := v_added + 1; else v_kept := v_kept + 1; end if;
  end loop;
  return query select 'job_titles'::text, v_added, v_kept;

  -- Positions (of this location; one for every location with the same name counts as there)
  select coalesce(array_agg(btrim(x)), '{}') into v_names from jsonb_array_elements_text(coalesce(p_plan -> 'positions', '[]'::jsonb)) x;
  v_added := 0; v_kept := 0;
  foreach v_name in array v_names loop
    if exists (select 1 from public.positions p
               where p.organization_id = v_l.organization_id and (p.location_id is null or p.location_id = v_l.id)
                 and p.archived_at is null and lower(btrim(p.name)) = lower(v_name)) then
      v_kept := v_kept + 1;
    else
      perform public.save_position(v_l.organization_id, v_l.id, v_name);
      v_added := v_added + 1;
    end if;
  end loop;
  return query select 'positions'::text, v_added, v_kept;

  -- Starters. The ones applied before are taken off the list here, so a second press does not ask
  -- a module that the first one switched off.
  select coalesce(array_agg(distinct x), '{}') into v_names from jsonb_array_elements_text(coalesce(p_plan -> 'checklists', '[]'::jsonb)) x;
  v_n := cardinality(v_names);
  v_names := array(select k from unnest(v_names) k
                   where not exists (select 1 from public.form_templates t where t.location_id = v_l.id and t.starter_key = k));
  v_added := 0;
  if cardinality(v_names) > 0 then
    v_ids := public.apply_starter_checklists(v_l.id, v_names);
    v_added := cardinality(v_ids);
  end if;
  return query select 'checklists'::text, v_added, v_n - v_added;

  select coalesce(array_agg(distinct x), '{}') into v_names from jsonb_array_elements_text(coalesce(p_plan -> 'readings', '[]'::jsonb)) x;
  v_n := cardinality(v_names);
  v_names := array(select k from unnest(v_names) k
                   where not exists (select 1 from public.reading_types t where t.location_id = v_l.id and t.starter_key = k));
  v_added := 0;
  if cardinality(v_names) > 0 then
    v_ids := public.apply_starter_reading_types(v_l.id, v_names);
    v_added := cardinality(v_ids);
  end if;
  return query select 'readings'::text, v_added, v_n - v_added;

  -- Last: a module switched off here refuses the writes above.
  v_added := 0; v_kept := 0;
  for v_key in select distinct x from jsonb_array_elements_text(coalesce(p_plan -> 'modules_off', '[]'::jsonb)) x order by 1 loop
    if exists (select 1 from public.location_modules m where m.location_id = v_l.id and m.module_key = v_key and not m.enabled) then
      v_kept := v_kept + 1;
    else
      perform public.set_location_module(v_l.id, v_key, false);
      v_added := v_added + 1;
    end if;
  end loop;
  return query select 'modules_off'::text, v_added, v_kept;
end;
$$;

revoke all on function
  public.create_customer_organization(text, text, text, text, text, text),
  public.apply_quick_setup(uuid, jsonb)
from public, anon, authenticated, service_role;
grant execute on function
  public.create_customer_organization(text, text, text, text, text, text),
  public.apply_quick_setup(uuid, jsonb)
to authenticated, service_role;
