# Security

Baseline: OWASP ASVS Level 2, with stricter controls on incident injury details.

## Roles (pilot)

Same model as RinkReports Pro (see `docs/REUSE_INVENTORY.md`):

| Role | Scope | Rank | Default use |
| --- | --- | --- | --- |
| `super_admin` | Platform | 100 | Max Facility staff only. A row in `platform_admins`, never a tenant role assignment. |
| `admin` | Organization or location | 80 (90 at org scope) | Users, roles, settings, everything in scope |
| `manager` | Location | 50 | Configure spaces, templates, forms, schedules; review incidents |
| `staff` | Location | 10 | Own shift, own tasks, checklists, file incidents, read notices |
| custom roles | Location (defined per organization) | 1-79 | Defined per organization by org-scope admins |

- Roles only seed defaults (`role_default_permissions`). What a person can do is their effective permission (module x level), see below.
- Job titles (`job_titles`) route tasks and notices ("Lifeguard", "Front Desk"). They grant no permissions. A policy may use them only to **narrow** what a member already permitted in that scope sees (which tasks at a location are theirs, which notices they are the audience of); never to give reach to a location, an organization or a module. Adding a job title to someone therefore exposes at most the tasks and notices routed to that title in a scope where they already have the module.
- Do not use `org_admin`, `facility_manager`, `gm` or `supervisor` as role keys (a check constraint rejects them). "Supervisor" is a job title.

## Access model (built in Phase 1)

**Membership.** A user is a member of an organization when they have an `accounts` row there with `disabled_at` null, their `people` row is not archived, and they hold at least one `role_assignments` row on a non-archived role (at a non-archived location, if location scoped). A `user_permissions` row alone grants nothing. A non-member sees nothing at all, including modules and system roles.

**Admin tier needs MFA (`aal2`)** (migration `20261112000100_auth_hardening`). Platform-admin status, and every assignment whose effective rank is >= 80 (admin at a location = 80, admin at organization scope = 90), count only when the session JWT has `aal` = `aal2` (`auth.jwt() ->> 'aal'`; Supabase Auth issues `aal1` after the first factor and `aal2` after a verified MFA challenge; a token without the claim is `aal1`). At `aal1` those grants are treated as if they did not exist: an admin-only user is a non-member (sees nothing, can do nothing), and someone who is admin at one location and staff at another keeps exactly the staff access. It is applied once, in the two cores everything else is built on: `private.my_assignments()` (the caller's assignments) and `private.person_effective_level()` when the person is the caller's own; plus `public.is_platform_admin()`. Every helper, policy, trigger and RPC inherits it. The threshold lives in `private.admin_tier_min_rank()` (80). A **target's** rank for the tier rule (`private.person_max_rank`) and `person_effective_permission` about **another** person are not affected, so an admin always counts at full rank as a target. `public.session_needs_mfa()` returns true when the caller holds admin-tier access that is suppressed right now, so the app can send them to the second-step screen. **Voluntary MFA** (since `20261112000600`): a user who has a verified factor (`auth.mfa_factors`, `status = 'verified'`) needs `aal2` for **any** grant to count, whatever their rank; at `aal1` they are a non-member everywhere and `session_needs_mfa()` is true for them. Same two cores (`private.user_has_verified_mfa(uid)` inside `my_assignments` and the caller's own `person_effective_level`). If `auth.mfa_factors` does not exist (the plain-Postgres stand-in), nobody has a verified factor, which equals the old rule. Consequences to know: an `aal1` admin-only user also cannot read their own messages and notifications or edit their own profile until they pass MFA (they are a non-member until then).

**Restricted data needs aal2 for everyone** (since `20261221000200`). The rule above follows rank, so a person below the admin tier (a manager, or anyone given an `accidents` = `admin` override) would otherwise reach accident details at aal1. `get_accident_details`, `open_incident_photo` and `remove_incident_photo` on an accident, and `record_incident_export` of an accident, refuse at aal1 with 42501 `not allowed` and write nothing (no audit row, no read pass). The accident page says "Turn on two-step sign-in to open accident details." Module admin levels below the admin tier otherwise still work at aal1, as before.

**Effective rank.** `roles.rank`, plus 10 when the assignment is organization scoped. So: org admin 90, location admin 80, manager 50, staff 10, custom 1-79, platform admin 100. A person's rank in scope is the highest of their assignments at org scope or at that location.

**Effective permission** (`effective_permission(org, location, module)`), levels `none < view < edit < admin`:
0. The scope must exist: `location` null means the organization exists; otherwise the location must belong to that organization. A scope that doesn't exist gives `none` / false / rank 0, even for platform admins.
1. No assignment covering the scope (org scope for `location` null; org scope or that location otherwise) → `none`, and `has_permission` is **false at every level, `none` included** (it answers "is a member in this scope and has at least this level").
2. Else a `user_permissions` row for that person, module and location → its level.
3. Else a `user_permissions` row for that person and module with `location_id` null → its level.
4. Else the highest `role_default_permissions` level among the roles covering the scope; else `none`.
Overrides can raise or lower. Platform admins always get `admin`. One implementation, `private.person_effective_level(org, person, location, module)`, backs both `effective_permission` (the caller) and `person_effective_permission` (another person), so the two can't drift.

`people_roles` levels: `admin` = manage people, accounts, role assignments and user permissions; `edit` = assign job titles only; `view` = nothing extra in Phase 1. Seeded defaults: admin = `admin` on every module; manager = no `people_roles` admin (`edit`), `audit_log` none, `accidents` `view` (since `20261209000100`; was none), mostly `admin` on operational modules; staff = `none` on `people_roles`, `audit_log`, `reports`, `accidents` `edit` (since `20261209000100`: report an accident and read your own report, never its injury details), otherwise `view`/`edit`. See "Incidents and accidents".

