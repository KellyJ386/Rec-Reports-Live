// Input validation for the admin forms of outside schedule imports. Mirrors the RPCs of
// supabase/migrations/20261224000100_schedule_imports.sql (docs/plans/schedule-imports.md,
// "Design"): same limits, same field names as the RPC parameters without the `p_`. The database
// stays the authority; these schemas reject bad input on the server before it reaches an RPC.
// Strict objects: unknown keys are rejected. Messages are plain sentences that never repeat what
// was typed: a feed link, a key and a secret are credentials.
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';

import { MAX_FEED_URL_CHARS, normalizeFeedUrl } from './logic';
import { BOOKING_KINDS, MATCH_TYPES, PROVIDERS, SOURCE_STATUSES } from './types';

export const MAX_SOURCE_NAME = 100;
export const MAX_DAYSMART_COMPANY = 100;
export const MAX_PATTERN = 200;
export const MAX_PRIORITY = 1000;
export const MAX_SECRET_CHARS = 500;
export const MAX_UPLOAD_BYTES = 5 * 1024 * 1024;
export const UPLOAD_EXTENSIONS = ['.ics', '.csv'] as const;

const ID = z.guid('Reload the page and try again');
const optionalId = z.guid('Reload the page and try again').nullable().optional();

function text(min: number, max: number, message: string) {
  return z.string().refine((v) => {
    const n = charLength(btrim(v));
    return n >= min && n <= max;
  }, message);
}

const kind = z.enum(BOOKING_KINDS, 'Choose a booking kind');
const matchType = z.enum(MATCH_TYPES, 'Choose exact, starts with or contains');
const priority = z
  .number('The priority must be a number from 0 to 1000')
  .int('The priority must be a number from 0 to 1000')
  .min(0, 'The priority must be a number from 0 to 1000')
  .max(MAX_PRIORITY, 'The priority must be a number from 0 to 1000');

// ---- sources ----

/** save_import_source. `daysmart_company` goes with DaySmart and only with it. */
export const sourceSaveSchema = z
  .strictObject({
    source_id: optionalId,
    location_id: ID,
    name: text(1, MAX_SOURCE_NAME, 'A name needs 1 to 100 characters'),
    provider: z.enum(PROVIDERS, 'Choose a feed link, a file or DaySmart'),
    default_space_id: optionalId,
    default_kind: kind,
    window_past_days: z
      .number('Days back must be a number from 0 to 31')
      .int('Days back must be a number from 0 to 31')
      .min(0, 'Days back must be a number from 0 to 31')
      .max(31, 'Days back must be a number from 0 to 31'),
    window_future_days: z
      .number('Days ahead must be a number from 1 to 400')
      .int('Days ahead must be a number from 1 to 400')
      .min(1, 'Days ahead must be a number from 1 to 400')
      .max(400, 'Days ahead must be a number from 1 to 400'),
    daysmart_company: z.string().nullable().optional(),
  })
  .superRefine((v, ctx) => {
    const company = v.daysmart_company == null ? '' : btrim(v.daysmart_company);
    if (v.provider === 'daysmart') {
      if (!/^[A-Za-z0-9_-]{1,100}$/.test(company)) {
        ctx.addIssue({
          code: 'custom',
          path: ['daysmart_company'],
          message: 'The company code is 1 to 100 letters, numbers, - or _',
        });
      }
    } else if (company !== '') {
      ctx.addIssue({
        code: 'custom',
        path: ['daysmart_company'],
        message: 'A company code is only for DaySmart',
      });
    }
  });

/** set_import_source_secret, an iCal feed: the link. webcal:// is turned into https:// first. */
export const feedSecretSchema = z.strictObject({
  source_id: ID,
  feed_url: z
    .string()
    .max(MAX_FEED_URL_CHARS * 2, 'That link is too long')
    .transform((raw, ctx) => {
      const r = normalizeFeedUrl(raw);
      if (!r.ok) {
        ctx.addIssue({ code: 'custom', message: r.error });
        return z.NEVER;
      }
      return r.url;
    }),
});

