# Data model

## Conventions

- UUID primary keys (`gen_random_uuid()`), `created_at` / `updated_at` as `timestamptz`. Both timestamps are set by the `private.tg_set_timestamps()` trigger on every insert/update; client values are ignored.
- `snake_case`, plural table names, prefixed by domain only where a name would clash.
- Every business table has `organization_id uuid not null`. Location-scoped tables also have `location_id uuid not null`.
- Foreign keys within a tenant are **composite**, `(id, organization_id)`, so a row can never point into another organization. A child that must stay in its parent's location uses `(id, organization_id, location_id)`.
- `id`, `organization_id` (and `location_id` where it pins a row to its parent) are immutable: `private.tg_immutable_columns(...)` raises for every role, service_role included.
- Every FK has an index whose leading columns cover it.
- Times are stored in UTC. Each location has an IANA `timezone`, and the UI shows local time.
- Soft-delete (`archived_at`) only for configuration rows: templates, spaces, positions. History rows are never deleted.
- Incident history and the audit log are append-only. Corrections go in as new rows.

## Hierarchy

Organization → Location → Space (a resource) → optional sub-space (a lane, a court half).

## Core tables (pilot)

| Domain | Tables |
| --- | --- |
| organizations | `organizations`, `locations`, `organization_settings` |
| identity | `people` (business person), `accounts` (maps `auth.users` to a person), `roles`, `role_default_permissions`, `modules`, `role_assignments` (person, role, scope: org / location), `user_permissions` (module x level override), `job_titles`, `person_job_titles`, `platform_admins` |
| resources | `space_kinds`, `spaces`, `space_hours`, `space_closures` |
| scheduling | `bookings`, `booking_space_holds`, `booking_series`, `booking_task_templates` |
| staffing | `positions`, `qualifications`, `position_qualifications`, `person_qualifications`, `schedules`, `shifts`, `shift_templates`, `shift_template_items`, `availability`, `time_off_requests`, `shift_swaps`, `shift_claims` (built in Phase 3); `coverage_rules` (Phase 5, with the coverage check) |
| workflows | `outbox_events`, `outbox_event_handlers`, `task_templates`, `workflow_rules`, `tasks`, `task_events` |
| forms, checklists | `form_templates`, `form_template_versions`, `checklist_assignments`, `checklist_runs` (built in Phase 4a; answers live on the run); `location_modules` (module switches) |
| incidents | `incident_forms`, `incidents`, `incident_parties`, `incident_sensitive_details`, `incident_history`, `incident_reviews` |
| daily log, headcounts | `daily_log_categories`, `daily_log_entries` (handoffs are entries with `is_handoff`), `daily_log_reads`, `headcount_points`, `headcounts` (built in Phase 4c) |
| communications | `messages`, `message_recipients`, `notices`, `notice_audiences`, `acknowledgments`, `notifications`, `notification_deliveries`, `push_subscriptions`, `notification_preferences` |
| audit | `audit_log` |

Key constraints:

- `booking_space_holds` (ADR-0006): one row per space a booking reserves. Booking a parent space (a whole gym) holds the parent and every active child (each court); booking a child holds only that child. An exclusion constraint on `(space_id, tstzrange(start_at - setup_buffer, end_at + cleanup_buffer, '[)'))` for active holds means no space, whole or divided, can ever be double-booked. `bookings` itself carries no exclusion constraint.
- `tasks`: `unique (source_event_id, task_template_id)` so a retried event can't create a duplicate task.
- `incident_sensitive_details` is a separate table with its own stricter RLS. It holds injury and medical details.

## Room left for deferred modules

- `people` is separate from `accounts`, so a future customer or guardian is just another person.
- `bookings.program_session_id uuid null`, with no FK yet. Programs come later.
- The outbox `type` is free text with a schema version, so payment events need no change to the outbox.
- `spaces.kind` is a configurable lookup (pool, gym, court, studio, rink, room), not an enum, so aquatics and rinks need no migration.

## Phase 1 schema (built)

Migrations: `20261111000100_organizations_and_resources`, `..000200_identity_and_access`, `..000300_rls_helpers_and_policies`, `..000400_audit_log`, `..000500_people_rpcs` (RPCs `create_person_with_assignment` and `update_own_profile`), `..000600_security_review_fixes` (review fixes; RPCs `person_effective_permission` and `replace_role_assignment`). Access rules and RPC contracts are in `docs/SECURITY.md`.

Schemas: `public` (tables, the public helpers); `private` (trigger functions and policy helpers, not exposed by the Data API).

