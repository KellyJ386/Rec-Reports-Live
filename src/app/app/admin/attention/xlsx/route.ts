// "Download Excel" of the compare table on /app/admin/attention. See attention-file.ts.
import { attentionFileResponse } from '@/experiences/admin/attention-file';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

export async function GET(request: Request) {
  return attentionFileResponse(request, 'xlsx');
}
