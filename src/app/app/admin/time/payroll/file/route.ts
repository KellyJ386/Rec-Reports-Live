// The payroll file: /app/admin/time/payroll/file?location=&period=&layout=&format=[&unapproved=yes].
// payroll_export checks the permission and writes the audit row before any byte is built.
import { payrollFileResponse } from '@/experiences/time-clock/payroll-file-response';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

export async function GET(request: Request) {
  return payrollFileResponse(request);
}
