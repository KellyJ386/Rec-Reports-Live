// The daily expiry sweeps (slices 7b and 7c): certification and document reminders. Scheduled by
// the wiring migration through private.install_job_schedule() (ADR-0007), with a daily backup in
// vercel.json.
import { withCronRoute } from '@/lib/cron/with-cron-route';
import { runRecords } from '@/lib/cron/jobs';

export const runtime = 'nodejs';
export const maxDuration = 60;

export const GET = withCronRoute('records', runRecords);