**Tier rule** (enforced by RLS, so it holds for any client using the user's JWT). A user can create or remove a role assignment, create/change/remove a `user_permissions` row, change or remove an account, or change a person only when:
- they hold `people_roles` = `admin` in that scope (a location-scoped admin has no org scope, so can never touch org-scope assignments or org-wide overrides, and acts only on people assigned at their location);
- the target's highest rank anywhere in the organization is strictly below the actor's rank in scope;
- any role being granted ranks (with its scope) strictly below the actor's rank;
- **permission cap:** for `user_permissions`, the level granted is at most the actor's own effective level for that module in that scope. For a role assignment (grant or removal), every `role_default_permissions` row of that role must be at or below the actor's own effective level for its module in that scope. For custom role defaults, an org admin can set a level only up to their own organization-scope level for that module;
- **visibility:** the target must be visible to the actor (see Reads). The old "or has no assignments yet" exception is gone, so a location admin can't claim unassigned or offboarded people;
- **archived targets:** an archived person can be changed (assignments, overrides, account, person row, un-archiving) only by an organization-scope `people_roles` admin;
- **last assignment:** only an organization-scope `people_roles` admin (or a platform admin, or service code without a user JWT) can remove a person's last role assignment. It is checked at end of statement by the `role_assignments_keep_last` trigger. Location admins offboard someone by archiving them. This keeps every person visible to the location that manages them;
- the target is not themselves. Nobody changes their own roles, permissions, account or person row through the tables. The one exception is `update_own_profile` (below), which edits only `preferred_name` and `phone`.

Consequences: an org admin (90) can create and remove location admins (80) but not other org admins; creating or removing an org admin needs a platform admin or the service role. A location admin (80) can't create another admin.

**Reads.**

| Data | Who reads |
| --- | --- |
| `organizations`, `organization_settings`, `locations`, `space_kinds`, `spaces`, `space_hours`, `space_closures`, `job_titles`, custom `roles` and their defaults | Every member of the organization (data class Public) |
| `modules`, system `roles` and their defaults | Any member of any organization |
| `people`, `role_assignments`, `person_job_titles` | Org-scope assignment holders: everyone in the org. Location-scoped users: people holding an assignment at one of their own locations, plus themselves. People with no assignments are visible only to org-scope users. |
| `accounts`, `user_permissions` | Own rows, plus people with `people_roles` = `admin` in scope (org scope: all; location: people assigned there) |
| `audit_log` | `audit_log` >= `view`: at org scope every row of the org; at a location only rows whose `location_id` is that location |
| `platform_admins` | Nobody through the API, service_role included (since `20261221000100`); only the owner in the SQL Editor |
| `outbox_events`, `outbox_event_handlers` | Same rule as `audit_log` (`audit_log` >= `view`; org scope all events of the org, a location only events with that `location_id`; org-wide events need org scope). This is the "failed jobs" screen. |
| `task_templates`, `workflow_rules` | `tasks` = `admin` at the row's location; an org-wide row (`location_id` null) by anyone with `tasks` = `admin` at org scope or at any location of the org |
| `tasks`, `task_events` | `tasks` = `admin` at the location: every task there. `tasks` >= `view` at the location: tasks assigned to them; tasks with no person assigned and either no job title or a job title they hold there (title at that location or everywhere); unassigned tasks. History rows follow their task. |
| `notices` | `communications` = `admin` in the notice's home scope (`location_id`, null = org); otherwise only while published, `publish_at` <= now, not expired, and the caller is in its audience (see Communications) |
| `notice_audiences` | `communications` = `admin` in the notice's home scope |
| `acknowledgments` | Own rows, plus `communications` = `admin` in the notice's home scope |
| `messages`, `message_recipients` | Sender and recipients only. **No admin or platform-admin exception.** A sender sees the recipient rows (and `read_at`) of their own messages. |
| `notifications`, `notification_deliveries`, `push_subscriptions`, `notification_preferences` | The person themselves only, no platform-admin exception. Deliveries: status columns only (no provider id, no error). Push subscriptions: never `endpoint`, `p256dh` or `auth_secret` (not even the owner; only service_role). |
| `positions`, `qualifications`, `position_qualifications` | Members with `staff_schedule` >= `view` at org scope or at any location of the org (Phase 3) |
| `person_qualifications` | The person, plus `staff_schedule` >= `edit` over that person (org scope, or a location where they hold an assignment) |
| `schedules` | `staff_schedule` >= `edit` at the location: drafts too. `staff_schedule` >= `view`: published only |
| `shifts` | `staff_schedule` >= `edit` at the location: all. Otherwise only shifts of a **published** schedule: every non-cancelled one at a location where the caller has `staff_schedule` >= `view`, plus the caller's own in any status (own = a person id of `private.my_person_ids()`, so the MFA rules and membership apply; 20261113000200). **Columns** (20261113000200): `authenticated` may read every column except `override_kinds`, `override_by_person_id`, `override_at` and `uncovered_emitted_for`; `select *` is refused. Schedulers read overrides with `shift_overrides(schedule_id)` |
| `shift_templates`, `shift_template_items` | `staff_schedule` >= `edit` at the location |
| `availability`, `time_off_requests` (reason included) | The person, plus `availability_time_off` = `admin` over that person. Nobody else |
| `shift_swaps` | The two parties, plus `shift_swaps` = `admin` at the location |
| `shift_claims` | The claimant, plus `shift_swaps` = `admin` at the location |
| `location_modules` | Anyone who reaches the location (`location_id in auth_location_ids()`) (Phase 4a) |
| `form_templates` | `forms` >= `view` in the form's scope (an org-wide form: `forms` >= `view` at org scope or at any location of the org). A checklist form also with `checklists` >= `view` in its scope (`private.can_read_form_template`) |
| `form_template_versions` | Same as the form; drafts only with the `forms` rule, a checklist reader sees published versions only (`private.can_read_form_version`) |
| `checklist_assignments`, `checklist_runs` (answers included) | `checklists` >= `view` at the location |

**Writes.**

| Table | Insert | Update | Delete |
| --- | --- | --- | --- |
| `organizations` | the owner in the SQL Editor (service_role until `20261221000100`) | org-scope admin, `name` only | the owner in the SQL Editor |
| `organization_settings` | trigger | org-scope admin | no |
| `locations` | org-scope admin | admin of that location or org-scope admin; changing `archived_at` (archive or restore) needs an org-scope admin (trigger) | no (archive) |
| `space_kinds` | `locations_spaces` >= edit at org scope | same | no (archive) |
| `spaces` | `locations_spaces` >= edit at that location | same | no (archive) |
| `space_hours`, `space_closures` | `locations_spaces` >= edit at that location | same | same |
| `roles` (custom), `role_default_permissions` (custom roles only) | org-scope admin; a default's level is capped at the admin's own org-scope level | same | defaults only |
| `job_titles` | org-scope admin | same | no (archive) |
| `person_job_titles` | `people_roles` >= edit in scope, person visible | no | same as insert |
| `people` | `people_roles` = admin at org scope (an unassigned person); everyone else onboards with `create_person_with_assignment` | tier rule | no (archive) |
| `accounts` | service_role (invite flow; SELECT and INSERT are its only table privileges since `20261221000100`) | tier rule, `disabled_at` only | tier rule |
| `role_assignments` | tier rule | no; use `replace_role_assignment` | tier rule; last assignment only by org scope |
| `user_permissions` | tier rule | tier rule, `level` only | tier rule |
| `audit_log`, `platform_admins`, `modules` | no | no | no |
| `outbox_events` | `private.emit_event` only (no role, service_role included, has INSERT) | worker functions; `retry_dead_outbox_event` | no |
| `outbox_event_handlers` | `record_outbox_handler` (service_role) | no | no |
| `task_templates` | `tasks` = `admin` in the row's scope (org-wide row: org scope); an assigned person must be visible | same, columns `title, instructions, default_priority, due_offset_minutes, assign_to, assign_job_title_id, assign_person_id, archived_at` | no (archive) |
| `workflow_rules` | `tasks` = `admin` in the row's scope; always created **disabled** (trigger); a location template only serves rules of that location | same, columns `name, event_type, condition, task_template_id, enabled, archived_at` | no (archive) |
| `tasks`, `task_events` | RPCs only (`create_task`, `create_task_from_event`) | RPCs only | no |
| `notices` | `communications` = `admin` in its home scope; always a draft, author = caller (trigger) | drafts only, columns `title, body, urgency, requires_acknowledgment, publish_at, expires_at`; status only via `publish_notice` / `archive_notice` | drafts only |
| `notice_audiences` | draft notice the caller manages; a location notice may only target its own location | no | same as insert |
| `acknowledgments` | `acknowledge_notice` only | never (trigger blocks every role, owner included) | no |
| `messages`, `message_recipients` | `send_message` only | `mark_message_read` only | no |
| `notifications`, `notification_deliveries` | worker functions only | `mark_notifications_read` / `mark_all_notifications_read`; worker functions | no |
| `push_subscriptions` | `save_push_subscription` (own) | same; `disable_push_subscription` (service_role) | own rows (`delete_push_subscription` or by id) |
| `notification_preferences` | own rows | own rows, `enabled` only | own rows |
| All Phase 3 (`staffing`) tables | RPCs only (see "Staff scheduling") | RPCs only | RPCs only (a draft shift, a template item, an availability window, a person qualification) |
| `location_modules`, `form_templates`, `form_template_versions`, `checklist_assignments`, `checklist_runs` (Phase 4a) | RPCs only (see "Module switches, forms and checklists"); no role, service_role included, has INSERT, UPDATE or DELETE; service_role has no SELECT either (20261208000200) | RPCs only | RPCs only (runs not yet open are deleted when their assignment changes) |

Platform admins pass every policy through the helpers (support needs no service-role key). A location-scoped admin can't insert into `people` directly. Onboarding goes through `create_person_with_assignment`, which is the only way to attach a first assignment to a person the caller can't already see, and only to the person that same call creates.

**Error messages.** BEFORE triggers run before RLS, so they must not describe rows the caller can't see. The role-assignment and space-hierarchy triggers first refuse a signed-in caller who is not a member of the row's organization with `42501 not allowed`. A role that doesn't exist and a role from another organization both give `42501 not allowed`. Own-org messages name no keys. The `space_hours` exclusion constraint includes `organization_id` and `location_id`, so its DETAIL (which prints the conflicting row) can only show a row of the caller's own tenant. Any new BEFORE trigger, or any constraint whose error echoes another row, must follow the same rule.

**Grants.** `anon` and `PUBLIC` have no privileges on any table or function. `authenticated` has only the table operations listed above, with column-level UPDATE grants (never `id`, `organization_id`, `location_id`, `slug`, `key`). `service_role` has select/insert/update/delete on Phase 1 tables but **no TRUNCATE, TRIGGER or REFERENCES** (also revoked in default privileges), and only SELECT on `audit_log`. Every audited table also has a `zz_audit_no_truncate` statement trigger that blocks TRUNCATE for every role, the owner included. Phase 2 tables are stricter for service_role: it has SELECT only on `outbox_events`, `outbox_event_handlers`, `tasks`, `task_events`, the communications tables and the notification tables, and writes them only through the worker functions, so no API key can skip a history row or an event, or forge an outbox row; it has select/insert/update/delete on `task_templates` and `workflow_rules` (configuration). Default privileges are revoked, so a new table or function is granted to nobody until a migration says so. Every new migration must: create the table, `enable row level security`, `revoke all ... from public, anon, authenticated`, grant exactly what its policies need, and attach the audit trigger. Phase 3 tables: `authenticated` and `service_role` have SELECT only; nobody has INSERT, UPDATE or DELETE. On `shifts`, `authenticated` has a column-level SELECT grant without the override and sweep columns (20261113000200). **Since `20261221000100` ("Service-role lockdown" below) everything said here about `service_role` table privileges is replaced: it holds no table, column or sequence privilege in `public` except SELECT and INSERT on `accounts`, and no default privilege of `postgres` gives it new tables or sequences.**

### Helper functions

All are `security definer`, `stable`, `set search_path = ''`, take identity only from `auth.uid()`, and return false / 0 / `none` / empty for organizations the caller is not in. `public` ones are granted to `authenticated` and `service_role` (and so are callable via `/rpc`); `private` ones are usable in policies but not exposed by the API.

```sql
public.is_platform_admin() returns boolean
public.auth_org_ids() returns setof uuid                 -- member orgs (all for platform admin)
public.auth_location_ids() returns setof uuid            -- all locations of org-scope orgs + assigned locations
public.current_person_id(p_organization_id uuid) returns uuid   -- active account's person, or null
public.has_role(p_organization_id uuid, p_location_id uuid, p_role_key text) returns boolean
    -- location null: org-scope assignment only; else org scope or that location. True for platform admin.
    -- All four below return false / 0 / 'none' when the location is not in that organization.
public.actor_rank(p_organization_id uuid, p_location_id uuid) returns integer   -- 0 if none, 100 platform
public.effective_permission(p_organization_id uuid, p_location_id uuid, p_module_key text) returns permission_level
public.has_permission(p_organization_id uuid, p_location_id uuid, p_module_key text, p_min_level permission_level) returns boolean

private.permitted_org_ids(p_module_key text, p_min_level permission_level) returns setof uuid
private.permitted_location_ids(p_module_key text, p_min_level permission_level) returns setof uuid
private.visible_person_ids() returns setof uuid
private.my_person_ids() returns setof uuid
private.people_admin_person_ids() returns setof uuid
private.can_create_person(p_organization_id uuid) returns boolean
private.can_manage_person(p_organization_id uuid, p_person_id uuid) returns boolean
private.can_manage_role_assignment(p_organization_id uuid, p_person_id uuid, p_role_id uuid, p_location_id uuid) returns boolean
private.can_manage_user_permission(p_organization_id uuid, p_person_id uuid, p_location_id uuid, p_module_key text, p_level permission_level) returns boolean
-- internal, not granted to anyone: private.my_assignments(), private.person_max_rank(uuid),
--   private.scope_exists(uuid, uuid), private.person_effective_level(uuid, uuid, uuid, text),
--   private.can_grant_role(uuid, uuid, uuid, uuid)   -- the tier/cap rule without the visibility check

-- Phase 2 (migrations 20261112000100-000500)
public.session_needs_mfa() returns boolean                                   -- authenticated, service_role
public.can_manage_person_account(p_organization_id uuid, p_person_id uuid) returns boolean   -- authenticated, service_role
private.has_permission_anywhere(p_organization_id uuid, p_module_key text, p_min_level permission_level) returns boolean
private.my_job_title_scopes() returns table (job_title_id uuid, location_id uuid)   -- "everywhere" titles expanded per location
private.can_read_task_config(p_organization_id uuid, p_location_id uuid) returns boolean
private.can_see_task(p_organization_id uuid, p_location_id uuid, p_assigned_person_id uuid, p_assigned_job_title_id uuid) returns boolean
private.can_manage_notice(uuid, uuid), private.can_manage_notice_id(uuid), private.can_edit_notice_audience(uuid, uuid, uuid),
private.in_notice_audience(uuid), private.can_read_notice_as_audience(uuid, text, timestamptz, timestamptz),
private.is_message_party(uuid), private.is_message_sender(uuid)             -- all boolean, used by policies
-- internal, not granted: private.admin_tier_min_rank(), private.session_is_aal2(), private.emit_event(...),
--   private.person_in_notice_audience(uuid, uuid), private.valid_task_assignee(uuid, uuid, uuid),
--   private.lock_task_for_caller(uuid, permission_level), private.record_task_change(...),
--   private.person_is_active_member(uuid, uuid), private.assert_service_caller()
```

Every boolean helper used as a gate in a PL/pgSQL `IF` must never return NULL (`coalesce(..., false)`), and RPCs test gates with `is not true`: `IF NOT NULL` does not raise. (Found and fixed while building `can_see_task`.)

`public.can_manage_person_account(org, person)`: true only when the caller is signed in, the person is in that organization, not archived, visible to the caller, has no account yet, and `private.can_manage_person` holds (people_roles = admin in a covering scope, caller's rank strictly above the person's highest rank, not themselves). False, never an error, for anything else. The invite flow checks it with the user's JWT before using the service key to create the login.

### Rate limits (migration `20261112000100_auth_hardening`)

```sql
public.consume_rate_limit(p_bucket text, p_key text, p_max integer, p_window_seconds integer) returns boolean  -- service_role ONLY
```
Fixed window: counts one hit for (bucket, key) in the current window and returns true while the count is <= `p_max`. Keys (an email or an IP) are normalized (since `000600`: every Unicode whitespace or invisible separator character removed anywhere, then lowercased; `private.normalize_rate_limit_key`) and stored only as HMAC-SHA256 with a random per-database secret (`private.rate_limit_secret`), so a copy of the table cannot be reversed with a list of emails. Tables live in schema `private` (not exposed by the API), have RLS on with no policies and no grants for any API role, and are not audited. Each call drops that key's expired windows; `private.purge_rate_limit_counters()` (service_role, direct connection or pg_cron only) deletes all expired windows. Not callable by `anon` or `authenticated`.

### Outbox and jobs (migration `20261112000200_outbox_and_jobs`)

`private.emit_event(org, location, type, entity_table, entity_id, payload, schema_version, correlation_id, available_at, causation_event_id)` (10th parameter since `000600`) is the only writer of `outbox_events`; nobody (service_role included) has INSERT. It is called inside the same transaction as the business change. **Payload rule** (`private.validate_event_payload`, also a CHECK): a flat object of at most 32 snake_case keys whose values are null, boolean, number, a string <= 200 chars, or an array of <= 100 strings <= 64 chars (ids); at most 8 kB. No nested objects, so free text and record copies cannot ride along; handlers re-read rows. `last_error` must not contain personal data (it is redacted in the audit log anyway).

Worker API, **service_role only** (each also refuses a caller with a user JWT):
```sql
public.claim_outbox_events(p_worker text, p_limit integer, p_lock_seconds integer) returns setof outbox_events
public.complete_outbox_event(p_id uuid, p_worker text) returns boolean          -- false = claim lost
public.fail_outbox_event(p_id uuid, p_worker text, p_error text) returns text   -- 'pending' | 'dead' | null (claim lost)
public.record_outbox_handler(p_event_id uuid, p_handler text) returns boolean   -- true = newly recorded
public.outbox_handlers_done(p_event_id uuid) returns setof text
```
Claims use `FOR UPDATE SKIP LOCKED`, count as an attempt, and set `lock_expires_at`; an expired lock is reclaimable (a crashed worker), or goes to `dead` if it was the last attempt. Attempts: `private.outbox_max_attempts()` = 8; backoff `private.outbox_backoff(n)` = 2^(n-1) minutes, capped at 6 hours. Admin API: `public.retry_dead_outbox_event(p_id uuid) returns void` (authenticated, service_role): `audit_log` = `admin` at org scope or at the event's location; 42501 `not allowed` for missing / other org / no permission; resets attempts, keeps the handler ledger, records `retried_at` / `retried_by_person_id`.

### Tasks RPCs (migration `20261112000300_tasks_and_workflows`)

Module `tasks` levels: `view` = see own / own-title / unassigned tasks at the location; `edit` = also start, complete, reopen-from-done, comment, and create a task for yourself or nobody; `admin` = all tasks at the location, create for anyone, assign, cancel, reopen cancelled, templates and rules. (Seeded: staff `edit`, manager `admin`.) All are security definer, identity from `auth.uid()`, 42501 `not allowed` without saying whether the task exists, 22023 for state errors on tasks the caller can see. Each writes the `task_events` row and emits `task.<kind>` in the same transaction. Granted to authenticated and service_role.
```sql
public.create_task(p_organization_id uuid, p_location_id uuid, p_title text, p_instructions text default null,
  p_due_at timestamptz default null, p_priority text default 'normal', p_space_id uuid default null,
  p_assigned_person_id uuid default null, p_assigned_job_title_id uuid default null) returns uuid
public.start_task(p_task_id uuid) returns void                 -- open -> in_progress; claims an unassigned task
public.complete_task(p_task_id uuid, p_note text default null) returns void
public.reopen_task(p_task_id uuid, p_reason text default null) returns void
public.assign_task(p_task_id uuid, p_person_id uuid, p_job_title_id uuid) returns void   -- admin; both null = unassign
public.cancel_task(p_task_id uuid, p_reason text default null) returns void               -- admin
public.add_task_comment(p_task_id uuid, p_body text) returns uuid                          -- task_events id
```
An assignee must be an active member covering the location (active account, not archived, an assignment at org scope or that location) and visible to the caller. There is no `source_event_id` parameter anywhere a tenant can reach. Worker functions, **service_role only**:
```sql
public.match_workflow_rules(p_event_id uuid) returns table (rule_id uuid, task_template_id uuid)
public.create_task_from_event(p_event_id uuid, p_rule_id uuid) returns uuid   -- existing task on retry; null if the rule no longer applies
public.emit_overdue_task_events(p_limit integer default 500) returns integer   -- task.overdue once per task per due_at
```

### Communications RPCs (migration `20261112000400_communications`)

Module `communications` levels: `view` = read notices you are the audience of and your own messages; `edit` = also send messages; `admin` = manage notices in scope. **Audience rule** (`private.person_in_notice_audience`, one implementation for the read policy and the worker fan-out): an audience row (location or whole org) x (job title or everyone) matches a person who has `communications` >= `view` at that location (org-wide row: at org scope or at any location they are assigned to), computed with `person_effective_level` (so: active account, not archived, covering assignment, MFA rule for the caller), and, for a job-title row, holds that non-archived title everywhere or at that location. **Messages are private**: only sender and recipients read them; no manager, admin or platform admin can (a deliberate choice; Phase 1 does not require a platform-admin exception). The audit log redacts message and notice bodies. Since `000600` this is literally true for metadata too: `message.sent` carries only `message_id`; no tenant (platform admins included) can read `message.*` outbox rows or the audit rows of `messages`, `message_recipients`, `notifications`, `notification_deliveries`, `push_subscriptions`, `notification_preferences`, `outbox_event_handlers`; so an org admin or platform admin cannot learn who messaged whom, or when.
```sql
public.publish_notice(p_notice_id uuid, p_publish_at timestamptz default null) returns void  -- needs >= 1 audience row; emits notice.published available at publish_at
public.archive_notice(p_notice_id uuid) returns void
public.acknowledge_notice(p_notice_id uuid) returns timestamptz   -- caller only, live notice in their audience; idempotent (returns the first time)
public.send_message(p_organization_id uuid, p_recipient_person_ids uuid[], p_body text) returns uuid
    -- 1-50 recipients, each visible to the sender, in the org, not archived, not the sender; communications >= edit somewhere in the org
public.mark_message_read(p_message_id uuid) returns void          -- recipient only; keeps the first read time
```
All granted to authenticated and service_role; all need a user JWT.

### Notifications (migration `20261112000500_notifications`)

Person RPCs (authenticated, service_role; own rows only):
```sql
public.mark_notifications_read(p_notification_ids uuid[]) returns integer   -- ids that are not yours are ignored
public.mark_all_notifications_read(p_organization_id uuid) returns integer
public.save_push_subscription(p_organization_id uuid, p_endpoint text, p_p256dh text, p_auth_secret text, p_user_agent text default null) returns uuid
public.delete_push_subscription(p_organization_id uuid, p_endpoint text) returns boolean
```
Worker functions, **service_role only**:
```sql
public.create_notification(p_event_id uuid, p_person_id uuid, p_kind text, p_title text, p_body text default null,
  p_link_path text default null, p_urgency text default null) returns uuid   -- idempotent on (event, person, kind); null if not an active member of the event's org
public.notice_audience_person_ids(p_notice_id uuid) returns setof uuid
public.task_recipient_person_ids(p_task_id uuid) returns setof uuid
public.claim_notification_deliveries(p_worker text, p_limit integer, p_lock_seconds integer, p_channel text default null) returns setof notification_deliveries
public.complete_notification_delivery(p_id uuid, p_worker text, p_provider_message_id text default null) returns boolean
public.fail_notification_delivery(p_id uuid, p_worker text, p_error text, p_permanent boolean default false) returns text
public.skip_notification_delivery(p_id uuid, p_worker text, p_reason text) returns boolean
public.disable_push_subscription(p_id uuid) returns boolean
```
`create_notification` writes three deliveries: `in_app` sent at once; `email` and `push` pending, or skipped when the person turned the channel off (**ignored for `critical`**) or, for push, has no active device. Deliveries retry up to `private.delivery_max_attempts()` = 5 with the outbox backoff. Titles, bodies and link paths of notifications, delivery errors and push endpoints/keys are redacted in the audit log.

Policy style: wrap argument-free helpers in a subselect (`organization_id in (select public.auth_org_ids())`, `(select public.is_platform_admin())`) so Postgres evaluates them once per statement. Policies on identity tables only call these definer helpers, so they never recurse. RLS is enabled (not `force`d) on every table: the definer helpers rely on the table owner bypassing RLS.

### Phase 2 review fixes (migration `20261112000600_phase2_review_fixes`)

**Limits (all of them, one list).** Per person (keyed by the caller's auth user id, `private.write_limits()`, counted with `consume_rate_limit` under bucket `write.<action>`); a refused call raises **SQLSTATE `PT429`, message `slow down`** (PostgREST answers HTTP 429) and does not count:

| Action | Limit | Where |
| --- | --- | --- |
| `task_create` | 60 / 10 min | `create_task` |
| `task_comment` | 60 / 10 min | `add_task_comment` |
| `task_transition` | 120 / 10 min | `start_task`, `complete_task`, `reopen_task`, `assign_task`, `cancel_task` |
| `message_send` | 30 / 10 min | `send_message` |
| `notice_publish` | 20 / hour | `publish_notice` |
| `notice_critical` | 5 / day | `publish_notice` of a `critical` notice (on top of the above) |
| `push_save` | 10 / hour | `save_push_subscription` |
| `staffing_config` | 120 / 10 min | `save_position`, `archive_position`, `save_qualification`, `archive_qualification`, `set_person_qualification`, `remove_person_qualification`, `save_shift_template`, `archive_shift_template`, `add_shift_template_item`, `remove_shift_template_item` (Phase 3), `set_staffing_switches` (20261113000200) |
| `shift_edit` | 300 / 10 min | `create_schedule`, `create_shift`, `update_shift`, `assign_shift`, `cancel_shift`; `apply_shift_template` is charged **once per shift it makes** (at least once per call; 20261113000200), so one call can make at most what is left of the 300 |
| `schedule_publish` | 20 / hour | `publish_schedule` |
| `shift_exchange` | 30 / 10 min | `request_shift_swap`, `respond_shift_swap`, `cancel_shift_swap`, `request_shift_drop`, `request_shift_claim`, `cancel_shift_claim` |
| `shift_decide` | 120 / 10 min | `decide_shift_swap`, `decide_shift_claim` |
| `availability_edit` | 60 / 10 min | `add_availability`, `remove_availability` |
| `time_off_request` | 20 / hour | `request_time_off`, `cancel_time_off` |
| `time_off_decide` | 120 / 10 min | `decide_time_off` |
| `module_switch` | 30 / 10 min | `set_location_module` (Phase 4a) |
| `form_edit` | 120 / 10 min | `save_form_template`, `save_form_draft`, `archive_form_template` |
| `form_publish` | 30 / hour | `publish_form_draft` |
| `checklist_config` | 120 / 10 min | `save_checklist_assignment`, `archive_checklist_assignment` |
| `checklist_submit` | 120 / 10 min | `submit_checklist_run` |
| `profile_edit` | 30 / 10 min | `update_own_profile` (20261221000200; later phases' limits are listed in their own sections) |
| `person_create` | 60 / 10 min | `create_person_with_assignment` (20261221000200) |

Other limits: event causation depth 3 (`private.outbox_max_causation_depth()`); 20 enabled workflow rules per organization per event type (`private.max_enabled_rules_per_event_type()`); 10 push subscriptions per person, oldest replaced (`private.max_push_subscriptions_per_person()`); 3 manual retries per dead event (`private.outbox_max_manual_retries()`); unchanged: outbox 8 attempts, deliveries 5, batches 1-500, overdue sweep 1-5000, `create_notifications` 1-10000 people.

**Workflow loops.** No rule reacts to an event about a rule-made task; no rule matches an event at causation depth 3; `task.overdue` rules need a template due >= 1 minute later (null offset allowed); 20 enabled rules per org per type (checked under an advisory lock). The `workflow_rules` trigger checks, in order: member of the org, `tasks` = `admin` in the rule's scope, the template exists in the org **and** is readable by the caller (all three: 42501 `not allowed`, so it never tells a template at another location from a missing one).

**Fairness.** `claim_outbox_events`, `claim_notification_deliveries` and `emit_overdue_task_events` take each organization's oldest due row first, then each one's second, and so on. Claim names are per-claim tokens in practice (the app passes `<job>:<random uuid>` per invocation; a reclaim overwrites `locked_by`), so signatures are unchanged.

**Push.** One allowlist, `private.push_endpoint_allowed(text)`: https, no userinfo, port 443 or none, host `fcm.googleapis.com`, `updates.push.services.mozilla.com`, `*.push.apple.com`, `*.notify.windows.com`. Enforced by a CHECK on `push_subscriptions` and by `save_push_subscription` (22023 `this push service is not supported`). Saving an endpoint removes every other person's row for that endpoint (any org; shared phone or kiosk) without saying whether there was one.

**Other.** Locks are taken only after the permission check (`lock_task_for_caller`, `retry_dead_outbox_event`, `publish_notice`, `archive_notice`), so a caller without access cannot detect a row by waiting on its lock. Archived job titles route nothing. A template whose `assign_person_id` the reader cannot see is not readable. Notice fan-out returns nobody unless the notice is published and live. The platform-admin branch of `person_effective_level` honours a disabled account or archived person. Append-only tables (`task_events`, `acknowledgments`) refuse UPDATE, DELETE and TRUNCATE for every role; DELETE passes only as the FK cascade of deleting the task / notice / organization. No timestamp column accepts +/-infinity. Free-text titles (`tasks.title`, `notices.title`, `task_templates.title`, `workflow_rules.name`) are redacted in the audit log.

New and changed functions (all security definer, `search_path = ''`; service_role-only ones also refuse any JWT with a `sub`):
```sql
-- authenticated + service_role
public.notice_acknowledgment_status(p_notice_id uuid) returns table (person_id uuid, acknowledged_at timestamptz)
    -- communications = admin over the notice's home scope, else 42501; audience + acknowledgers, limited to people the caller can see
public.my_notices(p_organization_id uuid default null, p_limit integer default 50) returns table (notice_id uuid,
    organization_id uuid, location_id uuid, title text, body text, urgency text, requires_acknowledgment boolean,
    publish_at timestamptz, expires_at timestamptz, acknowledged_at timestamptz)   -- live notices addressed to the caller; <= 200
public.can_resend_person_invite(p_organization_id uuid, p_person_id uuid) returns boolean
    -- tier rule of can_manage_person_account; true only for an active account whose auth user never confirmed and never signed in
-- service_role only
public.create_notifications(p_event_id uuid, p_person_ids uuid[], p_kind text, p_title text, p_summary text default null,
    p_link text default null, p_urgency text default null) returns integer   -- people who now have it (new or existing)
public.worker_task_for_event(p_event_id uuid) returns table (task_id, organization_id, location_id, location_name, title,
    status, priority, due_at, assigned_person_id, assigned_job_title_id)
public.worker_notice_for_event(p_event_id uuid) returns table (notice_id, organization_id, location_id, title, status, urgency,
    requires_acknowledgment, publish_at, expires_at)
public.worker_notification_for_delivery(p_delivery_id uuid) returns table (delivery_id, notification_id, organization_id,
    person_id, channel, status, attempts, kind, title, body, link_path, urgency)
public.worker_email_for_delivery(p_delivery_id uuid) returns text   -- confirmed auth.users.email of the person's active account; never people.email;
    -- since 000700 also null when auth.users.banned_until is in the future or deleted_at is set
public.worker_message_recipients_for_event(p_event_id uuid) returns table (organization_id uuid, message_id uuid, person_id uuid, link_path text)
    -- (000700) message.sent event only, message in the event's organization; recipients except the sender who are active
    -- members; no body, sender or read state. Handlers notify with generic text ("You have a new message").
public.worker_push_subscriptions_for_delivery(p_delivery_id uuid) returns table (subscription_id, endpoint, p256dh, auth_secret)
public.release_outbox_event(p_id uuid, p_worker text) returns boolean            -- give back a claim, attempt not counted
public.release_notification_delivery(p_id uuid, p_worker text) returns boolean
public.extend_outbox_lock(p_id uuid, p_worker text, p_seconds integer) returns boolean   -- holder only, lock not yet expired; 5-3600
public.escalate_overdue_task(p_event_id uuid) returns setof uuid
    -- task.overdue event; once per task per due_at; records an 'escalated' task_events row; returns tasks = admin people at the
    -- location when the task is unassigned or the assignee has not started/completed/reopened/commented; idempotent per event
```
Changed behaviour of existing functions: `retry_dead_outbox_event` refuses `message.*` events (42501) and a 4th manual retry (22023); `publish_notice` validates everything before writing (an expiry before the publish time is 22023, not 23514); `fail_notification_delivery` keeps `next_attempt_at` on a final failure; `create_task` / `publish_notice` refuse non-finite times with 22023.

### Message notifications (migration `20261112000700_worker_message_recipients`)

The worker learns who to tell about a message only through `public.worker_message_recipients_for_event` (service_role only; refuses any JWT with a `sub`). It returns ids and an app link (`/app/messages/<id>`), never content, so message text never reaches `notifications`, the outbox or the audit log: the notification title is generic ("You have a new message") and its body is empty. `escalate_overdue_task` does not exclude the assignee (it returns everyone with `tasks` = `admin` at the location, which can include an assignee who is a manager); notifying the assignee separately with the same `kind` and event is safe because `create_notification` is idempotent on (event, person, kind).

### Staff scheduling (migration `20261113000100_staff_scheduling`)

**Modules** (existing keys; seeded defaults staff / manager / admin):

| Module | `view` | `edit` | `admin` |
| --- | --- | --- | --- |
| `staff_schedule` (view / admin / admin) | Published schedules and shifts at the location; your own shifts | Also drafts; create schedules, add / change / assign / cancel shifts, stamp templates, publish; templates at the location | Also override the time off and qualification rules when assigning (any path); positions (org-wide ones need org scope), qualifications (admin anywhere in the org), and who holds them (admin over the person) |
| `shift_swaps` (edit / admin / admin) | nothing extra | Offer, accept, cancel swaps; request drops; claim open shifts (own only) | See every swap, drop and claim at the location; approve or deny them (not your own) |
| `availability_time_off` (edit / admin / admin) | Your own availability and time off | Also change your availability; request and cancel your own time off | Read and decide availability and time off of people in scope (org scope: all; a location: people assigned there); not your own |

**Assignment rules** (`private.shift_assignment_problems`, the one implementation, used by every path that puts a person on a shift: `create_shift`, `assign_shift`, `update_shift` (new time or position), `apply_shift_template`, `respond_shift_swap`, `decide_shift_swap`, the auto-approval, `request_shift_claim`, `decide_shift_claim`, plus `my_claimable_shifts` and the `shift.opened` fan-out):
1. `not_member`: the person is not archived, an active member (`person_is_active_member`), has `staff_schedule` >= `view` at the shift's location (`person_effective_level`: active account, covering assignment, MFA rule when it is the caller), and, on manager paths, is visible to the caller (`visible_person_ids`; platform admins skip this).
2. `overlap`: no other scheduled shift of that person anywhere in the organization overlaps (`[starts_at, ends_at)`). Also the `shifts_no_overlap` exclusion constraint; a race-time violation is turned into the same 23514.
3. `time_off`: no approved time off whose local days (in the shift location's time zone) overlap the shift.
4. `qualification`: every qualification the position requires is held with `valid_from <= d <= expires_on` (nulls open), `d` = the local date of the shift start.

`p_override` (on `create_shift`, `update_shift`, `assign_shift`, `decide_shift_swap`, `decide_shift_claim`) lets 3 and 4 through only for `staff_schedule` = `admin` at the location (otherwise 42501 `only a schedule admin can override`), and never when the person on the shift is the caller (42501 `you cannot override the rules for yourself`, 20261113000200; an override flag that is not needed is ignored); the kinds overridden are written to `shifts.override_kinds` / `_by` / `_at` (audited) and `shift.assigned` carries `override: true`. 1 and 2 are never overridable. Staff-initiated paths check only the acting person's own rules (a swap request checks only that B can work at the location and has `shift_swaps` >= `edit`; B's own rules are checked when B accepts), so nobody learns a co-worker's time off. `apply_shift_template` never overrides: an item whose default assignee fails a rule becomes an open shift and the result row names the rule.

**Atomicity.** Every path reads the row, checks permission, then locks: shift rows (`FOR UPDATE`, in id order when two), then the swap or claim row, then a transaction advisory lock per person (`staffing:person:<id>`, in id order), then re-checks state and rules and moves the assignment in the same transaction. `decide_time_off`, `cancel_time_off`, `set_person_qualification` and `remove_person_qualification` take the same person lock, so an approval of time off and an assignment of that person serialize (approval is refused while the person holds an overlapping scheduled shift). Changes to a shift's assignee close what no longer applies: open swaps / drops of it (as X or Y) become `cancelled`, open claims become `denied` (decided by the system, with events). Assignment RPCs also take a share lock on the schedule, so a change is either before or after `publish_schedule`, never half.

**Shift exchange design.** Swap: A offers X (optionally for B's Y at the same location) -> B accepts -> a manager approves, unless `settings.staffing.auto_approve_swaps` is true, the swap has **no counter shift** (20261113000200: with a counter shift the outcome would tell B whether A can work Y, so those always wait for a manager) and every rule passes at accept time (then it is approved at once; if any rule fails it silently waits for a manager). Drop: A requests; X stays A's until a manager approves, then it is open (`shift.opened`) and the claim path covers it. Claim: a person asks for an open shift; a manager approves, or with `settings.staffing.first_come_open_shifts` the first valid claim is approved at once under the shift lock. Exchanges only for scheduled shifts of a published schedule that have not started. One open swap or drop per shift.

RPCs (all `security definer`, `search_path = ''`, need a user JWT (`not signed in` otherwise), granted to `authenticated` and `service_role`; 42501 `not allowed` for missing, other organization or not permitted, without saying which; permission is checked before any row lock):
```sql
-- configuration (staffing_config limit)
public.position_shifts_missing_qualification(p_position_id uuid) returns integer   -- 000200; staff_schedule >= edit in the position's scope
public.save_position(p_organization_id uuid, p_location_id uuid, p_name text, p_qualification_ids uuid[] default null,
  p_position_id uuid default null) returns uuid            -- staff_schedule = admin in the position's scope; ids null = keep, '{}' = none
public.archive_position(p_position_id uuid, p_archived boolean default true) returns void
public.save_qualification(p_organization_id uuid, p_name text, p_qualification_id uuid default null) returns uuid  -- admin anywhere in the org
public.archive_qualification(p_qualification_id uuid, p_archived boolean default true) returns void   -- refused while a position requires it
public.set_person_qualification(p_organization_id uuid, p_person_id uuid, p_qualification_id uuid,
  p_valid_from date default null, p_expires_on date default null) returns uuid    -- admin over the person, person visible, not yourself; upsert
public.remove_person_qualification(p_person_qualification_id uuid) returns void
public.save_shift_template(p_organization_id uuid, p_location_id uuid, p_name text, p_span_days integer default 7,
  p_template_id uuid default null) returns uuid             -- staff_schedule >= edit at the location
public.archive_shift_template(p_template_id uuid, p_archived boolean default true) returns void
public.add_shift_template_item(p_template_id uuid, p_position_id uuid, p_day_offset integer, p_start_time time,
  p_duration_minutes integer, p_assigned_person_id uuid default null, p_notes text default null) returns uuid
public.remove_shift_template_item(p_item_id uuid) returns void
-- schedules and shifts (shift_edit; publish: schedule_publish); staff_schedule >= edit at the location
public.create_schedule(p_organization_id uuid, p_location_id uuid, p_week_start date) returns uuid   -- existing id if present
public.publish_schedule(p_schedule_id uuid) returns void
public.create_shift(p_schedule_id uuid, p_position_id uuid, p_starts_at timestamptz, p_ends_at timestamptz,
  p_assigned_person_id uuid default null, p_notes text default null, p_override boolean default false) returns uuid
public.update_shift(p_shift_id uuid, p_position_id uuid default null, p_starts_at timestamptz default null,
  p_ends_at timestamptz default null, p_notes text default null, p_override boolean default false) returns void  -- null = keep
public.assign_shift(p_shift_id uuid, p_person_id uuid, p_override boolean default false) returns void   -- null person = open it
public.cancel_shift(p_shift_id uuid) returns void            -- draft: deleted; published: cancelled + shift.cancelled
public.apply_shift_template(p_schedule_id uuid, p_template_id uuid, p_first_day integer default 0)
  returns table (shift_id uuid, assigned_person_id uuid, refused text, item_id uuid)   -- draft only; one row per item (000200)
public.shift_overrides(p_schedule_id uuid) returns table (shift_id uuid, override_kinds text[],
  override_by_person_id uuid, override_at timestamptz)        -- 000200; staff_schedule >= edit at the location
-- exchange (shift_exchange; decisions: shift_decide)
public.request_shift_swap(p_shift_id uuid, p_to_person_id uuid, p_counter_shift_id uuid default null, p_note text default null) returns uuid
public.respond_shift_swap(p_swap_id uuid, p_accept boolean) returns text   -- B only; 'accepted' | 'approved' (auto) | 'denied'
public.decide_shift_swap(p_swap_id uuid, p_approve boolean, p_override boolean default false) returns void  -- shift_swaps = admin, not a party
public.cancel_shift_swap(p_swap_id uuid) returns void        -- either party while requested / accepted
public.request_shift_drop(p_shift_id uuid, p_note text default null) returns uuid
public.request_shift_claim(p_shift_id uuid) returns uuid     -- shift_swaps >= edit; caller must pass every rule now
public.decide_shift_claim(p_claim_id uuid, p_approve boolean, p_override boolean default false) returns void
public.cancel_shift_claim(p_claim_id uuid) returns void      -- the claimant
public.swap_candidates(p_shift_id uuid) returns table (person_id uuid, display_name text)  -- 000200; the shift's assignee only
public.my_claimable_shifts(p_organization_id uuid, p_limit integer default 50) returns table (shift_id uuid,
  location_id uuid, schedule_id uuid, position_id uuid, starts_at timestamptz, ends_at timestamptz)   -- <= 200
-- availability and time off (availability_edit, time_off_request, time_off_decide)
public.add_availability(p_organization_id uuid, p_day_of_week integer, p_start_time time, p_end_time time, p_kind text,
  p_effective_from date default null, p_effective_to date default null) returns uuid   -- own; availability_time_off >= edit somewhere
public.remove_availability(p_availability_id uuid) returns void
public.request_time_off(p_organization_id uuid, p_starts_on date, p_ends_on date, p_reason text default null) returns uuid
public.cancel_time_off(p_time_off_id uuid) returns void      -- own; pending, or approved and not ended
public.decide_time_off(p_time_off_id uuid, p_approve boolean) returns void   -- availability_time_off = admin over the person, not own
-- organization settings (000200; staffing_config limit)
public.set_staffing_switches(p_organization_id uuid, p_auto_approve_swaps boolean default null,
  p_first_come_open_shifts boolean default null) returns void   -- admin role at organization scope; null = keep
```

Errors the app maps (stable messages; DETAIL carries the rule code on 23514 rule errors):

| SQLSTATE | Message | When |
| --- | --- | --- |
| 42501 | `not signed in` / `not allowed` | no JWT / missing, other org, or not permitted |
| 42501 | `only a schedule admin can override`, `you cannot override the rules for yourself` (000200), `you cannot decide your own swap`, `you cannot decide your own request`, `you cannot change your own qualifications` | visible row, wrong actor |
| 23514 | `that person cannot work at this location` (DETAIL `not_member`), `that person already has a shift at that time` (`overlap`), `that person has approved time off then` (`time_off`), `that person is missing a required qualification` (`qualification`) | assignment rules |
| 23514 | `you cannot take this shift` (DETAIL `unavailable`; 000200: on a staff path, the caller's overlap is with a draft shift), `a schedule holds at most 2000 shifts` (DETAIL `too_many_shifts`; 000200), `you cannot swap with that person` (`not_member`), `the shift changed since the swap was offered` / `... drop was requested` (`stale`), `this shift is no longer open` (`stale`), `that person has shifts on those days; reassign them first` (`has_shifts`), `another schedule already covers part of that week` | exchange and time off rules |
| 22023 | `invalid week`, `a week must start on the organization's first day of the week`, `a shift needs a start and an end`, `a shift ends after it starts and lasts at most 24 hours`, `the shift must start during the schedule week`, `unknown position at this location`, `notes are too long`, `the note is too long`, `the reason is too long`, `a name needs 1 to 100 characters`, `a position with that name already exists`, `a qualification with that name already exists`, `unknown qualification`, `at most 20 qualifications`, `a position still requires this qualification`, `the location of a position cannot change`, `a template covers 1 day or 7 days`, `the length of a template cannot change`, `that day is outside the template`, `that day is outside the week`, `a shift needs a start time and 15 minutes to 24 hours`, `a template holds at most 200 shifts`, `that template belongs to another location`, `that template is archived`, `a template can only be added to a draft schedule`, `this schedule is already published`, `a cancelled shift cannot be changed` / `... assigned`, `this shift is already cancelled`, `nothing to change`, `this shift cannot be swapped now` / `... dropped now`, `that shift cannot be part of this swap`, `this shift already has an open swap or drop`, `this swap is no longer open`, `this request is not waiting for a decision`, `this request is already closed`, `you already asked for this shift`, `accept or decline`, `approve or deny`, `invalid day`, `invalid kind`, `invalid dates`, `the end must be after the start`, `at most 100 availability windows`, `choose a first and last day, at most a year apart`, `those days are too far in the past or future`, `this request can no longer be cancelled` | bad input / state |
| PT429 | `slow down` | write limits above |

Worker functions, **service_role only** (each refuses a JWT with a `sub`; each joins only rows of the event's organization):
```sql
public.emit_uncovered_shift_events(p_within interval, p_limit integer default 500) returns integer
    -- shift.uncovered once per shift per starts_at: open, scheduled, published, starting in (now, now + p_within];
    -- p_within 1 minute .. 14 days, p_limit 1-5000; round-robin by organization, SKIP LOCKED
public.worker_shift_for_event(p_event_id uuid) returns table (shift_id, organization_id, location_id, location_name,
    location_timezone, schedule_id, schedule_status, week_start, position_id, position_name, starts_at, ends_at,
    assigned_person_id, status)        -- shift.* events, and the shift of a shift_swap.* / shift_claim.* event; no notes
public.worker_shift_event_recipients(p_event_id uuid) returns table (person_id uuid, reason text)
    -- every staffing event; one row per person; only active, non-archived members of the event's organization
```

| Event | Recipients (`reason`) |
| --- | --- |
| `schedule.published` | Current holders of scheduled shifts in that schedule (`schedule_published`). The payload carries `open_shift_count` (000200) so the notice can say "N open shifts" |
| `shift.assigned` / `.unassigned` / `.changed` / `.cancelled` | The payload `person_id` (`assigned` / `unassigned` / `changed` / `cancelled`) |
| `shift.opened` | Not emitted by `publish_schedule` (000200); at most 20 per location per clock hour. While still open, published and not started: people with `shift_swaps` >= `edit` at the location who pass every rule for it now (`can_claim`) |
| `shift.uncovered` | While still open: `staff_schedule` >= `edit` or `shift_swaps` = `admin` at the location (`uncovered`) |
| `shift_swap.requested` | Swap: B while still requested (`swap_offered`). Drop: `shift_swaps` admins at the location while requested, parties excluded (`needs_approval`) |
| `shift_swap.accepted` | A (`swap_accepted`); plus approvers while still accepted (`needs_approval`) |
| `shift_swap.approved` / `.denied` / `.cancelled` | Both parties except the payload's actor (`swap_approved` / `swap_denied` / `swap_cancelled`) |
| `shift_claim.requested` | Approvers at the location while still requested, claimant excluded (`needs_approval`) |
| `shift_claim.approved` / `.denied` | The claimant (`claim_approved` / `claim_denied`); `.cancelled`: nobody |
| `time_off.requested` | `availability_time_off` admins over the person while still pending (`needs_approval`) |
| `time_off.decided` | The person (`time_off_decided`) |
| `time_off.cancelled` | Approvers, only when it had been approved (`time_off_cancelled`) |

New private helpers: `private.has_permission_over_person(org, person, module, level)`, `private.can_see_schedule(org, location, status)`, `private.can_see_shift(org, location, schedule_id, assigned_person_id, status)` (policies; granted to authenticated and service_role); internal, not granted: `private.staffing_setting`, `private.shift_assignment_problems`, `private.require_assignable`, `private.lock_staffing_people`, `private.write_shift_assignee`, `private.after_assignee_change`, `private.close_shift_exchanges`, `private.lock_shift_for_scheduler`, `private.lock_swap_and_shifts`, `private.execute_swap`, `private.execute_claim`, `private.shift_is_exchangeable`, `private.staffing_location_people`, `private.time_off_approvers`, `private.validate_shift_times`, `private.validate_shift_position`, `private.emit_shift_event` / `emit_swap_event` / `emit_claim_event`, trigger `private.tg_shifts_validate`.

#### Review fixes (migration `20261113000200_staff_scheduling_review_fixes`)

| Item | Behaviour now |
| --- | --- |
| M1 | An override that is actually needed is refused when the person on the shift is the caller: 42501 `you cannot override the rules for yourself` (`create_shift`, `assign_shift`, `update_shift`). Another admin must do it. |
| M2 | `shifts.override_kinds`, `override_by_person_id`, `override_at`, `uncovered_emitted_for`: no SELECT for `authenticated` (column grants; `select *` on `shifts` is refused, name the columns). `shift_overrides(p_schedule_id)` returns them for `staff_schedule` >= `edit` at the schedule's location (42501 otherwise). Audit rows of `shifts` redact `override_kinds`, `override_by_person_id`, `override_at` (and `notes`) as `"[redacted]"`; that an override exists stays visible (non-null), its kind does not. Audit rows written before this migration are not rewritten (no real data exists yet). |
| M4 | (a) `apply_shift_template` charges `shift_edit` once per shift made (at least once). (b) At most **2,000 scheduled shifts per schedule**: `create_shift` and `apply_shift_template` refuse with 23514 `a schedule holds at most 2000 shifts` (DETAIL `too_many_shifts`); `apply_shift_template` is all or nothing. Serialized by a per-schedule advisory lock. (c) `publish_schedule` emits only `schedule.published`; the payload gains `open_shift_count`; recipients unchanged (current holders). (d) `shift.opened` (create on a published schedule, unassign, approved drop) is emitted at most **20 times per location per clock hour** (a fixed window from `consume_rate_limit`, bucket `staffing.shift_opened`, key `organization_id:location_id`; so up to 40 inside any sliding hour that spans two windows). Beyond that the action succeeds without the event; `emit_uncovered_shift_events` still covers those shifts. |
| M5 | `can_see_shift` own-shift branch, `cancel_time_off`, `cancel_shift_swap`, `cancel_shift_claim` require the caller's person to be in `private.my_person_ids()` (membership and the MFA rules). A person with no role, or an MFA user at aal1, gets 42501 / sees no own shifts. |
| L1 | `create_shift` and `assign_shift` run the `not_member` rule (organization, membership, location, visibility) before taking the person lock (`private.precheck_assignee`), so a person of another organization is refused at once. |
| L2 | `archive_qualification` locks the qualification `FOR UPDATE` before checking positions; `save_position` locks the qualifications it names `FOR SHARE` before checking them. The later call sees the earlier one: `unknown qualification` or `a position still requires this qualification`. |
| L3 | Auto-approval applies only to swaps without a counter shift. |
| L4 | Staff paths (`request_shift_claim`, first-come claim, `respond_shift_swap` accept): if the caller's overlap is only with shifts of draft schedules, the refusal is 23514 `you cannot take this shift` (DETAIL `unavailable`); an overlap with one of their published shifts still says `that person already has a shift at that time`. `my_claimable_shifts` still leaves such a shift out (absence only). `decide_time_off` keeps counting every scheduled shift of the person (drafts and other locations included) and keeps its message, which names no location or schedule: an approval must never leave approved time off under an assigned shift, and the decider (an `availability_time_off` admin over the person) learns only that some shift exists on those days. |
| L5 | `position_shifts_missing_qualification(p_position_id) returns integer`: future scheduled shifts of the position whose assignee lacks a requirement on the shift's local date and has no qualification override. `staff_schedule` >= `edit` in the position's scope. Call it after `save_position`. Nothing is refused or unassigned. `save_position` keeps its signature (returns the id). |
| L6 | `update_shift` that changes the time or position closes the shift's open swaps / drops (cancelled) and claims (denied), with events, like an assignee change. A notes-only change closes nothing. |
| L7 | `set_staffing_switches(p_organization_id, p_auto_approve_swaps, p_first_come_open_shifts)`: one UPDATE that merges into `settings.staffing` only (null = keep), so no other key is lost. Same guard as a direct settings update (admin role at organization scope, admin-tier MFA rule), plus the `staffing_config` limit. The app must stop writing the whole `settings` object for this. |
| DST | `apply_shift_template` returns one row per item (new last column `item_id`). `shift_id` null with `refused` = `time_change` (would last over 24 hours across a clock change) or `position_unavailable` (position archived or not at the location): no shift made. |
| G1 | `swap_candidates(p_shift_id) returns table (person_id, display_name)`: only for the shift's current assignee (a member) with `shift_swaps` >= `edit` at the location, on a shift they can see (42501 otherwise). Returns exactly the people `request_shift_swap` accepts as the other person (active members who can work at the location, have `shift_swaps` >= `edit` there and are visible to the caller), the caller excluded, at most 500, by name. It never looks at time off, qualifications or other shifts. `display_name` = preferred name (else first name) + last name, from people rows the caller can already read. |
| G2 | `update_shift`: `p_notes` null keeps the notes; `''` (or only spaces) clears them. Unchanged behaviour, now documented. |
| G3 | `apply_shift_template`: item `day_offset` d lands on local date `schedules.week_start + p_first_day + d` (the schedule's own `week_start`, the organization's first day of the week). `p_first_day` defaults to 0; a week template takes only 0, a day template 0-6. Unchanged behaviour, now documented. |

New private helpers (not granted): `private.assignee_not_member`, `private.precheck_assignee`, `private.lock_schedule_shift_count`, `private.emit_shift_opened`, `private.max_shifts_per_schedule()` (2000), `private.max_shift_opened_per_hour()` (20).

Known limits of Phase 3: losing an assignment or a qualification, or archiving a person, does not unassign their future shifts (the rules apply when someone is put on a shift); availability is not enforced; audit rows of `availability` and `time_off_requests` (dates and status, reason redacted) are readable by `audit_log` viewers, who are not necessarily `availability_time_off` admins (add both tables to `private.audit_hidden_tables()` if that is not acceptable).

### Module switches, forms and checklists (migration `20261208000100_forms_and_checklists`)

**Module switch.** `location_modules` turns a module off at one location (no row = on). `private.person_effective_level` (the one core behind `effective_permission`, `has_permission`, `person_effective_permission` and so every policy) returns `none` for a location-scoped check when the module is off there; platform admins are not affected (they keep `admin`). Org-scope checks (`location_id` null) ignore switches. The core modules `locations_spaces`, `people_roles` and `audit_log` cannot be turned off (CHECK plus RPC). The generator skips locations where `checklists` is off.

**Modules** (seeded staff / manager / admin):

| Module | `view` | `edit` | `admin` |
| --- | --- | --- | --- |
| `forms` (none / view / admin; was view / admin / admin) | Read forms in scope and their drafts | nothing extra | Create, rename, archive forms; save and publish drafts (org-wide forms need org scope) |
| `checklists` (edit / admin / admin) | Assignments and runs at the location; published checklist forms in scope | Also fill in checklists (scheduled or on the spot) | Also create, change and archive assignments |

**RPCs** (security definer, `search_path = ''`, revoked from public and anon, granted to authenticated; each checks sign-in, permission, then input, then the write limit):

| RPC | Who | Notes |
| --- | --- | --- |
| `set_location_module(p_location_id, p_module_key, p_enabled)` | `locations_spaces` = `admin` at the location; turning a module **off** needs it at organization scope (or a platform admin) | Upsert; core modules refused |
| `save_form_template(p_organization_id, p_location_id, p_kind, p_name, p_template_id)` | `forms` = `admin` in scope | Create (null id) or rename; kind and location never change |
| `save_form_draft(p_template_id, p_fields)` | `forms` = `admin` in the form's scope | Creates or replaces the one draft; fields validated by `private.validate_form_fields` |
| `publish_form_draft(p_template_id)` | same | Draft becomes the next published version; frozen after |
| `archive_form_template(p_template_id, p_archived)` | same | Archived forms take no drafts, assignments or runs |
| `save_checklist_assignment(p_organization_id, p_location_id, p_template_id, p_days_of_week, p_due_time, p_window_minutes, p_space_id, p_job_title_id, p_assignment_id)` | `checklists` = `admin` at the location | The form must be a published checklist, org-wide or at that location. A change deletes runs not yet open |
| `archive_checklist_assignment(p_assignment_id, p_archived)` | same | Archiving deletes runs not yet open |
| `submit_checklist_run(p_answers, p_run_id, p_template_id, p_location_id, p_space_id, p_client_submission_id)` | `checklists` >= `edit` at the location | Either a run id (open, between `opens_at` and `due_at + 60 minutes`; after `due_at` it is saved `completed_late`) or a form + location (on the spot, newest published version; `p_client_submission_id` required). Answers validated by `private.validate_form_answers`. A repeat with the same `client_submission_id` returns the first run id and writes nothing |

Worker functions, service_role only (not in `/rpc` for anyone else): `generate_checklist_runs(p_horizon_hours default 24)` (1-168) and `mark_missed_checklist_runs()`. Both return the number of rows written and are safe to run twice. Called by `/api/cron/checklists` (every 15 minutes from Supabase Cron, plus a daily backup run from `vercel.json`): it generates with a 24-hour horizon, then marks missed runs, and still marks missed runs when generating fails.

**Error messages** (SQLSTATE 22023 unless noted; the app shows them as written): `not signed in`, `not allowed` (42501; also for a row in another org or location, so it never confirms the row exists), `unknown module`, `choose on or off`, `this module cannot be turned off`, `invalid kind`, `a name needs 1 to 100 characters`, `a form with that name already exists`, `the kind of a form cannot change`, `the location of a form cannot change`, `this form is archived`, `invalid form fields`, `a form needs at least one field`, `there is no draft to publish`, `that form is not a checklist`, `publish the checklist first`, `this checklist is not published yet`, `invalid days`, `a checklist needs a due time`, `the window is 15 minutes to 24 hours`, `unknown space at this location`, `unknown job title`, `unknown checklist at this location`, `the location of an assignment cannot change`, `this assignment is archived`, `choose a scheduled checklist or a checklist form`, `this checklist is not open yet`, `this checklist is closed`, `this checklist was missed`, `this checklist is already done`, `some answers are not valid`, `that submission id was already used`, `invalid horizon`; since 20261208000200 also `only an organization admin can turn a module off` (42501), `a location holds at most 300 checklist assignments` (23514, DETAIL `too_many_assignments`), `a checklist filled in on the spot needs a submission id`. Write limits: PT429. Triggers: `a published form cannot be changed`, `a submitted or missed checklist cannot be changed` (23514, every role).

**Events** (`checklist.completed`, `checklist.item_failed`; payloads in `docs/DATA_MODEL.md`) carry ids, counts, keys and times only: never answers, labels or form names. `checklist.item_failed` is capped at 20 per run, and both types per location per clock hour (60 item_failed, 200 completed; see the review fixes below). Workflow rules on either type create tasks through the existing handler, one per event and rule (gate test `340_phase4a_gate`).

**Audit.** All five tables are audited; `form_templates.name`, `form_template_versions.fields` and `checklist_runs.answers` are redacted.

**Helpers** (security definer, `search_path = ''`): `private.module_enabled_at`, `private.can_read_form_template`, `private.can_read_form_version` (authenticated and service_role, used by policies); the validators `private.form_fields_problem`, `validate_form_fields`, `form_answers_problem`, `validate_form_answers` are immutable and granted to no API role.

Tests: `310_module_switches`, `320_forms`, `330_checklists`, `340_phase4a_gate` (allow and deny for every table and RPC, org B isolation, write limits, replays), `350_phase4a_review_fixes`.

#### Phase 4a review fixes (20261208000200)

Migration `20261208000200_forms_and_checklists_review_fixes` (000100 is unchanged). Tests: `350_phase4a_review_fixes`; 090, 180, 310, 320, 330 and 340 were adjusted where the behaviour deliberately changed.

| Finding | Fix |
| --- | --- |
| M1 task-engine flood through checklists on the spot | `checklist.item_failed` is capped at 60 and `checklist.completed` at 200 per location per clock hour (`public.consume_rate_limit`, buckets `checklists.item_failed` / `checklists.completed`, key org:location, like `shift.opened`). The run always saves; an event over the cap is not emitted and the run gets `events_capped = true`. The counters are taken in the same block as the write, so a refused write uses none. New write limit `checklist_adhoc`: 30 per 10 minutes per person for checklists on the spot, on top of `checklist_submit`. |
| M2 a location admin could hide a module's data at their location | Only an organization-scope `locations_spaces` admin (or a platform admin) turns a module off: `42501 only an organization admin can turn a module off`. A `locations_spaces` admin at the location may only turn one back on. The admin screen hides the off switch from them. |
| M3 unbounded run generator | At most 300 active assignments per location (`23514 a location holds at most 300 checklist assignments`, DETAIL `too_many_assignments`), counted under a per-location advisory lock when one is created or restored. `generate_checklist_runs` reads assignments in batches of 200 and writes at most 5,000 runs per call; the next call carries on. Archived assignments, forms, locations and spaces (L6) get no runs. |
| L1 duplicate runs after a schedule or time zone change | A change of `locations.timezone` deletes that location's runs that have not opened yet (trigger). `save_checklist_assignment` locks the assignment row `FOR UPDATE` before it reads anything else; the generator locks each batch (`FOR SHARE OF` assignment, location, form `SKIP LOCKED`) before it reads the schedule, so a concurrent save, time zone change or publish is either waited for or skipped until the next call. |
| L2 runs left on an old version | `publish_form_draft` deletes the form's runs that have not opened yet; the generator recreates them on the new version. Runs already open keep the version they opened on. |
| L3 concurrent retries | A retry with the same `client_submission_id` by the same person for the same target returns the existing run id, also when it lost the race on the run lock or on the unique key (`private.checklist_submission_replay`). A checklist on the spot needs a submission id: `22023 a checklist filled in on the spot needs a submission id`. |
| L4 item keys in events | No code change. `item_key` in `checklist.item_failed` payloads is the admin-chosen field key (`^[a-z][a-z0-9_]{0,62}$`). It is shown to workflow rules and stored in the outbox like any id. Admins must not encode sensitive facts (a name, an injury, a medical detail) in a key: put those in labels or answers, which never leave the run and are redacted in the audit log. |
| L5 service_role table reads | service_role has no SELECT on `location_modules`, `form_templates`, `form_template_versions`, `checklist_assignments`, `checklist_runs`. Nothing in `src/` reads them as service_role: `/api/cron/checklists` calls only `generate_checklist_runs` and `mark_missed_checklist_runs` (SECURITY DEFINER). |
| Late submissions (product decision) | A scheduled run can be submitted up to 60 minutes after `due_at` (`private.checklist_late_minutes()`); it is saved with `completed_late = true` and emits `checklist.completed` as usual. `mark_missed_checklist_runs` marks a run missed only after `due_at + 60 minutes`. The window before `due_at` is unchanged. The staff screens show "Late". |

Not testable in one session (pgTAP runs in one transaction): the concurrent paths of L1 and L3. The tests check the locks in the function bodies and the replay helper directly.

### Incidents and accidents (migration `20261209000100_incidents_and_accidents`)

**Modules** (seeded staff / manager / admin):

| Module | `view` | `edit` | `admin` |
| --- | --- | --- | --- |
| `incidents` (edit / admin / admin) | nothing | Report an incident at the location; read your own reports, their people, status changes and reviews, and your own notes; add notes to your own report | Read every incident at the location with all history; move status; add notes |
| `accidents` (edit / edit / admin since 20261209000200; was none / none / admin, then edit / view / admin) | `accident_summaries()` only: time, place, status, `events_capped` | Report an accident; read your own report's facts and people (never the injury details) and its status changes (never a note) | Everything at the location, including the injury details through `get_accident_details` (audited); move status; add notes |

Choices (`incident_lookups`) are readable by every member of the organization and managed by an `incidents` admin at organization scope. Published incident forms are readable with `incidents` or `accidents` >= `edit` in scope (`can_read_form_template` / `can_read_form_version` re-created), so a reporter can fill one in without `forms` access.

**RPCs** (security definer, `search_path = ''`, revoked from public and anon, granted to authenticated; each checks sign-in, permission, replay, the write limit, then input):

| RPC | Who | Notes |
| --- | --- | --- |
| `save_incident_lookup(p_organization_id, p_kind, p_label, p_sort_order, p_lookup_id)` | `incidents` = `admin` at org scope | Create (null id) or relabel; kind never changes; at most 100 per kind |
| `reorder_incident_lookups(p_organization_id, p_kind, p_lookup_ids)` | same | List every active choice of the kind once |
| `archive_incident_lookup(p_lookup_id, p_archived)` | same | Keeps at least one active choice per kind |
| `submit_incident(p_location_id, p_occurred_at, p_incident_type_id, p_severity_id, p_summary, p_client_submission_id, p_space_id, p_activity_id, p_parties, p_form_version_id, p_answers)` | `incidents` >= `edit` at the location | Type and severity required. Up to 20 people. A repeat with the same submission id by the same person for the same kind and location returns the first id and writes nothing |
| `submit_accident(p_location_id, p_occurred_at, p_summary, p_details, p_client_submission_id, p_space_id, p_activity_id, p_severity_id, p_parties, p_form_version_id, p_answers)` | `accidents` >= `edit` at the location | `p_details` (the injury) required and validated key by key; severity optional; no type. Same replay rule |
| `transition_incident(p_incident_id, p_status, p_note)` | the module's `admin` at the location | submitted -> in_review (written as a review), in_review -> resolved, resolved -> archived, resolved -> in_review. Emits `*.reviewed` |
| `add_incident_note(p_incident_id, p_body)` | the module's `admin`, or the reporter of their own **incident** (not accident) with `incidents` >= `edit` | Not on an archived report. No event |
| `accident_summaries(p_location_id, p_since, p_before, p_limit)` | `accidents` >= `view` at the location | Returns `incident_id, location_id, space_id, occurred_at, status, submitted_at`; limit 1-500 |

Worker functions, service_role only: `worker_incident_for_event(p_event_id)` (ids, location name and time zone, space name, time and status; no summary, names or details) and `worker_incident_event_recipients(p_event_id)`: `incident.submitted` -> `incidents` admins at the location minus the reporter; `accident.submitted` -> `accidents` admins minus the reporter; `accident.reviewed` -> `accidents` admins minus the actor; `incident.reviewed` -> nobody (workflow rules handle it). The notification handlers are not wired yet.

**Write limits** (per person): `incident_config` 120 / 10 min, `incident_submit` 20 / 10 min, `accident_submit` 10 / 10 min (on top of `incident_submit`), `incident_review` 120 / 10 min, `incident_note` 60 / 10 min. Event caps per location per clock hour: `incident.submitted` 60, `accident.submitted` 30 (buckets `incidents.incident_submitted` / `incidents.accident_submitted`); the report always saves and `events_capped` records a withheld event.

**Error messages** (SQLSTATE 22023 unless noted; no message ever contains a value from the details): `not signed in`, `not allowed` (42501, also for a row in another org or location), `a report needs a submission id`, `that submission id was already used`, `this location is archived`, `a report needs the time it happened`, `the time it happened is in the future`, `the time it happened is more than a year ago`, `a summary needs 1 to 4000 characters`, `unknown space at this location`, `choose a type`, `unknown incident type`, `choose a severity`, `an accident has no incident type`, `unknown severity`, `unknown activity`, `some people are not valid` (DETAIL names the key), `send a form and its answers together`, `unknown incident form at this location`, `some answers are not valid`, `an accident needs the injury details`, `some injury details are not valid` (DETAIL names the key, never the value), `an incident has no injury details`, `invalid status`, `the note is too long` and `nothing to change` (since 20261209000200 `a note can have at most 2,000 characters` and `the report already has that status`, plus `an accident status change has no note: add a note instead`), `that change is not allowed` (DETAIL from -> to), `a note needs 1 to 2000 characters`, `this report is archived`, `invalid limit`, `invalid time`, `a label needs 1 to 100 characters`, `invalid order`, `the kind of a choice cannot change`, `this choice is archived`, `a choice with that label already exists`, `invalid kind`, `list every active choice once`, `keep at least one choice`, `at most 100 choices of each kind` (23514, DETAIL `too_many_lookups`). Triggers (23514): `a choice of the wrong kind`, `not an incident form of this location`, `an accident needs its injury details`. Write limits: PT429.

**Restricted data.** `incident_sensitive_details` is readable only by an `accidents` admin at the location (and platform admins), and since `20261209000200` only through `get_accident_details`, which records each read in the audit log; the reporter cannot read it back. It never appears in an event, a notification, a worker function result, an error message or the audit log (all columns redacted and the table is audit-hidden). Party names, phones and emails, summaries, answers and notes are redacted in the audit log.

Tests: `360_incidents` (156), `370_accidents_restricted` (102), `380_incident_events` (48: one `incident.submitted` with a rule makes exactly one task, also after a replay; no rule can name `accident.*`; caps; recipients); 000, 010, 020, 040, 050, 070, 090, 100, 180, 190 and 320 adjusted.

#### Phase 4b review fixes (20261209000200)

Migration `20261209000200_incidents_and_accidents_review_fixes` (000100 is unchanged). Tests: `390_phase4b_review_fixes` (84); 000, 010, 020, 040, 050, 070, 090, 180, 360 and 370 were adjusted where the behaviour deliberately changed (370 now gives manager A1 an `accidents` = `view` override to keep testing a view-only reader).

| Finding | Fix |
| --- | --- |
| M1 the reporter of an accident could read the admin's review note | `transition_incident` refuses a note on an accident: `22023 an accident status change has no note: add a note instead`. Admin commentary on an accident goes into note rows (`add_incident_note`), which its reporter never reads. A trigger refuses a body on any status or review row of an accident (23514, every role); rows written before were split into a status row without a body and a note row. The history policy (`private.can_read_incident_history(incident_id, kind, actor, has_body)`) gives the reporter of an accident only status and review rows without a body, so a body never reaches them even if one were stored. The admin screen shows no note box on an accident's status buttons, and the server action refuses one before the database does. |
| M2 one person could use up a location's event cap | Per-person hourly write limits below the caps: `accident_hourly` 3 per hour and `incident_hourly` 6 per hour (PT429), on top of the 10-minute limits, which stay. A replay with the same submission id still answers first. A report saved with `events_capped = true` stays visible: the admin incident and accident lists and the report page say "Alert held back", and `accident_summaries` returns `events_capped` (re-created; its result type changed). |
| M3 managers could not report accidents | The seeded manager default for `accidents` is `edit` (was `view`). A manager reports an accident and reads their own report's facts; never the injury details. The Phase 4b "tier consequence" is gone with it: a manager with people admin now holds the staff role's `accidents` level. |
| L1 summaries | Intended, no change: `accident_summaries` needs only `accidents` >= `view`, so staff and managers at a location see the time, place, status and `events_capped` of every accident there, never who was hurt, the summary or the people. |
| M4 reads of injury details were not audited | `authenticated` has no privilege on `incident_sensitive_details` (no API role has any; the row policy stays as a second line). `public.get_accident_details(p_incident_id)` (SECURITY DEFINER, `search_path = ''`, authenticated only) returns the row to an `accidents` admin at the report's location (aal2, through `has_permission`) or a platform admin, and writes one `audit_log` row per call: `action` `view`, `table_name` `incidents`, `row_id` the report, actor and time, `new_row` `{"kind":"accident","viewed":"incident_sensitive_details"}`; never a value. `audit_log.action` now allows `view`; this function is the only writer of such rows. Everyone else (the reporter, a manager, an incidents admin, another location's accidents admin, another organization, aal1, an incident id, an unknown id, anon, service_role) gets 42501 and nothing is written. The app reads the details only through it, once per page view. |
| L2 audit metadata of accidents | The `audit_log` policy hides the audit rows of `incidents`, `incident_history` and `incident_parties` that belong to an accident (by the row's `kind`, or its report's) from anyone who is not an `accidents` admin at the row's location (platform admins pass), on top of the `audit_log` >= `view` rule; the `view` rows are hidden the same way. The `incident_sensitive_details` audit rows stay hidden from every tenant. Not covered: the audit rows of `outbox_events` are written only for retries and carry an accident event's type, `incident_id` and `location_id`; `audit_log` viewers can see those (Confidential metadata: that an accident happened, no details). |
| L3 input bounds | `reported_to_supervisor_at` must lie between a day before `occurred_at` and now + 5 minutes (`some injury details are not valid`, DETAIL `reported_to_supervisor_at: between a day before it happened and now`). `injured_age` is stored through `numeric`, so 17.0 is accepted as 17; 17.5 is refused (DETAIL `injured_age: a whole number from 0 to 120`). `employee_person_id` may name any non-archived person of the organization (not only staff of the location): the reporter picks the injured employee, and only accidents admins ever read it. |
| L4 status churn | `incident.reviewed` and `accident.reviewed` are capped at 10 per report per clock hour (`consume_rate_limit`, bucket `incidents.reviewed`, key the report). The status change and its history row always save; over the cap there is no event. |
| L6 | A wrong comment in `070_review_fixes` was corrected (the manager's `accidents` level is now the seeded `edit`, no override). |
| Messages | `transition_incident` says `the report already has that status` (was `nothing to change`) and `a note can have at most 2,000 characters` (was `the note is too long`), so `src/lib/db-errors.ts` maps them directly; the per-screen overrides for those two texts were removed. |

### Daily log, headcounts, admin home (migration `20261210000100_daily_log_headcounts_admin_home`)

Built with the 4a and 4b review lessons from the start: required submission ids with same-person same-location replay, per-person write limits below silent per-location / per-space event caps, no service_role SELECT on the new tables, bounded loops, free text redacted in the audit log, no free text in events, distinct error messages, and every level check through `has_permission` / `person_effective_level` (so a module turned off at a location refuses there, for organization admins too; platform admins are not affected).

**Modules** (seeded staff / manager / admin):

| Module | `view` | `edit` | `admin` |
| --- | --- | --- | --- |
| `daily_log` (edit / admin / admin) | Read the log at the location; mark handoffs read; read your own reads | Also write entries and handoffs | Also read everyone's reads at the location; get every handoff notification there; at organization scope, manage categories |
| `headcounts` (edit / admin / admin) | Read counting points and counts at the location | Also enter counts | Also manage counting points; get the over-capacity alert when on shift (or when nobody with admin is on shift) |

Categories (`daily_log_categories`) are readable by every member of the organization.

**RPCs** (security definer, `search_path = ''`, revoked from public and anon, granted to authenticated and service_role (the server key without a user gets `not signed in`); each checks sign-in, permission, replay, the write limit, then input):

| RPC | Who | Notes |
| --- | --- | --- |
| `save_daily_log_category(p_organization_id, p_label, p_sort_order, p_category_id)` | `daily_log` = `admin` at organization scope | Create (null id) or rename; at most 50 per organization |
| `archive_daily_log_category(p_category_id, p_archived)` | same | Keeps at least one active category |
| `post_daily_log_entry(p_location_id, p_category_id, p_body, p_client_submission_id, p_space_id, p_is_handoff, p_corrects_entry_id)` | `daily_log` >= `edit` at the location, with a person there | `business_date` = local date now. A repeat with the same submission id by the same person for the same location returns the first id and writes nothing. A handoff emits `handoff.posted` |
| `mark_handoff_read(p_entry_id)` | `daily_log` >= `view` at the entry's location, with a person there | Handoffs only; once per person (a repeat returns the same id, uses no write limit) |
| `save_headcount_point(p_location_id, p_space_id, p_label, p_times, p_point_id)` | `headcounts` = `admin` at the location | Create or change; a point of another location is refused like an unknown id; the space never changes; at most 100 active per location (per-location advisory lock) |
| `archive_headcount_point(p_point_id, p_archived)` | same | A restore counts against the 100 |
| `record_headcount(p_location_id, p_space_id, p_count, p_client_submission_id, p_counted_at, p_point_id, p_note)` | `headcounts` >= `edit` at the location, with a person there | `p_counted_at` default now, at most 5 minutes ahead and 7 days back. Same replay rule. Over the space's capacity: `headcount.over_capacity` |
| `admin_attention(p_location_id)` | Anyone who reaches the location (`has_permission(..., 'locations_spaces', 'none')`: a member there at the right assurance level, or a platform admin) | STABLE, writes nothing. One row of counts; each is null when the caller lacks its level there: `overdue_tasks` (tasks admin), `uncovered_shifts_48h` (staff_schedule >= edit; open shifts of published schedules starting in the next 48 hours), `missed_checklists_today` and `open_checklists_now` (checklists admin; local date; open = opened and not past the 60-minute late window), `incidents_waiting` (incidents admin; status submitted), `accidents_waiting` (accidents admin only; counts, never details), `pending_time_off` (availability_time_off admin; people assigned at the location, the caller's own excluded), `pending_swaps_and_claims` (shift_swaps admin; drops requested, swaps accepted, claims requested), `handoffs_unread_by_me` (daily_log >= view; last 24 hours, by someone else; null without a person here), `over_capacity_today` (headcounts >= view; local date) |
| `apply_starter_checklists(p_location_id, p_keys)` | `forms` = `admin` at the location | 1-6 distinct keys of `private.starter_checklist_keys()`. Per key not yet applied at the location: a location checklist form with `starter_key` and one DRAFT version of starter fields (pass_fail items, the safety ones with `fail_creates_task`). Idempotent per (location, key), also after a rename or archive. A taken name gets " (starter)" (then a number, at most 10 tries). Returns the ids created by this call (`{}` when none). Nothing is published and no event is emitted |

Worker functions, **service_role only** (each refuses a JWT with a `sub`; each joins only rows of the event's organization; both return person ids and a reason, never text):

| Function | Event | Recipients (`reason`) |
| --- | --- | --- |
| `worker_handoff_recipients(p_event_id)` | `handoff.posted` | Active, non-archived members with `daily_log` >= `view` at the location, the author excluded: people with a scheduled shift of a published schedule at the location starting between now and now + 12 hours (`next_shift`), plus `daily_log` admins there (`daily_log_admin`). One row per person (`next_shift` wins) |
| `worker_over_capacity_recipients(p_event_id)` | `headcount.over_capacity` | Active members on a scheduled shift of a published schedule at the location right now with `headcounts` = `admin` there (`manager_on_shift`); when there is none, every `headcounts` admin at the location (`headcounts_admin`). The person who entered the count is excluded |

Neither event is a workflow trigger (see `docs/DATA_MODEL.md`). The notification handlers are wired (`src/domains/daily-log/worker`, `src/domains/headcounts/worker`): no body, no person's name; since 20261210000200 the titles name the place (see the review fixes below).

**Write limits** (per person): `daily_log_config` 120 / 10 min, `daily_log_post` 60 / 10 min, `handoff_post` 6 / hour (handoffs, on top of `daily_log_post`), `handoff_read` 300 / 10 min (first read only), `headcount_config` 120 / 10 min, `headcount_record` 60 / 10 min, `starter_apply` 10 / hour. Event caps (silent; the row saves with `events_capped = true`): `handoff.posted` 20 per location per clock hour; `headcount.over_capacity` 4 per space per clock hour and (since 20261210000200) 1 per person per clock hour, except that the first alert of a space each hour is never held back by the person cap.

**Error messages** (SQLSTATE 22023 unless noted): `not signed in`, `not allowed` (42501; also for a row of another organization or location, an unknown id, or a caller without a person in the organization), `a label needs 1 to 100 characters`, `invalid order`, `this category is archived`, `a category with that label already exists`, `at most 50 categories` (23514, DETAIL `too_many_categories`), `keep at least one category`, `an entry needs a submission id`, `that submission id was already used`, `this location is archived`, `choose a category`, `unknown category`, `an entry needs 1 to 2000 characters`, `unknown space at this location`, `unknown entry at this location`, `that entry is not a handoff`, `times are 1 to 24 different times of day`, `the space of a counting point cannot change`, `this counting point is archived`, `a counting point with that label already exists`, `a location holds at most 100 counting points` (23514, DETAIL `too_many_points`), `a count needs a submission id`, `a count is a whole number from 0 to 100000`, `invalid time`, `the count time is in the future`, `the count time is more than 7 days ago`, `unknown counting point at this location`, `that counting point belongs to another space`, `a note can have at most 500 characters`, `choose starter checklists from the list`, `a form with that name already exists`. Triggers and checks (23514, every role): `a correction points at an earlier entry of this location`, `form_templates.starter_key cannot be changed`; the append-only tables raise 42501 `<table> is append-only (... blocked)`. Write limits: PT429 `slow down`.

**Data classes.** Daily log entries, reads, counting points and counts are Internal. Entry bodies and count notes are free text that staff may fill with names or details: they are redacted in the audit log, never in an event or a worker result, and the app must not log them. Staff should not write injury or medical details in the daily log; those belong in an accident report.

Tests: `400_daily_log` (120), `410_headcounts` (107), `420_admin_home_and_starters` (66); 000, 020, 050, 090, 100 and 180 adjusted (the Phase 4c rows block in 020 / 050 / 090 / 100, the /rpc and service_role allowlists, the matrix, the write-limit table).

#### Phase 4c review fixes (20261210000200)

Migration `20261210000200_daily_log_headcounts_review_fixes` (000100 is unchanged). Tests: `430_phase4c_review_fixes` (66); 000, 090, 100 and 410 were adjusted where the behaviour deliberately changed (100's `ev_over` now names a real over-capacity count; 410's cap block follows the new per-person cap).

| Finding | Fix |
| --- | --- |
| L1 a few people could hold back the over-capacity alert of a space | `private.max_over_capacity_per_person_per_hour()` is 1 (was 2). The first `headcount.over_capacity` of a space in a clock hour (bucket `headcounts.over_capacity_first`, key the space) is never held back by the person cap: only the space cap of 4 applies to it (it still uses its sender's hourly allowance). Later alerts need the sender's allowance first, then the space's, so a held-back count does not use up the space cap. Holding back a space's alerts now takes four people in one hour, after a real first alert has gone out. A held-back handoff stays in `admin_attention.handoffs_unread_by_me`, and the log screen marks it "Alert held back" for `daily_log` admins. |
| L2 backdated counts raised live alerts | `record_headcount` emits only when `counted_at >= now() - 2 hours` (`private.over_capacity_alert_window()`). An older count above capacity saves with `over_capacity = true`, `events_capped = false` (nothing was held back: it is a late entry, not an alert), no event, and uses none of the alert caps. It still shows as "Over capacity" and counts in `over_capacity_today`. |
| L3 the workers trusted the event | `worker_over_capacity_recipients` answers only for a count with `over_capacity` and not `events_capped`; `worker_handoff_recipients` only for an entry with `is_handoff` and not `events_capped`. An event naming any other row (a forged or replayed event, a held-back row, a count within capacity, an ordinary entry) tells nobody. |
| L4 anyone with `daily_log` edit could correct someone else's entry | `post_daily_log_entry` accepts `p_corrects_entry_id` only from the author of that entry or a `daily_log` admin at the location; everyone else gets 42501 `only the author or a log admin can correct an entry` and nothing is written (checked after `unknown entry at this location`, so the message reveals nothing a `view` reader cannot already read). The log screen shows "Correct this" only to those people, and "Corrected by <name> in a newer entry" beside the original. |
| G1 notification titles could not name the place | `public.worker_place_for_event(p_event_id)` (service_role only; refuses a JWT with a `sub`) returns `location_id`, `location_name`, `space_id`, `space_name` (null when a handoff names no space) of a `handoff.posted` or `headcount.over_capacity` event, joined only within the event's organization; nothing for any other type, a payload key of the wrong kind, or an unknown event. Names only: never an entry body or a note. Titles: "Handoff posted at Lakeside Pool", "Main Gym is over capacity: 120 counted, capacity 100" (clipped to 120 characters; the old generic titles when there is no place). |
| G2 moving a category took several saves | `public.reorder_daily_log_categories(p_organization_id, p_ids)`: `daily_log` = `admin` at organization scope, write limit `daily_log_config`, the categories advisory lock; the list must name every active category of the organization exactly once (`22023 list every active category once`); `sort_order` becomes 10, 20, 30 ... in one statement. The admin screen's "Move up / Move down" call it once. |
| G3 `?location=` from the admin home | `/app/admin/schedule/requests` now honours `?location=`: swaps, drops and claims at that location, and pending time off of the people assigned there (pick lists cap at 200 people). The other pages the admin home links to already did. |

Known gap: a small group can still use up a location's handoff cap (20 per location per hour, 6 per person per hour, so four people). Handoffs over the cap still save, still show on the log screen ("Alert held back" for admins) and still count in `handoffs_unread_by_me` on the admin home; only the notification is held back.

### Facility schedule (migration `20261211000100_facility_schedule`)

Built with the Phase 4 review lessons from the start: required submission ids with same-person same-location replay, per-person write limits, a silent per-location cap on the one alert event, no service_role SELECT on the new tables, bounded loops, contact details redacted in the audit log and kept out of events and worker results, distinct error messages, and every level check through `has_permission` / `person_effective_level` (so `facility_schedule` turned off at a location refuses there, for organization admins too; platform admins are not affected). No custom range type: holds use `tstzrange`.

**Module** (seeded staff / manager / admin = view / admin / admin):

| Module | `view` | `edit` | `admin` |
| --- | --- | --- | --- |
| `facility_schedule` | Read bookings, series and holds at the location; find free spaces | Also create, move and cancel bookings and series | Also booking task templates and coverage rules; book outside opening hours or in a closure (`p_override`, recorded in `hours_override`, audited); read coverage rules, alerts and gaps; the coverage count on the admin home |

Coverage (rules, alerts, `coverage_gaps`) is also readable with `staff_schedule` >= `edit` at the location (`private.can_read_coverage`): the scheduler fills the gaps. `booking_task_templates` are readable by `facility_schedule` admins only.

**RLS.** SELECT policies only: `bookings`, `booking_series`, `booking_space_holds` by `facility_schedule` >= `view` at the row's location; `booking_task_templates` by `facility_schedule` = `admin`; `coverage_rules` and `booking_coverage_alerts` by `private.can_read_coverage`. `public`, `anon`, `authenticated` and `service_role` have every privilege revoked; `authenticated` gets SELECT back. The `spaces` triggers that keep holds right (ADR-0006) run for any writer of `spaces` (tenants write spaces directly through RLS with `locations_spaces` >= `edit`).

**RPCs** (security definer, `search_path = ''`, revoked from public and anon, granted to authenticated and service_role (the server key without a user gets `not signed in`); each checks sign-in, permission, replay, the write limit, then input):

| RPC | Who | Notes |
| --- | --- | --- |
| `create_booking(p_location_id, p_space_id, p_title, p_kind, p_start_at, p_end_at, p_client_submission_id, p_setup_minutes, p_cleanup_minutes, p_contact_name, p_contact_note, p_override)` | `facility_schedule` >= `edit` at the location, with a person there; `p_override` needs `admin` | An active space of the location. Holds the space and its active children; a clash raises 23P01 in plain words naming the space the other booking booked and its local time ("Gym is already booked Fri Dec 11, 6:00 PM to 7:00 PM", plus "(held ... with setup and cleanup)" when it has buffers). Closed or outside hours: 23514 unless overridden. Must end in the future and start at most 2 years ahead. The same person sending the same submission id again for the same location gets the first id back and nothing is written; another location: `that submission id was already used`. Emits `booking.confirmed` |
| `update_booking(p_booking_id, p_space_id, p_title, p_start_at, p_end_at, p_setup_minutes, p_cleanup_minutes, p_contact_name, p_contact_note, p_override)` | `facility_schedule` >= `edit` at the booking's location | Full replace (send every field; a null contact clears it); the kind never changes. Only a confirmed booking that has not ended. Holds are rewritten when the space, time or a buffer changes (a clash leaves the booking as it was); hours and closures are checked again when the space or time changes. Emits `booking.rescheduled` only when the space or time changes |
| `cancel_booking(p_booking_id)` | same | Only a confirmed booking that has not ended. Holds go inactive at once. Emits `booking.cancelled` |
| `create_booking_series(p_location_id, p_space_id, p_title, p_kind, p_days_of_week, p_start_time, p_duration_minutes, p_starts_on, p_ends_on, p_client_submission_id, p_setup_minutes, p_cleanup_minutes, p_contact_name, p_contact_note, p_skip_conflicts, p_override)` | as `create_booking` | ISO days (1 = Monday), local start time, from today on, at most 52 weeks and 400 bookings, all in one transaction. Returns `(series_id, booking_count, clash_dates, closed_dates)`. Default all or nothing: any clash (`clash_dates`) or closed / out-of-hours date (`closed_dates`) writes nothing and returns `series_id` null. `p_skip_conflicts`: those dates are skipped (and stored on the series), the rest written; with no date left, nothing is written. An occurrence today whose time has passed is left out silently. A retry with the same submission id returns the first answer. One `booking.confirmed` per booking |
| `cancel_booking_series(p_series_id, p_from)` | `facility_schedule` >= `edit` at the series' location | Cancels its confirmed bookings that have not ended, from local date `p_from` on; returns how many. One `booking.cancelled` each |
| `find_free_spaces(p_location_id, p_start, p_end, p_setup_minutes, p_cleanup_minutes)` | `facility_schedule` >= `view` at the location | Reads only. Active spaces whose holds (the space and its active children) are free over the held range and that are open then |
| `save_booking_task_template(p_location_id, p_booking_kind, p_task_template_id, p_anchor, p_offset_minutes, p_booking_task_template_id)` | `facility_schedule` = `admin` at the location | Create (null id) or change anchor and offset; a row of another location is refused like an unknown id; kind and task template never change. The task template must be active, of the organization, org-wide or at this location, and readable by the caller (`private.can_read_task_template`: tasks admin), else `unknown task template`. At most 5 active per location and kind |
| `archive_booking_task_template(p_booking_task_template_id, p_archived)` | same | A restore counts against the 5 and needs the task template still active |
| `save_coverage_rule(p_location_id, p_position_id, p_min_staff, p_booking_kind, p_space_id, p_space_kind_id, p_rule_id)` | `facility_schedule` = `admin` at the location | Create or change; position active and org-wide or at this location; a space or a kind of space, not both; at most 100 active per location |
| `archive_coverage_rule(p_rule_id, p_archived)` | same | A restore counts against the 100 |
| `coverage_gaps(p_location_id, p_from, p_to)` | `facility_schedule` = `admin` or `staff_schedule` >= `edit` at the location | Reads only; at most 31 days. One row per confirmed booking overlapping the window and position short of its requirement: ids, kind, times, `required`, `scheduled` (no title, no contact) |
| `admin_attention(p_location_id)` (changed) | as in 20261210000100 | New last column `coverage_gaps_48h`: (booking, position) gaps of confirmed bookings starting in the next 48 hours; null unless `facility_schedule` = `admin`. Every other column, null rule and refusal is unchanged |

Worker functions, **service_role only** (each refuses a JWT with a `sub`; each reads only rows of the event's organization; each is safe to run twice):

| Function | Does |
| --- | --- |
| `create_booking_tasks(p_event_id)` | For a `booking.confirmed` event that is the booking's recorded `confirmed_event_id`, while the booking is confirmed: one task per active booking task template of the location and kind (`on conflict (source_event_id, task_template_id) do nothing`), with a `created` history row and `task.created`. Returns the number of the booking's template tasks |
| `move_booking_tasks(p_event_id)` | For `booking.rescheduled`: the open tasks keyed on the booking's `confirmed_event_id` are due again (template anchor and offset; a workflow-rule task at the new start plus its template's offset) at the booked space. Reads the booking as it is now |
| `cancel_booking_tasks(p_event_id)` | For `booking.cancelled` of a cancelled booking: cancels those open and in-progress tasks, each with a `cancelled` history row by the system |
| `emit_coverage_gap_events(p_within default 48 hours, p_limit default 500)` | The `/api/cron/coverage` sweep: clears alerts whose gap is gone, then emits `booking.coverage_gap` once per booking and position with no open alert, at most 30 per location per clock hour (a gap over the cap is not recorded, so a later run announces it), round-robin by organization. Window 1 minute to 14 days, limit 1 to 5000 |
| `worker_booking_for_event(p_event_id)` | The booking a `booking.*` event is about: ids, location and space names, time zone, title, kind, times, status, series. Never the contact name or note |
| `worker_coverage_gap_recipients(p_event_id)` | For a `booking.coverage_gap` whose alert is still open: active, non-archived members with `staff_schedule` >= `edit` at the location (`scheduler`), then `facility_schedule` admins there (`facility_admin`); one row per person. Nothing for a covered, moved or cancelled booking or another event type |

**Write limits** (per person, PT429): `booking_edit` 120 / 10 min (create, update, cancel), `booking_series` 10 / hour (create and cancel a series), `facility_config` 120 / 10 min (booking task templates, coverage rules). The `booking.*` events of bookings are not capped (a held-back `booking.confirmed` would be a booking without its tasks); `booking.coverage_gap` is capped silently at 30 per location per clock hour.

**Error messages** (SQLSTATE 22023 unless noted): `not signed in`, `not allowed` (42501; also for a row of another organization or location, an unknown id, or a caller without a person in the organization), `only a facility schedule admin can book outside opening hours` (42501), `a booking needs a submission id`, `a series needs a submission id`, `that submission id was already used`, `this location is archived`, `unknown space at this location`, `a title needs 1 to 200 characters`, `choose a kind of booking`, `invalid time`, `a booking ends after it starts`, `a booking lasts at most 24 hours`, `a booking must end in the future`, `a booking starts at most 2 years ahead`, `setup and cleanup are 0 to 240 minutes`, `a contact name has at most 200 characters`, `a contact note has at most 500 characters`, `do not enter card or account numbers`, `this booking is cancelled`, `this booking is already cancelled`, `a booking that has ended cannot change`, `a booking that has ended cannot be cancelled`, `choose days of the week`, `choose a start time`, `a booking lasts 1 to 1440 minutes`, `invalid date`, `a series starts today or later`, `a series ends on or after its first day`, `a series spans at most 52 weeks`, `no dates match those days`, `a series holds at most 400 bookings`, `choose a date`, `choose before the start or after the end`, `the offset is 0 to 1440 minutes`, `the kind and the task template cannot change`, `this booking task is archived`, `unknown task template`, `that task template is archived`, `that task is already made for this kind of booking`, `at most 5 tasks per kind of booking` (23514, DETAIL `too_many_booking_tasks`), `the minimum is 1 to 20 people`, `choose a space or a kind of space, not both`, `unknown position`, `unknown kind of space`, `this coverage rule is archived`, `a rule like that already exists`, `a location holds at most 100 coverage rules` (23514, DETAIL `too_many_coverage_rules`), `look at most 31 days at a time`, `invalid window`, `invalid limit`. Clashes: 23P01 `<space> is already booked <time>` (see `create_booking`); a restored child space whose bookings clash: 23P01 `<space> has bookings at the same time as bookings of the whole space`. Hours: 23514 `<space> is closed at that time` (DETAIL `closed`), `that time is outside the opening hours of <space>` (DETAIL `outside_hours`). Moving a space: 23514 `a space with future bookings cannot move to or from a parent space` (DETAIL `space_has_bookings`). The app maps 23P01 and 23514 to the message as written.

**Data classes.** Bookings, series, holds, booking task templates, coverage rules and alerts are Internal. `contact_name` and `contact_note` are personal free text: not selectable by `authenticated` (read only through `booking_contact`, `facility_schedule` edit, since 20261211000200), redacted in the audit log, never in an event, a worker result or `coverage_gaps`, and the app must not log them; a run of 13 or more digits is refused so no card or account number is stored.

Tests: `440_bookings` (117), `450_phase5a_gate` (78: the plan's gate tests), `460_facility_config_coverage` (112); 000, 020, 050, 090, 100, 180, 300 and 420 adjusted (the Phase 5a rows block in 020 / 050 / 090 / 100, the location-pairing, /rpc and service_role allowlists, the matrix, the write-limit table, the sixth job, the admin_attention column).

#### Phase 5a review fixes (20261211000200)

Migration `20261211000200_facility_schedule_review_fixes` (000100 is unchanged). Tests: `470_phase5a_review_fixes` (95); 000, 090 and 180 gained the new RPC and write limit; 440 and 450 read the new `dst_dates` column; 460 archives Court B with the new trigger off (it stands for a space archived before this migration); 120 and 170 give their stand-in `booking.confirmed` events a real confirmed booking (`pg_temp.back_with_booking`), since a rule on `booking.confirmed` now needs one.

| Finding | Fix |
| --- | --- |
| M1 archiving a space left its future bookings live, and its parent could then be booked over them | Trigger `spaces_booking_archive` (BEFORE UPDATE OF `archived_at`, `private.tg_spaces_booking_archive`): archiving a space that holds a future active booking (its own, or as a child of a booked parent: both are holds on it) is refused with 23514 `<space> has future bookings. Cancel or move its future bookings first.` (DETAIL `space_has_bookings`, shown as written). It takes the per-space advisory locks of the space and its old and new parent in uuid order, so a booking made at the same moment is either seen or sees the space archived. `update_booking` refuses a booking whose current space is archived (a booking from before this migration): 22023 `the space of this booking is archived: cancel the booking, or restore the space first`; `cancel_booking` still works. |
| M2 a workflow-rule task on `booking.confirmed` could be made after the booking was cancelled or moved | `create_task_from_event` (same signature, still service_role only): for a `booking.confirmed` event about a booking (`entity_table = 'bookings'`), nothing is made (null) unless the booking, read FOR SHARE, is still confirmed and its `confirmed_event_id` is this event; the due time is anchored on the booking's start as it is now and the task is at its space as it is now (not the event's payload). FOR SHARE makes a cancel or a move wait for the task, so its `booking.cancelled` / `booking.rescheduled` sees it. Every other event type works as before (payload `anchor_at` and `space_id`); a retry still returns the task the event already made. |
| L1 every `facility_schedule` viewer could read booking contacts | `authenticated` loses SELECT on `contact_name` and `contact_note` of `bookings` and `booking_series` (table SELECT revoked, every other column granted back, as for the `shifts` override columns); `select *` on those tables is refused. `public.booking_contact(p_booking_id)` returns `(contact_name, contact_note)` for `facility_schedule` >= `edit` at the booking's location, 42501 `not allowed` for anyone else, another organization or an unknown id. The booking page calls it only for editors and shows the contact and the edit form only to them (without the contact the full-replace form is not shown). |
| L2 setup and cleanup were never checked against closures; a buffer-only edit skipped the checks | Decision: a closure is checked against the whole held range (setup start to cleanup end); opening hours against the booked time only, because staff may set up before opening and clean up after closing. A closure that touches only the buffers: 23514 `<space> is closed during the setup or cleanup time` (DETAIL `closed`); `p_override` covers it like any closure. `update_booking` checks again whenever the space, start, end, setup or cleanup changes. `find_free_spaces` and the series (its `closed_dates`) use the same rule. `private.booking_time_refusal` and `private.check_booking_time` now take the buffers (the old versions are dropped). |
| L3 `update_booking` could deadlock | Before rewriting holds it takes the advisory locks of the old and the new space in uuid order (as `tg_spaces_booking_move`); `place_booking_holds` then takes the new one again (re-entrant). |
| L4 a weekly booking shifted start times on clock-change days | `private.local_time_status(local timestamp, zone)` says `ok`, `missing` (spring forward) or `ambiguous` (fall back). `create_booking_series` leaves those dates out and returns them in a new last column `dst_dates` (kept as `booking_series.skipped_dst_dates`, so a retry answers the same). They never block all-or-nothing mode; with no other date left, nothing is written. The weekly booking screen lists them: "Clock change, book these by hand: ...". The function was dropped and created again for the new column, with the same grants. |
| L5 no cap on booking volume | Write limit `booking_volume` 1,000 per person per hour counts booked occurrences: 1 per `create_booking`, one per booking a `create_booking_series` writes (`private.enforce_write_volume`, the same counters as the other limits). Over it: PT429 and nothing is written (a refused series writes no booking). A 52-week weekly series (52 bookings, or up to 364 on every day) fits; `booking_series` (10 per hour) and `booking_edit` (120 per 10 minutes) still apply. |

### Equipment and maintenance (migration `20261212000100_equipment_and_maintenance`)

Built (Phase 5b): the database (`20261212000100`, review fixes `20261212000200` below), domain `src/domains/maintenance` (services, drain handlers), the screens and `/api/cron/maintenance` (the preventive sweep, then the recovery of held-back checklist work orders). Built with the Phase 4 and 5a review lessons from the start: a required submission id with same-person same-location replay on problem reports, per-person write limits, silent per-location caps on the alert events, no service_role SELECT on the new tables, bounded loops, free text redacted in the audit log and kept out of events and worker results, and every level check through `has_permission` / `person_effective_level` (so `equipment` or `maintenance` turned off at a location refuses there, for organization admins too).

**Modules** (seeded staff / manager / admin):

| Module | Defaults | `view` | `edit` | `admin` |
| --- | --- | --- | --- | --- |
| `equipment` | view / admin / admin | Read the assets at the location (categories: every member of the organization) | (no more than view) | Add, change, mark out of service / in service / retired, archive and restore assets at the location; asset categories need `admin` at organization scope |
| `maintenance` | edit / admin / admin | Nothing | Report a problem and read your own requests (with the decline reason); read the work orders you own and their history, and add notes, parts used and a status (open / in progress / on hold / done) to them | Read every request, work order, history row and plan at the location; decline, accept (open a work order), create, change, assign and cancel work orders; preventive plans; the two maintenance counts on the admin home |

**One owner.** A work order has at most one owner, `assigned_person_id`. Every RPC that sets it (and the preventive sweep, for a plan's default owner) requires `private.valid_work_order_assignee`: a non-archived person of the organization who is an active member (`private.person_is_active_member`: an enabled account, a live role) with `maintenance` >= `edit` at the work order's location; otherwise 22023 `that person cannot take work orders at this location` (DETAIL `invalid_assignee`). Losing that later does not unassign them (as for shifts), but they stop reading the work order (RLS needs `maintenance` >= `edit`) and get no more notifications for it.

**RLS.** SELECT policies only: `asset_categories` by membership of the organization; `assets` by `equipment` >= `view` at the location; `maintenance_requests` by `maintenance` = `admin` at the location, or your own (`reported_by_person_id` among your people) with `maintenance` >= `edit`; `work_orders` by `maintenance` = `admin`, or the current owner with `maintenance` >= `edit`; `work_order_updates` by `maintenance` = `admin`, or `edit` and owner of the parent work order; `maintenance_plans` by `maintenance` = `admin`. `public`, `anon`, `authenticated` and `service_role` have every privilege revoked; `authenticated` gets SELECT back. A reporter does not read the work order made from their request (they see the request accepted, and get `work_order.completed`'s notification).

**RPCs** (security definer, `search_path = ''`, revoked from public and anon, granted to authenticated and service_role (the server key without a user gets `not signed in`); each checks sign-in, permission, replay, the write limit, then input):

| RPC | Who | Notes |
| --- | --- | --- |
| `save_asset_category(p_organization_id, p_label, p_sort_order, p_category_id)` | `equipment` = `admin` at organization scope | Create (key from the label) or rename / move; labels unique per organization among active ones, case-insensitive; at most 50 (23514, DETAIL `too_many_categories`) |
| `archive_asset_category(p_category_id, p_archived)` | same | Assets keep their category; the last active category stays (`keep at least one category`) |
| `save_asset(p_location_id, p_category_id, p_name, p_space_id, p_tag, p_make, p_model, p_serial, p_installed_on, p_asset_id)` | `equipment` = `admin` at the location | Create or full replace (a null clears an optional field); the location never changes (an asset of another location is refused like an unknown id). Active category of the organization (a changed asset may keep an archived one it has), active space of the location, tag unique among the organization's active assets (`an asset with that tag already exists`; accepted in review 20261212000200 (L5): an equipment admin at one location learns that a tag is in use elsewhere in the organization, which is by design: tags are Internal and unique per organization so a tag names one asset), install date at most a year ahead. At most 5,000 per location (23514, DETAIL `too_many_assets`) |
| `set_asset_status(p_asset_id, p_status, p_reason)` | same | in_service / out_of_service (reason 1-500 required) / retired; not on an archived asset. Emits `asset.out_of_service` when it goes out of service, `asset.back_in_service` from out of service to in service; nothing when nothing changes |
| `archive_asset(p_asset_id, p_archived)` | same | Its requests, work orders and plans stay (the sweep skips its plans); a restore needs its tag still free |
| `report_maintenance_problem(p_location_id, p_summary, p_client_submission_id, p_urgency, p_space_id, p_asset_id)` | `maintenance` >= `edit` at the location, with a person there | Summary 1-2000; urgency low / normal / urgent; optional active space and asset (not archived or retired) of the location (the asset's space when no space is given). Required submission id: the same person sending it again for the same location gets the first id back and nothing is written (also over the write limit); another location: `that submission id was already used`. An urgent request emits `maintenance.requested`, at most 30 per location per clock hour (over that it saves with `events_capped`); since 20261212000200 a low or normal one emits nothing, spends none of the cap and is never `events_capped` |
| `decline_maintenance_request(p_request_id, p_reason)` | `maintenance` = `admin` at the request's location | A new request only (`this request was already handled`); reason 1-500, read by the reporter |
| `create_work_order_from_request(p_request_id, p_title, p_priority, p_due_on, p_assigned_person_id, p_description)` | same | How an admin accepts a new request: one work order (source `request`, `unique (source_request_id)`) with the request's location, space and asset (unless archived or retired since), the admin's title (the summary is never copied), priority default = the urgency. The request becomes `accepted` with `work_order_id` |
| `create_work_order(p_location_id, p_title, p_priority, p_description, p_asset_id, p_space_id, p_due_on, p_assigned_person_id)` | `maintenance` = `admin` at the location | Source `manual` |
| `update_work_order(p_work_order_id, p_title, p_description, p_priority, p_due_on, p_assigned_person_id, p_status)` | same | Full replace; status open / in_progress / on_hold / done (cancel with `cancel_work_order`); not on a cancelled work order. A new owner gets `work_order.assigned`; owner and status changes go into the history |
| `add_work_order_update(p_work_order_id, p_note, p_status, p_parts_used, p_client_submission_id)` (the id since 20261212000200) | the owner with `maintenance` >= `edit` at the location, or a `maintenance` admin there | Note 1-2000, status open / in_progress / on_hold / done, parts used 1-500; at least one, and a status that changes; not on a cancelled work order. Ownership is checked again under the row lock. `done` sets `completed_at` / `completed_by_person_id` and, the first time only, emits `work_order.completed`; leaving `done` clears them. Returns the history row's id. Optional submission id (the app always sends one): the same person sending it again for the same work order gets the first row's id back and nothing is written (also over the write limit, or after a cancel); for another work order `that submission id was already used`; unique per author. Without one, a retried call adds a second note |
| `cancel_work_order(p_work_order_id, p_note)` | `maintenance` = `admin` at the location | Not a done or cancelled one; final. A request it came from stays accepted |
| `save_maintenance_plan(p_asset_id, p_title, p_interval_count, p_interval_unit, p_next_due_on, p_default_assignee_person_id, p_priority, p_plan_id)` | `maintenance` = `admin` at the asset's location | Create or full replace; an active asset (not archived or retired) that never changes; every 1-365 days / weeks / months; next due at most a year back and 5 years ahead (the location's date); a default owner checked like an owner; at most 500 active per location (23514, DETAIL `too_many_plans`) |
| `archive_maintenance_plan(p_plan_id, p_archived)` | same | A restore counts against the 500 and needs its asset active |
| `booking_space_warnings(p_location_id, p_space_id, p_start, p_end)` | `facility_schedule` >= `view` at the location (equipment view not needed for the warning) | Reads only: out-of-service, non-archived assets in the space, its parent or its active children (asset and space names, the reason, since when); at most 200 rows. A warning only: booking holds are unchanged. Since 20261212000200: no rows while `equipment` is off at the location, and the reason only for `equipment` >= `view` there (null otherwise) |
| `admin_attention(p_location_id)` (changed) | as in 20261211000100 | Two new last columns: `open_urgent_requests` (new urgent requests) and `overdue_work_orders` (open, in progress or on hold, due before the location's today); both null unless `maintenance` = `admin`. Every other column, null rule and refusal is unchanged |

Worker functions, **service_role only** (each refuses a JWT with a `sub`; each reads only rows of the event's organization; each is safe to run twice):

| Function | Does |
| --- | --- |
| `create_work_order_from_checklist_event(p_event_id)` | For `checklist.item_failed_maintenance`: exactly one work order per (run, item) (unique pair, `on conflict do nothing`), titled with the field's label, only while the run is completed with the item failed, the field still flagged and `maintenance` on at the location. Returns the work order's id (new or existing) or null |
| `open_preventive_work_orders(p_limit default 500)` | The `/api/cron/maintenance` sweep (`docs/DATA_MODEL.md`, "Preventive sweep"). Returns the number opened |
| `open_missed_checklist_work_orders(p_limit default 200)` (20261212000200) | Run by `/api/cron/maintenance` after the sweep: the missing work order of every flagged failed item of a completed `events_capped` run of the last 48 hours (maintenance on, location active), at most `p_limit` (1-5000) per call, idempotent through the unique (run, item) pair (`docs/DATA_MODEL.md`, "Recovery of held-back items"). Returns the number opened |
| `worker_maintenance_request_for_event(p_event_id)` | The request a `maintenance.requested` event is about: location, space and asset names, time zone, urgency, status. Never the summary or the reporter |
| `worker_maintenance_request_recipients(p_event_id)` | For an urgent request that is still new: the `maintenance` admins at the location (`maintenance_admin`; active members), the reporter excluded |
| `worker_work_order_for_event(p_event_id)` | The work order of a `work_order.*` event: title, priority, status, due date, source, location, space and asset names. Never a description, a note or a person's name |
| `worker_work_order_recipients(p_event_id)` | `work_order.assigned`: the owner named in the event (`assignee`), while they still own it, it is not done or cancelled, and they may still take work orders there. `work_order.completed`: the reporter of the request it came from (`requester`), while it is still done, unless they completed it themselves or are no longer an active member with `maintenance` >= `edit` there |

**Write limits** (per person, PT429): `equipment_config` 120 / 10 min (categories and assets), `maintenance_report` 10 / hour (below the location cap of 30), `maintenance_triage` 120 / 10 min (decline, accept, create, update, cancel), `work_order_update` 60 / 10 min, `maintenance_config` 120 / 10 min (plans). Silent caps: `maintenance.requested` 30 per location per clock hour (urgent requests only, since 20261212000200); `checklist.item_failed_maintenance` 20 per run, 15 per person per clock hour (since 20261212000200, counted first) and 60 per location per clock hour, with what a cap held back opened later by `open_missed_checklist_work_orders`; `work_order.completed` once per work order.

**Failed checklist items.** A `pass_fail` field may carry `fail_creates_work_order` (and an `asset_id`, checked at save and publish to be an active asset of the form's location; a form for every location names no asset since 20261212000200; checklists only). `submit_checklist_run` keeps all its behaviour and adds the `checklist.item_failed_maintenance` events; the work order comes from the event, never inline. None of the Phase 5b events is a workflow trigger, so a rule cannot turn them into tasks.

**The wall.** Incidents and accidents never create, link to or show maintenance requests or work orders. No column or foreign key links the incident tables (`incidents`, `incident_parties`, `incident_sensitive_details`, `incident_history`, `incident_lookups`) and the maintenance tables in either direction, and no incident function mentions them. `490_maintenance_requests_work_orders` checks the catalog: no FK path either way, no column naming the other side, no function of either domain mentioning the other.

**Error messages** (SQLSTATE 22023 unless noted): `not signed in`, `not allowed` (42501; also for a row of another organization or location, an unknown id, or a caller without a person there), `a label needs 1 to 100 characters`, `invalid order`, `this category is archived`, `a category with that label already exists`, `at most 50 categories` (23514), `keep at least one category`, `this location is archived`, `a name needs 1 to 200 characters`, `a tag has at most 50 characters`, `make, model and serial have at most 100 characters each`, `invalid install date`, `unknown category`, `unknown space at this location`, `unknown asset at this location`, `this asset is archived`, `an asset with that tag already exists`, `a location holds at most 5000 assets` (23514), `choose in service, out of service or retired`, `say why it is out of service (1 to 500 characters)`, `a reason is only for out of service`, `a report needs a submission id`, `that submission id was already used`, `describe the problem in 1 to 2000 characters`, `choose low, normal or urgent`, `this request was already handled`, `say why (1 to 500 characters)`, `a title needs 1 to 200 characters`, `a description has at most 2000 characters`, `choose a priority`, `invalid date`, `that person cannot take work orders at this location` (DETAIL `invalid_assignee`), `choose open, in progress, on hold or done`, `this work order is cancelled`, `this work order is already cancelled`, `this work order is done`, `a note has at most 2000 characters`, `parts used has at most 500 characters`, `add a note, a status or the parts used`, `this asset is archived or retired`, `the asset of a plan cannot change`, `repeat every 1 to 365`, `choose days, weeks or months`, `the next due date is at most a year back and 5 years ahead`, `this plan is archived`, `a location holds at most 500 maintenance plans` (23514), `invalid time`, `invalid limit`. Form fields: `invalid form fields` with DETAIL `field N: fail_creates_work_order is only for pass_fail fields (true or false)`, `field N: asset_id goes with fail_creates_work_order and is an asset id`, `field N: only a checklist can open work orders`, `field N: unknown asset`, `field N: a form for every location cannot name an asset` (20261212000200).

**Data classes.** Assets, categories, plans and work order titles are Internal. Request summaries, decline reasons, work order descriptions, notes and parts used are staff free text, and out-of-service reasons are admin free text (since 20261212000200) (Internal, may name people): redacted in the audit log, never in an event or a worker result, and the app must not log them. An out-of-service reason is read only by people with `equipment` >= `view` at the asset's location (the assets policy, and `booking_space_warnings` since 20261212000200). A work order's title goes to its owner's notification, never to the reporter's.

Tests: `480_equipment_assets` (67), `490_maintenance_requests_work_orders` (126: requests, triage, owners, updates, workers, admin_attention, the wall, audit redaction), `500_phase5b_gate` (83: the plan's gate tests: one work order per flagged failed item even with the handler or the worker run twice, none without the flag, one task and one work order for both flags, the caps, the form field rules, plans and the idempotent sweep); 000, 020, 050, 090, 100, 180, 300 and 420 adjusted (the Phase 5b rows block in 020 / 050 / 090 / 100, the /rpc and service_role allowlists, the matrix, the write-limit table, the seventh job, the two admin_attention columns).

#### Phase 5b review fixes (20261212000200)

Migration `20261212000200_equipment_and_maintenance_review_fixes` (000100 is unchanged). Tests: `510_phase5b_review_fixes` (91); 000 and 100 gained the new service_role function; 490 (an urgent request for the cap test, no event for a normal one, the out-of-service reason in the redaction list) and 500 (an organization-wide checklist cannot name an asset; a flood of failed items stops at the person's 15) follow the new rules.

| Finding | Fix |
| --- | --- |
| M1 `assets.out_of_service_reason` is admin free text, and every facility schedule viewer read it | Redacted in the audit log (`private.enable_audit('public.assets', 'id', array['out_of_service_reason'])`). `booking_space_warnings` (same signature and columns) returns no rows while `equipment` is off at the location, and the reason only to a caller with `equipment` >= `view` there (null otherwise; asset and space names stay: the warning is the point). The booking screens show "Out of service: <asset>" without a reason then. Data classes: the reason is free text. |
| M2 one person could use up the per-location caps and silently suppress work orders and urgent alerts | `checklist.item_failed_maintenance`: a per-person cap of 15 per clock hour (bucket `checklists.item_failed_maintenance.person`, `private.max_checklist_work_orders_per_person_hour()`), counted before the location's 60, so a held-back item spends none of the location's. What any cap held back is recoverable: `open_missed_checklist_work_orders` (service_role, called by the hourly `/api/cron/maintenance` after the preventive sweep) opens the missing work orders of completed `events_capped` runs of the last 48 hours, bounded and idempotent; both it and the event handler use `private.open_checklist_work_order`. `maintenance.requested`: only an urgent request spends the location cap and emits the event (nobody is told about the others); a low or normal one emits nothing and is never `events_capped`; the per-person write limit `maintenance_report` is unchanged. `admin_attention.open_urgent_requests` already counted from the table (capped or not): unchanged, proven in 510. |
| L1 a retried `add_work_order_update` added a second note | New last parameter `p_client_submission_id` (optional; dropped and created again, same grants), column `work_order_updates.client_submission_id` with `unique (author_person_id, client_submission_id)` and CHECK `work_order_updates_submission_only_update`. Replay as for problem reports: the same person and id on the same work order returns the first row's id and writes nothing (before the write limit and the cancelled check); on another work order `that submission id was already used`; a concurrent retry that loses the unique race is answered the same (its writes undone). The work order pages render a fresh server-side id in the note form (FillForm keyed on it, so a saved form starts empty); the zod schema requires it. |
| L2 monthly plans drifted after a short month (Jan 31 -> Feb 28 -> Mar 28) | `maintenance_plans.anchor_on` (NOT NULL, backfilled from `next_due_on`; a direct insert without it takes `next_due_on`): set when a plan is made or its next due date, count or unit changes, kept otherwise (a rename does not move the series). The sweep moves `next_due_on` with `private.plan_due_after(anchor, count, unit, after)`: anchor + k intervals, months clamped to the month's length (Jan 31 -> Feb 28 -> Mar 31 -> Apr 30), bounded loop. `private.next_plan_due` is dropped. |
| L3 the reporter's `work_order.completed` notification carried the work order's title (an admin wrote it for the team) | The handler titles it "Your problem report was fixed (<location>)": the place only. The owner's `work_order.assigned` keeps the title. |
| L4 an organization-wide checklist could name an asset (at one location) on a work order field | `private.form_work_order_problem` refuses any `asset_id` on a form with no location (`field N: a form for every location cannot name an asset`, at save and publish; the app maps it to "A form for every location cannot name an asset. Save it again without one."). The form builder offers no asset picker there and no hidden field, and the save action drops an asset id that came back from an older draft instead of sending it. |
| L5 `save_asset` tells an equipment admin that a tag is used elsewhere in the organization | Accepted: tags are Internal and unique per organization by design (one tag, one asset); the message names no asset or location. No change. |
| L6 stale docs | This section, the first paragraph of "Equipment and maintenance", `docs/DATA_MODEL.md` (`anchor_on`, `client_submission_id`, the recovery) and the open item in `CLAUDE.md` about the seventh job. |

### Time clock (migration `20261213000100_time_clock`)

Built (Phase 5c): the database, domain `src/domains/time-clock` (services, drain handlers), the screens and `/api/cron/time-clock` (the no-show and missed clock-out sweep). Built with the Phase 4 and 5 review lessons from the start: a required submission id with same-person replay on clock in and clock out, per-person write limits, silent per-location caps on the sweep's events, no service_role SELECT on the new tables, bounded loops, the fix reason redacted in the audit log and kept out of events and worker results, and every level check through `has_permission` / `person_effective_level` (so `time_clock` turned off at a location refuses there, for organization admins too). App punches use server time only; the phone's clock is never asked for. No GPS or location check in the pilot.

**Module** (seeded staff / manager / admin):

| Module | Defaults | `view` | `edit` | `admin` |
| --- | --- | --- | --- | --- |
| `time_clock` | edit / admin / admin | Read your own punches and their fix history at the location | Also clock yourself in and out at the location | Read every punch, fix and no-show at the location; the day view with flags; fix a punch and add a missed punch (never your own); the two time clock counts on the admin home |

**RLS.** SELECT policies only: `time_punches` by `time_clock` = `admin` at the location, or your own punch (`person_id` among your people) with `time_clock` >= `view`; `time_punch_edits` by `admin`, or `view` and the punch is your own (staff can read why their punch was changed); `time_clock_no_shows` by `admin` only. `public`, `anon`, `authenticated` and `service_role` have every privilege revoked; `authenticated` gets SELECT back.

**RPCs** (security definer, `search_path = ''`, revoked from public and anon, granted to authenticated and service_role (the server key without a user gets `not signed in`)):

| RPC | Who | Notes |
| --- | --- | --- |
| `clock_in(p_location_id, p_shift_id default null, p_client_submission_id default null)` | `time_clock` >= `edit` at the location, with a person there (an active member) | The id is required (`a punch needs a submission id`; the default only lets it follow the optional shift). The same person sending it again gets the first punch back and nothing is written (also over the write limit); at another location `that submission id was already used`. Then: `this location is archived`, `you are already clocked in`, `that overlaps another punch`, the shift (`that is not your shift here` unless it is the caller's scheduled shift of a published schedule at the location, current or starting within 60 minutes). Without a shift, the nearest such shift is linked. Takes an advisory lock per person. No event |
| `clock_out(p_punch_id, p_break_minutes default 0, p_client_submission_id default null)` (punch id since 20261213000200) | the caller, on their own open punch `p_punch_id`, with `time_clock` >= `edit` at its location, or while `time_clock` is off there (closing only) | Required id, replayed the same way (stored as `clock_out_submission_id`; for another punch `that submission id was already used`). An unknown, someone else's or a closed punch: `you are not clocked in`. `you are not clocked in`; a punch over 24 hours long is refused (`this punch is over 24 hours long; ask a manager to fix it`); break 0-480 and shorter than the time worked. No event |
| `admin_fix_punch(p_punch_id, p_clock_in_at, p_clock_out_at, p_break_minutes, p_reason)` | `time_clock` = `admin` at the punch's location (while the module is off there: an organization-scope `time_clock` admin, closing an open punch only) | Never your own punches (42501 `you cannot fix your own punches`); only for people below you (the tier rule, since 20261213000200). Reason 1-500 (`say why (1 to 500 characters)`). New times: not in the future, at most a year back, clock-out after clock-in and at most 24 hours later (or null: the punch stays or becomes open, with no break), break rules as above, no overlap with the person's other punches (an open punch may not be opened while another is open), and something must change (`the punch already has those times`). Writes one `time_punch_edits` row with the old and new values; returns its id |
| `admin_add_punch(p_person_id, p_location_id, p_clock_in_at, p_clock_out_at, p_break_minutes, p_reason)` | `time_clock` = `admin` at the location | Never for yourself (42501), only for people below you (the tier rule, since 20261213000200). The person must be able to use the time clock there (an active member with `time_clock` >= `edit`; `that person cannot use the time clock here`). Same time, break, overlap and reason rules. `source` admin_fix, `created_by_person_id` = the caller, the most-overlapping shift linked. Writes an edit row with no old values; returns the punch's id. No submission id: a double submit is refused as an overlap |
| `time_clock_day(p_location_id, p_date)` | `time_clock` = `admin` at the location | One row per punch and per shift with no punch (published, scheduled, assigned) of the location's local day (a 23- or 25-hour day on a clock change), with the person's name, the position, the shift and punch times, the break, `source`, `edited`, the five flags and (since 20261213000200) `punched_elsewhere`. At most 5000 rows. `invalid date` for a null or infinite date |
| `my_punches(p_from, p_to)` | signed in with a person; rows only where the caller has `time_clock` >= `view` | The caller's own punches whose local day (as above, in the punch location's zone) is in the range, at most 31 days (`choose at most 31 days`), newest first, with the location's name and zone, the shift, `edited` and the flags (no `no_show`) |
| `admin_attention(p_location_id)` (changed) | as in 20261212000100 | Two new last columns: `no_shows_today` (the location's local today, same rule as the flag) and `open_punches_over_16h` (open punches that began more than 16 hours ago); both null unless `time_clock` = `admin`. Every other column, null rule and refusal is unchanged |

Worker functions, **service_role only** (each refuses a JWT with a `sub`; each reads only rows of the event's organization; each is safe to run twice):

| Function | Does |
| --- | --- |
| `flag_time_clock_exceptions(p_limit default 500)` | The `/api/cron/time-clock` sweep (`docs/DATA_MODEL.md`, "Sweep"): one `shift.no_show` per shift and one `time_punch.missed_clock_out` per punch, ids and times only, at most 30 of each per location per clock hour (a shift or punch a cap held back is recorded without an event and never sent later). Returns the number of events |
| `worker_time_clock_for_event(p_event_id)` | The place of a time clock event: kind, location name and zone, the shift or punch id, and the shift start or clock-in time. Never a person's name or a reason |
| `worker_time_clock_recipients(p_event_id)` | `shift.no_show`: the `time_clock` admins at the location (`no_show`; active members; since 20261213000200 not the `staff_schedule` admins), the absent person excluded, while the shift is still scheduled, still theirs and still has no punch linked or at that location over it. `time_punch.missed_clock_out`: the person (`own_punch`, while they may use the time clock there) and the `time_clock` admins at the location (`time_clock_admin`, the person excluded), while the punch is still open |

**Write limits** (per person, PT429): `time_clock_punch` 20 / hour (clock in and out; a replay of the same id is answered before the limit), `time_clock_fix` 120 / 10 min (fix and add). Silent caps: `shift.no_show` and `time_punch.missed_clock_out`, 30 per location per clock hour each.

**Error messages** (SQLSTATE 22023 unless noted): `not signed in` and `not allowed` (42501; also for a punch or location of another organization, an unknown id, a caller without a person there, or the module off), `you cannot fix your own punches` (42501), `a punch needs a submission id`, `that submission id was already used`, `this location is archived`, `you are already clocked in`, `you are not clocked in`, `that overlaps another punch`, `that is not your shift here`, `this punch is over 24 hours long; ask a manager to fix it`, `enter the clock-in time`, `enter the clock-out time`, `a punch cannot be in the future`, `a punch is at most a year back`, `clock-out must be after clock-in`, `a punch is at most 24 hours long`, `a break is 0 to 480 minutes`, `a break is entered at clock-out`, `the break must be shorter than the time worked`, `say why (1 to 500 characters)`, `the punch already has those times`, `that person cannot use the time clock here`, `invalid date`, `choose at most 31 days`, `invalid limit`. A second punch that races past the checks is refused by the unique index (23505) or the exclusion constraint (23P01); the app maps both by constraint name.

**Data classes.** Punch times are Internal (a person's working hours; readable by the person and the location's `time_clock` admins only). The fix reason is admin free text (Internal, may name people): redacted in the audit log, never in an event, a notification or a worker result, and the app does not log it. Notification titles name the location and a time only; the admins open the day view to see who.

Tests: `520_time_clock_punches` (97: clock in and out, replay, shift links, table rules, RLS, the module switch, write limits, audit), `530_time_clock_fixes` (64: fixes and added punches, the history and who reads it, the time rules, overlap, redaction), `540_time_clock_flags` (42: the flags of a day, clock-change days, who may read a day, `my_punches`, the admin home counts), `550_time_clock_sweep` (46: the sweep once per shift and punch, caps, the module switch, the lookback, payloads, worker places and recipients from the current state); 000, 020, 050, 090, 100, 180, 300 and 420 adjusted (the Phase 5c rows block in 020 / 050 / 090 / 100, the /rpc and service_role allowlists, the matrix, the write-limit table, the eighth job, the two admin_attention columns).

#### Phase 5c review fixes (20261213000200)

Migration `20261213000200_time_clock_review_fixes` (000100 is unchanged). Tests: `560_phase5c_review_fixes` (57); 000 (`my_open_punch` on the /rpc allowlist), 090 (`clock_out` with a punch id, `my_open_punch` in the aal matrix), 520 (`clock_out` signature, the location in `you are already clocked in at <location>`, closing while the module is off reaches the break rule), 540 (`clock_out` signature) and 550 (a sweep start older than the shifts; the switch-back-on rule; no-show recipients are `time_clock` admins only) follow the new rules.

| Finding | Fix |
| --- | --- |
| M1 a punch at another location hid a shift here (the day view, the admin home, the sweep and the recipients treated any overlapping punch in the organization as covering) | Only a punch linked to the shift, or an overlapping punch of its person **at the same location**, covers a shift (`private.time_clock_rows`, `flag_time_clock_exceptions`, `worker_time_clock_recipients`). A shift whose person had an overlapping punch at another location stays in `time_clock_day` with the new last column `punched_elsewhere` = true (a boolean only: no time, no location; the function was dropped and created again with the same grants) and is still a `no_show` there, so the sweep reports it and the admins at that location are told: the person was not where they were scheduled. Known inference: an admin at the shift's location learns that the person was clocked in somewhere else in the organization during the shift (not where or when). The day view shows "Clocked in at another location then". |
| L1 two admins could pad each other's hours | The tier rule, as the people and role RPCs apply it (`public.actor_rank(org, location) > private.person_max_rank(person)`): `admin_fix_punch` and `admin_add_punch` refuse a person who does not rank strictly below the caller at the location (42501 `you can only fix the punches of people below you`; app: "You can only fix the punches of people below your level. Ask someone above them."). Exempt (`private.time_clock_outranks`): an organization-scope `time_clock` admin (`has_permission(org, null, 'time_clock', 'admin')`) and a platform admin; they still never fix or add their own. |
| L2 the self-fix check looked at `private.my_person_ids()` only (a platform admin's person without a role, or the person behind a disabled account, slipped through) | `private.time_clock_is_mine(org, person)`: among `my_person_ids()`, equal to `public.current_person_id(org)`, or the person of any account of `auth.uid()` (a disabled one included). Used by both RPCs, before every other admin check. |
| L3 the overlap refusal could confirm a punch at another location | `private.time_punch_overlap_where`: an overlap at the same location keeps `that overlaps another punch`; one only at other locations reads `that person already has a punch at that time` (no location; also the answer when the exclusion constraint catches a race). Known inference: that the person worked somewhere at that time. |
| L4 no-shows went to `staff_schedule` admins who may not use the time clock | `shift.no_show` recipients are the `time_clock` admins at the location only (the absent person excluded). The handler is unchanged (it sends to whoever the database returns). |
| L5 the first sweep (and the first after switching the module back on) would report every recent shift and long-open punch at once | `private.time_clock_sweep_state (location_id, organization_id, started_at)` (RLS on, no policy, no grant): each run first gives every active location with `time_clock` on and no row a start of now. The sweep reports no shift that started, and flags no punch that began, before `private.time_clock_sweep_since(location)`: that start, or the `updated_at` of an enabled `location_modules` row for `time_clock` (the last switch back on), whichever is later. Those shifts and punches are never reported later (the day view and the admin home still show them). **Operational note:** the per-location cap (30 of each event type per clock hour) still applies after the first run; a location with more than 30 no-shows in an hour records the rest without an event (never sent later), and the day view is the complete list. |
| L6 a punch left open when `time_clock` was switched off could not be closed (and `clock_in` did not say where the open punch was) | `clock_out` closes the caller's own open punch while the module is off at its location (closing only; `private.time_clock_may_close_own`). `admin_fix_punch` lets an organization-scope `time_clock` admin (or a platform admin) close an open punch there while the module is off: the same clock-in and a clock-out, nothing else (`not allowed` otherwise; a location admin has no `time_clock` level while it is off). `clock_in` refuses with `you are already clocked in at <location>` (the location of the caller's own open punch; the app shows "You are already clocked in at <location>. Clock out there first."). New `public.my_open_punch()` (authenticated; `not signed in` without a user): the caller's own open punches (punch, organization, location id, name and zone, clock-in), whatever the module switch says; the clock card reads it instead of the table. |
| L7 the add-punch screen said a clock-out could be left blank | The zod schema requires `clock_out_at` ("Enter the clock-out time."), the field is required, and the copy says to enter both times. |
| L8 `clock_out` closed "the" open punch rather than the one the screen showed | `clock_out(p_punch_id, p_break_minutes default 0, p_client_submission_id default null)` (dropped and created again, same grants): the punch must be the caller's own and open (`you are not clocked in` otherwise, also for someone else's id). The clock card sends the id it shows; the zod schema requires it. |
| L9 the day view scanned a location's punches without a time bound | `time_clock_rows` reads punches with `clock_in_at` from `p_from - 48 hours` to `p_to + 24 hours` (served by `time_punches_location_idx (location_id, organization_id, clock_in_at)`, both leading columns equalities, so no new index) plus the punches linked to the day's shifts (so a fix that moved a linked punch far from its shift still shows it on the shift's day). `my_punches` gets the same kind of window on the person index. |

### Photos and the report PDF (slice 4d, migration `20261214000100_photos_and_incident_pdf`)

Photos of incidents, accidents and work orders, and the PDF of an incident or accident report. Reviewed before merge (Opus); the fixes are in the same migration.

- **Two private buckets, one per side of the wall.** `incident-photos` and `work-order-photos`, JPEG only, at most 2 MiB a photo (bucket limits, the finish RPCs and the app all check). Paths are `<organization>/<report or work order>/<photo>.jpg`, written by the database (a CHECK ties the path to its row). No table, function, bucket or policy touches both sides (pgTAP 490 and 360 still pass; `src/lib/incident-accident-wall.test.ts` covers the new incident files).
- **Only the person's own session reaches Storage** (`src/lib/photos/storage.ts`, never the service-role key; the auth cookies are httpOnly, so a page script cannot reach Storage either). No signed URL, signed upload URL or public URL exists anywhere (`src/lib/photos/photos-guard.test.ts`). Photos reach the browser only through `/app/incidents/photos/<id>` and `/app/maintenance/photos/<id>`, which check the session, refuse other sites (`Sec-Fetch-Site`), ask the database (`open_*_photo`) on every request, check the bytes are a JPEG, and answer `no-store`, `nosniff` and a sandbox CSP.
- **Life cycle.** `begin_*_photo` (with a required submission id; a replay returns the same reservation, an expired one says "add the photo again") reserves a row and its path. Storage's INSERT policy takes a file only at a path the caller reserved in the last 15 minutes, while they may still add photos there. `finish_*_photo` (the uploader only) checks the file's size, type and records its eTag. There is no UPDATE policy: a file is never overwritten or moved, and a file replaced behind Storage's back (an upsert through a signed upload URL made while reserved) no longer matches its row's size and eTag, so nobody can read or open it (review H1). `remove_*_photo` (module admin) marks the row removed, with who and when; the remover may delete the file for 15 minutes.
- **Who.** Incident photos: added by the reporter (incidents edit) or an incidents admin while the report is not archived; seen by whoever reads the report. Work order photos: added by the owner (maintenance edit) or a maintenance admin while not cancelled; seen by whoever reads the work order. At most 10 photos per report and per work order (the parent row is locked while counting). Write limits `photo_add` and `photo_remove` (30 per 10 minutes). A module switched off refuses everything, and the uploader then no longer sees their own rows.
- **Accident photos are Restricted.** Only an accidents admin at the location (and platform admins) sees one. Every open (`open_incident_photo`) writes an audit_log `view` row (`{"kind":"accident","viewed":"incident_photo","photo_id":...}`) and gives that person a one-minute read pass for that one file (`private.incident_photo_view_grants`); Storage's SELECT policy needs the pass. Removing one is audited the same way, because deleting the file needs the pass too (review M1). The reporter may add photos to their own accident report and sees only how many they sent. Audit rows of `incident_photos` for an accident are shown only to accidents admins (`audit_log_select`).
- **Metadata.** The phone turns every picture into a JPEG of at most 1600 pixels; the server also strips every APPn and comment segment (EXIF with GPS, XMP, ICC, maker notes) before storing (`src/lib/photos/jpeg.ts`, unit tested). A photo never carries where it was taken.
- **PDF.** `/app/admin/incidents/<id>/pdf` (incidents admin) and `/app/admin/accidents/<id>/pdf` (accidents admin, with the injury details and photos) call `record_incident_export` first (an audit_log `view` row, `{"kind":...,"exported":"pdf"}`, write limit `report_export` 30 per 10 minutes), then read the injury details once through `get_accident_details` and each photo through the audited open. The file is `attachment`, `no-store`; its name holds the kind, date and a short id only. Built with `pdf-lib` and the standard fonts (`src/domains/incidents/pdf.ts`). Once downloaded, an accident PDF is the admin's to keep safe; the audit log says who took one and when.
- **Accepted, not fixed (review M3, L1).** Someone who steals a session token can still ask Storage for a signed URL of a photo they may read; the httpOnly cookies, short sessions and the size/eTag check limit this. Files of reservations never finished, and of removed photos whose delete failed, stay in the bucket, hidden from everyone; a cleanup sweep (through the worker) is an open item.
- Tests: pgTAP `570_photos_and_export` (116), the aal1/aal2 matrix rows 131 to 139, tenant isolation rows for both tables (the Phase 4D rows block in 020, 050, 090, 100).

### Service-role lockdown (migration `20261221000100_service_role_lockdown`)

The service-role key bypasses RLS, so a table privilege it holds is a read (or write) of every organization's rows for whoever holds the key. Until this migration it still had select/insert/update/delete on the Phase 1 tables (including `people`, `accounts`, `platform_admins`, `organizations`) and SELECT on the Phase 2 and 3 tables (messages, notifications, push subscription keys, the audit log, shifts). Nothing in `src/` used them: the worker and every `/api/cron/*` route call only SECURITY DEFINER worker functions.

- **Revoked.** Every table, view, column and sequence privilege in schema `public` is revoked from `service_role` (one DO block over the catalog, so no table is missed). Granted back: SELECT and INSERT on `accounts`, which the invite flow (`src/domains/identity/provisioning.ts`) needs to find and link a login. No UPDATE or DELETE on `accounts`.
- **Default privileges.** `alter default privileges for role postgres in schema public revoke all on tables / sequences from service_role`. A new table is granted to nobody until its migration says so. Functions keep their default (every migration already revokes and grants each function).
- **Who does what instead.** New organizations and platform admins are made in the SQL Editor (the owner), as they already were on the hosted project. An org admin is made by a platform admin (tier rule) or the owner.
- **`public.worker_seed_login_candidates()`** (service_role only; refuses a JWT with a `sub`): the non-archived people with an `@example.com` email (the mock seed's domain), `id`, `organization_id`, `email`. `scripts/seed-users.mjs` uses it instead of reading `people`, so a real person's email never comes back through it.
- **Guard.** Every `public` function `service_role` can run is SECURITY DEFINER, so a table grant can never be what makes a worker call work (pgTAP 580 checks it from the catalog).
- **Not changed.** `auth.*` and `storage.*` (Supabase's own), `audit_log` triggers and columns, function grants.

Tests: `580_service_role_lockdown` (23: the catalog checks above, the server key refused on `people`, `messages`, `audit_log`, `platform_admins`, `organizations`, the `accounts` link still working, and the seed function). 000, 040, 050, 100, 110, 150, 190, 230 and 290 now assert no service_role privilege; files that read rows while acting as the worker (120, 270, 280, 340, 370, 380, 400, 410, 470, 550, 560) take a test-only SELECT grant inside their own rolled-back transaction.

### Function review (migration `20261221000200_definer_review_fixes`)

On Dec 20, 2026 all 139 `public` SECURITY DEFINER functions that `authenticated` can call through `/rpc` (the Supabase advisor's warning 0029, "signed-in users can call this security definer function") were reviewed one by one, with the private helpers they call: identity only from `auth.uid()`, permission checked on the row's own organization and location before any read, write or lock, the same `not allowed` for a missing and a forbidden id, `search_path = ''`, no unsafe dynamic SQL, bounded loops, no free text or Restricted data in events or results for the wrong person, aal2 for the admin tier. No high findings. Fixed:

| # | Finding | Fix |
| --- | --- | --- |
| M1 | Restricted data followed the rank rule for aal2, so a person below rank 80 with an `accidents` = `admin` override read injury details and accident photos with a password only | aal2 required in `get_accident_details`, `open_incident_photo` (accidents), `remove_incident_photo` (accidents), `record_incident_export` (accidents), after the permission check; nothing written when refused. `person_effective_level` is unchanged |
| L1 | `finish_incident_photo`, `finish_work_order_photo` locked the photo row before the uploader check, so a signed-in user could make another's finish wait | Check first, then `FOR UPDATE` and check the status again |
| L2 | `update_own_profile` had no write limit (each real change is an audit row) | `profile_edit` 30 / 10 min |
| L3 | `create_person_with_assignment` had no write limit | `person_create` 60 / 10 min |

Advisor warning 0029 stays by design: these functions are the API, and each defends itself as above. A new public SECURITY DEFINER function needs the same review before it merges.

**Leaked passwords.** Supabase's own leaked-password protection (the advisor's `auth_leaked_password_protection` warning) is available on the Pro plan and above only. On the free plan the app checks instead: `src/lib/auth/pwned-password.ts`, called by the password reset and invite page (`src/app/reset-password/actions.ts`, the only place a password is set), asks the Have I Been Pwned Pwned Passwords range API with k-anonymity (only the first 5 hex characters of the password's SHA-1 are sent, with `Add-Padding`) and refuses a breached password with "This password has appeared in a data breach. Choose a different one." It fails open after 3 seconds or on any error, and never logs the password or its hash. Someone calling Supabase Auth directly with their own session could skip it for their own account only. The advisor warning stays until the project is on Pro and the switch is on.

Tests: `590_definer_review_fixes` (33); 180 adjusted (the write-limit list). Vitest: `src/lib/auth/pwned-password.test.ts`, the aal1 message in `src/domains/incidents/service.test.ts`.

### Retention and legal hold (slice 7a, migration `20261222000100_retention_and_legal_hold`)

How long records are kept, their archives, the nightly purge, legal holds, and the deletion of audit log rows by two admins. The record types, floors and archive format are in `docs/DATA_MODEL.md` ("Slice 7a schema"). "Organization admin" means `audit_log` = `admin` at organization scope, which needs aal2.

- **NEEDS SECURITY REVIEW: the purge bypass.** The purge deletes rows from `audit_log`, from append-only children (task events, incident history, work order updates, punch fixes) and from audited tables. Before this migration every one of those deletes raised, or wrote one audit row per record. Three trigger functions were replaced with `create or replace`, keeping the same signatures:
  - `private.tg_audit_log_append_only` (audit_log) lets a DELETE through only when two things are true: the current role is not `anon`, `authenticated` or `service_role`, and `private.retention_purge_active()` is true. UPDATE and TRUNCATE still raise for every role.
  - `private.tg_append_only` lets a DELETE through when `private.retention_purge_active()` is true.
  - `private.tg_audit_row` (zz_audit) writes no row for a DELETE when `private.retention_purge_active()` is true. Each purged batch instead writes ONE summary row: action `delete`, `row_id` null, and `new_row` = `{retention: "purge", record_type, archived, purged, oldest, newest, archive_ids}`, plus `kind` for incidents and accidents. The summary holds counts and dates only, never a value.

  `retention_purge_active()` is true only when the transaction-local setting `rr.retention_purge` equals a random token stored in `private.retention_purge_tokens` for the current transaction id (`pg_current_xact_id()`). Only `private.retention_begin_purge()` writes that token. It is SECURITY DEFINER, owned by the migration role, and called only from the purge functions. No API role can read or write the token table or execute the token functions. So a tenant who sets `rr.retention_purge` (through `set_config` in a query, a PostgREST GUC header, or any RPC) gains nothing: the value never matches a token for their transaction.

  pgTAP 640 tries to forge it. The tests set a made-up token as the owner, use a token written for another transaction, and set the flag as a signed-in admin. The admin then tries to delete audit rows, call the purge check, start a purge and write a token. service_role tries to call `private.run_retention` directly and to delete audit rows, and a user JWT tries to call `worker_run_retention`. All of these fail. The tests also check that an ordinary delete outside a purge is still audited row by row, and that no token or flag is left after a run.

  The purge ends with `retention_end_purge()`, which clears the setting and deletes the token, so later statements of the same job transaction are audited normally. Things to review:
  - the three replaced functions. They must stay in step with any later change to `20261111000400` and `20261112000600`.
  - the three functions that call `retention_begin_purge()`. `private.retention_purge_batch` and `private.retention_purge_housekeeping` are reached only from `private.run_retention` (the job). `private.retention_destroy_audit` is reached only from `approve_audit_destruction`, on the second approval. That RPC runs as the definer, so the role check on audit_log sees the migration role, not `authenticated`.
- **Archive first, in the same transaction.** Each batch covers one organization, location, record type and UTC month, oldest month first. It writes its CSV into `private.retention_archives` and then deletes those rows, in one transaction: if the delete fails, the archive rolls back too. The cutoff is `least(now - keep_days, archived watermark)`. A row with no archive is never deleted, and a second run over the same data changes nothing. A run is bounded (`worker_run_retention(p_max_rows, p_max_seconds)`, 1 to 100,000 rows and 1 to 50 seconds; the app sends 20,000 rows and 20 seconds). Rows are deleted only for types with `auto_purge` on, which is off until an organization admin turns it on. Notifications and done or dead outbox events are housekeeping: they are deleted after a fixed 90 or 30 days, with no archive and no setting.
- **Floors for every role.** The floors are enforced by a trigger on `retention_settings` (23514), not only by the RPC, so a platform admin or the migration role cannot go below them either. Incidents, accidents and the audit log keep at least 7 years and time punches at least 3. `keep_days` = 0 means forever.
- **Who.** Only organization admins read and change settings, the overview, the archive list and audit log deletions. Downloading an archive (`download_retention_archive`) needs the archive's module `admin` at its location. An accident archive (restricted: it holds injury details from `incident_sensitive_details`) needs `accidents` = `admin` there. An audit log archive needs an organization admin, plus `accidents` = `admin` for its restricted part. Every download writes an audit_log `view` row (schema `private`, table `retention_archives`, the archive id, no content) and counts against `retention_download` (20 per 10 minutes). The file is `attachment`, `no-store` and `nosniff`; the route refuses other sites (`Sec-Fetch-Site`). Archives are never in Storage and never have a URL of their own. Injury details are read by the purge as the definer, never through `get_accident_details`, and they are never logged; the archive is their only copy outside the live table.
- **Sealed audit rows.** Audit rows of `private.audit_hidden_tables()` (messages, message recipients and the other person-private tables) and of private outbox event types go into a **sealed** archive. No function lists or returns a sealed archive, platform admins included, and its rows are then destroyed with the rest. Messages and `message_recipients` are not in the registry, so they are never archived or purged (Kelly's rule: private messages and their metadata never appear in an archive an admin can read).
- **Audit log deletions need two admins.** The job archives expired audit rows by class (module, restricted, sealed). It then proposes one `audit_destructions` row per organization with the exact row ids (`private.audit_destruction_rows`). Two different organization admins must approve (`approve_audit_destruction`); a CHECK also requires the two approvers to differ. The second approval deletes the rows at once and writes one summary row. Any organization admin can cancel. After a cancel, nothing new is proposed for 30 days. While a deletion is pending, the job proposes nothing else for that organization. The audit log ignores `auto_purge`: a deletion is proposed whenever its keep period is not forever. Write limit `audit_destruction` (30 per 10 minutes).
- **Legal holds.** An audit_log admin can place or release a hold: at organization scope for a hold on every location, or at the location for a hold on one location. A record hold also needs `view` on the record's module at its location, so an admin cannot learn whether a record exists in a module they cannot see ("record not found" either way). Each hold needs a reason of 3 to 1000 characters, redacted in the audit log. At most 500 active holds per organization; write limit `legal_hold` (30 per 10 minutes). A held row is still archived, once (`private.retention_kept_rows` keeps its hash), and skipped by the delete: the BEFORE DELETE trigger `zz_legal_hold` returns NULL. Outside a purge, deleting a held row raises 55006. Removing a photo of a held report or work order is refused. Releasing a hold lets the next run delete the row, and archive it again only if it changed. Held audit rows are left out of the archive and of any deletion until released.
- **service_role.** The job reaches the database only through `worker_run_retention` (`assert_service_caller`, service_role only), which calls `private.run_retention` as the definer. service_role has no privileges on any table of this slice, and the purge does not rely on any service_role table privilege (lane `20261221000100` revokes them).
- **Accepted, not fixed.** Storage files of purged incident and work order photos stay in their buckets, hidden from everyone (no row points to them). This is the same open cleanup sweep as slice 4d. A CSV that an admin has downloaded is theirs to keep safe; the audit log records who took it and when.
- **Tests.**
  - pgTAP `640_retention_and_legal_hold`, 144 tests. They cover the settings and floors for every role, and a month of fixture data archived then purged, with a second run changing nothing. They also cover a held record surviving and being purged after release, nothing purged without an archive, one summary audit row per batch, the forged bypass attempts, downloads and their audit rows, and the two-admin deletion and its cancel.
  - Other pgTAP files: aal1/aal2 matrix rows 140 to 147 in 090, service-only row 55 in 100, and the Phase 7A rows block in 020, 050, 090 and 100.
  - Unit tests: `src/domains/retention/*.test.ts`, `src/lib/cron/retention-job.test.ts`, and the retention cases in `src/lib/db-errors.test.ts`.

### Certification expiry and documents (slices 7b and 7c, migrations `20261222000200_certification_expiry` and `20261222000300_documents`)

**Certification expiry (7b).**

- `expiring_qualifications(p_organization_id, p_within_days default 60)` (authenticated): `certifications` admin somewhere in the organization, else 42501. Days 0-366, else 22023 "invalid days". It returns the expired rows and those that expire within the window, only of people the caller holds `certifications` admin over (`has_permission_over_person`). Archived qualifications and people are left out. At most 2,000 rows.
- `my_expiring_qualifications(p_organization_id)`: the caller's own rows from 30 days expired to 60 days ahead. It is empty without a person in the organization or without `certifications` view somewhere. At most 50 rows.
- `/app` shows the person's own rows within 30 days ("Your certifications"). `/app` is a page the phone may keep offline, so these names and dates (the person's own, Internal) can be on their phone.
- The "Expiring" view (`/app/admin/qualifications?view=expiring`) is for certifications admins. A certifications admin without `staff_schedule` admin sees only that view.
- Reminders go to the person and to the certifications admins over them. Neither the event nor the title names the person.

**Documents (7c).**

- **Who reads what.**
  - A **documents admin of the document's scope** reads it whatever its audience, archived or not, with every version. For an organization-wide document, that is a documents admin anywhere in the organization. Managing an organization-wide document needs `documents` admin at organization scope; managing a location's needs admin at that location.
  - **Everyone else** with `documents` view where it lives (any location for an organization-wide one) reads it only when it is for "everyone", not archived and has a file, and then only its current version.
  - Admins-only documents and old versions are never shown to staff: the RLS on `documents` and `document_versions`, the storage SELECT policy and `open_document_version` all check `private.can_read_document_version`.
  - A location with `documents` off shows its people nothing.
- **Writes.** Every write goes through an RPC:
  - `create_document`, `update_document` and `archive_document` (archive or restore) use write limit `document_edit`.
  - `begin_document_version` uses write limit `document_upload`.
  - `finish_document_version` and `open_document_version` complete the set.
  - Every one checks the caller is a documents admin of the scope, the location is active and the document is not archived. Each takes plain refusals that are mapped in `src/lib/db-errors.ts`.
  - A replayed `client_submission_id` returns the same document or version.
- **Storage life cycle (copied from slice 4d photos).**
  - The bucket `documents` is private, holds the 11 types, and takes at most 25 MB a file.
  - `begin_document_version` reserves a row and its exact path, `<organization>/<document>/<version>.<ext>`. The file name and type are declared then, and the type must be one of the 11.
  - The INSERT policy takes a file only at a path the caller reserved in the last 30 minutes, while they may still manage the document. At most 5 uploads can be pending per document.
  - `finish_document_version` (the uploader only) checks the stored size and type against the reservation through `private.photo_object_info`, records the eTag, and makes the version current.
  - The SELECT policy serves a finished file only while its size and eTag still match (`private.photo_file_matches`). A file replaced behind Storage's back reads as nobody's.
  - There is no UPDATE or DELETE policy: old versions are kept (append-only), and retention does not purge documents.
  - Files of reservations never finished stay hidden in the bucket. The open cleanup sweep covers them too.
- **App.**
  - Only `src/lib/documents/storage.ts` and `src/lib/photos/storage.ts` touch Storage, always with the person's session (`src/lib/photos/photos-guard.test.ts`). No signed, signed-upload or public URL is made.
  - Files leave only through `/app/documents/files/<version id>`. That route checks `Sec-Fetch-Site`, the session and `open_document_version` on every request.
  - The response is `no-store` and `nosniff`, with a sandbox CSP. Pictures are shown inline; every other type, PDFs included, is an `attachment` (a PDF or Office file may hold scripts or macros). The filename is sanitized (`contentDisposition`).
  - Before anything is reserved, the server takes the type from the file's extension (never the browser's guess) and checks the first bytes against it (`checkDocumentFile`).
- **Upload route.**
  - A file of up to 25 MB is over the 3 MB Server Action limit, which stays as it is for every other form. So the "Add file" form, a plain multipart form, posts to `POST /app/admin/documents/<id>/file`.
  - The route makes the same checks as `/api/offline-sync`:
    - an `Origin` equal to `SITE_URL`'s origin in production, and `Sec-Fetch-Site: same-origin` when sent;
    - multipart only (415 otherwise);
    - `Content-Length` at most 25 MB plus 64 kB;
    - the session before the body is read;
    - the body read with a hard stop at that size.
  - It answers with a redirect back to the document page and a fixed result key (`?upload=added` and similar). The page shows only fixed sentences, never text from the address.
- **Reminders.** `document.expiring` goes to the documents admins of the document's scope. The notification title holds the document's title: an admin-written label every recipient can already read, not treated as sensitive. Descriptions and file names never go in an event, a notification or a log.
- **Audit.** All three public tables are audited (`zz_audit`). Opening a file writes no audit row: documents are Internal, not Restricted.
- **Known limit.** On Vercel a function request or response body is at most 4.5 MB. Until uploads and downloads go another way that keeps the no-signed-URL rule, files over about 4.5 MB fail there with 413. This is an open item.
- Tests: pgTAP `650_certification_expiry` (63) and `660_documents` (137), the aal1/aal2 matrix rows 148 to 155 in 090, service-only rows 56 to 61 in 100, and the tenant isolation rows (the Phase 7C rows block in 020, 050, 090 and 100). Unit tests cover the handlers, the file checks, the upload route checks and the records cron route.

### Offline on the phone (slice 5d, no migration)

What a phone keeps, all of it tagged with the signed-in account (the auth user id, `owner`) and partitioned by it (`src/lib/offline/owners.ts`); a person's own sign-out deletes their part:

| Kept | Where | How long | Holds |
| --- | --- | --- | --- |
| Queued submissions | IndexedDB `rec-reports-offline` / `queue` | Until the server answers `ok` or `replayed`, the person presses "Discard" on a refused one, their own sign-out, or 30 days without that person being seen online on this phone. Not expired otherwise (a lost checklist would be worse); the server refuses what is too late. Kept when someone else signs in | A checklist run's or an incident report's form as typed (Internal checklist answers; Confidential incident summary and witnesses), since Phase 14 also a daily log entry or handoff, a headcount or a problem report (Internal), the run id, the organization, the submission id |
| Incident drafts | IndexedDB / `drafts` | 7 days (dropped when that person's session is next confirmed online; hidden once expired), Delete, Send, their own sign-out, or 30 days unseen | The incident form as typed (Confidential), only after "Save draft on this phone" |
| Checklist forms | IndexedDB / `runs` | 7 days, sign-out, or the sign-in page loading | The run id, the checklist name and its fields (Internal) |
| Pages | Cache Storage `rr-pages-v1`, keyed by path and owner | Until replaced on the next online visit, sign-out, the sign-in page, a navigation that ends on `/sign-in`, or another person's session being confirmed | `/app`, `/app/checklists`, `/app/checklists/<run id>` as last loaded without an error (Internal: the person's own counts, open runs, answers of done runs) |
| App files | Cache Storage `rr-static-v1` | At most 300 files, or sign-out | `/_next/static/*`, nobody's data |

**Never on the phone:** anything about an accident (no draft, no queue, no cached page; the accident form refuses to send offline and shows "You need a connection to send an accident report."), injury details, any admin page, incident pages (`/app/incidents/*` stays `no-store`; the drafts list needs the page open), API or Server Action responses, RSC data, other people's messages. Enforced by `src/lib/accident-offline-guard.test.ts` (every file reachable from the accident screens, the accident fields, the restricted section and the report actions is scanned for IndexedDB, localStorage, sessionStorage, Cache Storage, the service worker and the offline modules; the worker's page list and the `X-Offline-Cache` header sources are checked), by the worker's path list plus the server's `X-Offline-Cache: page` header (both are needed to keep a page), and by the sync schema, which has no accident kind.

**Sign-out and a different person.** The phone's current owner and a "verified session" mark per person (IndexedDB `meta`: `owner`, `verified:<id>`, `seen:<id>`) are written only after the server confirmed the session: `OfflineSetup` asks `GET /api/offline-sync` (`{ owner }`, or a redirect to `/sign-in`) on every offline-capable page load and on `online`, and the worker reads the owner from the success marker of a page the server has just rendered. The owner written in a page proves nothing, because the page may be a copy the worker kept. The sign-out button deletes only that person's queue, drafts and kept forms, and only after the server confirmed the session being signed out is theirs (it asks first when items wait), then asks the worker to delete every cache. When `/sign-in` loads (a session that ended without the button: idle sign-out, expiry, the next person), or the server answers that nobody is signed in, or the worker sees a navigation to `/sign-in`, the phone forgets its owner and every verified mark, drops kept checklist forms, and the worker deletes every kept page. Queued items and drafts stay, each with its owner: they are that person's unsent work and are sent only when that same person signs in again (the sync route refuses another account's queue). No page of one person can delete another person's queue or drafts; only their own sign-out, the server's answer, Discard, Delete, or age (drafts 7 days, everything of a person not seen online for 30 days) removes them. At most 3 people keep offline data on one phone; a fourth gets "This phone already keeps offline work for 3 people." and pushes nobody out. Kept pages are stored under their owner (cache key and an `X-Offline-Owner` header) and served only when the network fails and only to the phone's current owner. An offline Submit (or "Save draft on this phone") keeps the form only when the phone's current owner is the page's owner and that person's session was verified online in the last 12 hours; otherwise it says "Sign in again to fill this in." **Residual risk:** within 12 hours of the person's last online page load, someone holding their unlocked phone, offline, can open a kept page and queue a checklist or an incident that will send as that person the next time that person's session is online (the server still checks permission, the run's window and the form). The idle sign-out cannot reach a phone that is offline. Mitigations: the phone's own screen lock, signing out with the button, and the 12-hour bound.

**`POST /api/offline-sync`.** Authenticated by the person's session cookie (`getSessionContext`; no session is a redirect to `/sign-in`, a pending second step is 401, and the phone keeps its queue). It is not a Server Action, so it checks the origin itself (`src/experiences/employee/offline-sync/request-checks.ts`): `Content-Type: application/json` (415 otherwise), an `Origin` equal to `SITE_URL`'s origin in production (the request's own origin only in development; `Host` and `X-Forwarded-Host` are never used; a missing `SITE_URL` refuses everything) and, when sent, `Sec-Fetch-Site: same-origin` (403 otherwise). A `Content-Length` over 512 kB is refused (413) before anything else is read, the session is checked before the body is read, and the body is read up to 512 kB counted in bytes (it stops reading past that). zod-strict (`owner`, 1 to 20 items of kind `checklist` or `incident`, uuids, at most 300 `[name, value]` pairs of at most 100 / 4000 characters). `owner` must be the signed-in user (403 otherwise; the item stays on the phone). Per item: the organization must be one of the caller's with a person; a row this person already wrote with that submission id (`findRunBySubmission`, `findIncidentBySubmission`, both under RLS) answers `replayed`; otherwise `has_permission(... 'checklists' | 'incidents', 'edit')` at the run's or the form's location (a failed lookup answers `retry`, never `refused`: `checkPermission` is yes / no / error), then the answers are checked against the form version the server holds (never fields from the phone) or with the online form's reader, then `submit_checklist_run` / `submit_incident` runs with the item's `client_submission_id` and keeps every database check (closed and missed runs, write limits, replays). A write limit (PT429) or an unknown failure answers `retry`; other refusals answer `refused` with the plain sentence from `src/lib/db-errors.ts`. Nothing typed is logged or returned. Tests: `src/experiences/employee/offline-sync/core.test.ts`, `src/lib/offline/queue-logic.test.ts`, the two lookups in the domain service tests.

### Phase 5d review fixes (no migration)

- **M1, a kept page belonged to whoever loaded it last.** Kept pages are stored under their owner and served only to the phone's current owner, only when the network fails (the 10-second "slow network" fallback is gone: online, the server always answers). The current owner comes only from the server (`GET /api/offline-sync`, or the marker of a page it has just rendered), never from a page that may be a cached copy. A navigation to `/sign-in`, the sign-in page itself (`SignInReset`), and a "nobody is signed in" answer forget the owner and delete every kept page. Data is partitioned by owner (`src/lib/offline/owners.ts`): `prepareForOwner`, which deleted everyone else's queue when a page loaded, is replaced by `confirmOwner` (server-confirmed owner only; drops that person's expired drafts and forms and anyone unseen for 30 days) and `deleteOwnerData` (the person's own sign-out). At most 3 people keep data on one phone. An offline Submit needs the phone's current owner to be the page's owner with a session verified in the last 12 hours, otherwise "Sign in again to fill this in." Residual risk in "Sign-out and a different person" above.
- **L1.** `OfflineSetup` is mounted on `/app` for every signed-in person, staff or not, so the phone's owner checks and cleanup run for everyone.
- **L2.** The sync route compares `Origin` with `SITE_URL`'s origin in production; the request host is used only in development; `X-Forwarded-Host` is never read.
- **L3.** `Content-Length` over 512 kB is refused first, the session is checked before the body is read, and the body is read up to 512 kB in bytes (`readBodyLimited`, which also measures with `TextEncoder`).
- **L4.** A failed permission lookup answers `retry` (`checkPermission`: yes / no / error), so a database hiccup never makes the phone show "You cannot fill in this checklist any more."
- **L5.** App Router pages cannot set a header per render, so `X-Offline-Cache: page` stays a path allow-list in `next.config.ts`, and the page adds an explicit success marker (`OfflineSetup keep`, `<div hidden data-rr-offline-page="<owner>">`) only when it rendered without an error (a checklist run whose form loaded; the checklist list when both lists loaded; `/app`). The worker keeps a page only with status 200, the header, the path on its list and exactly one marker. Text typed by a person cannot forge the marker (React escapes quotes; the RSC data escapes them as `\"`).
- **L6.** `src/lib/accident-offline-guard.test.ts` also starts from `app/app/incidents/[id]` and `app/app/report`, follows `import()` and `next/dynamic` imports, and refuses a dynamic import of offline code.
- **L7.** `/api/offline-sync` (both methods) no longer re-stamps the admin idle cookie in `src/proxy.ts` (`stampsActivity`): the sync runs by itself and must not keep an idle admin session alive. It is still subject to the idle sign-out.
- Tests: `src/lib/offline/owners.test.ts` (partitioning, sign-out, the 3-owner cap, the 12-hour rule, the session answer), `src/lib/offline/sw.test.ts` (the worker's keep and serve rules, run in a sandbox), `src/experiences/employee/offline-sync/core.test.ts` (permission retry, the origin against `SITE_URL`, size in bytes), `src/lib/auth/activity.test.ts` (`stampsActivity`). Preview deployments on another origin than `SITE_URL` cannot sync (refused 403); that is intended.

### Phase 14: offline log entries, headcounts and problem reports (no migration)

The 5d queue now also holds a **daily log entry or handoff** (`/app/log`; never a correction), a **headcount** (`/app/headcounts`) and a **maintenance problem report** (`/app/report/problem`), with the same rules as above: kept in IndexedDB `queue` under the form's `client_submission_id`, partitioned by owner, kept only for the phone's current owner verified online in the last 12 hours, the same sign-out and 30-day rules, sent on load, on `online` and on Background Sync. No IndexedDB version change (the kinds are values in the same store), no new dependency, no database change: `post_daily_log_entry`, `record_headcount` and `report_maintenance_problem` already treat the same person's repeat of a submission id at the same location as the same row.

- **What is kept.** The form as typed: an entry body and its category, space and handoff box (Internal, free text that may hold names); a count, its place and note (Internal); a problem summary, urgency, space and asset (Internal, free text). The phone's list names them with fixed words only ("Log entry", "Headcount", "Problem report", `QUEUE_LABELS`), never with what was typed. After a form is kept, it is emptied and given a new submission id on the phone (`freshAfterQueue`), so the next entry is a new item instead of replacing the kept one.
- **No page is kept for these forms.** `/app/log`, `/app/headcounts`, `/app/report` and `/app/report/problem` are not on the worker's list or in `X-Offline-Cache` (checked by `src/lib/accident-offline-guard.test.ts`). The log page shows other people's entries, handoffs and names; the problem form lists the location's spaces and equipment; the headcount page shows other people's counts and notes. Keeping any of them would put more of other people's data on a phone than the 5d pages do. So the form works offline only when the page was opened online: the case it covers is the connection dropping while the form is open or during the send, which is when typed work used to be lost. Opening one of these pages with no connection shows the static `/offline` page.
- **The sync route.** New item kinds `log_entry`, `headcount` (with `counted_at`, an ISO time with an offset: when the person pressed Save on the phone) and `problem_report`, zod-strict like the others. Per item, as for incidents: the organization must be one of the caller's; a row this person already wrote with that submission id (`findEntryBySubmission`, `findCountBySubmission`, `findProblemBySubmission`, under RLS) answers `replayed`; then `has_permission(... 'daily_log' | 'headcounts' | 'maintenance', 'edit')` at the location in the form (a failed lookup is `retry`); then the same form reader as the Server Action (`src/experiences/employee/log-input.ts`, `headcount-input.ts`, `problem-input.ts`) and the RPC with the item's submission id. A log item that names `corrects_entry_id` is refused ("A correction needs a connection. Add it again when you are back online."): a correction names an entry as it is now, so it is online only, and the page never queues one (the correction form is the plain `FillForm`). A headcount's time is never taken later than the server's now (a phone clock a little ahead must not make it "in the future"); an older time is kept up to 12 hours back (a count sent more than 2 hours later raises no over-capacity alert: the 2-hour window), and a time more than 12 hours back (or unreadable) becomes the server's now, so a hand-made item cannot backdate a count by days (`countedAtNoLaterThanNow`, `MAX_QUEUED_HEADCOUNT_AGE_MS`). Messages are the readers' and `src/lib/db-errors.ts`'s plain sentences; nothing typed is logged or returned.
- **An older worker.** A service worker from before Phase 14 sent every non-checklist item as `incident`. The route now answers `retry` for an `incident` item whose form has no `incident_type_id` (every incident form has one), so such an item stays waiting and the page sends it under its own kind. The new worker sends only the kinds it knows (`QUEUE_KINDS`, the same list as `src/lib/offline/queue-logic.ts`).
- **Known effects.** A log entry is dated by the database when it arrives (`business_date` is the location's local date at the write): an entry kept offline before midnight and sent after it is in the next day's log. A headcount keeps the phone's time, so a wrong phone clock (within 12 hours, not ahead) dates the count wrongly. An urgent problem report alerts when it arrives, not when it was typed.
- **Accidents.** Unchanged: nothing is kept. `app/app/report/problem` is the one folder under the accident entry folders that is not scanned as an entry (it holds no accident file, which the guard checks); the guard also proves the three pages, their readers and the offline form reach no accident file, and that no accident screen reaches them.
- Tests: `src/experiences/employee/offline-sync/core.test.ts` (the new kinds: valid, invalid, wrong owner and organization, replayed, refused, retry, the headcount time, the older worker), `src/experiences/employee/offline-inputs.test.ts` (the shared readers), `src/lib/offline/queue-logic.test.ts` and `src/lib/offline/sw.test.ts` (the request body by kind, and the worker's copy of it), the three lookups in the domain service tests, `src/lib/accident-offline-guard.test.ts`. **Not verified with a real phone yet:** queuing and sending each new kind end to end, Background Sync, iOS Safari.

### Job schedule (migration `20261207000100_background_job_schedule`, ADR-0007)

`private.install_job_schedule()` is security invoker, has `search_path = pg_catalog, pg_temp`, and is revoked from `public`, `anon`, `authenticated` and `service_role`: only the owner (`postgres`, as in the SQL Editor) runs it. The jobs it creates call the cron routes with `Authorization: Bearer <secret>`, read from Supabase Vault at each run, so the secret is never stored in `cron.job` and rotating it is a Vault update plus the same value in Vercel's `CRON_SECRET`. The routes still refuse a missing or short secret (`src/lib/cron/auth.ts`). Tests: `300_job_schedule.test.sql` (grants, refusals, and the eight jobs (`rec-reports-checklists` since `20261208000100`, `rec-reports-coverage` since `20261211000100`, `rec-reports-maintenance`, hourly at minute 11, since `20261212000100`, `rec-reports-time-clock`, every 15 minutes at minute 13, since `20261213000100`) against stand-ins for pg_cron, pg_net and Vault).

### People RPCs (migration `20261111000500_people_rpcs`)

Both are `security definer`, `set search_path = ''`, take identity from `auth.uid()` only, raise `42501` (insufficient_privilege) when refused, and are granted to `authenticated` and `service_role` (not anon). Their writes go through the normal triggers, so the audit log records the real caller (`actor_role = authenticated`, the caller's user and person ids).

```sql
public.create_person_with_assignment(
  p_organization_id uuid, p_first_name text, p_last_name text,
  p_role_id uuid, p_location_id uuid,            -- p_location_id null = organization scope (admin role only)
  p_preferred_name text default null, p_email text default null,
  p_phone text default null, p_employee_number text default null
) returns uuid                                   -- the new person id
```
Creates the person and their first role assignment in one transaction. It checks `private.can_create_person(org)`, then `private.can_grant_role(org, new_person, role, location)`: the policy rule (tier rule, scope, rank, permission cap) minus the visibility check, which a person created moments ago can't pass. Then the `role_assignments` validation trigger runs. Any failure rolls back both rows. The caller can read both rows back afterwards. There is no service-role shortcut: without a user JWT it raises "not signed in". Server code holding the service key inserts the two rows directly. The session `role` setting is never trusted for authorization, because the API login role (`authenticator`) is a member of `service_role`.

```sql
public.update_own_profile(p_organization_id uuid, p_preferred_name text, p_phone text) returns uuid  -- caller's person id
```
For a member of the organization (active account, person not archived, at least one active assignment): sets exactly `preferred_name` and `phone` on the caller's own person row. A null or blank value clears the field. It can't change names of record, `email` (the contact/invite address), `employee_number`, `archived_at`, `organization_id`, or anything that affects access. Platform admins with no person in the org, disabled accounts, non-members and service_role without a JWT are refused.

### Admin RPCs (migration `20261111000600_security_review_fixes`)

Same standards as the people RPCs. Both refuse with `42501 not allowed`, without saying whether the row exists.

```sql
public.person_effective_permission(p_organization_id uuid, p_person_id uuid, p_location_id uuid, p_module_key text)
  returns permission_level
```
Another person's effective permission, computed exactly as `effective_permission` would for them: a disabled account, an archived person, an archived role or location, or a person with no account all give `none`. Callable by a platform admin, an org-scope `people_roles` admin, or a `people_roles` admin at a location where that person holds an assignment. It is read-only, so it writes no audit row.

```sql
public.replace_role_assignment(p_assignment_id uuid, p_role_id uuid, p_location_id uuid) returns uuid  -- new assignment id
```
Swaps one assignment for another for the same person in one transaction. Both the removal and the grant must pass `private.can_manage_role_assignment` (tier rule, scope, visibility, archived target, permission cap). It inserts the new row before deleting the old one, so the person never has zero assignments. If the person already holds the replacement, the old row is removed and the existing id is returned. The same role and scope raise `22023 nothing to change`. The insert and delete are audited normally.

### Audit log

Append-only, written by a trigger in the same transaction as every change to a Phase 1 table and most Phase 2 changes (exactly what is and is not audited for Phase 2 is listed in `docs/DATA_MODEL.md`; worker bookkeeping on `outbox_events`, `outbox_event_handlers` and `notification_deliveries` is not) (details in `docs/DATA_MODEL.md`). UPDATE, DELETE and TRUNCATE raise for every role, including service_role and the owner. The one exception is a DELETE inside a retention purge (slice 7a, see "Retention and legal hold"; needs security review). Only the trigger function inserts rows: neither `authenticated` nor `service_role` has INSERT, so no API key can forge an actor or timestamp. The Phase 4 "sensitive record viewed" rows will need a dedicated security-definer writer. Only someone who owns the table (the migration role) could drop or disable that trigger, so a migration that touches `audit_log` triggers needs security review. Reads of Restricted data are not captured by triggers: since `20261209000200` the injury details are read only through `get_accident_details`, the one security-definer writer of `view` rows (see "Phase 4b review fixes").

## Data classes

| Class | Examples | Who can read |
| --- | --- | --- |
| Public | Facility name, space names | Anyone in the org |
| Internal | Schedules, tasks, notices, forms, checklist answers, module switches, daily log entries and handoff reads, headcounts, bookings and booking series (contact details redacted in the audit log), coverage rules and alerts | Org members in scope |
| Confidential | Incident and accident reports: summary, answers, people involved and witnesses (`incidents`, `incident_parties`), notes (`incident_history`) | The module's `admin` at the location, plus the reporter for their own report |
| Restricted | Injury and medical details of an accident (`incident_sensitive_details`): the injured person, guardian, body parts, injury types, treatment, staff-injury facts; accident photos (`incident_photos` of an accident) | `accidents` = `admin` at the location (and platform admins) only, at aal2 (two-step sign-in, since 20261221000200), through `get_accident_details` (photos through `open_incident_photo`). Never in events, notifications, errors, logs or the audit log. Every read is recorded in the audit log (who, when, which report) |

## Required controls

- RLS enabled on every table, with no permissive default. Helper functions (see "Helper functions") are `security definer` with a fixed `search_path`.
- MFA for `admin` tier and above (enforced in the database since `20261112000100`; the app still has to run the MFA enrollment and challenge screens); admin idle sign-out after 30 minutes (not built).
- Rate limits on auth endpoints (database primitive `consume_rate_limit` built; the app calls it on sign-in and password reset). Per-person write limits on the event-emitting RPCs (`000600`, table above).
- Server-side zod validation on every mutation.
- No sensitive fields in logs or error reports.
- Secrets live only in Vercel and Supabase settings, and gitleaks runs in CI.
- Photos in private buckets only, served through the app's own photo routes (no signed or public URLs; slice 4d).

## Required tests (CI-blocking)

- pgTAP: for every table, a user in org A can't read or write org B's rows.
- pgTAP: `staff` can't read `incident_sensitive_details`.
- pgTAP: a user can't reach a location they aren't assigned to.
- Integration: a retried outbox event creates no duplicate tasks or messages.
- Integration: two overlapping bookings on one space fail.

## All my locations and the compare CSV (Phase 13, no migration)

`/app/admin/attention` ("All my locations", linked from the admin menu and from the admin home's "Needs attention" block when there is more than one location) shows the `admin_attention(p_location_id)` counts for every location the person reaches (`getLocationsWithPermission(orgId, 'locations_spaces', 'none')`: the same `has_permission` test `admin_attention` uses, checked per location, so a member of one site sees only that site and the 50-location cap applies to their own locations), as one card per location (`?view=cards`, the default) or as a table with locations as rows (`?view=compare`; `view` is validated with zod, anything else falls back to cards). It is open to everyone in the admin area, like the admin home: the database returns null for each count the caller may not see at that location, a null count is hidden on a card and is a blank cell in the table, and a column appears only when the count is visible at one location at least. A location that `admin_attention` refuses shows the refusal text on its card and row. At most 50 locations are counted per view (one call each, 8 at a time); the page says when there are more. Labels and links come from the one shared mapping in `src/experiences/admin/attention.ts`, used by the admin home too.

`GET /app/admin/attention/csv` ("Download CSV") returns the same table as CSV. It needs `Sec-Fetch-Site` same-origin or none (as the PDF downloads), takes no query parameters (zod, anything else is 400), a session that finished two-step sign-in, and membership of the active organization. It reads through the person's session client only, never the service-role key (`src/lib/admin-client-usage.test.ts`), and writes nothing. Content: a header row, then the location name, the visible counts (a null count is blank, never 0) and a `Note` of "Could not load" for a refused location. Counts and location names only: no ids, no person names, no incident or accident details, no refusal text. UTF-8 with a BOM, CRLF lines, RFC 4180 quoting, and a text cell starting with `=`, `+`, `-`, `@`, a tab or CR gets a leading `'` against formula injection (`src/lib/csv.ts`, tested in `src/lib/csv.test.ts`). The answer is `Cache-Control: private, no-store` with `nosniff`. Not written to the audit log: it holds counts only, the same the person sees on the admin home.

## Facility calendar: month view, drag to move, team schedule (Phase 8, no migration)

- Month view (`/app/facility?view=month`): per day a count and the first three titles of the confirmed bookings the person can already read (the same `listBookings` columns as the day view, never a contact). Grid and bounds in `src/domains/scheduling/month.ts`, in the location's time zone.
- Drag to move and resize in the day view: only rendered for `facility_schedule` edit at the chosen location, only for bookings that have not ended. The browser sends four values to `moveBookingAction` (`src/experiences/employee/actions/facility-move.ts`): booking, space, start, end (strict zod, UTC ISO, no title, contact or override). The server re-checks `facility_schedule` edit, refuses cancelled or ended bookings, reads the contact through `booking_contact()` only to send it back unchanged (it never reaches the browser and is never logged), and calls the same `updateBooking` / `update_booking` the edit page uses, never with an override. Every refusal (23P01 clash, 23514 space move and closures, PT429) is shown through `src/lib/db-errors.ts` and the block snaps back. The edit page stays the fallback without drag.
- Team schedule (`/app/schedule/team`, `staff_schedule` view): read only, published schedules and scheduled shifts only, through the staffing services `getSchedule` and `listScheduleShifts` under the viewer's session (RLS decides), no override columns and no shift notes shown.
