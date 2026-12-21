// One retention archive as a CSV file, for an organization audit_log admin (an accidents admin too
// for an accident archive). download_retention_archive checks who may read it and writes an audit
// "view" row on every call. The answer is never cached; the file name holds the kind, the month
// and a short id only. Nothing here logs the archive's contents.
import { z } from 'zod';
import { getActiveOrganization, getSessionContext } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { sameSiteDownload } from '@/lib/photos/fetch-site';
import { downloadRetentionArchive } from '@/domains/retention';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const FILE_NAME = /^[a-z_]{1,40}-\d{4}-\d{2}-[0-9a-f]{8}\.csv$/;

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

export async function GET(request: Request, { params }: { params: Promise<{ id: string }> }) {
  if (!sameSiteDownload(request.headers.get('sec-fetch-site'))) return plain(403, 'Not allowed.');
  const parsed = z.guid().safeParse((await params).id);
  if (!parsed.success) return plain(404, 'Not found.');
  const ctx = await getSessionContext(); // redirects to /sign-in when there is no session
  if (mfaStepPath(ctx.mfaStep)) return plain(401, 'Finish signing in first.');
  if (!(await getActiveOrganization())) return plain(404, 'Not found.');
  const result = await downloadRetentionArchive(parsed.data);
  if (!result.ok) return plain(403, result.message);
  if (!result.data) return plain(404, 'Not found.');
  const { file_name: name, csv, sha256 } = result.data;
  const fileName = FILE_NAME.test(name) ? name : `archive-${parsed.data.slice(0, 8)}.csv`;
  return new Response(csv, {
    status: 200,
    headers: {
      'Content-Type': 'text/csv; charset=utf-8',
      'Content-Disposition': `attachment; filename="${fileName}"`,
      'Cache-Control': 'private, no-store, max-age=0',
      'X-Content-Type-Options': 'nosniff',
      'X-Archive-SHA256': /^[0-9a-f]{64}$/.test(sha256) ? sha256 : '',
    },
  });
}
