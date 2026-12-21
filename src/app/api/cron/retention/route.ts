// The nightly retention job: archives and purges records past their keep period (legal holds
// skipped) and proposes audit log deletions for two organization admins to approve.
import { withCronRoute } from '@/lib/cron/with-cron-route';
import { runRetention } from '@/lib/cron/jobs';

export const runtime = 'nodejs';
export const maxDuration = 60;
export const GET = withCronRoute('retention', runRetention);