| Table | Scope | Notes that differ from the obvious |
| --- | --- | --- |
| `organizations` | tenant root (no `organization_id`) | `slug` unique, lowercase `a-z0-9-`. Insert/delete by service_role only. Insert trigger creates the `organization_settings` row and default `space_kinds` (pool, gym, court, studio, rink, field, room, other). |
| `organization_settings` | org | Exactly one row per org (`organization_id` unique). `default_timezone` (IANA), `week_starts_on` 0-6 (0 = Sunday), `settings jsonb` object, at most 64 kB as text. |
| `locations` | org | Archiving or restoring needs an org-scope admin (trigger). `timezone` required, validated: `UTC` or an `Area/Location` name in `pg_timezone_names` (rejects `EST`, `UTC+5`). Optional `code` unique per org. Unique active name per org. `archived_at`. |
| `space_kinds` | org | Per-org lookup, `unique (organization_id, key)`; `key` immutable. `archived_at`. |
| `spaces` | location | FKs: `(location_id, organization_id)`, `(space_kind_id, organization_id)`, `(parent_space_id, organization_id, location_id)`. One level of nesting only (trigger): a parent is top level, a space with children can't get a parent. `location_id` immutable. Unique active name per (location, parent). `archived_at`; no hard delete by tenants. |
| `space_hours` | location | `day_of_week` ISO 1 = Monday .. 7 = Sunday; `opens_at < closes_at` (`24:00` allowed, overnight = two rows); optional `effective_from/to` dates for seasons. Exclusion constraint `space_hours_no_overlap` (btree_gist): no two rows for the same space and weekday may overlap in time (`[opens_at, closes_at)`, compared as a timestamp range on a fixed date) when their date ranges overlap. A null date is open-ended. Adjacent rows such as 06:00-12:00 and 12:00-18:00 are fine. FK `(space_id, organization_id, location_id)`. |
| `space_closures` | location | `space_id` null = whole location closed. `starts_at < ends_at` (timestamptz). |
| `platform_admins` | platform | `user_id` PK → `auth.users`. The `super_admin` tier. Service-role only. |
| `modules` | global lookup | PK is `key` (text). 22 keys: locations_spaces, people_roles, audit_log, communications, tasks, staff_schedule, availability_time_off, shift_swaps, time_clock, timesheets, certifications, forms, checklists, incidents, accidents, daily_log, headcounts, facility_schedule, equipment, maintenance, documents, reports. |
| `roles` | global (system) or org (custom) | `organization_id` null = system role. `unique nulls not distinct (organization_id, key)`; `key` immutable. `rank`: super_admin 100, admin 80, manager 50, staff 10; custom 1-79. Custom keys can't reuse system keys; `org_admin`, `facility_manager`, `gm`, `supervisor` are rejected by constraint. |
| `role_default_permissions` | global or org | `(role_id, module_key)` unique, `level permission_level`. `organization_id` is copied from the role by trigger (null for system roles). |
| `people` | org | Business person; may have no account. `first_name`, `last_name`, `preferred_name`, `email`, `phone`, `employee_number` (unique per org). `archived_at`; never hard-deleted by tenants. Onboard with `create_person_with_assignment` (person + first assignment, atomic). A member edits only their own `preferred_name` and `phone`, through `update_own_profile`. |
| `accounts` | org | `user_id` → `auth.users`. `unique (user_id, organization_id)`, `unique (person_id)`. `disabled_at` set = not a member. Created by service_role only. |
| `role_assignments` | org or location | `location_id` null = organization scope, allowed only for the system `admin` role (trigger). A person's last assignment can be removed only by org scope (trigger `role_assignments_keep_last`). Swap roles with `replace_role_assignment`. `role_id` is a plain FK (system roles have no org); a trigger requires a system role or a custom role of the same org, never `super_admin`, never an archived role. `unique nulls not distinct (person_id, role_id, location_id)`. No updates by tenants: delete + insert. |
| `user_permissions` | org or location | Override of the role default for one module. `unique nulls not distinct (person_id, module_key, location_id)`. Only `level` is updatable. |
| `job_titles` | org | Routing only. Unique active name per org. `archived_at`. |
| `person_job_titles` | org or location | `location_id` null = everywhere the person works. `unique nulls not distinct (person_id, job_title_id, location_id)`. |
| `audit_log` | org / location / platform | See below. |

Type: `permission_level` enum, ordered `none < view < edit < admin`. Comparisons use enum order, so new levels must be inserted in the right place.

### Audit log

`audit_log` (`id bigint identity`, not uuid): `occurred_at` (transaction time), `transaction_id`, `organization_id` (null only for platform rows: `modules`, system `roles`, `platform_admins`), `location_id`, `actor_user_id` (`auth.uid()`), `actor_person_id` (caller's person in that org), `actor_role` (database role: `authenticated`, `service_role`, `postgres`), `action` (`insert`/`update`/`delete`, and since `20261209000200` `view`: a read of injury details recorded by `get_accident_details`, with `table_name` `incidents`, `row_id` the report and `new_row` `{"kind":"accident","viewed":"incident_sensitive_details"}`, never a value), `table_schema`, `table_name`, `row_id` (**text**, the row's PK), `old_row`, `new_row` (jsonb), `changed_columns` (updates only, `updated_at` excluded). No FKs, so rows outlive what they describe. No-op updates are not logged.

Written by `private.tg_audit_row()` (security definer, AFTER row trigger named `zz_audit`) in the same transaction as the change. `organization_id`/`location_id` come from the row's columns of those names (for `organizations` / `locations`, the row's own `id`). Attach to a new table with one line, listing columns to redact (value becomes `"[redacted]"`, the name still appears in `changed_columns`):

```sql
select private.enable_audit('public.my_table');                                   -- PK column "id"
select private.enable_audit('public.incident_sensitive_details', 'id', array['injury_description']);
```

Every table that may hold injury or medical details must list those columns in `p_redact`. UPDATE, DELETE and TRUNCATE on `audit_log` raise for every role, owner included. Only the trigger function inserts (`service_role` has SELECT only). `enable_audit` also installs a `zz_audit_no_truncate` statement trigger, so TRUNCATE on any audited table raises (it would bypass row triggers).

## Phase 2 schema (built)

Migrations: `20261112000100_auth_hardening` (admin tier needs `aal2`, `consume_rate_limit`, `can_manage_person_account`), `..000200_outbox_and_jobs`, `..000300_tasks_and_workflows`, `..000400_communications`, `..000500_notifications`, `..000600_phase2_review_fixes` (review fixes; changes noted in the rows below), `..000700_worker_message_recipients` (worker read function for message recipients; no schema change). Access rules and RPC contracts are in `docs/SECURITY.md`. Every table below follows the conventions above (composite FKs, immutable `id`/`organization_id`/`location_id`, server timestamps, RLS, explicit grants, `zz_audit`).

