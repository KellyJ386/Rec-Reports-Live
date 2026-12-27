// A person's own shifts for their calendar app: /feeds/shifts/<token>.ics (Phase 8). No sign-in:
// read as anon through staff_shift_feed. An address that does not work answers the same 404
// whatever the reason. The proxy skips /feeds/ (no cookies are read or written).
import { buildShiftIcs, readShiftFeed, shiftFeedTokenOf } from '@/domains/staffing';
import { feedResponse } from '@/experiences/public/feed-response';

export const dynamic = 'force-dynamic';

export async function GET(_request: Request, { params }: { params: Promise<{ file: string }> }) {
  const { file } = await params;
  const token = shiftFeedTokenOf(file);
  if (!token) return feedResponse({ status: 'not_found' });
  const read = await readShiftFeed(token);
  return feedResponse(
    read.status === 'ok' ? { status: 'ok', body: buildShiftIcs(read.data) } : read,
  );
}
