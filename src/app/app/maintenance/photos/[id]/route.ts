// One photo of a work order, for its owner and the maintenance admins of its location.
import { openWorkOrderPhoto } from '@/domains/maintenance';
import { servePhoto } from '@/lib/photos/route';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

export async function GET(request: Request, { params }: { params: Promise<{ id: string }> }) {
  return servePhoto(request, (await params).id, openWorkOrderPhoto);
}
