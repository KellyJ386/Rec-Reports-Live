# Phase 4 plan: facility operations

Dec 7, 2026. Roadmap modules 4 (admin home and setup), 15 (forms), 16 (checklists), 17 (incidents), 18 (accidents), 19 (daily log and handoffs), 20 (headcounts). Gate: **a failed check creates exactly one corrective task; injury details stay restricted.**

Phase 4 ships in three slices, each its own pull request, in this order. Each slice follows CLAUDE.md in full: one migration (plus a review-fix migration if the security review finds anything), pgTAP allow and deny tests, regenerated `src/lib/supabase/database.types.ts`, a domain in `src/domains/<x>`, plain screens, and updates to `DATA_MODEL.md` and `SECURITY.md`. Phase 3 (`20261113000100_staff_scheduling.sql`, `src/domains/staffing`, `src/app/app/schedule`, `src/app/app/admin/schedule`) is the pattern to copy: tenants get SELECT policies only, every write is an RPC, every RPC checks permission in its body, events carry ids and times only.

## Slice 4a: module switches, forms, checklists

### Module switches (part of module 4)
- `location_modules (organization_id, location_id, module_key, enabled boolean, updated_by_person_id)`, `unique (location_id, module_key)`. No row means on.
- `public.effective_permission` returns `none` for a location whose row says off. Organization-scope reads (location null) are unchanged. The core modules `locations_spaces`, `people_roles`, `audit_log` cannot be turned off (CHECK).
- `set_location_module(p_location_id, p_module_key, p_enabled)`: an organization-scope admin, or `locations_spaces` admin at that location. Audited. Turning a module off hides data and refuses writes; it deletes nothing.

### Forms (module 15, key `forms`)
- `form_templates` (org or location, `kind` checklist / incident / daily_log, `name`, `archived_at`).
- `form_template_versions` (`template_id`, `version` 1..n, `fields jsonb`, `status` draft / published, `published_at`). One draft per template. A published version is immutable; editing makes a new draft. Every run or report points at the exact version it was filled in on.
- `fields` is an array of 1 to 200 objects validated by `private.validate_form_fields`: `key` (`^[a-z][a-z0-9_]{0,62}$`, unique), `label` (1..200), `type` in `text`, `long_text`, `number`, `yes_no`, `pass_fail`, `choice`, `multi_choice`, `date`, `time`, `required` boolean, `options` (1..50 strings, choice types only), `min` / `max` (number only), `help` (<= 500). `pass_fail` fields may carry `fail_creates_task` boolean.
- Answers are validated in the database by `private.validate_form_answers(fields, answers)` (keys known, required present, types and options right, text <= 4000). zod mirrors it in the app.
- Levels (staff / manager / admin defaults: none / view / admin): view = read templates; admin = create, edit, publish, archive.

### Checklists (module 16, key `checklists`)
- `checklist_assignments`: a published checklist template + `location_id` + optional `space_id` + `days_of_week int[]` (ISO) + `due_time` (local) + `window_minutes` (15..1440) + optional `job_title_id`, `archived_at`.
- `checklist_runs`: `assignment_id` (null = done on the spot), `template_version_id`, `location_id`, `space_id`, `due_at`, `status` open / completed / missed, `answers jsonb`, `failed_keys text[]`, `completed_by_person_id`, `completed_at`, `client_submission_id` (unique per person, for offline retries). `unique (assignment_id, due_at)`. Submitted once; no edits after.
- `generate_checklist_runs(p_horizon_hours)` and `mark_missed_checklist_runs()` (service_role, idempotent), called by a new route `/api/cron/checklists`; `private.install_job_schedule()` gains it (every 15 minutes) and `vercel.json` a daily backup.
- `submit_checklist_run(p_run_id | ad hoc template, p_answers, p_client_submission_id)`: validates answers, records failed `pass_fail` keys, emits `checklist.completed` once and `checklist.item_failed` once per failed item marked `fail_creates_task` (at most 20 per run), payload `run_id, location_id, space_id, item_key, anchor_at`. No answer text in any payload.
- Levels (defaults edit / admin / admin): view = see runs; edit = fill in runs at the location; admin = assignments.
- **Gate test:** a workflow rule on `checklist.item_failed` plus one failed item gives exactly one task, also after the event is retried, and an item without `fail_creates_task` gives none.

