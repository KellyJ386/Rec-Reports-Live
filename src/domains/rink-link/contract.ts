// The RinkReports add-on contract, version 1 (ADR-0010, docs/plans/rink-link.md). Pure: no network,
// no database. Everything that crosses between Rec Reports and RinkReports Pro is parsed here,
// strictly: an unknown key, kind, module or tile is refused, so no typed text, reading, name or note
// can arrive from RinkReports, and no address can be smuggled in as a tile.
import { z } from 'zod';

export const RINK_CONTRACT_VERSION = 1;

/** The five rink modules. A tile is always one of these names, never an address. */
export const RINK_TILES = [
  'refrigeration',
  'air_quality',
  'ice_operations',
  'ice_depth',
  'dasher_boards',
] as const;
export type RinkTile = (typeof RINK_TILES)[number];

export const RINK_TILE_LABELS: Readonly<Record<RinkTile, string>> = {
  refrigeration: 'Refrigeration',
  air_quality: 'Air quality',
  ice_operations: 'Ice operations',
  ice_depth: 'Ice depth',
  dasher_boards: 'Dasher boards',
};

export const RINK_ALERT_KINDS = [
  'reading_out_of_range',
  'log_missed',
  'check_failed',
  'alarm',
  'equipment_problem',
] as const;
export type RinkAlertKind = (typeof RINK_ALERT_KINDS)[number];

export const RINK_ALERT_KIND_LABELS: Readonly<Record<RinkAlertKind, string>> = {
  reading_out_of_range: 'Reading out of range',
  log_missed: 'Log missed',
  check_failed: 'Check failed',
  alarm: 'Alarm',
  equipment_problem: 'Equipment problem',
};

export function isRinkTile(v: unknown): v is RinkTile {
  return typeof v === 'string' && (RINK_TILES as readonly string[]).includes(v);
}

export function isRinkAlertKind(v: unknown): v is RinkAlertKind {
  return typeof v === 'string' && (RINK_ALERT_KINDS as readonly string[]).includes(v);
}

/** "Refrigeration: alarm" — the same words the database uses for a work order title. */
export function rinkAlertTitle(kind: string, module: string): string {
  const m = isRinkTile(module) ? RINK_TILE_LABELS[module] : 'Rink';
  const k = isRinkAlertKind(kind) ? RINK_ALERT_KIND_LABELS[kind].toLowerCase() : 'alert';
  return `${m}: ${k}`;
}

/** Fixed paths on the RinkReports side (the base address comes only from RINKREPORTS_URL). */
export const RINK_PATHS = {
  preview: '/api/rec-link/v1/pair/preview',
  claim: '/api/rec-link/v1/pair/claim',
  poll: '/api/rec-link/v1/poll',
  open: '/rec-link/v1/open',
  return: '/rec-link/v1/return',
} as const;

// ---------------------------------------------------------------------------
// Values
// ---------------------------------------------------------------------------

/** A secret or a pass: 43 characters of base64url (32 random bytes). */
export const rinkTokenSchema = z.string().regex(/^[A-Za-z0-9_-]{43}$/);
/** The phone's one-time value from RinkReports' cookie (at least 128 bits). */
export const rinkNonceSchema = z.string().regex(/^[A-Za-z0-9_-]{22,128}$/);
/** RinkReports' id for a rink, or for an alert. */
export const rinkRefSchema = z.string().regex(/^[A-Za-z0-9_-]{1,64}$/);

/**
 * A pairing code as a manager reads it out: letters and digits, spaces and dashes ignored, 8 to 32
 * characters. Upper-cased so "abcd-1234" and "ABCD 1234" are the same code.
 */
export const pairingCodeSchema = z
  .string()
  .transform((v) => v.replace(/[\s-]+/g, '').toUpperCase())
  .pipe(z.string().regex(/^[A-Z0-9]{8,32}$/, 'Enter the code from RinkReports.'));

const rinkNameSchema = z
  .string()
  .trim()
  .min(1)
  .max(200)
  .refine((v) => !/[\p{Cc}]/u.test(v), 'no control characters');

const isoTime = z.iso.datetime({ offset: true });
/** The same shape the database checks (at most 6 decimals), so a parsed alert is never refused there. */
const alertTime = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?(Z|[+-]\d{2}:\d{2})$/)
  .refine((v) => Number.isFinite(Date.parse(v)));

// ---------------------------------------------------------------------------
// Answers from RinkReports (parsed strictly: anything else is refused)
// ---------------------------------------------------------------------------

export const previewAnswerSchema = z.strictObject({
  version: z.literal(RINK_CONTRACT_VERSION),
  rink_name: rinkNameSchema,
});
export type PreviewAnswer = z.infer<typeof previewAnswerSchema>;

export const claimAnswerSchema = z.strictObject({
  version: z.literal(RINK_CONTRACT_VERSION),
  rink_ref: rinkRefSchema,
  rink_name: rinkNameSchema,
  /** The secret RinkReports sends when it swaps a pass. Only its sha256 is kept here. */
  rink_secret: rinkTokenSchema,
});
export type ClaimAnswer = z.infer<typeof claimAnswerSchema>;

const countSchema = z.strictObject({
  module: z.enum(RINK_TILES),
  needs_attention: z.number().int().min(0).max(100_000),
  missed_logs: z.number().int().min(0).max(100_000),
});

const alertSchema = z.strictObject({
  id: rinkRefSchema,
  kind: z.enum(RINK_ALERT_KINDS),
  module: z.enum(RINK_TILES),
  at: alertTime,
  tile: z.enum(RINK_TILES),
});
export type RinkAlertIn = z.infer<typeof alertSchema>;

