# ADR-0007: Background jobs on the free Vercel plan

Status: Accepted (Dec 7, 2026). Amends the worker runtime in ADR-0003 and ARCHITECTURE.md.

## Context
Kelly decided (Dec 7, 2026) to stay on Vercel's free Hobby plan. Hobby runs a cron job at most once a day, within the hour it is set for; a schedule like `*/5 * * * *` fails the deployment ([Vercel docs](https://vercel.com/docs/cron-jobs/usage-and-pricing), checked Dec 7, 2026). Our jobs (four at the time, five since Phase 4a, six since Phase 5a, seven since Phase 5b) ran every 5 or 15 minutes from `vercel.json` (the seventh, the preventive maintenance sweep, runs hourly).

Simply slowing them to once a day would hold every notice, message alert and task notification for up to a day, and the overdue and uncovered-shift sweeps would fire a day late. That defeats the purpose of the alerts.

## Decision
- **Supabase Cron calls the job routes.** `pg_cron` + `pg_net` in the Rec Reports Supabase project call the same `/api/cron/*` routes, with the same `Authorization: Bearer <CRON_SECRET>` header Vercel Cron sends, on the old cadence: drain-outbox every 5 minutes, deliver-notifications every 5 (offset 1 minute), task-overdue, uncovered-shifts, checklists and coverage every 15 (offset: minutes 2, 7, 4 and 9), and maintenance once an hour at minute 11. Supabase Cron is part of Supabase at no extra cost.
- `private.install_job_schedule()` (migration `20261207000100`, replaced in `20261208000100` to add the fifth, in `20261211000100` to add the sixth and in `20261212000100` to add the seventh) creates those seven jobs: `rec-reports-drain-outbox`, `rec-reports-deliver-notifications`, `rec-reports-task-overdue`, `rec-reports-uncovered-shifts`, `rec-reports-checklists` (`/api/cron/checklists`: makes the checklist runs due in the next 24 hours and marks missed ones, every 15 minutes) `rec-reports-coverage` (`/api/cron/coverage`: announces coverage gaps of bookings in the next 48 hours, every 15 minutes at minute 9) and `rec-reports-maintenance` (`/api/cron/maintenance`: opens the preventive maintenance work orders that are due, through `open_preventive_work_orders()`, every hour at minute 11; the route is not built yet). Run the installer again after `20261212000100` so the seventh job exists (until its route is deployed, its calls get a 404 and do nothing). It reads the app address and the secret from Supabase Vault (`rec_reports_app_url`, `rec_reports_cron_secret`) at each run, so the secret never sits in `cron.job`. It is run once, by hand, in the SQL Editor, and is safe to repeat.
- **`vercel.json` keeps one daily run of each route** (09:00 to 13:00 UTC) as a backup that is legal on Hobby. A missed Supabase run costs a delay, never a lost event: the outbox and delivery queues hold the work.
- The routes, their secret check, their time budgets and the handlers do not change.

## Consequences
- Same latency as before (up to about 5 minutes for a notice), at no cost.
- Setup is three dashboard steps plus one SQL call (turn on pg_cron and pg_net, store two Vault secrets, run the installer), done with the Vercel connection.
- Each run is a request to a Vercel Function. In a 30-day month: 12 x 24 x 30 = 8,640 drain calls and as many delivery calls, plus 4 x 24 x 30 = 2,880 calls for each of the four 15-minute jobs (task-overdue, uncovered-shifts, checklists, coverage), 11,520 in all, plus 24 x 30 = 720 hourly maintenance calls, plus 7 x 30 = 210 daily backup runs from `vercel.json` (once the coverage and maintenance routes have their daily entries): about 29,700 invocations, well under Hobby's 1,000,000 included.
- If the app moves to Vercel Pro later, the jobs can move back into `vercel.json`; run `select cron.unschedule(jobid) from cron.job where jobname like 'rec-reports-%'` first so they do not run twice (harmless, since every job is idempotent, but wasteful).
- Vercel describes Hobby as a plan for personal projects. A paid customer site would need a review of that before launch; the mock-facility pilot is not affected.