## Slice 4b: incidents and accidents (modules 17 and 18)

- Rec defaults are seeded per organization (and backfilled for the two mock ones): incident types, severity levels, activities (open gym, pickleball, lap swim, fitness class, youth sports, camp, rental, other), accident locations come from spaces.
- `incident_lookups` (org, `kind` incident_type / severity / activity, `key`, `label`, `sort_order`, `archived_at`).
- `incidents`: `kind` incident / accident, location, space, `occurred_at`, `reported_by_person_id`, type, severity, activity, `summary` (<= 4000), optional form version + `answers`, `status` submitted / in_review / resolved / archived, `client_submission_id`. No server drafts (offline drafts of incidents only come with Phase 5; accidents never have drafts).
- `incident_parties`: witnesses and people involved (name, phone, email, `is_minor`). For an accident, the injured person is not here.
- `incident_sensitive_details` (one per accident): injured person, age, `is_minor`, guardian name and phone, body parts (with left / right), injury types, treatment level (none, first aid on site, referred to doctor, EMS called, hospital), `ems_called`, `aed_used`, `care_refused`, description, staff injury flag and workers' comp fields. RLS: only `accidents` admin at the location. The reporter cannot read it back. Every column is redacted in the audit log. Never logged by the app.
- `incident_history`: append-only status changes and follow-up notes.
- Events: `incident.submitted`, `incident.reviewed` (both workflow triggers, follow-up tasks allowed). `accident.submitted` and `accident.reviewed` notify accident admins only, carry `incident_id` and `location_id` only, and are **not** workflow triggers (Rink Reports rule: accidents never feed the task engine).
- Incidents and accidents never create or link to maintenance work orders (Rink Reports rule, Dec 2, 2026; the wall test comes with module 22).
- Levels: incidents (edit / admin / admin): edit = report and read your own; admin = read all at the location, review, resolve. accidents (edit / view / admin): edit = report; view = see that an accident happened (time, place, status) without details; admin = everything.
- Photos (Supabase Storage) and the PDF are slice 4d (built Dec 19, 2026: see below).

## Slice 4c: daily log, headcounts, admin home

- `daily_log_entries` (location, local `business_date`, optional space, author, `category` from a lookup, `body` <= 2000, `is_handoff`). Append-only; a correction is a new entry pointing at the old one. `daily_log_reads` records who read a handoff. Event `handoff.posted` notifies the next shift's people at the location.
- `headcount_points` (space, label, optional times of day) and `headcounts` (location, space, `counted_at`, `count` 0..100000, entered by, note, `client_submission_id`). Over the space's capacity emits `headcount.over_capacity` (notify managers on shift).
- Admin home `/app/admin`: `admin_attention(p_location_id)` returns counts the caller may see: overdue tasks, uncovered shifts in the next 48 hours, missed checklists today, incidents waiting for review, accidents waiting for review (accidents admins only), pending time off, swaps and claims.
- Setup: `apply_starter_checklists(p_location_id, p_keys text[])` adds starter templates (pool opening, pool closing, gym opening, gym closing, fitness floor walk, building close) as drafts.

## Slice 4d: photos and the report PDF (roadmap lane 3)

- Photos on incidents, accidents and work orders (up to 10 each), in two private Storage buckets, uploaded and read with the person's own session only. Accident photos are Restricted (accidents admins only, every view audited). Details: `docs/SECURITY.md` ("Photos and the report PDF").
- The PDF of an incident (incidents admin) or an accident (accidents admin, with injury details and photos), audited on every download.
- Screens: a Photos section on `/app/incidents/<id>` (an accident's reporter sees a count only), `/app/admin/incidents/<id>`, `/app/admin/accidents/<id>`, `/app/maintenance/orders/<id>`, `/app/admin/maintenance/orders/<id>`; "Download PDF" on the two admin report pages.
- Photos need a connection: nothing is kept on the phone, and an offline incident draft keeps no photo.

## Not in Phase 4
Facility schedule, time clock and equipment and maintenance are Phase 5. Offline queues come with Phase 5.
