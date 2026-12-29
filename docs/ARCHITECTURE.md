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

A PWA service worker plus IndexedDB, limited to checklist runs and incident drafts (slice 5d), and since Phase 14 the queue for daily log entries and handoffs (not corrections), headcounts, problem reports, readings (not corrections) and found items, plus the person's own shifts to read. Synced writes carry a client-generated UUID so retries can't create duplicates. No library: `public/sw.js` is hand-written.

- **One worker.** `public/sw.js` serves push (Phase 2) and offline. Both `src/experiences/employee/push-toggle.tsx` and `src/experiences/offline/offline-setup.tsx` register the same `/sw.js` at scope `/`, which is one registration.
- **What it caches.** `/_next/static/*` cache first (`rr-static-v1`, at most 300 files), and the pages `/app`, `/app/checklists`, `/app/checklists/<run id>` and `/app/schedule/mine` network only while there is a network (`rr-pages-v1`, keyed by path and owner). A page is kept only when the server marks it `X-Offline-Cache: page` (`next.config.ts`, a path allow-list), the response is a 200 for the path asked, the path is on the worker's list, and the HTML holds exactly one success marker, `<div hidden data-rr-offline-page="<owner>">`, which `OfflineSetup keep` renders only on a render without an error. A checklist opened with a tap inside the app is not a page load, so `OfflineSetup keep` also sends the worker `keep-page`, and it fetches that checklist page itself in the background (checklist list and runs only). A kept page is served only when the network fails, and only to the phone's current owner. Server Actions, `/api/*`, RSC requests and every other page pass through. With no network and no copy, an `/app` page gets the static `/offline` page.
- **Owners.** Everything on the phone is partitioned by owner (the auth user id; rules in `src/lib/offline/owners.ts`). The current owner and a per-person "verified session" time (IndexedDB `meta`) are written only from the server's word: `OfflineSetup` (on `/app` for everyone signed in, and on the offline pages) asks `GET /api/offline-sync`, then calls `confirmOwner` and sends the worker `set-owner`; the worker also takes the owner from the marker of a page the server just rendered. `/sign-in` (`SignInReset`), a navigation the worker sees to `/sign-in`, or a "not signed in" answer forget the owner and the kept pages; queued items and drafts stay with their owner until that person signs in again. Only the person's own sign-out deletes their data (`deleteOwnerData`); anyone unseen for 30 days is dropped; at most 3 people keep data on a phone. An offline Submit is kept only when the current owner is the page's owner, verified in the last 12 hours ("Sign in again to fill this in." otherwise). `/api/offline-sync` does not count as activity for the admin idle timer (`stampsActivity` in `src/proxy.ts`).
- **The queue.** `OfflineFillForm` (`src/experiences/offline/offline-fill-form.tsx`) calls the same Server Action as the online form. Offline, or when the action fails for lack of a network, it stores the form as typed (`[name, value]` pairs) in IndexedDB (`rec-reports-offline`, store `queue`, key `client_submission_id`). `src/lib/offline/sync.ts` sends the queue on page load, on `online`, after queuing, and the worker sends it on Background Sync (`rr-offline-sync`, Chrome and Edge); both take the Web Lock `rr-offline-sync`.
- **The sync route.** `POST /api/offline-sync` (`src/app/api/offline-sync/route.ts`): same-origin JSON only (the `Origin` must be `SITE_URL`'s origin in production), `Content-Length` and then the body checked against 512 kB in bytes, the session checked before the body is read, at most 20 items, zod-checked (`src/experiences/employee/offline-sync/core.ts`). It signs in with the person's session cookie, answers 403 when the queue's owner is not the signed-in account, and replays each item: a row this person already wrote with that submission id is `replayed`; otherwise the permission is asked of the database (a failed lookup is `retry`), the answers are read against the form version the server holds (checklists) or with the same reader as the online form (`src/experiences/employee/report-input.ts`, incidents), and `submit_checklist_run` / `submit_incident` is called with the same `client_submission_id`. Results per item: `ok`, `replayed`, `refused` with a plain message (kept on the phone with "Discard"), or `retry` (a write limit or an unknown failure; stays waiting). The database decides late and missed runs.
- **Phase 14 kinds.** `/app/log` (new entries and handoffs; a correction uses the plain online form), `/app/headcounts` and `/app/report/problem` use `OfflineFillForm` with `kind` `log_entry`, `headcount` or `problem_report` and `freshAfterQueue` (a kept form is emptied and gets a new submission id). Their pages are not kept by the worker (they show other people's entries, counts and the location's equipment), so the form works offline only when the page was opened online. The sync route replays them with the same readers as their Server Actions (`src/experiences/employee/log-input.ts`, `headcount-input.ts`, `problem-input.ts`); a headcount carries the time it was saved on the phone (`counted_at`, never later than the server's now). `syncItem()` in `src/lib/offline/queue-logic.ts` and `syncItem()` in `public/sw.js` build the same request item per kind.
- **Readings, found items and own shifts.** `/app/readings` and `/app/lost-found` queue the same way (`kind` `reading` and `lost_item`, readers `reading-input.ts` and `lost-item-input.ts`), with `saved_at`: the reading was taken, or the item found, when Save was pressed, unless the form says another time. The reading form carries its safe ranges, so a missing "What was done" is caught on the phone (`src/lib/offline/reading-check.ts`). `/app/schedule/mine` (own shifts only) is the fourth page the worker keeps: `OfflineSetup scheduleOrg` on Home and the schedule sends `keep-schedule`, and the worker fetches it, with the files it needs, at most every 30 minutes per organization (at once when the schedule was just shown); offline, `/app/schedule` redirects to it.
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

## Help cards

The in-app Help (roadmap Phase 17, no database change): `/app/help` lists how-to cards grouped "For staff" and "For managers", and `/app/help/[slug]` shows one card. The cards are typed data in `src/experiences/help/cards.ts`: a slug, title, summary, audience, the permission modules they are about, the access they need (a `StaffAccess` or `AdminAccess` flag, `everyone` or `anyAdmin`), the app routes they describe, and short numbered steps. `src/experiences/help/filter.ts` shows a person only the cards whose access they hold, from the same `getStaffAccess` / `getAdminAccess` flags the menu uses; a card the person cannot see answers 404. "Help" is the last link of the menu, for everyone.

A screen label (button, field, heading) is written in straight double quotes in a step. The stale check, `src/experiences/help/cards.test.ts`, fails when a card's route has no page under `src/app` (dynamic segments resolve to the `[param]` folder), when a quoted label is not in the source of the card's pages, their layouts or the UI files they import (through `src/app` and `src/experiences`, plus the `logic.ts` of each domain they use), when a staff menu link or a built module (a module key the access checks ask about) has no card, or when an accident card does not say an accident needs a connection. Change a screen's words, and update its card in the same change. Cards never hold personal or injury data.
