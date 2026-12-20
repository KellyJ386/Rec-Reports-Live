// The calendar feed: /feeds/<token>.ics, optionally ?space=<space id> (that space's bookings and
// those of its parent that hold it). No sign-in: read as anon through public_facility_schedule.
// RFC 5545 text from buildIcs. A link that does not work answers the same 404 whatever the reason.
// Short private caching, so a turned-off or replaced link stops within minutes even in a client.
import { z } from 'zod';
import { buildIcs, feedTokenOf, getPublicSchedule } from '@/domains/scheduling';
import { feedResponse } from '@/experiences/public/feed-response';

export const dynamic = 'force-dynamic';

const SPACE = z.guid();

export async function GET(request: Request, { params }: { params: Promise<{ file: string }> }) {
  const { file } = await params;
  const token = feedTokenOf(file);
  if (!token) return feedResponse({ status: 'not_found' });
  const space = new URL(request.url).searchParams.get('space');
  let spaceId: string | null = null;
  if (space !== null) {
    const parsed = SPACE.safeParse(space);
    if (!parsed.success) return feedResponse({ status: 'not_found' });
    spaceId = parsed.data;
  }
  const read = await getPublicSchedule(token, 'feed', spaceId);
  return feedResponse(read.status === 'ok' ? { status: 'ok', body: buildIcs(read.data) } : read);
}
