import { withCronRoute } from '@/lib/cron/with-cron-route';
import { runReadings } from '@/lib/cron/jobs';

export const runtime = 'nodejs';
export const maxDuration = 60;

export const GET = withCronRoute('readings', runReadings);
