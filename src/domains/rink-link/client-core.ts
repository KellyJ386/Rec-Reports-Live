// Calls to RinkReports Pro, with the network injected so the rules are unit tested. Every call is a
// POST of JSON to one fixed path of the one configured address, with no redirect followed (the
// guarded fetch refuses any 3xx for a POST), an 8-second budget and a 256 KB answer cap. A failure
// is one code from a fixed list: never the address, the body, a secret or RinkReports' own words.
import type { z } from 'zod';
import {
  FetchError,
  type PinnedFetchOptions,
  type PinnedFetchResult,
} from '@/lib/net/pinned-fetch-core';
import {
  RINK_CONTRACT_VERSION,
  RINK_PATHS,
  claimAnswerSchema,
  pollAnswerSchema,
  previewAnswerSchema,
  type ClaimAnswer,
  type PollAnswer,
  type PollRequest,
  type PreviewAnswer,
} from './contract';

export type RinkCallError =
  'not_set_up' | 'network' | 'timeout' | 'refused' | 'bad_answer' | 'http';
export type RinkCall<T> = { ok: true; data: T } | { ok: false; error: RinkCallError };

export type RinkFetch = (url: string, opts: PinnedFetchOptions) => Promise<PinnedFetchResult>;

export const RINK_CALL_LIMITS = { timeoutMs: 8_000, maxBytes: 256 * 1024 } as const;

function errorOf(e: unknown): RinkCallError {
  if (!(e instanceof FetchError)) return 'network';
  switch (e.code) {
    case 'timeout':
      return 'timeout';
    case 'http_status':
      return e.status === 401 ||
        e.status === 403 ||
        e.status === 404 ||
        e.status === 409 ||
        e.status === 410
        ? 'refused'
        : 'http';
    case 'redirect_invalid':
    case 'too_many_redirects':
    case 'redirect_unparseable':
    case 'rejected':
    case 'too_large':
    case 'unsupported_encoding':
      return 'bad_answer';
    default:
      return 'network';
  }
}

async function post<T>(
  deps: { baseUrl: string | null; fetch: RinkFetch },
  path: string,
  body: unknown,
  schema: z.ZodType<T>,
  secret?: string,
): Promise<RinkCall<T>> {
  if (!deps.baseUrl) return { ok: false, error: 'not_set_up' };
  const url = new URL(path, deps.baseUrl).href;
  let res: PinnedFetchResult;
  try {
    res = await deps.fetch(url, {
      method: 'POST',
      body: new TextEncoder().encode(JSON.stringify(body)),
      timeoutMs: RINK_CALL_LIMITS.timeoutMs,
      maxBytes: RINK_CALL_LIMITS.maxBytes,
      headers: {
        'Content-Type': 'application/json',
        Accept: 'application/json',
        'X-Rink-Link-Version': String(RINK_CONTRACT_VERSION),
        ...(secret ? { Authorization: `Bearer ${secret}` } : {}),
      },
      acceptResponse: ({ headers }) => {
        const type = (headers['content-type'] ?? '').toLowerCase();
        if (!type.startsWith('application/json')) {
          throw new FetchError('rejected', 'The answer is not JSON.');
        }
      },
    });
  } catch (e) {
    return { ok: false, error: errorOf(e) };
  }
  let json: unknown;
  try {
    json = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(res.body));
  } catch {
    return { ok: false, error: 'bad_answer' };
  }
  const parsed = schema.safeParse(json);
  return parsed.success ? { ok: true, data: parsed.data } : { ok: false, error: 'bad_answer' };
}

export function createRinkClient(deps: { baseUrl: string | null; fetch: RinkFetch }) {
  return {
    /** The rink's name for a pairing code, before anything is linked. Uses up a try at RinkReports. */
    preview(code: string): Promise<RinkCall<PreviewAnswer>> {
      return post(
        deps,
        RINK_PATHS.preview,
        { version: RINK_CONTRACT_VERSION, code },
        previewAnswerSchema,
      );
    },
    /**
     * Claims a pairing code: sends the link's id, the secret Rec Reports will send, and the names a
     * RinkReports manager sees before confirming. Answers the rink's id, its name and its secret.
     */
    claim(input: {
      code: string;
      linkId: string;
      sendSecret: string;
      organizationName: string;
      locationName: string;
    }): Promise<RinkCall<ClaimAnswer>> {
      return post(
        deps,
        RINK_PATHS.claim,
        {
          version: RINK_CONTRACT_VERSION,
          code: input.code,
          rec_link_id: input.linkId,
          rec_secret: input.sendSecret,
          organization_name: input.organizationName.slice(0, 200),
          location_name: input.locationName.slice(0, 200),
        },
        claimAnswerSchema,
      );
    },
    /** The every-5-minutes call: link state, counts when asked, new alerts; sessions to end go along. */
    poll(request: PollRequest, sendSecret: string): Promise<RinkCall<PollAnswer>> {
      return post(deps, RINK_PATHS.poll, request, pollAnswerSchema, sendSecret);
    },
  };
}
export type RinkClient = ReturnType<typeof createRinkClient>;
