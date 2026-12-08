# Architecture

## Shape

One Next.js app and one Postgres database, organized as a **modular monolith** (ADR-0001). The domains have clear boundaries, so a domain can be split into its own service later if scale ever justifies it.

```
src/
  domains/          business logic; each domain owns its tables
    identity/       accounts, people, role assignments
    organizations/  organizations, locations, settings
    resources/      spaces and equipment, hours, closures
    communications/ messages, notices, acknowledgments, handoffs
    workflows/      rules, tasks, escalations, outbox consumers
    checklists/     templates, runs, items, failures
    incidents/      forms, reports, reviews, history
    scheduling/     bookings, recurrence, conflicts
    staffing/       shifts, positions, qualifications, availability, swaps
    audit/          the audit log
  experiences/      UI composed from domains
    employee/       My Shift
    supervisor/     Shift Control
    admin/          Admin
    executive/      Command Center
  lib/              Supabase clients, auth helpers, zod, utilities
supabase/
  migrations/
  tests/            pgTAP RLS and constraint tests
```

**The boundary rule:** a domain exports service functions from `src/domains/<x>/index.ts`. Other domains and experiences import only from that file.

## Requests

- Reads: React Server Components query Supabase through the user's session, so RLS applies.
- Writes: Server Actions validate with zod, then call a domain service. That service runs the change and writes its outbox event in one transaction, using a Postgres function where atomicity matters.
- The service-role key is used only in job workers and admin provisioning, never in request handlers.

## Events and jobs (ADR-0003)

1. A domain writes the business change plus a row in `outbox_events` (id, organization_id, location_id, type, entity_id, payload, schema_version, correlation_id, created_at) in the same transaction.
2. A worker claims pending events with `FOR UPDATE SKIP LOCKED`, runs the handlers, and marks each event done. Failures retry with backoff. After N attempts the event moves to the dead-letter state and shows up in Admin.
3. Handlers are idempotent: generated rows carry `source_event_id` with a unique constraint.

Pilot event types include `booking.confirmed`, `booking.rescheduled`, `booking.cancelled`, `shift.uncovered`, `checklist.item_failed`, `checklist.completed`, `incident.submitted`, `incident.reviewed`, `task.overdue`, and `notice.published`.

Worker runtime: `/api/cron/*` routes (`withCronRoute` + `CRON_SECRET`, as in RinkReports Pro). On the free Vercel plan, Supabase Cron (`pg_cron` + `pg_net`) calls them every 5 or 15 minutes, and `vercel.json` keeps one daily backup run of each (ADR-0007). If the pilot needs lower latency, a Supabase queue with an edge-function worker replaces it. Either way the handlers stay the same.

## Offline

A PWA service worker plus IndexedDB, limited to checklist runs and incident drafts (slice 5d). Synced writes carry a client-generated UUID so retries can't create duplicates. No library: `public/sw.js` is hand-written.

- **One worker.** `public/sw.js` serves push (Phase 2) and offline. Both `src/experiences/employee/push-toggle.tsx` and `src/experiences/offline/offline-setup.tsx` register the same `/sw.js` at scope `/`, which is one registration.
- **What it caches.** `/_next/static/*` cache first (`rr-static-v1`, at most 300 files), and the pages `/app`, `/app/checklists` and `/app/checklists/<run id>` network first (`rr-pages-v1`, keyed by path; a slow network gives up after 10 seconds when a copy exists). A page is kept only when the server marks it `X-Offline-Cache: page` (`next.config.ts`), the response is not a redirect, and the path is on the worker's list. Server Actions, `/api/*`, RSC requests and every other page pass through. With no network and no copy, an `/app` page gets the static `/offline` page.
- **The queue.** `OfflineFillForm` (`src/experiences/offline/offline-fill-form.tsx`) calls the same Server Action as the online form. Offline, or when the action fails for lack of a network, it stores the form as typed (`[name, value]` pairs) in IndexedDB (`rec-reports-offline`, store `queue`, key `client_submission_id`). `src/lib/offline/sync.ts` sends the queue on page load, on `online`, after queuing, and the worker sends it on Background Sync (`rr-offline-sync`, Chrome and Edge); both take the Web Lock `rr-offline-sync`.
- **The sync route.** `POST /api/offline-sync` (`src/app/api/offline-sync/route.ts`): same-origin JSON only, at most 512 kB and 20 items, zod-checked (`src/experiences/employee/offline-sync/core.ts`). It signs in with the person's session cookie, answers 403 when the queue's owner is not the signed-in account, and replays each item: a row this person already wrote with that submission id is `replayed`; otherwise the permission is asked of the database, the answers are read against the form version the server holds (checklists) or with the same reader as the online form (`src/experiences/employee/report-input.ts`, incidents), and `submit_checklist_run` / `submit_incident` is called with the same `client_submission_id`. Results per item: `ok`, `replayed`, `refused` with a plain message (kept on the phone with "Discard"), or `retry` (a write limit or an unknown failure; stays waiting). The database decides late and missed runs.
- **Drafts.** "Save draft on this phone" on the incident form only. Drafts never reach the server until Send; they are listed on `/app/incidents/new` (Resume with `?draft=<id>`, Delete).
- **Accidents.** No draft, no queue, no cache. The accident form says "You need a connection to send an accident report." when offline and does not try to send. `src/lib/accident-offline-guard.test.ts` follows every import of the accident screens and refuses browser storage or offline code on that path.
- **Pure logic** (enqueue, dedupe, expiry, batching, result handling) is in `src/lib/offline/queue-logic.ts`; `public/sw.js` mirrors its replay part and opens the same database layout (`src/lib/offline/store.ts`): change them together.

## Environments

| Env | Supabase | Vercel |
| --- | --- | --- |
| Local | `supabase start` | `next dev` |
| Preview | Rec Reports staging project | Preview deployments per PR |
| Production | Rec Reports prod project | Production |

These are separate from every RinkReports Pro project.
