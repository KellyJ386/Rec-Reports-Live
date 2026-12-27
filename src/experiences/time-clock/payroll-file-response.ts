// Builds the payroll file (CSV or Excel) for a time clock admin. The person must be signed in with
// two-step sign-in finished. payroll_export checks the permission, leaves out hours that are not
// approved unless asked, and audits the call. The file is an attachment that is never cached; its
// name holds the place and the dates only. Nothing here logs a row.
import { getActiveOrganization, getSessionContext } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { sameSiteDownload } from '@/lib/photos/fetch-site';
import { DENIED_ERROR, TOO_FAST_ERROR } from '@/lib/db-errors';
import { FORMAT_TYPES, buildCsv, buildXlsx, slugText } from '@/domains/reports';
import {
  PAYROLL_COLUMNS,
  getPayrollFile,
  payrollFileQuerySchema,
  payrollFilename,
  payrollLines,
} from '@/domains/time-clock';

const NO_STORE = {
  'Cache-Control': 'private, no-store, max-age=0',
  'X-Content-Type-Options': 'nosniff',
};

function plain(status: number, text: string): Response {
  return new Response(text, {
    status,
    headers: { ...NO_STORE, 'Content-Type': 'text/plain; charset=utf-8' },
  });
}

export async function payrollFileResponse(request: Request): Promise<Response> {
  if (!sameSiteDownload(request.headers.get('sec-fetch-site'))) return plain(403, 'Not allowed.');
  const params = new URL(request.url).searchParams;
  const place = params.get('location') ?? '';
  const parsed = payrollFileQuerySchema.safeParse({
    location_id: place === 'all' ? null : place,
    period_start: params.get('period') ?? '',
    layout: params.get('layout') ?? '',
    format: params.get('format') ?? '',
    include_unapproved: params.get('unapproved') === 'yes',
  });
  if (!parsed.success) return plain(400, parsed.error.issues[0]?.message ?? 'Check the period.');
  const ctx = await getSessionContext(); // redirects to /sign-in when there is no session
  if (mfaStepPath(ctx.mfaStep)) return plain(401, 'Finish signing in first.');
  const active = await getActiveOrganization();
  if (!active) return plain(404, 'Not found.');

  const q = parsed.data;
  const result = await getPayrollFile(active.organizationId, q);
  if (!result.ok) {
    const status =
      result.message === DENIED_ERROR ? 403 : result.message === TOO_FAST_ERROR ? 429 : 400;
    return plain(status, result.message);
  }
  const lines = payrollLines(result.data, q.layout);
  if (lines.length === 0) {
    return plain(409, 'No approved hours in this pay period yet. Approve the timesheets first.');
  }
  const columns = PAYROLL_COLUMNS[q.layout];
  // Dates only: no column needs a time zone. No note line: a payroll import would read it as hours.
  const body =
    q.format === 'csv'
      ? buildCsv({ columns, rows: lines, timeZone: 'UTC' })
      : await buildXlsx({ sheetName: 'Payroll', columns, rows: lines, timeZone: 'UTC' });
  const filename = payrollFilename(
    result.data,
    q.location_id === null ? 'all-locations' : slugText(result.data.location_name ?? ''),
    q.format,
  );
  return new Response(typeof body === 'string' ? body : (body as BodyInit), {
    status: 200,
    headers: {
      ...NO_STORE,
      'Content-Type': FORMAT_TYPES[q.format],
      'Content-Disposition': `attachment; filename="${filename}"`,
    },
  });
}
