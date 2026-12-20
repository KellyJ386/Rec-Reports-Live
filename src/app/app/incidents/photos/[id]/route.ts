// One photo of an incident or accident report, for a person the database lets open it. An
// accident photo only for an accidents admin, and every request writes a "viewed" audit row.
import { openReportPhoto } from '@/domains/incidents';
import { servePhoto } from '@/lib/photos/route';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

export async function GET(request: Request, { params }: { params: Promise<{ id: string }> }) {
  return servePhoto(request, (await params).id, openReportPhoto);
}