export const pollAnswerSchema = z
  .strictObject({
    version: z.literal(RINK_CONTRACT_VERSION),
    link_state: z.enum(['waiting', 'confirmed', 'ended']),
    counts: z.array(countSchema).max(RINK_TILES.length).optional(),
    counts_as_of: isoTime.optional(),
    alerts: z.array(alertSchema).max(200).optional(),
  })
  .refine((a) => (a.counts === undefined) === (a.counts_as_of === undefined), {
    message: 'counts and counts_as_of come together',
  })
  .refine((a) => !a.counts || new Set(a.counts.map((c) => c.module)).size === a.counts.length, {
    message: 'one count per module',
  });
export type PollAnswer = z.infer<typeof pollAnswerSchema>;

// ---------------------------------------------------------------------------
// What Rec Reports sends
// ---------------------------------------------------------------------------

export type EndSession = { person_ref: string; before: string };

export type PollRequest = {
  version: typeof RINK_CONTRACT_VERSION;
  rec_link_id: string;
  rink_ref: string;
  state: 'pending' | 'active' | 'ended';
  want_counts: boolean;
  end_sessions: EndSession[];
};

const endSessionsSchema = z
  .array(z.strictObject({ person_ref: z.uuid(), before: z.string().min(1).max(40) }))
  .max(1000);

/** Builds the poll body from a worker_rink_links_due row (the secret goes in a header, not here). */
export function pollRequest(row: {
  linkId: string;
  rinkRef: string;
  state: string;
  wantCounts: boolean;
  endSessions: unknown;
}): PollRequest | null {
  if (row.state !== 'pending' && row.state !== 'active' && row.state !== 'ended') return null;
  const ends = endSessionsSchema.safeParse(row.endSessions ?? []);
  if (!ends.success || !rinkRefSchema.safeParse(row.rinkRef).success) return null;
  return {
    version: RINK_CONTRACT_VERSION,
    rec_link_id: row.linkId,
    rink_ref: row.rinkRef,
    state: row.state,
    want_counts: row.wantCounts,
    end_sessions: ends.data,
  };
}

// ---------------------------------------------------------------------------
// The pass swap (RinkReports' server calls /api/rink-link/v1/swap)
// ---------------------------------------------------------------------------

export const swapRequestSchema = z.strictObject({
  version: z.literal(RINK_CONTRACT_VERSION),
  rec_link_id: z.uuid(),
  pass: rinkTokenSchema,
  nonce: rinkNonceSchema,
});
export type SwapRequest = z.infer<typeof swapRequestSchema>;

/** What rink_pass_swap returns, checked again before it leaves. */
export const swapAnswerSchema = z.strictObject({
  version: z.literal(RINK_CONTRACT_VERSION),
  person_ref: z.uuid(),
  name: z.string().min(1).max(200),
  level: z.enum(['view', 'edit', 'admin']),
  aal2: z.boolean(),
  tile: z.enum(RINK_TILES),
});
export type SwapAnswer = z.infer<typeof swapAnswerSchema>;

/** The link secret from `Authorization: Bearer <secret>`, or null. */
export function bearerToken(header: string | null | undefined): string | null {
  const m = /^Bearer ([A-Za-z0-9_-]{43})$/.exec((header ?? '').trim());
  return m ? m[1]! : null;
}

// ---------------------------------------------------------------------------
// Addresses the browser goes to
// ---------------------------------------------------------------------------

/** The tile link: RinkReports sets the phone's one-time value, then sends the browser to /app/rink/pass. */
export function openTileUrl(base: string, linkId: string, tile: RinkTile): string {
  const u = new URL(RINK_PATHS.open, base);
  u.searchParams.set('link', linkId);
  u.searchParams.set('tile', tile);
  return u.href;
}

/** Back to RinkReports with the pass, on the fixed return path of the fixed address. */
export function returnUrl(base: string, linkId: string, pass: string): string {
  const u = new URL(RINK_PATHS.return, base);
  u.searchParams.set('link', linkId);
  u.searchParams.set('pass', pass);
  return u.href;
}

export const passRequestSchema = z.strictObject({
  link: z.uuid(),
  tile: z.enum(RINK_TILES),
  nonce: rinkNonceSchema,
});

// ---------------------------------------------------------------------------
// Words on the screen
// ---------------------------------------------------------------------------

export const NO_ANSWER_AFTER_MS = 60 * 60 * 1000;

/** True when RinkReports has not answered for an hour (counts must not be shown as current). */
export function isStale(lastAnswerAt: string | null, now: number): boolean {
  if (!lastAnswerAt) return true;
  const t = Date.parse(lastAnswerAt);
  return !Number.isFinite(t) || now - t > NO_ANSWER_AFTER_MS;
}

export const RINK_LINK_ERROR_TEXT: Readonly<Record<string, string>> = {
  not_set_up: 'RinkReports is not set up on this server yet.',
  network: 'RinkReports could not be reached.',
  timeout: 'RinkReports took too long to answer.',
  refused: 'RinkReports refused the request.',
  bad_answer: 'RinkReports sent an answer Rec Reports does not understand.',
  http: 'RinkReports had a problem answering.',
};

export const RINK_LINK_STATE_TEXT: Readonly<Record<string, string>> = {
  pending: 'Waiting for a RinkReports manager to confirm',
  active: 'Linked',
  ended: 'Unlinked',
};
