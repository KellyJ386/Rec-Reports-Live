// A report's rows as a CSV, Excel or PDF file. Checked and audited by report_export.
import { reportExportResponse } from '@/experiences/reports/export-response';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

export async function GET(request: Request) {
  return reportExportResponse(request);
}
