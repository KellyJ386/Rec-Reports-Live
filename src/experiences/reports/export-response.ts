// Builds the answer of /app/reports/export?location=&report=&from=&to=&format=csv|xlsx|pdf.
// The person must be signed in (two-step sign-in finished). report_export checks reports view and
// the export level on the source module (accidents: accidents admins only), spends one
// report_export write and writes the audit 'view' row before any byte is built. The file is an
// attachment that is never cached; its name holds the module, a slug of the location and the
// dates only. X-Export-Truncated: 1 when only the newest 2,000 rows are in it (the file says so too).
// Nothing here logs a row.
import { getActiveOrganization, getSessionContext } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { sameSiteDownload } from '@/lib/photos/fetch-site';
import { DENIED_ERROR, TOO_FAST_ERROR } from '@/lib/db-errors';
import {
  EXPORT_COLUMNS,
  FORMAT_TYPES,
  REPORT_LABELS,
  buildCsv,
  buildExportPdf,
  buildXlsx,
  countText,
  exportFilename,
  exportQuerySchema,
  exportReport,
  rangeText,
  truncatedNote,
} from '@/domains/reports';

function plain(status: number, text: string): Response {
  return new Response(text, {
    status,
    headers: {
      'Content-Type': 'text/plain; charset=utf-8',
      'Cache-Control': 'private, no-store, max-age=0',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

export async function reportExportResponse(request: Request): Promise<Response> {
  if (!sameSiteDownload(request.headers.get('sec-fetch-site'))) return plain(403, 'Not allowed.');
  const url = new URL(request.url);
  const parsed = exportQuerySchema.safeParse({
    location_id: url.searchParams.get('location') ?? '',
    report: url.searchParams.get('report') ?? '',
    from: url.searchParams.get('from') ?? '',
    to: url.searchParams.get('to') ?? '',
    format: url.searchParams.get('format') ?? '',
  });
  if (!parsed.success) return plain(400, parsed.error.issues[0]?.message ?? 'Check the dates.');
  const ctx = await getSessionContext(); // redirects to /sign-in when there is no session
  if (mfaStepPath(ctx.mfaStep)) return plain(401, 'Finish signing in first.');
  const active = await getActiveOrganization();
  if (!active) return plain(404, 'Not found.');

  const q = parsed.data;
  const result = await exportReport(q);
  if (!result.ok) {
    const status =
      result.message === DENIED_ERROR ? 403 : result.message === TOO_FAST_ERROR ? 429 : 400;
    return plain(status, result.message);
  }
  const data = result.data;
  const columns = EXPORT_COLUMNS[q.report];
  const note = data.truncated ? truncatedNote(data.row_count) : null;
  const title = REPORT_LABELS[q.report];

  let body: Uint8Array | string;
  if (q.format === 'csv') {
    body = buildCsv({ columns, rows: data.rows, timeZone: data.timezone, note });
  } else if (q.format === 'xlsx') {
    body = await buildXlsx({
      sheetName: title,
      columns,
      rows: data.rows,
      timeZone: data.timezone,
      note,
    });
  } else {
    body = await buildExportPdf({
      title,
      subtitle: `${data.location_name}. ${rangeText(q.from, q.to)}. ${countText(data.row_count)} ${data.row_count === 1 ? 'row' : 'rows'}. Times in ${data.timezone}.`,
      columns,
      rows: data.rows,
      timeZone: data.timezone,
      note,
    });
  }
  const filename = exportFilename(q.report, data.location_name, q.from, q.to, q.format);
  const headers: Record<string, string> = {
    'Content-Type': FORMAT_TYPES[q.format],
    'Content-Disposition': `attachment; filename="${filename}"`,
    'Cache-Control': 'private, no-store, max-age=0',
    'X-Content-Type-Options': 'nosniff',
  };
  if (data.truncated) headers['X-Export-Truncated'] = '1';
  return new Response(typeof body === 'string' ? body : (body as BodyInit), {
    status: 200,
    headers,
  });
}
