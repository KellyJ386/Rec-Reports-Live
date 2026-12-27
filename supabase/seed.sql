-- Mock data for local development and the pilot test environments.
--
-- MOCK ONLY: no real facility, no real person, and every email uses example.com.
-- Runs as the database owner (psql / migration role), so it may create the
-- org-scope admin assignment that tenants cannot create themselves.
--
-- Idempotent: every row has a fixed UUID and is inserted with ON CONFLICT DO NOTHING,
-- and the rows that have no natural key (hours) are guarded with NOT EXISTS.
-- Does NOT touch auth.users, accounts or platform_admins (see scripts/seed-users.mjs
-- for auth users and accounts).
--
-- Fixed-ID scheme (all UUIDs are valid RFC 9562 version 4):
--   organizations 10000000-...-00000000000N   locations 20000000-...
--   spaces        30000000-...-0000000000NN   people    40000000-...
--   role_assignments 70000000-...             person_job_titles 80000000-...
--   job_titles    50000000-... (Lakeside), 51000000-... (Summit)
--   closures      90000000-...
--   task_templates 60000000-...  workflow_rules 61000000-...  tasks 62000000-...
--   task_events    63000000-...  notices 64000000-...  notice_audiences 65000000-...
--   Phase 3 (staffing): positions 91000000-...  qualifications 92000000-...
--   position_qualifications 93000000-...  person_qualifications 94000000-...
--   schedules 95000000-...  shifts 96000000-...  shift_templates 97000000-...
--   shift_template_items 98000000-...  availability a1000000-...  time_off_requests a2000000-...
--   shift_swaps a3000000-...  shift_claims a4000000-...
-- (Each row's UUID is "<prefix>-0000-4000-8000-0000000000<NN>".)

-- ---------------------------------------------------------------------------
-- Organizations. The insert trigger creates organization_settings and the
-- default space_kinds (pool, gym, court, studio, rink, field, room, other).
-- ---------------------------------------------------------------------------
insert into public.organizations (id, name, slug) values
  ('10000000-0000-4000-8000-000000000001', 'Lakeside Parks & Recreation (Mock)', 'lakeside-parks-mock'),
  ('10000000-0000-4000-8000-000000000002', 'Summit Valley Recreation District (Mock)', 'summit-valley-mock')
on conflict do nothing;

update public.organization_settings
set default_timezone = 'America/Denver'
where organization_id = '10000000-0000-4000-8000-000000000002'
  and default_timezone <> 'America/Denver';

-- ---------------------------------------------------------------------------
-- Locations
-- ---------------------------------------------------------------------------
insert into public.locations (id, organization_id, name, code, timezone, address) values
  ('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001',
   'Lakeside Community Center', 'LCC', 'America/New_York', '100 Mock Lane (example)'),
  ('20000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001',
   'Riverbend Aquatic & Fitness Center', 'RAC', 'America/New_York', '200 Mock Road (example)'),
  ('20000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000002',
   'Summit Valley Fieldhouse', 'SVF', 'America/Denver', '300 Mock Trail (example)')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Spaces. Top-level first, then sub-spaces (a sub-space must reference a parent
-- that is already inserted, and a parent cannot itself be a sub-space).
-- Kind subqueries look up the org's space_kinds by key.
-- ---------------------------------------------------------------------------
insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name, capacity, sort_order) values
  -- Lakeside Community Center
  ('30000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'gym'),
   null, 'Main Gym', 60, 10),
  ('30000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'studio'),
   null, 'Fitness Studio', 30, 20),
  ('30000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'pool'),
   null, 'Pool', 40, 30),
  ('30000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'court'),
   null, 'Basketball Court', 20, 40),
  ('30000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'room'),
   null, 'Meeting Room A', 16, 50),
  ('30000000-0000-4000-8000-000000000008', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'other'),
   null, 'Front Desk', null, 60),
  -- Riverbend Aquatic & Fitness Center
  ('30000000-0000-4000-8000-000000000011', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'pool'),
   null, 'Lap Pool', 50, 10),
  ('30000000-0000-4000-8000-000000000015', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'gym'),
   null, 'Fitness Room', 35, 20),
  ('30000000-0000-4000-8000-000000000016', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'studio'),
   null, 'Cardio Studio', 25, 30),
  ('30000000-0000-4000-8000-000000000017', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'court'),
   null, 'Racquetball Court', 2, 40),
  ('30000000-0000-4000-8000-000000000018', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'other'),
   null, 'Front Desk', null, 60),
  -- Summit Valley Fieldhouse (second organization; tenant isolation test data)
  ('30000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000002' and k.key = 'court'),
   null, 'Main Court', 30, 10),
  ('30000000-0000-4000-8000-000000000022', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000002' and k.key = 'field'),
   null, 'Turf Field', 80, 20),
  ('30000000-0000-4000-8000-000000000023', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000002' and k.key = 'room'),
   null, 'Multipurpose Room', 40, 30),
  ('30000000-0000-4000-8000-000000000024', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000002' and k.key = 'other'),
   null, 'Front Desk', null, 40)
on conflict do nothing;

insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name, capacity, sort_order) values
  -- Lanes of the Lakeside pool
  ('30000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'pool'),
   '30000000-0000-4000-8000-000000000003', 'Lane 1', 10, 10),
  ('30000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'pool'),
   '30000000-0000-4000-8000-000000000003', 'Lane 2', 10, 20),
  -- Lanes of the Riverbend lap pool
  ('30000000-0000-4000-8000-000000000012', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'pool'),
   '30000000-0000-4000-8000-000000000011', 'Lane 1', 12, 10),
  ('30000000-0000-4000-8000-000000000013', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'pool'),
   '30000000-0000-4000-8000-000000000011', 'Lane 2', 12, 20),
  ('30000000-0000-4000-8000-000000000014', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   (select k.id from public.space_kinds k where k.organization_id = '10000000-0000-4000-8000-000000000001' and k.key = 'pool'),
   '30000000-0000-4000-8000-000000000011', 'Lane 3', 12, 30)
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Weekly hours for top-level spaces (sub-spaces inherit their parent's hours).
-- ISO days: 1 = Monday .. 7 = Sunday. No natural key, so guard with NOT EXISTS.
-- ---------------------------------------------------------------------------
insert into public.space_hours (organization_id, location_id, space_id, day_of_week, opens_at, closes_at)
select s.organization_id, s.location_id, s.id, d.day,
       case when d.day <= 5 then time '06:00' when d.day = 6 then time '08:00' else time '10:00' end,
       case when d.day <= 5 then time '21:00' when d.day = 6 then time '18:00' else time '17:00' end
from public.spaces s
cross join generate_series(1, 7) as d (day)
where s.organization_id in ('10000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000002')
  and s.parent_space_id is null
  and s.name <> 'Front Desk'
  and not exists (
    select 1 from public.space_hours h
    where h.space_id = s.id and h.day_of_week = d.day and h.effective_from is null);

insert into public.space_hours (organization_id, location_id, space_id, day_of_week, opens_at, closes_at)
select s.organization_id, s.location_id, s.id, d.day, time '06:00', time '22:00'
from public.spaces s
cross join generate_series(1, 7) as d (day)
where s.organization_id in ('10000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000002')
  and s.parent_space_id is null
  and s.name = 'Front Desk'
  and not exists (
    select 1 from public.space_hours h
    where h.space_id = s.id and h.day_of_week = d.day and h.effective_from is null);

-- ---------------------------------------------------------------------------
-- One closure per location (whole location closed, space_id null).
-- ---------------------------------------------------------------------------
insert into public.space_closures (id, organization_id, location_id, space_id, starts_at, ends_at, reason) values
  ('90000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   null, '2027-01-01T00:00:00-05:00', '2027-01-02T00:00:00-05:00', 'New Year closure (mock)'),
  ('90000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   null, '2027-01-01T00:00:00-05:00', '2027-01-02T00:00:00-05:00', 'New Year closure (mock)'),
  ('90000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   null, '2027-01-01T00:00:00-07:00', '2027-01-02T00:00:00-07:00', 'New Year closure (mock)')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Job titles (routing only; they grant no permissions).
-- ---------------------------------------------------------------------------
insert into public.job_titles (id, organization_id, name) values
  ('50000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'Lifeguard'),
  ('50000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', 'Front Desk'),
  ('50000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', 'Building Supervisor'),
  ('50000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', 'Facility Attendant'),
  ('50000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', 'Aquatics Coordinator'),
  ('51000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000002', 'Front Desk'),
  ('51000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000002', 'Facility Attendant'),
  ('51000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000002', 'Building Supervisor')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- People (no accounts here). Email domain is example.com only.
-- Lakeside: 1 org admin; per location 1 location admin, 2 managers, 5 staff.
-- Summit Valley: 1 org admin, 1 manager, 3 staff.
-- ---------------------------------------------------------------------------
insert into public.people (id, organization_id, first_name, last_name, email) values
  -- Lakeside organization admin
  ('40000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'Morgan', 'Mock', 'lakeside.org.admin@example.com'),
  -- Lakeside Community Center (LCC)
  ('40000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', 'Riley', 'Mock', 'lcc.admin@example.com'),
  ('40000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', 'Jamie', 'Mock', 'lcc.manager1@example.com'),
  ('40000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', 'Taylor', 'Mock', 'lcc.manager2@example.com'),
  ('40000000-0000-4000-8000-000000000008', '10000000-0000-4000-8000-000000000001', 'Casey', 'Mock', 'lcc.staff1@example.com'),
  ('40000000-0000-4000-8000-000000000009', '10000000-0000-4000-8000-000000000001', 'Drew', 'Mock', 'lcc.staff2@example.com'),
  ('40000000-0000-4000-8000-000000000010', '10000000-0000-4000-8000-000000000001', 'Quinn', 'Mock', 'lcc.staff3@example.com'),
  ('40000000-0000-4000-8000-000000000011', '10000000-0000-4000-8000-000000000001', 'Avery', 'Mock', 'lcc.staff4@example.com'),
  ('40000000-0000-4000-8000-000000000012', '10000000-0000-4000-8000-000000000001', 'Sam', 'Mock', 'lcc.staff5@example.com'),
  -- Riverbend Aquatic & Fitness Center (RAC)
  ('40000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', 'Parker', 'Mock', 'rac.admin@example.com'),
  ('40000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', 'Reese', 'Mock', 'rac.manager1@example.com'),
  ('40000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000001', 'Logan', 'Mock', 'rac.manager2@example.com'),
  ('40000000-0000-4000-8000-000000000013', '10000000-0000-4000-8000-000000000001', 'Harper', 'Mock', 'rac.staff1@example.com'),
  ('40000000-0000-4000-8000-000000000014', '10000000-0000-4000-8000-000000000001', 'Rowan', 'Mock', 'rac.staff2@example.com'),
  ('40000000-0000-4000-8000-000000000015', '10000000-0000-4000-8000-000000000001', 'Emery', 'Mock', 'rac.staff3@example.com'),
  ('40000000-0000-4000-8000-000000000016', '10000000-0000-4000-8000-000000000001', 'Skyler', 'Mock', 'rac.staff4@example.com'),
  ('40000000-0000-4000-8000-000000000017', '10000000-0000-4000-8000-000000000001', 'Finley', 'Mock', 'rac.staff5@example.com'),
  -- Summit Valley Recreation District
  ('40000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', 'Dana', 'Mock', 'summit.org.admin@example.com'),
  ('40000000-0000-4000-8000-000000000022', '10000000-0000-4000-8000-000000000002', 'Blake', 'Mock', 'summit.manager@example.com'),
  ('40000000-0000-4000-8000-000000000023', '10000000-0000-4000-8000-000000000002', 'Robin', 'Mock', 'summit.staff1@example.com'),
  ('40000000-0000-4000-8000-000000000024', '10000000-0000-4000-8000-000000000002', 'Kendall', 'Mock', 'summit.staff2@example.com'),
  ('40000000-0000-4000-8000-000000000025', '10000000-0000-4000-8000-000000000002', 'Shay', 'Mock', 'summit.staff3@example.com')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Role assignments. Role ids come from the system roles (organization_id null).
-- Org-scope assignments (location_id null) are allowed only for the admin role.
-- ---------------------------------------------------------------------------
insert into public.role_assignments (id, organization_id, person_id, role_id, location_id) values
  -- Lakeside
  ('70000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000001',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'admin'), null),
  ('70000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000002',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'admin'), '20000000-0000-4000-8000-000000000001'),
  ('70000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000003',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'admin'), '20000000-0000-4000-8000-000000000002'),
  ('70000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000004',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'manager'), '20000000-0000-4000-8000-000000000001'),
  ('70000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000005',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'manager'), '20000000-0000-4000-8000-000000000001'),
  ('70000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000006',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'manager'), '20000000-0000-4000-8000-000000000002'),
  ('70000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000007',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'manager'), '20000000-0000-4000-8000-000000000002'),
  ('70000000-0000-4000-8000-000000000008', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000008',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000001'),
  ('70000000-0000-4000-8000-000000000009', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000009',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000001'),
  ('70000000-0000-4000-8000-000000000010', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000010',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000001'),
  ('70000000-0000-4000-8000-000000000011', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000011',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000001'),
  ('70000000-0000-4000-8000-000000000012', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000012',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000001'),
  ('70000000-0000-4000-8000-000000000013', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000013',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000002'),
  ('70000000-0000-4000-8000-000000000014', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000014',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000002'),
  ('70000000-0000-4000-8000-000000000015', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000015',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000002'),
  ('70000000-0000-4000-8000-000000000016', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000016',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000002'),
  ('70000000-0000-4000-8000-000000000017', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000017',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000002'),
  -- Summit Valley
  ('70000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000021',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'admin'), null),
  ('70000000-0000-4000-8000-000000000022', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000022',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'manager'), '20000000-0000-4000-8000-000000000003'),
  ('70000000-0000-4000-8000-000000000023', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000023',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000003'),
  ('70000000-0000-4000-8000-000000000024', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000024',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000003'),
  ('70000000-0000-4000-8000-000000000025', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000025',
   (select r.id from public.roles r where r.organization_id is null and r.key = 'staff'), '20000000-0000-4000-8000-000000000003')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Job titles per person (routing only).
-- ---------------------------------------------------------------------------
insert into public.person_job_titles (id, organization_id, person_id, job_title_id, location_id) values
  ('80000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000004', '50000000-0000-4000-8000-000000000003', '20000000-0000-4000-8000-000000000001'),
  ('80000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000005', '50000000-0000-4000-8000-000000000005', '20000000-0000-4000-8000-000000000001'),
  ('80000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000006', '50000000-0000-4000-8000-000000000003', '20000000-0000-4000-8000-000000000002'),
  ('80000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000007', '50000000-0000-4000-8000-000000000005', '20000000-0000-4000-8000-000000000002'),
  ('80000000-0000-4000-8000-000000000008', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000008', '50000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001'),
  ('80000000-0000-4000-8000-000000000009', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000009', '50000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000001'),
  ('80000000-0000-4000-8000-000000000010', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000010', '50000000-0000-4000-8000-000000000004', '20000000-0000-4000-8000-000000000001'),
  ('80000000-0000-4000-8000-000000000011', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000011', '50000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001'),
  ('80000000-0000-4000-8000-000000000012', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000012', '50000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000001'),
  ('80000000-0000-4000-8000-000000000013', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000013', '50000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002'),
  ('80000000-0000-4000-8000-000000000014', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000014', '50000000-0000-4000-8000-000000000004', '20000000-0000-4000-8000-000000000002'),
  ('80000000-0000-4000-8000-000000000015', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000015', '50000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000002'),
  ('80000000-0000-4000-8000-000000000016', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000016', '50000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002'),
  ('80000000-0000-4000-8000-000000000017', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000017', '50000000-0000-4000-8000-000000000004', '20000000-0000-4000-8000-000000000002'),
  ('80000000-0000-4000-8000-000000000022', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000022', '51000000-0000-4000-8000-000000000003', '20000000-0000-4000-8000-000000000003'),
  ('80000000-0000-4000-8000-000000000023', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000023', '51000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000003'),
  ('80000000-0000-4000-8000-000000000024', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000024', '51000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003'),
  ('80000000-0000-4000-8000-000000000025', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000025', '51000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000003')
on conflict do nothing;

-- ===========================================================================
-- Phase 2: tasks, workflows and notices (mock data).
--
-- Written as the database owner, so the functions that need a signed-in caller
-- (create_task, publish_notice, record_task_change) are not called. Each row is
-- what those functions would write, minus the outbox event: the seed creates no
-- outbox_events, notifications, messages or push subscriptions. Triggers still
-- run (timestamps, enabled = false on rules, notice status). Every insert is
-- ON CONFLICT DO NOTHING and every status change is guarded by its old status,
-- so a second run changes nothing and writes no audit rows.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- Task templates. Lakeside: 3 organization-wide or per location, 1 for whoever is on shift.
-- Summit Valley: 1 template at the Fieldhouse.
-- ---------------------------------------------------------------------------
insert into public.task_templates (id, organization_id, location_id, title, instructions, default_priority,
                                   due_offset_minutes, assign_to, assign_job_title_id, assign_person_id) values
  ('60000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', null,
   'Pre-open facility walk', 'Walk every room, check the exits and lights, and note anything broken in the log.',
   'normal', -60, 'none', null, null),
  ('60000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   'Check pool chemistry', 'Test free chlorine and pH. Log both readings.',
   'high', 30, 'job_title', '50000000-0000-4000-8000-000000000001', null),
  ('60000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   'Lock up the gym and courts', 'Check every door, turn off the lights and sign the closing log.',
   'normal', 120, 'person', null, '40000000-0000-4000-8000-000000000004'),
  ('60000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', null,
   'Restock the first-aid kit', null,
   'low', null, 'on_shift', null, null),
  ('60000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   'Turf field line check', 'Walk the turf field and report faded lines.',
   'normal', 60, 'job_title', '51000000-0000-4000-8000-000000000002', null)
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Workflow rules. Left disabled: the insert trigger forces enabled = false.
-- Each rule's template must belong to the rule's location (or be organization-wide).
-- ---------------------------------------------------------------------------
insert into public.workflow_rules (id, organization_id, location_id, name, event_type, condition, task_template_id, enabled) values
  ('61000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', null,
   'Follow up a failed checklist item', 'checklist.item_failed', '{}'::jsonb,
   '60000000-0000-4000-8000-000000000001', false),
  ('61000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   'Lock up after a high-urgency incident', 'incident.submitted',
   '{"all":[{"field":"urgency","op":"in","value":["high","critical"]}]}'::jsonb,
   '60000000-0000-4000-8000-000000000003', false),
  ('61000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   'Recheck pool chemistry when overdue', 'task.overdue', '{}'::jsonb,
   '60000000-0000-4000-8000-000000000002', false)
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Tasks. Lakeside: 4 at Lakeside Community Center, 4 at Riverbend. Summit Valley: 2.
-- Mixed states: open, in_progress, done, cancelled. Some assigned to a person, some to a
-- job title, one unassigned. Each closed task has completed_at / cancelled_at set.
-- ---------------------------------------------------------------------------
insert into public.tasks (id, organization_id, location_id, space_id, title, instructions, status, priority, due_at,
                          assigned_person_id, assigned_job_title_id, created_by_person_id, completed_by_person_id,
                          completed_at, cancelled_at) values
  -- Lakeside Community Center
  ('62000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '30000000-0000-4000-8000-000000000001', 'Set up the main gym for Saturday',
   'Put out 4 volleyball nets and the bleachers. Check with the front desk first.',
   'open', 'normal', '2026-11-14T09:00:00-05:00',
   '40000000-0000-4000-8000-000000000008', null, '40000000-0000-4000-8000-000000000002', null, null, null),
  ('62000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '30000000-0000-4000-8000-000000000002', 'Check the fitness studio equipment', null,
   'in_progress', 'high', '2026-11-12T12:00:00-05:00',
   null, '50000000-0000-4000-8000-000000000004', '40000000-0000-4000-8000-000000000004', null, null, null),
  ('62000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '30000000-0000-4000-8000-000000000003', 'Repair the pool-side chair', null,
   'done', 'low', '2026-11-06T17:00:00-05:00',
   '40000000-0000-4000-8000-000000000010', null, '40000000-0000-4000-8000-000000000004',
   '40000000-0000-4000-8000-000000000010', '2026-11-06T16:20:00-05:00', null),
  ('62000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '30000000-0000-4000-8000-000000000007', 'Replace the light in Meeting Room A', null,
   'cancelled', 'normal', null,
   null, null, '40000000-0000-4000-8000-000000000002', null, null, '2026-11-07T08:30:00-05:00'),
  -- Riverbend Aquatic & Fitness Center
  ('62000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '30000000-0000-4000-8000-000000000011', 'Check lap pool chlorine', null,
   'in_progress', 'urgent', '2026-11-11T09:00:00-05:00',
   '40000000-0000-4000-8000-000000000013', null, '40000000-0000-4000-8000-000000000006', null, null, null),
  ('62000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '30000000-0000-4000-8000-000000000016', 'Clean the cardio studio mirrors', null,
   'open', 'normal', '2026-11-13T18:00:00-05:00',
   null, '50000000-0000-4000-8000-000000000004', '40000000-0000-4000-8000-000000000007', null, null, null),
  ('62000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '30000000-0000-4000-8000-000000000017', 'Check the racquetball court lights', null,
   'done', 'low', '2026-11-05T12:00:00-05:00',
   '40000000-0000-4000-8000-000000000014', null, '40000000-0000-4000-8000-000000000006',
   '40000000-0000-4000-8000-000000000014', '2026-11-05T11:45:00-05:00', null),
  ('62000000-0000-4000-8000-000000000008', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   null, 'Update the lost and found log', null,
   'open', 'normal', null,
   null, null, '40000000-0000-4000-8000-000000000003', null, null, null),
  -- Summit Valley Fieldhouse
  ('62000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   '30000000-0000-4000-8000-000000000022', 'Inspect the turf field lines', null,
   'open', 'normal', '2026-11-16T08:00:00-07:00',
   null, '51000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000022', null, null, null),
  ('62000000-0000-4000-8000-000000000022', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   '30000000-0000-4000-8000-000000000023', 'Empty the lost property bin', null,
   'done', 'low', '2026-11-08T15:00:00-07:00',
   '40000000-0000-4000-8000-000000000023', null, '40000000-0000-4000-8000-000000000022',
   '40000000-0000-4000-8000-000000000023', '2026-11-08T15:00:00-07:00', null)
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Task history (task_events), as the RPCs write it. Created rows carry the assignee at
-- creation; status changes carry from/to status and the note or reason in body.
-- ---------------------------------------------------------------------------
insert into public.task_events (id, organization_id, location_id, task_id, kind, actor_person_id, from_status, to_status,
                                assigned_person_id, assigned_job_title_id, body) values
  -- created (one per task)
  ('63000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '62000000-0000-4000-8000-000000000001', 'created', '40000000-0000-4000-8000-000000000002', null, 'open',
   '40000000-0000-4000-8000-000000000008', null, null),
  ('63000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '62000000-0000-4000-8000-000000000002', 'created', '40000000-0000-4000-8000-000000000004', null, 'open',
   null, '50000000-0000-4000-8000-000000000004', null),
  ('63000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '62000000-0000-4000-8000-000000000003', 'created', '40000000-0000-4000-8000-000000000004', null, 'open',
   '40000000-0000-4000-8000-000000000010', null, null),
  ('63000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '62000000-0000-4000-8000-000000000004', 'created', '40000000-0000-4000-8000-000000000002', null, 'open',
   null, null, null),
  ('63000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '62000000-0000-4000-8000-000000000005', 'created', '40000000-0000-4000-8000-000000000006', null, 'open',
   '40000000-0000-4000-8000-000000000013', null, null),
  ('63000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '62000000-0000-4000-8000-000000000006', 'created', '40000000-0000-4000-8000-000000000007', null, 'open',
   null, '50000000-0000-4000-8000-000000000004', null),
  ('63000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '62000000-0000-4000-8000-000000000007', 'created', '40000000-0000-4000-8000-000000000006', null, 'open',
   '40000000-0000-4000-8000-000000000014', null, null),
  ('63000000-0000-4000-8000-000000000008', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '62000000-0000-4000-8000-000000000008', 'created', '40000000-0000-4000-8000-000000000003', null, 'open',
   null, null, null),
  -- later changes
  ('63000000-0000-4000-8000-000000000009', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '62000000-0000-4000-8000-000000000002', 'started', '40000000-0000-4000-8000-000000000009', 'open', 'in_progress',
   null, null, null),
  ('63000000-0000-4000-8000-000000000010', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '62000000-0000-4000-8000-000000000002', 'commented', '40000000-0000-4000-8000-000000000009', 'in_progress', 'in_progress',
   null, null, 'Rowing machine fixed. The bike still needs a look.'),
  ('63000000-0000-4000-8000-000000000011', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '62000000-0000-4000-8000-000000000003', 'started', '40000000-0000-4000-8000-000000000010', 'open', 'in_progress',
   null, null, null),
  ('63000000-0000-4000-8000-000000000012', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '62000000-0000-4000-8000-000000000003', 'completed', '40000000-0000-4000-8000-000000000010', 'in_progress', 'done',
   null, null, 'Chair leg re-bolted and tested.'),
  ('63000000-0000-4000-8000-000000000013', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '62000000-0000-4000-8000-000000000004', 'cancelled', '40000000-0000-4000-8000-000000000002', 'open', 'cancelled',
   null, null, 'Facilities contract covers the light.'),
  ('63000000-0000-4000-8000-000000000014', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '62000000-0000-4000-8000-000000000005', 'started', '40000000-0000-4000-8000-000000000013', 'open', 'in_progress',
   null, null, null),
  ('63000000-0000-4000-8000-000000000015', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '62000000-0000-4000-8000-000000000005', 'commented', '40000000-0000-4000-8000-000000000006', 'in_progress', 'in_progress',
   null, null, 'Please log both readings.'),
  ('63000000-0000-4000-8000-000000000016', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '62000000-0000-4000-8000-000000000007', 'started', '40000000-0000-4000-8000-000000000014', 'open', 'in_progress',
   null, null, null),
  ('63000000-0000-4000-8000-000000000017', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '62000000-0000-4000-8000-000000000007', 'completed', '40000000-0000-4000-8000-000000000014', 'in_progress', 'done',
   null, null, 'All four lights working.'),
  -- Summit Valley
  ('63000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   '62000000-0000-4000-8000-000000000021', 'created', '40000000-0000-4000-8000-000000000022', null, 'open',
   null, '51000000-0000-4000-8000-000000000002', null),
  ('63000000-0000-4000-8000-000000000022', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   '62000000-0000-4000-8000-000000000022', 'created', '40000000-0000-4000-8000-000000000022', null, 'open',
   '40000000-0000-4000-8000-000000000023', null, null),
  ('63000000-0000-4000-8000-000000000023', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   '62000000-0000-4000-8000-000000000022', 'completed', '40000000-0000-4000-8000-000000000023', 'open', 'done',
   null, null, 'Bin emptied.')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Notices. Inserted as drafts (the insert trigger forces draft); the published ones are
-- then moved to published with the same stamps publish_notice would set. The status
-- update is guarded by status = 'draft', so a re-run changes nothing.
-- ---------------------------------------------------------------------------
insert into public.notices (id, organization_id, location_id, title, body, urgency, requires_acknowledgment,
                            publish_at, expires_at, status, author_person_id) values
  -- Lakeside: draft (organization-wide home, audience for one location)
  ('64000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', null,
   'Summer camp schedule (draft)', 'Draft schedule for the summer camp weeks. Not for release yet.',
   'normal', false, null, null, 'draft', '40000000-0000-4000-8000-000000000001'),
  -- Lakeside: published, normal, home location Riverbend
  ('64000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   'Lap swim lanes change on Monday', 'Lane 3 is closed for tile work. Lap swim uses lanes 1 and 2 from Monday.',
   'normal', false, null, null, 'draft', '40000000-0000-4000-8000-000000000003'),
  -- Lakeside: published, critical, needs acknowledgment, organization-wide
  ('64000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', null,
   'Boiler repair: both buildings closed Thursday', 'The boiler needs repair. Both buildings are closed Thursday. Read this and acknowledge it.',
   'critical', true, null, null, 'draft', '40000000-0000-4000-8000-000000000001'),
  -- Summit Valley: published, normal
  ('64000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   'Turf field closed Saturday', 'The turf field is closed Saturday for line painting. Use the multipurpose room instead.',
   'normal', false, null, null, 'draft', '40000000-0000-4000-8000-000000000021')
on conflict do nothing;

update public.notices
set status = 'published', publish_at = '2026-11-02T06:00:00-05:00', published_at = '2026-11-02T06:00:00-05:00',
    published_by_person_id = '40000000-0000-4000-8000-000000000003'
where id = '64000000-0000-4000-8000-000000000002' and status = 'draft';

update public.notices
set status = 'published', publish_at = '2026-11-10T07:00:00-05:00', published_at = '2026-11-10T07:00:00-05:00',
    published_by_person_id = '40000000-0000-4000-8000-000000000001'
where id = '64000000-0000-4000-8000-000000000003' and status = 'draft';

update public.notices
set status = 'published', publish_at = '2026-11-09T09:00:00-07:00', published_at = '2026-11-09T09:00:00-07:00',
    published_by_person_id = '40000000-0000-4000-8000-000000000021'
where id = '64000000-0000-4000-8000-000000000021' and status = 'draft';

-- ---------------------------------------------------------------------------
-- Notice audiences. A notice with a home location targets only that location.
-- ---------------------------------------------------------------------------
insert into public.notice_audiences (id, organization_id, notice_id, location_id, job_title_id) values
  ('65000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '64000000-0000-4000-8000-000000000001',
   '20000000-0000-4000-8000-000000000001', null),
  ('65000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '64000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000002', null),
  ('65000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '64000000-0000-4000-8000-000000000003',
   '20000000-0000-4000-8000-000000000001', null),
  ('65000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '64000000-0000-4000-8000-000000000003',
   null, '50000000-0000-4000-8000-000000000003'),
  ('65000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', '64000000-0000-4000-8000-000000000021',
   '20000000-0000-4000-8000-000000000003', null)
on conflict do nothing;

-- ===========================================================================
-- Phase 3: staff scheduling (mock data).
--
-- Written as the database owner, so the RPCs (save_position, create_shift,
-- publish_schedule, request_shift_swap, ...) are not called. Each row is what they
-- would write, minus the outbox events: no shift.* or schedule.* events, no
-- notifications. The assignment rules that the RPCs enforce are respected by hand
-- (membership at the location, qualification valid on the shift date, no overlap,
-- no approved time off overlap); the seed is checked for them in the verify step.
-- Dates: the published week is Sunday 2027-01-03 to Saturday 2027-01-09 and the draft
-- week is 2027-01-10 to 2027-01-16 (organization week_starts_on = 0, Sunday, both orgs).
-- Times are written with the location's UTC offset (January: New York -05:00, Denver -07:00),
-- so the stored starts_at / ends_at are UTC. No DST change falls in these weeks.
-- Every insert is ON CONFLICT DO NOTHING and the publish update is guarded by
-- status = 'draft', so a second run changes nothing.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- Positions. Lakeside: one organization-wide (Shift Supervisor), three per location.
-- Summit Valley: two at the Fieldhouse.
-- ---------------------------------------------------------------------------
insert into public.positions (id, organization_id, location_id, name) values
  ('91000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', null, 'Shift Supervisor'),
  ('91000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'Lifeguard'),
  ('91000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'Front Desk'),
  ('91000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'Facility Attendant'),
  ('91000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002', 'Lifeguard'),
  ('91000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002', 'Front Desk'),
  ('91000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002', 'Facility Attendant'),
  ('91000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003', 'Front Desk'),
  ('91000000-0000-4000-8000-000000000022', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003', 'Facility Attendant')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Qualifications (organization-wide). Lakeside: Lifeguard Certification, CPR/AED,
-- First Aid. Summit Valley: CPR/AED, First Aid of its own.
-- ---------------------------------------------------------------------------
insert into public.qualifications (id, organization_id, name) values
  ('92000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'Lifeguard Certification'),
  ('92000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', 'CPR/AED'),
  ('92000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', 'First Aid'),
  ('92000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', 'CPR/AED'),
  ('92000000-0000-4000-8000-000000000022', '10000000-0000-4000-8000-000000000002', 'First Aid')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Which qualifications each position requires. Lifeguard: certification + CPR/AED.
-- Facility Attendant: First Aid. Shift Supervisor: CPR/AED. Front Desk: none.
-- ---------------------------------------------------------------------------
insert into public.position_qualifications (id, organization_id, position_id, qualification_id) values
  ('93000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001',
   '91000000-0000-4000-8000-000000000001', '92000000-0000-4000-8000-000000000002'),
  ('93000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001',
   '91000000-0000-4000-8000-000000000002', '92000000-0000-4000-8000-000000000001'),
  ('93000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001',
   '91000000-0000-4000-8000-000000000002', '92000000-0000-4000-8000-000000000002'),
  ('93000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001',
   '91000000-0000-4000-8000-000000000004', '92000000-0000-4000-8000-000000000003'),
  ('93000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001',
   '91000000-0000-4000-8000-000000000005', '92000000-0000-4000-8000-000000000001'),
  ('93000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001',
   '91000000-0000-4000-8000-000000000005', '92000000-0000-4000-8000-000000000002'),
  ('93000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000001',
   '91000000-0000-4000-8000-000000000007', '92000000-0000-4000-8000-000000000003'),
  ('93000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002',
   '91000000-0000-4000-8000-000000000022', '92000000-0000-4000-8000-000000000022')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Person qualifications. Valid: most. Expiring soon: Quinn's certification ends
-- 2027-01-15 (valid for every shift in the draft week up to the 14th). Expired:
-- Avery's certification ended 2026-12-31 (Avery is never put on a Lifeguard shift).
-- Summit: two people, to show the same rules at the second organization.
-- ---------------------------------------------------------------------------
insert into public.person_qualifications (id, organization_id, person_id, qualification_id, valid_from, expires_on) values
  -- Lakeside Community Center
  ('94000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000004', '92000000-0000-4000-8000-000000000002', null, null),
  ('94000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000005', '92000000-0000-4000-8000-000000000001', null, null),
  ('94000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000005', '92000000-0000-4000-8000-000000000002', null, null),
  ('94000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000008', '92000000-0000-4000-8000-000000000001', null, null),
  ('94000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000008', '92000000-0000-4000-8000-000000000002', null, null),
  ('94000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000009', '92000000-0000-4000-8000-000000000002', null, null),
  ('94000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000010', '92000000-0000-4000-8000-000000000001', null, date '2027-01-15'),
  ('94000000-0000-4000-8000-000000000008', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000010', '92000000-0000-4000-8000-000000000002', null, null),
  ('94000000-0000-4000-8000-000000000009', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000011', '92000000-0000-4000-8000-000000000001', date '2025-06-01', date '2026-12-31'),
  ('94000000-0000-4000-8000-000000000010', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000011', '92000000-0000-4000-8000-000000000003', null, null),
  ('94000000-0000-4000-8000-000000000011', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000012', '92000000-0000-4000-8000-000000000003', null, null),
  -- Riverbend Aquatic & Fitness Center
  ('94000000-0000-4000-8000-000000000012', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000013', '92000000-0000-4000-8000-000000000001', null, null),
  ('94000000-0000-4000-8000-000000000013', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000013', '92000000-0000-4000-8000-000000000002', null, null),
  ('94000000-0000-4000-8000-000000000014', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000014', '92000000-0000-4000-8000-000000000003', null, null),
  ('94000000-0000-4000-8000-000000000015', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000014', '92000000-0000-4000-8000-000000000002', null, null),
  ('94000000-0000-4000-8000-000000000016', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000015', '92000000-0000-4000-8000-000000000001', null, null),
  ('94000000-0000-4000-8000-000000000017', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000015', '92000000-0000-4000-8000-000000000002', null, null),
  ('94000000-0000-4000-8000-000000000018', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000017', '92000000-0000-4000-8000-000000000002', null, null),
  -- Summit Valley Fieldhouse
  ('94000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000023', '92000000-0000-4000-8000-000000000021', null, null),
  ('94000000-0000-4000-8000-000000000022', '10000000-0000-4000-8000-000000000002', '40000000-0000-4000-8000-000000000024', '92000000-0000-4000-8000-000000000022', null, null)
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Schedules. Each location: the published week (2027-01-03) and the draft week
-- (2027-01-10). Created as drafts here; the published ones are moved to published
-- below, with the same stamps publish_schedule would set.
-- ---------------------------------------------------------------------------
insert into public.schedules (id, organization_id, location_id, week_start, status, created_by_person_id) values
  ('95000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   date '2027-01-03', 'draft', '40000000-0000-4000-8000-000000000004'),
  ('95000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   date '2027-01-10', 'draft', '40000000-0000-4000-8000-000000000004'),
  ('95000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   date '2027-01-03', 'draft', '40000000-0000-4000-8000-000000000006'),
  ('95000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   date '2027-01-10', 'draft', '40000000-0000-4000-8000-000000000006'),
  ('95000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   date '2027-01-03', 'draft', '40000000-0000-4000-8000-000000000022')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Shifts. Assigned people hold the required qualifications on the shift date, are
-- active at the location, and do not overlap another shift or approved time off.
-- Lakeside published week: two open shifts per location (assigned_person_id null).
-- ---------------------------------------------------------------------------
insert into public.shifts (id, organization_id, location_id, schedule_id, position_id, starts_at, ends_at,
                           assigned_person_id, status, created_by_person_id) values
  -- Lakeside Community Center, published week 2027-01-03 (New York, -05:00)
  ('96000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000002',
   '2027-01-04T06:00:00-05:00', '2027-01-04T12:00:00-05:00', '40000000-0000-4000-8000-000000000008', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000003',
   '2027-01-04T08:00:00-05:00', '2027-01-04T14:00:00-05:00', '40000000-0000-4000-8000-000000000009', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000004',
   '2027-01-04T12:00:00-05:00', '2027-01-04T18:00:00-05:00', '40000000-0000-4000-8000-000000000012', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000002',
   '2027-01-05T06:00:00-05:00', '2027-01-05T12:00:00-05:00', '40000000-0000-4000-8000-000000000010', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000003',
   '2027-01-05T14:00:00-05:00', '2027-01-05T20:00:00-05:00', '40000000-0000-4000-8000-000000000009', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000002',
   '2027-01-06T12:00:00-05:00', '2027-01-06T18:00:00-05:00', '40000000-0000-4000-8000-000000000008', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000001',
   '2027-01-06T16:00:00-05:00', '2027-01-06T21:00:00-05:00', '40000000-0000-4000-8000-000000000004', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000008', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000002',
   '2027-01-07T06:00:00-05:00', '2027-01-07T12:00:00-05:00', null, 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000009', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000004',
   '2027-01-07T14:00:00-05:00', '2027-01-07T20:00:00-05:00', '40000000-0000-4000-8000-000000000011', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000010', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000002',
   '2027-01-08T06:00:00-05:00', '2027-01-08T12:00:00-05:00', '40000000-0000-4000-8000-000000000005', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000011', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000003',
   '2027-01-08T16:00:00-05:00', '2027-01-08T21:00:00-05:00', null, 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000012', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000003',
   '2027-01-09T09:00:00-05:00', '2027-01-09T15:00:00-05:00', '40000000-0000-4000-8000-000000000012', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000013', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000001',
   '2027-01-09T15:00:00-05:00', '2027-01-09T21:00:00-05:00', '40000000-0000-4000-8000-000000000005', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  -- Lakeside Community Center, draft week 2027-01-10
  ('96000000-0000-4000-8000-000000000014', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000002', '91000000-0000-4000-8000-000000000002',
   '2027-01-11T06:00:00-05:00', '2027-01-11T12:00:00-05:00', '40000000-0000-4000-8000-000000000008', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000015', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000002', '91000000-0000-4000-8000-000000000003',
   '2027-01-12T08:00:00-05:00', '2027-01-12T14:00:00-05:00', '40000000-0000-4000-8000-000000000009', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000016', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000002', '91000000-0000-4000-8000-000000000002',
   '2027-01-14T06:00:00-05:00', '2027-01-14T12:00:00-05:00', '40000000-0000-4000-8000-000000000010', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  ('96000000-0000-4000-8000-000000000017', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '95000000-0000-4000-8000-000000000002', '91000000-0000-4000-8000-000000000001',
   '2027-01-16T15:00:00-05:00', '2027-01-16T21:00:00-05:00', '40000000-0000-4000-8000-000000000005', 'scheduled', '40000000-0000-4000-8000-000000000004'),
  -- Riverbend Aquatic & Fitness Center, published week 2027-01-03 (New York, -05:00)
  ('96000000-0000-4000-8000-000000000021', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000005',
   '2027-01-04T06:00:00-05:00', '2027-01-04T12:00:00-05:00', '40000000-0000-4000-8000-000000000015', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000022', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000006',
   '2027-01-04T09:00:00-05:00', '2027-01-04T15:00:00-05:00', '40000000-0000-4000-8000-000000000016', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000023', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000005',
   '2027-01-05T06:00:00-05:00', '2027-01-05T12:00:00-05:00', '40000000-0000-4000-8000-000000000013', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000024', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000007',
   '2027-01-05T12:00:00-05:00', '2027-01-05T18:00:00-05:00', '40000000-0000-4000-8000-000000000014', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000025', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000005',
   '2027-01-06T12:00:00-05:00', '2027-01-06T18:00:00-05:00', '40000000-0000-4000-8000-000000000015', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000026', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000006',
   '2027-01-06T15:00:00-05:00', '2027-01-06T21:00:00-05:00', '40000000-0000-4000-8000-000000000017', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000027', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000005',
   '2027-01-07T06:00:00-05:00', '2027-01-07T12:00:00-05:00', null, 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000028', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000007',
   '2027-01-08T08:00:00-05:00', '2027-01-08T14:00:00-05:00', '40000000-0000-4000-8000-000000000014', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000029', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000005',
   '2027-01-08T12:00:00-05:00', '2027-01-08T18:00:00-05:00', null, 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000030', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000006',
   '2027-01-09T09:00:00-05:00', '2027-01-09T15:00:00-05:00', '40000000-0000-4000-8000-000000000016', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  -- Riverbend Aquatic & Fitness Center, draft week 2027-01-10
  ('96000000-0000-4000-8000-000000000031', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000004', '91000000-0000-4000-8000-000000000005',
   '2027-01-11T06:00:00-05:00', '2027-01-11T12:00:00-05:00', '40000000-0000-4000-8000-000000000013', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000032', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000004', '91000000-0000-4000-8000-000000000006',
   '2027-01-13T09:00:00-05:00', '2027-01-13T15:00:00-05:00', '40000000-0000-4000-8000-000000000017', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  ('96000000-0000-4000-8000-000000000033', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002',
   '95000000-0000-4000-8000-000000000004', '91000000-0000-4000-8000-000000000005',
   '2027-01-15T12:00:00-05:00', '2027-01-15T18:00:00-05:00', '40000000-0000-4000-8000-000000000015', 'scheduled', '40000000-0000-4000-8000-000000000006'),
  -- Summit Valley Fieldhouse, published week 2027-01-03 (Denver, -07:00)
  ('96000000-0000-4000-8000-000000000041', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   '95000000-0000-4000-8000-000000000005', '91000000-0000-4000-8000-000000000021',
   '2027-01-04T08:00:00-07:00', '2027-01-04T16:00:00-07:00', '40000000-0000-4000-8000-000000000023', 'scheduled', '40000000-0000-4000-8000-000000000022'),
  ('96000000-0000-4000-8000-000000000042', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   '95000000-0000-4000-8000-000000000005', '91000000-0000-4000-8000-000000000022',
   '2027-01-05T10:00:00-07:00', '2027-01-05T16:00:00-07:00', '40000000-0000-4000-8000-000000000024', 'scheduled', '40000000-0000-4000-8000-000000000022'),
  ('96000000-0000-4000-8000-000000000043', '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000003',
   '95000000-0000-4000-8000-000000000005', '91000000-0000-4000-8000-000000000022',
   '2027-01-06T12:00:00-07:00', '2027-01-06T18:00:00-07:00', null, 'scheduled', '40000000-0000-4000-8000-000000000022')
on conflict do nothing;

-- Publish the two Lakeside published weeks and the Summit week (guarded by status).
update public.schedules
set status = 'published', published_at = '2026-11-09T09:00:00-05:00',
    published_by_person_id = '40000000-0000-4000-8000-000000000002'
where id = '95000000-0000-4000-8000-000000000001' and status = 'draft';

update public.schedules
set status = 'published', published_at = '2026-11-09T10:00:00-05:00',
    published_by_person_id = '40000000-0000-4000-8000-000000000003'
where id = '95000000-0000-4000-8000-000000000003' and status = 'draft';

update public.schedules
set status = 'published', published_at = '2026-11-09T09:00:00-07:00',
    published_by_person_id = '40000000-0000-4000-8000-000000000021'
where id = '95000000-0000-4000-8000-000000000005' and status = 'draft';

-- ---------------------------------------------------------------------------
-- Shift template: a typical week at Lakeside Community Center (span 7, day 0 = the
-- first day of the week). Two items are assigned to people who hold the qualification.
-- ---------------------------------------------------------------------------
insert into public.shift_templates (id, organization_id, location_id, name, span_days) values
  ('97000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   'Typical week (Community Center)', 7)
on conflict do nothing;

insert into public.shift_template_items (id, organization_id, location_id, template_id, position_id, day_offset,
                                         start_time, duration_minutes, assigned_person_id, notes) values
  ('98000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '97000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000003', 0, time '08:00', 360, null, 'Open the front desk early'),
  ('98000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '97000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000002', 1, time '06:00', 360, null, null),
  ('98000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '97000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000003', 1, time '14:00', 360, null, null),
  ('98000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '97000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000002', 3, time '12:00', 360, '40000000-0000-4000-8000-000000000008', null),
  ('98000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '97000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000004', 5, time '14:00', 360, '40000000-0000-4000-8000-000000000011', null),
  ('98000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '97000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000001', 6, time '15:00', 360, '40000000-0000-4000-8000-000000000005', null)
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Availability (weekly windows, ISO day: 1 = Monday, 7 = Sunday). Informational only.
-- ---------------------------------------------------------------------------
insert into public.availability (id, organization_id, person_id, day_of_week, start_time, end_time, kind) values
  ('a1000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000009', 1, time '08:00', time '14:00', 'preferred'),
  ('a1000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000008', 6, time '00:00', time '24:00', 'unavailable'),
  ('a1000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000010', 4, time '06:00', time '12:00', 'available'),
  ('a1000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000015', 1, time '06:00', time '12:00', 'preferred'),
  ('a1000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000012', 7, time '00:00', time '24:00', 'unavailable')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Time off (local dates, inclusive). One approved (Casey, no shift on those days),
-- one pending (Sam), one denied (Quinn).
-- ---------------------------------------------------------------------------
insert into public.time_off_requests (id, organization_id, person_id, starts_on, ends_on, reason, status,
                                      decided_by_person_id, decided_at) values
  ('a2000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000008',
   date '2027-01-14', date '2027-01-15', 'Family trip (mock)', 'approved',
   '40000000-0000-4000-8000-000000000004', '2026-11-10T10:00:00-05:00'),
  ('a2000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000012',
   date '2027-01-12', date '2027-01-13', 'Dental appointment (mock)', 'pending',
   null, null),
  ('a2000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000010',
   date '2027-01-06', date '2027-01-06', 'Wedding (mock)', 'denied',
   '40000000-0000-4000-8000-000000000004', '2026-11-10T10:05:00-05:00')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Shift exchanges, all requested (open). A swap: Casey offers the Monday lifeguard
-- shift to Quinn. A drop: Sam releases the Monday facility attendant shift.
-- A claim: Quinn asks for an open Thursday lifeguard shift (2027-01-07).
-- ---------------------------------------------------------------------------
insert into public.shift_swaps (id, organization_id, location_id, kind, shift_id, counter_shift_id,
                                from_person_id, to_person_id, note, status) values
  ('a3000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   'swap', '96000000-0000-4000-8000-000000000001', null,
   '40000000-0000-4000-8000-000000000008', '40000000-0000-4000-8000-000000000010', 'Can you cover my Monday lifeguard shift? (mock)', 'requested'),
  ('a3000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   'drop', '96000000-0000-4000-8000-000000000003', null,
   '40000000-0000-4000-8000-000000000012', null, 'Family commitment (mock)', 'requested')
on conflict do nothing;

insert into public.shift_claims (id, organization_id, location_id, shift_id, person_id, status) values
  ('a4000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '96000000-0000-4000-8000-000000000008', '40000000-0000-4000-8000-000000000010', 'requested')
on conflict do nothing;
