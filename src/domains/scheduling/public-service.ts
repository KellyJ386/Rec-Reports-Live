// The public views' one read: public_facility_schedule, called as anon (no session) with the link
// token. Never logs the token or the answer. A wrong, rotated or turned-off token, a token of
// another kind, an archived location, the module switched off and a space filter that is not the
// location's all come back as `not_found`, so a page cannot tell them apart either.
import { createAnonClient } from '@/lib/supabase/anon';
import {
  isTokenShape,
  parsePublicSchedule,
  type PublicLinkKind,
  type PublicSchedule,
} from './public-links';

export type PublicRead =
  | { status: 'ok'; data: PublicSchedule }
  | { status: 'not_found' }
  | { status: 'slow_down' }
  | { status: 'error' };

export async function getPublicSchedule(
  token: string,
  kind: PublicLinkKind,
  spaceId: string | null = null,
): Promise<PublicRead> {
  if (!isTokenShape(token)) return { status: 'not_found' };
  const supabase = createAnonClient();
  const { data, error, status } = await supabase.rpc('public_facility_schedule', {
    p_token: token,
    p_kind: kind,
    p_space_id: spaceId,
  });
  if (error) {
    if (error.code === 'PT429' || status === 429) return { status: 'slow_down' };
    console.error('public schedule read failed', error.code ?? '');
    return { status: 'error' };
  }
  if (data === null) return { status: 'not_found' };
  const parsed = parsePublicSchedule(data);
  if (!parsed) {
    console.error('public schedule answer was not in the expected shape');
    return { status: 'error' };
  }
  return { status: 'ok', data: parsed };
}