| Table | Scope | Notes that differ from the obvious |
| --- | --- | --- |
| `outbox_events` | org, optional location | Written only by `private.emit_event`. `type` like `task.completed` (dotted snake case), `schema_version`, `entity_table` + `entity_id`, `payload` (flat object of ids/scalars, <= 32 keys, <= 8 kB; CHECK), `correlation_id` (defaults to the event's own id; follow-on events carry the source's). `status` pending / processing / done / dead; `attempts`, `next_attempt_at`, `locked_at`, `locked_by`, `lock_expires_at` (processing iff locked), `last_error` (<= 2000), `processed_at` (iff done), `retried_at`, `retried_by_person_id`, `manual_retries` (at most 3). `causation_id` (the event being handled when this one was emitted; no FK) and `causation_depth` (0 = caused by a person or a sweep; cause's depth + 1 otherwise; `private.emit_event` refuses a depth over 3 with 54000). The descriptive columns, including the causation columns, are immutable for every role. |
| `outbox_event_handlers` | org | PK `(event_id, handler)`, `completed_at`. The per-handler ledger: a retried event skips handlers listed here. FK to the event with cascade. |
| `rate_limit_counters`, `rate_limit_secret` | schema `private` | Not tenant data: `(bucket, key_hash bytea, window_start)` PK, `window_end`, `hits`. Keys are HMAC'd, never stored. No API role has any privilege. |
| `task_templates` | org or location (`location_id` null = every location) | `due_offset_minutes` (-525600..525600, from the event's `anchor_at` payload field or the event time; negative = before), `assign_to` none / job_title / person / on_shift (Phase 3 placeholder: unassigned for now), with `assign_job_title_id` / `assign_person_id` required exactly when chosen. `archived_at`. |
| `workflow_rules` | org or location | `event_type` must be in `private.workflow_trigger_types()` (pilot event list; of the `task.*` events only `task.overdue`). That list alone did **not** stop loops: a rule on `task.overdue` whose template is already overdue fed itself (reviewed in Phase 2: 14 -> 374 tasks in five sweeps). Since `000600` loops are stopped by: `match_workflow_rules` never matching an event about a task that a rule created (`source_rule_id` set); event causation depth (no rule matches an event at depth 3); a rule on `task.overdue` needs a template with `due_offset_minutes` null or >= 1 (rule trigger, and a `task_templates` trigger refuses lowering the offset to <= 0 while such a rule exists); and at most 20 enabled rules per organization per `event_type`. `condition` jsonb: `{}` or `{"all":[{"field","op":"eq"|"in","value"}]}`, 1-10 clauses, scalars only (CHECK `private.validate_workflow_condition`). Always inserted with `enabled = false` (trigger). An archived rule cannot be enabled; a location template only serves rules of the same location. A condition clause on a field the payload does not have never matches (`eq` and `in`). |
| `tasks` | location | `space_id` (FK pinned to the location), `status` open / in_progress / done / cancelled (`completed_at` iff done, `cancelled_at` iff cancelled), `priority` low / normal / high / urgent, `due_at`, `assigned_person_id` and/or `assigned_job_title_id`, `created_by_person_id` (null = system), `completed_by_person_id`. `source_event_id` + `source_rule_id` + `task_template_id`: **`unique (source_event_id, task_template_id)`**, so one event makes at most one task per template. `source_event_id` is an idempotency key without an FK (outbox rows are purged after retention, tasks are kept). `overdue_emitted_for` = the `due_at` for which `task.overdue` was emitted; `escalated_for` = the `due_at` for which the task was escalated. No tenant writes. |
| `task_events` | location | Append-only history (`created`, `assigned`, `started`, `completed`, `reopened`, `cancelled`, `commented`, `escalated`): `actor_person_id` (null = system), `from_status` / `to_status`, new assignee for `created`/`assigned`, `body` (<= 2000: comment, note, reason), `source_event_id`. UPDATE, DELETE and TRUNCATE raise for every role (owner included); a DELETE passes only as the cascade of deleting its task (or the organization). FK `(task_id, organization_id, location_id)`. |
| `notices` | org (`location_id` = home scope, null = organization) | `title`, `body` (<= 5000), `urgency` normal / high / critical, `requires_acknowledgment`, `publish_at`, `expires_at` (> `publish_at`), `status` draft / published / archived, `author_person_id` (trigger), `published_at`, `published_by_person_id`, `archived_at`. Inserted as a draft only; edited only while draft. |
| `notice_audiences` | org | `(location_id or null = whole org) x (job_title_id or null = everyone)`, `unique nulls not distinct (notice_id, location_id, job_title_id)`. A location notice targets only its own location. |
| `acknowledgments` | org | `unique (notice_id, person_id)`, `acknowledged_at` server time. Written once by `acknowledge_notice`; UPDATE, DELETE and TRUNCATE raise for every role; a DELETE passes only as the cascade of deleting its notice (or the organization). |
| `messages` | org | `sender_person_id`, `body` (<= 4000, immutable). Written only by `send_message`. |
| `message_recipients` | org | `unique (message_id, person_id)`, `read_at`. |
| `notifications` | org, per person | `kind`, `title`, `body` (<= 500 summary), `link_path` (app-relative, `/...`), `source_table`, `source_id`, `source_event_id` (not null, no FK), `urgency`, `read_at`. **`unique (source_event_id, person_id, kind)`**. Everything except `read_at` is immutable. |
| `notification_deliveries` | org, per person | `channel` in_app / email / push, `status` pending / sent / failed / skipped, `attempts`, `next_attempt_at`, lock columns (a claim keeps status pending with `locked_by` set), `provider_message_id`, `last_error`, `sent_at` (iff sent). **`unique (notification_id, channel)`**. |
| `push_subscriptions` | org, per person | `endpoint` (CHECK `private.push_endpoint_allowed`: https, no userinfo, port 443 or none, host `fcm.googleapis.com`, `updates.push.services.mozilla.com`, `*.push.apple.com` or `*.notify.windows.com`), at most 10 per person (saving an 11th removes the least recently saved), one person per endpoint (saving removes other people's rows for it), `p256dh`, `auth_secret`, `user_agent`, `last_used_at`, `disabled_at`. `unique (person_id, endpoint)`. Endpoint and keys are never granted to `authenticated`. |
| `notification_preferences` | org, per person | `channel` email / push, `enabled`. `unique (person_id, channel)`. In-app cannot be turned off; critical ignores the setting. |

FKs into org-or-location parents (`tasks` -> `task_templates`, `tasks` -> `workflow_rules`, `workflow_rules` -> `task_templates`, `notice_audiences` -> `notices`) are `(id, organization_id)` only: the parent's null `location_id` means "every location", so pairing `location_id` would be wrong. Location compatibility is enforced by the `workflow_rules` trigger, `match_workflow_rules`, and the `notice_audiences` policy.

No timestamp or date column in `public` (except `audit_log`) accepts `infinity` / `-infinity`: each has a CHECK named `finite_<column>` (`000600`). New tables must add the same check (suggested catalog guard: every timestamptz/date column of a public table has a `finite_<column>` check).

Audit redactions (value becomes `"[redacted]"`): `outbox_events.last_error`, `task_templates.instructions/title`, `workflow_rules.name`, `tasks.instructions/title`, `task_events.body`, `notices.body/title`, `messages.body`, `notifications.title/body/link_path`, `notification_deliveries.last_error/provider_message_id`, `push_subscriptions.endpoint/p256dh/auth_secret/user_agent`. What is audited (since `000600`): every insert, update and delete of every Phase 2 table except: `outbox_events` (only a person's manual retry: `manual_retries` / `retried_at` change; not inserts, not any worker change), `outbox_event_handlers` (nothing: the trigger fires only on UPDATE, which no code does), `notification_deliveries` (only a change of `status`; not inserts, attempts, locks or retry times). Audit rows of `messages`, `message_recipients`, `notifications`, `notification_deliveries`, `push_subscriptions`, `notification_preferences` and `outbox_event_handlers`, and of `message.*` outbox events, are readable by no tenant (platform admins included; `private.audit_hidden_tables()`); service_role still reads them. Nothing here is Restricted or Sensitive yet; the redactions keep free text out of the audit log and keep it from becoming a way to read private messages.

### Outbox event types emitted (schema_version 1)

| Type | Emitted by | location_id | Payload |
| --- | --- | --- | --- |
| `task.created`, `task.started`, `task.completed`, `task.reopened`, `task.assigned`, `task.cancelled`, `task.commented` | the task RPCs and `create_task_from_event` | the task's | `task_id, task_event_id, location_id, status, priority, assigned_person_id, assigned_job_title_id, actor_person_id (null = system), due_at` |
| `task.overdue` | `emit_overdue_task_events` | the task's | `task_id, location_id, due_at, priority, space_id, assigned_person_id, assigned_job_title_id` |
| `notice.published` | `publish_notice` (available to workers at `publish_at`) | the notice's home | `notice_id, location_id, urgency, requires_acknowledgment, publish_at, expires_at` |
| `notice.archived` | `archive_notice` | the notice's home | `notice_id, location_id` |
| `notice.acknowledged` | `acknowledge_notice` (first time only) | the notice's home | `notice_id, person_id` |
| `message.sent` | `send_message` | null | `message_id` (sender and recipients were removed in `000600`, also from rows written before; no tenant can read `message.*` rows). The worker gets the recipients from `worker_message_recipients_for_event` (`000700`). |

Every event also carries `correlation_id`, `causation_id` and `causation_depth` (columns, not payload). Events emitted while handling another event (`task.created` from a rule, `task.overdue` of a rule-made task) pass it as the cause.

Producers of `booking.*`, `checklist.*` and `incident.*` come with their domains (`shift.*` came with Phase 3, below). A producer that wants a task anchored to a time puts `anchor_at` (ISO timestamp) and, optionally, `space_id` in its payload.

## Phase 3 schema (built)

Migrations: `20261113000100_staff_scheduling` and `20261113000200_staff_scheduling_review_fixes` (domain `staffing`). Access rules, module levels and RPC contracts are in `docs/SECURITY.md` ("Staff scheduling"). Every table follows the conventions above: composite FKs, immutable `id` / `organization_id` / `location_id` (plus the columns listed), server timestamps, a `finite_<column>` CHECK on every date and timestamp column, RLS with SELECT policies only, `zz_audit`. **No tenant and no service_role has INSERT, UPDATE or DELETE on any of them**: every write is an RPC. Range checks use the built-in `tstzrange` / `daterange` only (no custom range type, so no implicit functions).

| Table | Scope | Notes that differ from the obvious |
| --- | --- | --- |
| `positions` | org or location (`location_id` null = every location) | `name` (1-100), unique among active rows per (org, location) case-insensitively (`nulls not distinct`). `archived_at`. Written by `save_position` / `archive_position`. |
| `qualifications` | org | `name` (1-100), unique among active rows per org. `archived_at`; one still required by a non-archived position cannot be archived. |
| `position_qualifications` | org | `unique (position_id, qualification_id)`; cascade from the position. Set as a whole by `save_position(..., p_qualification_ids)`. |
| `person_qualifications` | org | `valid_from` (null = always), `expires_on` (last valid day, null = never). `unique (person_id, qualification_id)`: renewing updates the dates. |
| `schedules` | location | One per location per week: `week_start` (local date; must be the org's `week_starts_on` weekday when created), `unique (location_id, week_start)` and exclusion `schedules_no_overlap` on `daterange(week_start, week_start + 7)` so weeks of one location never overlap even if `week_starts_on` changes. `status` draft / published (the publish lock; no un-publish), `published_at` iff published, `published_by_person_id`, `created_by_person_id`. `week_start` immutable. |
| `shifts` | location | FK `(schedule_id, organization_id, location_id)` (pinned to the schedule's location), `position_id` (org-or-location parent, see below), `starts_at < ends_at`, at most 24 hours, starts on a local date inside the schedule week (RPC check + trigger `shifts_validate`), `assigned_person_id` (null = open shift), `status` scheduled / cancelled (`cancelled_at` iff cancelled; a draft shift is deleted instead), `notes` (<= 1000). **Exclusion `shifts_no_overlap`**: `(organization_id =, assigned_person_id =, tstzrange(starts_at, ends_at, '[)') &&) where assigned_person_id is not null and status = 'scheduled'`, so one person never holds overlapping shifts anywhere in the org (adjacent shifts are fine). Override record for the current assignee: `override_kinds` (subset of `time_off`, `qualification`), `override_by_person_id`, `override_at` (cleared when the assignee changes or the override is no longer needed). `uncovered_emitted_for` = the `starts_at` for which `shift.uncovered` was emitted. **Since 000200** the four columns `override_kinds`, `override_by_person_id`, `override_at`, `uncovered_emitted_for` are not readable by `authenticated` (column-level SELECT grant; read overrides with `shift_overrides(schedule_id)`; `select *` fails). At most 2,000 scheduled shifts per schedule (RPC check under a per-schedule advisory lock). |
| `shift_templates` | location | `name`, `span_days` 7 (week pattern) or 1 (day pattern), immutable. `archived_at`. |
| `shift_template_items` | location | FK `(template_id, organization_id, location_id)` cascade; `position_id`; `day_offset` 0-6 (< span), `start_time` (local wall time), `duration_minutes` 15-1440 (end = local start + duration, so a night shift ends at the same clock time across a DST change); optional default `assigned_person_id`; `notes`. At most 200 per template. |
| `availability` | org, per person | `day_of_week` ISO 1-7, `start_time < end_time` (`24:00` allowed; overnight = two rows), `kind` available / unavailable / preferred, optional `effective_from` / `effective_to`. Preferences only: no rule reads them. At most 100 per person. |
| `time_off_requests` | org, per person | `starts_on` .. `ends_on` inclusive (<= 366 days), `reason` (<= 500, immutable), `status` pending / approved / denied / cancelled, `decided_by_person_id`, `decided_at` (set iff approved / denied, kept on a later cancel), `cancelled_at` iff cancelled. Dates are read in the time zone of each shift's location when checked against shifts. |
| `shift_swaps` | location | `kind` swap (A offers X to B, optional counter shift Y held by B at the same location) or drop (A releases X). `shift_id`, `counter_shift_id` (FKs pinned to the location), `from_person_id`, `to_person_id` (swap only), `note` (<= 500, immutable), `status` requested / accepted (swap only) / approved / denied / cancelled, `accepted_at`, `decided_by_person_id` (null on a decided row = the system: auto-approval, or closed because the shift changed), `decided_at`, `auto_approved`. **At most one open (requested / accepted) swap or drop per shift** (partial unique index). The parties and shifts are immutable. |
| `shift_claims` | location | `shift_id`, `person_id`, `status` requested / approved / denied / cancelled, `decided_by_person_id` (null = system), `decided_at`, `auto_approved`. One open claim per (shift, person). |

FKs into the org-or-location parent `positions` (`shifts.position_id`, `shift_template_items.position_id`) are `(id, organization_id)` only, like `tasks -> task_templates`: a position with `location_id` null serves every location. The location rule (the position is org-wide or at the shift's location) is enforced by the RPCs and by the `shifts_validate` trigger. The catalog guard's location-pairing allowlist needs these two entries.

Organization settings used (no new columns): `organization_settings.week_starts_on` (0 = Sunday) for the schedule week, and `organization_settings.settings -> 'staffing'`, an object with optional booleans `auto_approve_swaps` (default false) and `first_come_open_shifts` (default false), checked by `organization_settings_staffing_valid`. Org-scope admins change them with `set_staffing_switches` (000200), which merges into `settings.staffing` only; the existing whole-object `organization_settings` update grant still works but loses concurrent changes to other keys.

Audit redactions added: `positions.name`, `qualifications.name`, `shift_templates.name`, `shift_template_items.notes`, `shifts.notes`, `time_off_requests.reason`, `shift_swaps.note`; since 000200 also `shifts.override_kinds`, `shifts.override_by_person_id`, `shifts.override_at` (rows written before 000200 keep them). Every insert, update and delete of every Phase 3 table is audited (including the sweep's `uncovered_emitted_for` update). None are on `private.audit_hidden_tables()`, so `audit_log` viewers see availability windows and time off dates and status (not reasons) in audit rows; see `docs/SECURITY.md`.

### Outbox event types emitted by Phase 3 (schema_version 1)

`shift.*` events are emitted only for shifts of a **published** schedule (drafts are audited, not announced). Every `shift.*` payload has `shift_id, schedule_id, location_id, position_id, person_id, starts_at, ends_at, anchor_at` (= `starts_at`, for workflow templates) and `actor_person_id` (null = system), plus the keys listed. Entity is the row named in the first column. No payload carries notes, reasons or names.

| Type | Emitted by | Extra payload / meaning of `person_id` |
| --- | --- | --- |
| `schedule.published` | `publish_schedule` (entity `schedules`) | `schedule_id, location_id, week_start, shift_count, open_shift_count` (000200), `actor_person_id` (no shift keys) |
| `shift.assigned` | create / assign / swap / claim on a published schedule | `person_id` = new assignee; `previous_person_id`, `via` (manager / swap / claim), `override` (boolean) |
| `shift.unassigned` | the same paths, and an approved drop | `person_id` = who lost it; `new_person_id`, `via` (manager / swap / drop / claim) |
| `shift.opened` | an open shift added to a published schedule, an unassignment, an approved drop. **Not** at publish since 000200 (use `open_shift_count`), and at most 20 per location per clock hour (beyond that no event; the uncovered sweep still covers the shift) | `via` (manager / drop / swap / claim; `publish` no longer occurs) |
| `shift.changed` | `update_shift` changing time or position of an assigned published shift | `previous_starts_at, previous_ends_at, previous_position_id` |
| `shift.cancelled` | `cancel_shift` on a published schedule | `person_id` = assignee at the time (may be null) |
| `shift.uncovered` | `emit_uncovered_shift_events` (sweep) | once per shift per `starts_at`; already in `private.workflow_trigger_types()` |
| `shift_swap.requested` / `.accepted` / `.approved` / `.denied` / `.cancelled` | swap and drop RPCs (entity `shift_swaps`) | `swap_id, kind (swap / drop), shift_id, counter_shift_id, location_id, from_person_id, to_person_id, status, auto_approved, actor_person_id` |
| `shift_claim.requested` / `.approved` / `.denied` / `.cancelled` | claim RPCs; `.denied` also when another claim wins or the shift changes (entity `shift_claims`) | `claim_id, shift_id, location_id, person_id, status, auto_approved, actor_person_id` |
| `time_off.requested` / `.decided` / `.cancelled` | time off RPCs (entity `time_off_requests`, `location_id` null) | `time_off_id, person_id, starts_on, ends_on, status`; `.decided` adds `decided_by_person_id`; `.cancelled` adds `previous_status` |

## Job schedule (20261207000100, ADR-0007)

No new tables. `private.install_job_schedule()` (owner only; no API role can run it) schedules the `/api/cron/*` routes (five since `20261208000100`: `rec-reports-checklists`, every 15 minutes at minute 4, calls `/api/cron/checklists`) with Supabase Cron + pg_net, reading `rec_reports_app_url` and `rec_reports_cron_secret` from Supabase Vault at each run. Run it once in the SQL Editor after turning on `pg_cron` and `pg_net`; it replaces jobs of the same name, so it is safe to repeat.

## Phase 4a schema (built)

Migrations: `20261208000100_forms_and_checklists` (module switches, forms, checklists) and `20261208000200_forms_and_checklists_review_fixes` (see the end of this section). Access rules, levels and RPC contracts are in `docs/SECURITY.md` ("Module switches, forms and checklists"). Same conventions as Phase 3: composite FKs, immutable `id` / `organization_id` / `location_id` (plus the columns listed), server timestamps, `finite_<column>` CHECKs, RLS with SELECT policies only, `zz_audit`. No tenant and no service_role has INSERT, UPDATE or DELETE: every write is an RPC. Since `20261208000200`, service_role cannot SELECT these five tables either; the worker calls only the two SECURITY DEFINER worker RPCs.

| Table | Scope | Notes that differ from the obvious |
| --- | --- | --- |
| `location_modules` | location | `module_key` (FK `modules`), `enabled`, `updated_by_person_id`. `unique (location_id, module_key)`; no row = on. CHECK `location_modules_core_always_on`: `locations_spaces`, `people_roles`, `audit_log` can never be off. `location_id` and `module_key` immutable. Written by `set_location_module`. |
| `form_templates` | org or location (`location_id` null = every location) | `kind` checklist / incident / daily_log (immutable), `name` (1-100, unique among active forms per (org, location, kind), case-insensitive), `archived_at`, `created_by_person_id`. |
| `form_template_versions` | org (no `location_id`: the form's scope decides reads) | `template_id`, `version` 1..n (`unique (template_id, version)`), `fields jsonb`, `status` draft / published, `published_at` iff published, `published_by_person_id`. **One draft per form** (partial unique index). A published row is frozen for every role (trigger `form_template_versions_frozen`). CHECK: a draft may be `[]`; otherwise `private.validate_form_fields(fields)`. |
| `checklist_assignments` | location | `template_id` (a checklist form, org-wide or at this location; org-or-location parent like `positions`), optional `space_id` (FK pinned to the location), `days_of_week smallint[]` (ISO 1-7, distinct), `due_time` (local wall time), `window_minutes` 15-1440 (the run opens this long before it is due), optional `job_title_id` (routing only), `archived_at`. |
| `checklist_runs` | location | `assignment_id` (null = filled in on the spot), `template_version_id` (the exact version), `space_id`, `due_at` / `opens_at` (scheduled runs only; `opens_at = due_at - window`), `status` open / completed / missed, `answers jsonb` (iff completed, <= 256 kB), `failed_keys text[]` (pass_fail keys answered fail, form order), `completed_by_person_id`, `completed_at`, `missed_at` (iff missed), `client_submission_id` (`unique (completed_by_person_id, client_submission_id)`; required for a run on the spot since `20261208000200`), `completed_late` (submitted after `due_at`, within the 60-minute late window; scheduled runs only, CHECKs `checklist_runs_late_only_completed` / `_late_only_scheduled`), `events_capped` (an event of this run was withheld by the location's hourly cap; completed only, CHECK `checklist_runs_capped_only_completed`). `unique (assignment_id, due_at)`. An ad hoc run is written completed. A completed or missed run is frozen for every role (trigger `checklist_runs_frozen`). |

**Form fields** (`private.form_fields_problem` / `validate_form_fields`): an array of 1-200 objects (<= 256 kB) with `key` (`^[a-z][a-z0-9_]{0,62}$`, unique), `label` (1-200), `type` (`text`, `long_text`, `number`, `yes_no`, `pass_fail`, `choice`, `multi_choice`, `date`, `time`), optional `required` (boolean), `options` (choice types only, required there, 1-50 distinct strings of 1-200), `min` / `max` (number only), `help` (<= 500), `fail_creates_task` (pass_fail only, boolean). Nothing else. **Answers** (`private.form_answers_problem` / `validate_form_answers`): an object keyed by field key; unknown keys refused; a required field needs an answer (null, `""` and `[]` count as none); text <= 4000; number within min/max; yes_no boolean; pass_fail `"pass"` / `"fail"`; choice one option; multi_choice distinct options; date `YYYY-MM-DD`; time `HH:MM[:SS]`. The app's zod schemas must mirror both.

**Scheduling.** `generate_checklist_runs(p_horizon_hours)` makes a run for each local date in the location's time zone whose `date + due_time` (converted with `at time zone`, so the local clock time holds across DST; a time that does not exist on a spring-forward day lands an hour later) falls in `(now, now + horizon]`, for active assignments of active, published checklist forms at active locations with `checklists` on. It uses the newest published version at that moment. `mark_missed_checklist_runs()` marks open runs as missed once `due_at + 60 minutes` has passed (the late window; `private.checklist_late_minutes()`). Both are idempotent. Changing an assignment's form, space, days, time or window, or archiving it, deletes its runs that have not opened yet (`opens_at > now()`); open, done and missed runs stay. Since `20261208000200` the same happens to a location's runs when `locations.timezone` changes (trigger `locations_timezone_checklist_runs`) and to a checklist form's runs when a new version is published (the generator recreates them on the new version). The generator reads active assignments in batches of 200 (by id), locks each batch with its location and form (`FOR SHARE SKIP LOCKED`), skips assignments whose space is archived, and writes at most 5,000 runs per call (runs that already exist are left out first, so the next call carries on). A location holds at most 300 active assignments (`private.max_checklist_assignments_per_location()`, checked under a per-location advisory lock on create and restore).

Seeded defaults changed: `forms` staff `none` (was view), manager `view` (was admin); `checklists` unchanged (edit / admin / admin).

Audit redactions added: `form_templates.name`, `form_template_versions.fields`, `checklist_runs.answers`. Every insert, update and delete of the five tables is audited (the generator's inserts and the sweep's updates too).

The catalog guard's location-pairing allowlist has one more entry: `checklist_assignments.template_id -> form_templates` (org-or-location parent; `save_checklist_assignment` enforces "org-wide or this location").

### Outbox event types emitted by Phase 4a (schema_version 1)

Entity `checklist_runs`, `location_id` = the run's. No payload carries answers, labels or names. Both types were already in `private.workflow_trigger_types()`.

| Type | Emitted by | Payload |
| --- | --- | --- |
| `checklist.completed` | `submit_checklist_run`, once per run, at most 200 per location per clock hour (over the cap: not emitted, run `events_capped`) | `run_id, template_id, template_version_id, assignment_id (null = on the spot), location_id, space_id, due_at (null on the spot), anchor_at (= completed_at), failed_count, completed_by_person_id` |
| `checklist.item_failed` | `submit_checklist_run`, once per pass_fail field answered fail whose `fail_creates_task` is true, in form order, at most 20 per run and 60 per location per clock hour (over the cap: not emitted, run `events_capped`) | `run_id, template_id, location_id, space_id, item_key, anchor_at (= completed_at)` |

Nothing is emitted for generated or missed runs (`checklist.missed` is not built).

## Phase 4b schema (built)

Migration: `20261209000100_incidents_and_accidents`. Access rules, levels and RPC contracts are in `docs/SECURITY.md` ("Incidents and accidents"). Same conventions as Phase 4a: composite FKs, immutable `id` / `organization_id` / `location_id` (plus the columns listed), server timestamps, `finite_<column>` CHECKs, RLS with SELECT policies only, `zz_audit`. No tenant and no service_role has INSERT, UPDATE or DELETE, and service_role has no SELECT: every write is an RPC, and the worker calls only the two worker functions. There are no drafts: a report is written once, whole; corrections are notes in `incident_history`. Nothing here links to maintenance requests or work orders.

| Table | Scope | Notes that differ from the obvious |
| --- | --- | --- |
| `incident_lookups` | org | `kind` incident_type / severity / activity (immutable), `key` (`unique (organization_id, kind, key)`), `label` (1-100, unique among active choices per (org, kind), case-insensitive), `sort_order`, `archived_at`. At most 100 per kind. Seeded with 20 defaults for every organization (backfilled for existing ones; new ones through `tg_organization_bootstrap` calling `private.seed_incident_lookups`). |
| `incidents` | location | `kind` incident / accident, `space_id`, `occurred_at` (not in the future, at most a year back at submit), `reported_by_person_id`, `incident_type_id` (incidents only, required; CHECKs `incidents_incident_needs_type` / `incidents_accident_has_no_type`), `severity_id` (required for incidents, optional for accidents), `activity_id`, `summary` (1-4000), `form_template_version_id` + `answers` (together; a published incident form of this location or org-wide), `status` submitted / in_review / resolved / archived, `status_changed_at` / `status_changed_by_person_id`, `client_submission_id` NOT NULL (`unique (reported_by_person_id, client_submission_id)`), `events_capped`. Every column but the status ones is immutable. Trigger `incidents_validate` checks the lookup kinds and the form. Deferred constraint trigger `incidents_accident_details`: an accident without its details row fails at commit. |
| `incident_parties` | location | `incident_id`, `position` 1-20, `role` witness / involved, `name`, `phone`, `email`, `is_minor`. Never the injured person of an accident (that is in the details). Append-only. |
| `incident_sensitive_details` | location | **Restricted.** Exactly one per accident (`unique (incident_id)`; `incident_kind` is always `accident` and is part of the FK to `incidents`, so an incident cannot have one). `injured_name`, `injured_age`, `is_minor`, `guardian_name` / `guardian_phone`, `body_parts[]`, `injury_types[]`, `treatment_level`, `ems_called`, `aed_used`, `care_refused`, `description` (1-4000), and for a staff injury `is_staff_injury`, `employee_person_id`, `reported_to_supervisor_at`, `lost_time`. CHECKs: a minor needs a guardian name and phone, age agrees with the minor flag (under 18), treatment `ems_called` needs `ems_called`, the employee fields only on a staff injury. Append-only. Allowlists: `private.incident_body_parts()`, `incident_injury_types()`, `incident_treatment_levels()`. |
| `incident_history` | location | Append-only. `kind` status_change / review / note, `actor_person_id`, `from_status` / `to_status` (status rows only), `body` (<= 2000; required for a note). The first move out of `submitted` is written as `review`. Since `20261209000200` a status or review row of an **accident** never has a body (trigger `incident_history_accident_body`, 23514); rows written before were split into a status row without a body and a note row holding it. |

**Audit.** Every insert, update and delete of the five tables is audited. Redactions added: `incidents.summary/answers`, `incident_parties.name/phone/email/is_minor`, `incident_history.body`, and all 16 detail columns of `incident_sensitive_details`. Because the audit trigger keeps a null as null (which would show which fields were filled in), `incident_sensitive_details` is also on `private.audit_hidden_tables()`: its audit rows are readable by no tenant, platform admins included.

Seeded defaults changed: `accidents` staff `edit` (was none), manager `view` (was none; `edit` since `20261209000200`). `incidents` is edit / admin / admin.

**Review fixes (`20261209000200_incidents_and_accidents_review_fixes`).** No table or column was added. `authenticated` has no privilege on `incident_sensitive_details` any more: the details are read only through `get_accident_details(p_incident_id)` (accidents admin at the location or platform admin), which writes one `audit_log` row (`action` `view`) per call. `accident_summaries` also returns `events_capped`. The audit rows of `incidents`, `incident_history` and `incident_parties` that belong to an accident are readable only by an accidents admin at the row's location (and platform admins). New per-person write limits `incident_hourly` (6 per hour) and `accident_hourly` (3 per hour); `incident.reviewed` / `accident.reviewed` are capped at 10 per report per clock hour (bucket `incidents.reviewed`). `injured_age` is stored through `numeric` (17.0 is 17); `reported_to_supervisor_at` must lie between a day before `occurred_at` and now. Details in `docs/SECURITY.md`.

### Outbox event types emitted by Phase 4b (schema_version 1)

`location_id` = the report's. No payload carries a summary, a name, answers or any injury detail.

| Type | Workflow trigger | Entity | Emitted by | Payload |
| --- | --- | --- | --- | --- |
| `incident.submitted` | yes | `incidents` | `submit_incident`, once per report, at most 60 per location per clock hour (over the cap: not emitted, `events_capped`) | `incident_id, location_id, space_id, incident_type_id, severity_id, anchor_at (= created_at), status` |
| `incident.reviewed` | yes | `incident_history` | `transition_incident` on an incident, every status change, at most 10 per report per clock hour (since `20261209000200`; the change always saves) | same keys; `anchor_at` = the history row's time, `status` = the new status |
| `accident.submitted` | **no** | `incidents` | `submit_accident`, at most 30 per location per clock hour | `incident_id, location_id` only |
| `accident.reviewed` | **no** | `incident_history` | `transition_incident` on an accident, every status change, at most 10 per report per clock hour (same bucket) | `incident_id, location_id` only |

Accidents never feed the task engine: `accident.*` is not in `private.workflow_trigger_types()`, so no workflow rule can name them. Notes emit nothing.

## Phase 4c schema (built)

Migrations: `20261210000100_daily_log_headcounts_admin_home`, then `20261210000200_daily_log_headcounts_review_fixes` (no table changes: functions only). Access rules, levels and RPC contracts are in `docs/SECURITY.md` ("Daily log, headcounts, admin home"). Same conventions as Phases 4a and 4b: composite FKs, immutable `id` / `organization_id` / `location_id` (plus the columns listed), server timestamps, `finite_<column>` CHECKs, RLS with SELECT policies only, `zz_audit`. No tenant and no service_role has INSERT, UPDATE or DELETE, and service_role has no SELECT on any of these tables: every write is a SECURITY DEFINER RPC and the worker reads through `worker_*` functions.

| Table | Scope | Notes that differ from the obvious |
| --- | --- | --- |
| `daily_log_categories` | org | `key` (`unique (organization_id, key)`, immutable, made from the label), `label` (1-100, unique among active categories per org, case-insensitive), `sort_order`, `archived_at`. At most 50 per organization. Seeded for every organization (backfilled; new ones through `tg_organization_bootstrap` calling `private.seed_daily_log_categories`): General, Facility, Guest, Safety, Staffing, Maintenance note. The order of the active ones is set in one call by `reorder_daily_log_categories` (20261210000200). |
| `daily_log_entries` | location | `business_date` (the local date at the location when written, set by the RPC), optional `space_id` (FK pinned to the location), `author_person_id`, `category_id`, `body` (1-2000, trimmed), `is_handoff`, `corrects_entry_id` (an earlier entry of the same location: FK `(corrects_entry_id, organization_id, location_id)` plus trigger `daily_log_entries_validate` for "earlier"; the original stays; since 20261210000200 only its author or a `daily_log` admin at the location may write one), `client_submission_id` NOT NULL (`unique (author_person_id, client_submission_id)`), `events_capped` (handoffs only). **Append-only**: UPDATE, DELETE and TRUNCATE raise for every role; a DELETE passes only as the cascade of deleting the organization. |
| `daily_log_reads` | location | `entry_id` (FK `(entry_id, organization_id, location_id)`, cascade), `person_id`, `read_at` (server time). `unique (entry_id, person_id)`. Append-only (a DELETE passes only as the cascade of its entry). Written only by `mark_handoff_read`. |
| `headcount_points` | location | `space_id` (immutable, FK pinned to the location), `label` (1-100, unique among active points per location, case-insensitive), `times time[]` (null = any time, else 1-24 distinct local times of day; `private.valid_count_times`), `archived_at`, `created_by_person_id`. At most 100 active per location. `unique (id, organization_id, location_id, space_id)` so a count can pin its point to its space. |
| `headcounts` | location | `space_id`, `point_id` (FK `(point_id, organization_id, location_id, space_id)`: the point must belong to the same space), `counted_at` (CHECK `headcounts_counted_at_window`: at most 5 minutes after and 7 days before `created_at`), `count` 0-100000, `capacity` (the space's capacity when entered; null = none), `over_capacity` (CHECK: `capacity` set and `count > capacity`), `entered_by_person_id`, `note` (1-500, trimmed), `client_submission_id` NOT NULL (`unique (entered_by_person_id, client_submission_id)`), `events_capped` (over-capacity counts only). Counts are entered by staff, never detected. **Append-only**: a wrong count is fixed by entering a new one. |
| `form_templates` (changed) | org or location | New column `starter_key` (one of `private.starter_checklist_keys()`: pool_opening, pool_closing, gym_opening, gym_closing, fitness_floor_walk, building_close; only on a location checklist form; immutable; unique per (location, key) through index `form_templates_starter_key`). Written only by `apply_starter_checklists`. |

**Audit.** Every insert, update and delete of the five new tables is audited. Redactions added: `daily_log_entries.body`, `headcounts.note`. Category and point labels are configuration and stay readable.

**Indexes for the admin home.** `daily_log_entries_handoff_idx (organization_id, location_id, created_at) where is_handoff` and `headcounts_location_idx (organization_id, location_id, counted_at)` are new; every other count of `admin_attention` uses an index that already existed (`tasks_org_location_status_idx`, `shifts_org_location_time_idx`, `checklist_runs_location_idx`, `incidents_location_idx`, `time_off_requests_pending_idx`, `shift_swaps_location_idx`, `shift_claims_location_idx`, `daily_log_reads` unique key).

Seeded defaults: `daily_log` and `headcounts` are edit / admin / admin (staff / manager / admin), as seeded in Phase 1 (restated by the migration).

### Outbox event types emitted by Phase 4c (schema_version 1)

Neither type is a workflow trigger: a handoff is a note for people, not work, and an over-capacity count is an alert to the manager on shift; neither should create tasks without a reviewed reason. Adding either to `private.workflow_trigger_types()` later needs its own migration.

| Type | Entity | Emitted by | Payload |
| --- | --- | --- | --- |
| `handoff.posted` | `daily_log_entries` | `post_daily_log_entry` with `p_is_handoff`, once per entry, at most 20 per location per clock hour (bucket `daily_log.handoff_posted`; over the cap: not emitted, `events_capped`) | `entry_id, location_id, business_date ('YYYY-MM-DD'), anchor_at (= created_at)` |
| `headcount.over_capacity` | `headcounts` | `record_headcount` when the space has a capacity, the count is above it and it was counted at most 2 hours ago (older: saved over capacity, not emitted, not `events_capped`); 4 per space per clock hour (bucket `headcounts.over_capacity`) and 1 per person per clock hour (bucket `headcounts.over_capacity_person`), except that the first one of a space each hour (bucket `headcounts.over_capacity_first`) is subject to the space cap only; over a cap: not emitted, `events_capped` (20261210000200) | `headcount_id, location_id, space_id, count, capacity, anchor_at (= counted_at)` |

No payload carries an entry body, a note, a category or point label, or a name. Recipients come from `worker_handoff_recipients` and `worker_over_capacity_recipients`, which since 20261210000200 answer only for a row that is a handoff / over capacity and not `events_capped`; the place names for the titles come from `worker_place_for_event` (see `docs/SECURITY.md`); the notification handlers are wired in `src/domains/daily-log/worker` and `src/domains/headcounts/worker`.
