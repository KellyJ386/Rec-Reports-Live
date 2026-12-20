// The PDF of one accident report with its injury details and photos (Restricted), for an
// accidents admin at its location. The export, the injury details and every photo are recorded in
// the audit log; the file is never cached.
import { reportPdfResponse } from '@/experiences/incidents/report-pdf';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

export async function GET(request: Request, { params }: { params: Promise<{ id: string }> }) {
  return reportPdfResponse(request, (await params).id, 'accident');
}