const keyText = (message: string) =>
  z
    .string()
    .refine((v) => {
      const t = v.trim();
      return t.length >= 1 && t.length <= MAX_SECRET_CHARS && !/[\s\u0000-\u001f]/.test(t);
    }, message)
    .transform((v) => v.trim());

/** set_import_source_secret, DaySmart: the key and the secret. */
export const daysmartSecretSchema = z.strictObject({
  source_id: ID,
  api_key: keyText('Enter the API key (no spaces)'),
  api_secret: keyText('Enter the API secret (no spaces)'),
});

/** "Test connection": a typed link on a location, nothing saved. */
export const testFeedSchema = z.strictObject({
  location_id: ID,
  /** A saved source of that location: its place and kind rules are used to map the events. */
  source_id: optionalId,
  feed_url: feedSecretSchema.shape.feed_url,
  default_space_id: optionalId,
  default_kind: kind.optional(),
  window_past_days: sourceSaveSchema.shape.window_past_days.optional(),
  window_future_days: sourceSaveSchema.shape.window_future_days.optional(),
});

/** set_import_source_status. */
export const sourceStatusSchema = z.strictObject({
  source_id: ID,
  status: z.enum(SOURCE_STATUSES, 'Choose active, paused or archived'),
});

/** "Sync now" for a feed or DaySmart source. */
export const syncNowSchema = z.strictObject({ source_id: ID });

/** confirm_import_removal: a one-time waiver for the count the admin saw. */
export const confirmRemovalSchema = z.strictObject({
  source_id: ID,
  max_removals: z
    .number('The number of bookings is not valid')
    .int('The number of bookings is not valid')
    .min(1, 'The number of bookings is not valid')
    .max(5000, 'The number of bookings is not valid'),
});

// ---- rules ----

const PATTERN_MESSAGE = 'A pattern needs 1 to 200 characters';

/** save_import_place_rule: the other system's place name -> a space. */
export const placeRuleSaveSchema = z.strictObject({
  rule_id: optionalId,
  source_id: ID,
  match_type: matchType,
  pattern: text(1, MAX_PATTERN, PATTERN_MESSAGE),
  space_id: ID,
  priority,
});

/** save_import_kind_rule: an event title -> a booking kind. */
export const kindRuleSaveSchema = z.strictObject({
  rule_id: optionalId,
  source_id: ID,
  match_type: matchType,
  pattern: text(1, MAX_PATTERN, PATTERN_MESSAGE),
  kind,
  priority,
});

export const ruleDeleteSchema = z.strictObject({ rule_id: ID });

// ---- file upload ----

/**
 * The file chosen for a `file` source: .ics or .csv, not empty, at most 5 MB. Checked on the
 * server from what the browser sent, and again on the text actually read (`bytes` there).
 */
export const uploadFileSchema = z.strictObject({
  source_id: ID,
  name: z
    .string()
    .refine(
      (n) => UPLOAD_EXTENSIONS.some((ext) => n.toLowerCase().endsWith(ext)),
      'Choose a .ics or .csv file',
    ),
  size: z
    .number('The file could not be read')
    .int('The file could not be read')
    .min(1, 'That file is empty')
    .max(MAX_UPLOAD_BYTES, 'That file is larger than 5 MB'),
});

/** The reader a file name selects, or null for any other name. */
export function fileFormatOf(name: string): 'ics' | 'csv' | null {
  const n = name.trim().toLowerCase();
  if (n.endsWith('.ics')) return 'ics';
  if (n.endsWith('.csv')) return 'csv';
  return null;
}

export type SourceSaveInput = z.infer<typeof sourceSaveSchema>;
export type FeedSecretInput = z.infer<typeof feedSecretSchema>;
export type DaysmartSecretInput = z.infer<typeof daysmartSecretSchema>;
export type PlaceRuleSaveInput = z.infer<typeof placeRuleSaveSchema>;
export type KindRuleSaveInput = z.infer<typeof kindRuleSaveSchema>;
