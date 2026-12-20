// The PDF of one incident report, for an incidents admin at its location. Recorded in the audit log.
import { reportPdfResponse } from '@/experiences/incidents/report-pdf';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

export async function GET(request: Request, { params }: { params: Promise<{ id: string }> }) {
  return reportPdfResponse(request, (await params).id, 'incident');
}
