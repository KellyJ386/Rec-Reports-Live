// POST /api/offline-sync: replays what a phone queued while offline (slice 5d). This file holds
// the validation and the per-item decisions; ./deps.ts wires them to the domains and
// src/app/api/offline-sync/route.ts to the request. Pure apart from the deps, so vitest tests it.
//
// Every item is checked again as if it were typed now: the organization must be one of the
// caller's, the person's permission at the location is asked of the database, answers are read
// against the form the server holds (never a form from the phone), and the RPC decides the rest
// (closed or missed runs, limits, replays). Nothing typed is ever logged or sent back.
//
// Phase 14 adds daily log entries and handoffs (never a correction), headcounts, maintenance
// problem reports, readings (never a correction) and found items. Each is replayed through the same form reader as its Server Action, under the
// same permission, and its RPC treats a repeat of the submission id as the same submission.
import { z } from 'zod';
import { GENERIC_ERROR, TOO_FAST_ERROR, type Result } from '@/lib/db-errors';
import {
  MAX_ENTRIES,
  MAX_NAME,
  MAX_VALUE,
  SYNC_BATCH,
  type SyncResult,
} from '@/lib/offline/queue-logic';

const entries = z
  .array(z.tuple([z.string().min(1).max(MAX_NAME), z.string().max(MAX_VALUE)]))
  .max(MAX_ENTRIES);

const checklistItem = z.strictObject({
  kind: z.literal('checklist'),
  client_submission_id: z.uuid(),
  org_id: z.uuid(),
  run_id: z.uuid(),
  answers: entries,
});

const incidentItem = z.strictObject({
  kind: z.literal('incident'),
  client_submission_id: z.uuid(),
  org_id: z.uuid(),
  answers: entries,
});

const logEntryItem = z.strictObject({
  kind: z.literal('log_entry'),
  client_submission_id: z.uuid(),
  org_id: z.uuid(),
  answers: entries,
});

const headcountItem = z.strictObject({
  kind: z.literal('headcount'),
  client_submission_id: z.uuid(),
  org_id: z.uuid(),
  /** When the person pressed Save on the phone (its clock). The server never takes a later one. */
  counted_at: z.iso.datetime({ offset: true }),
  answers: entries,
});

const problemReportItem = z.strictObject({
  kind: z.literal('problem_report'),
  client_submission_id: z.uuid(),
  org_id: z.uuid(),
  answers: entries,
});

/** When the person pressed Save on the phone (its clock). The server never takes a later one. */
const savedAt = z.iso.datetime({ offset: true });

const readingItem = z.strictObject({
  kind: z.literal('reading'),
  client_submission_id: z.uuid(),
  org_id: z.uuid(),
  saved_at: savedAt,
  answers: entries,
});

const lostItem = z.strictObject({
  kind: z.literal('lost_item'),
  client_submission_id: z.uuid(),
  org_id: z.uuid(),
  saved_at: savedAt,
  answers: entries,
});

/** The request body. Accidents are not a kind: they are never queued. */
export const syncRequestSchema = z.strictObject({
  owner: z.uuid(),
  /** The phone's clock when it sent this (absent from an older page or worker). */
  sent_at: z.iso.datetime({ offset: true }).optional(),
  items: z
    .array(
      z.discriminatedUnion('kind', [
        checklistItem,
        incidentItem,
        logEntryItem,
        headcountItem,
        problemReportItem,
        readingItem,
        lostItem,
      ]),
    )
    .min(1)
    .max(SYNC_BATCH),
});

export type SyncRequest = z.infer<typeof syncRequestSchema>;
export type ChecklistItem = z.infer<typeof checklistItem>;
export type IncidentItem = z.infer<typeof incidentItem>;
export type LogEntryItem = z.infer<typeof logEntryItem>;
export type HeadcountItem = z.infer<typeof headcountItem>;
export type ProblemReportItem = z.infer<typeof problemReportItem>;
export type ReadingItem = z.infer<typeof readingItem>;
export type LostItem = z.infer<typeof lostItem>;

type PlaceItem = LogEntryItem | HeadcountItem | ProblemReportItem | ReadingItem | LostItem;

/** The Phase 14 kinds: one form at one location, sent through that module's RPC. */
export type PlaceKind = 'log_entry' | 'headcount' | 'problem_report' | 'reading' | 'lost_item';

type PlaceModule = 'daily_log' | 'headcounts' | 'maintenance' | 'readings' | 'lost_found';

/** Something with get/getAll/keys, like FormData: what the form readers expect. */
export type FormLike = FormData;

export type SyncDeps = {
  /** The signed-in auth user. */
  userId: string;
  /** The caller's organizations and their person in each. */
  memberships: readonly { organizationId: string; personId: string | null }[];
  /** 'error' (the lookup failed) is not a refusal: the item is tried again later. */
  checkPermission(
    orgId: string,
    locationId: string,
    module: 'checklists' | 'incidents' | PlaceModule,
    level: 'edit',
  ): Promise<'yes' | 'no' | 'error'>;
  /** The run this person already completed with this submission id, if any. */
  findRunBySubmission(
    orgId: string,
    personId: string,
    csid: string,
  ): Promise<Result<string | null>>;
  getRun(
    orgId: string,
    runId: string,
  ): Promise<Result<{ location_id: string; template_version_id: string } | null>>;
  /** Reads the answers against the run's own form version: typed answers, or a sentence. */
  checkRunAnswers(
    orgId: string,
    versionId: string,
    form: FormLike,
  ): Promise<{ ok: true; answers: Record<string, unknown> } | { ok: false; message: string }>;
  submitRun(runId: string, answers: Record<string, unknown>, csid: string): Promise<Result<string>>;
  /** The incident this person already reported with this submission id, if any. */
  findIncidentBySubmission(
    orgId: string,
    personId: string,
    csid: string,
  ): Promise<Result<string | null>>;
  /** Builds and sends the incident exactly as the online form does. */
  submitIncident(orgId: string, locationId: string, form: FormLike): Promise<Result<string>>;
  /** What this person already sent of this kind with this id, if anything. */
  findPlaceSubmission(
    kind: PlaceKind,
    orgId: string,
    personId: string,
    csid: string,
  ): Promise<Result<string | null>>;
  /**
   * Builds and sends the item exactly as its online form does (corrections refused). `at` is when
   * the headcount, reading or found item was saved on the phone, never later than now.
   */
  submitPlace(
    kind: PlaceKind,
    orgId: string,
    locationId: string,
    form: FormLike,
    at: string | null,
  ): Promise<Result<string>>;
};

export const NOT_YOURS = 'This was saved by someone else on this phone.';
export const NOT_IN_ORG = 'You are no longer a member of that organization.';
export const RUN_GONE = 'This checklist is not available any more.';
export const NO_CHECKLIST_ACCESS = 'You cannot fill in this checklist any more.';
export const NO_INCIDENT_ACCESS = 'You cannot report an incident at this location any more.';
export const BAD_PLACE = 'This report has no valid location. Fill it in again.';
export const NO_LOG_ACCESS = 'You cannot add to the log at this location any more.';
export const NO_HEADCOUNT_ACCESS = 'You cannot enter counts at this location any more.';
export const NO_READING_ACCESS = 'You cannot record readings at this location any more.';
export const NO_LOST_ITEM_ACCESS = 'You cannot log found items at this location any more.';
export const NO_PROBLEM_ACCESS = 'You cannot report a problem at this location any more.';

const PLACE_RULES: Record<PlaceKind, { module: PlaceModule; noAccess: string }> = {
  log_entry: { module: 'daily_log', noAccess: NO_LOG_ACCESS },
  headcount: { module: 'headcounts', noAccess: NO_HEADCOUNT_ACCESS },
  problem_report: { module: 'maintenance', noAccess: NO_PROBLEM_ACCESS },
  reading: { module: 'readings', noAccess: NO_READING_ACCESS },
  lost_item: { module: 'lost_found', noAccess: NO_LOST_ITEM_ACCESS },
};

/** Rebuilds the form the person filled in. The submission id comes from the item, not the form. */
export function formFrom(answers: readonly [string, string][], csid: string): FormData {
  const form = new FormData();
  for (const [name, value] of answers) {
    if (name !== 'client_submission_id') form.append(name, value);
  }
  form.set('client_submission_id', csid);
  return form;
}

/** A database refusal stays refused; a limit or an unknown failure is tried again later. */
export function resultFromFailure(csid: string, message: string): SyncResult {
  if (message === TOO_FAST_ERROR || message === GENERIC_ERROR)
    return { client_submission_id: csid, status: 'retry', message };
  return { client_submission_id: csid, status: 'refused', message };
}

const refused = (csid: string, message: string): SyncResult => ({
  client_submission_id: csid,
  status: 'refused',
  message,
});

const retry = (csid: string): SyncResult => ({
  client_submission_id: csid,
  status: 'retry',
  message: GENERIC_ERROR,
});

async function syncChecklist(item: ChecklistItem, personId: string, deps: SyncDeps) {
  const csid = item.client_submission_id;
  const prior = await deps.findRunBySubmission(item.org_id, personId, csid);
  if (!prior.ok) return resultFromFailure(csid, prior.message);
  if (prior.data)
    return { client_submission_id: csid, status: 'replayed', id: prior.data } as const;
  const run = await deps.getRun(item.org_id, item.run_id);
  if (!run.ok) return resultFromFailure(csid, run.message);
  if (!run.data) return refused(csid, RUN_GONE);
  const allowed = await deps.checkPermission(
    item.org_id,
    run.data.location_id,
    'checklists',
    'edit',
  );
  if (allowed === 'error') return retry(csid);
  if (allowed === 'no') return refused(csid, NO_CHECKLIST_ACCESS);
  const checked = await deps.checkRunAnswers(
    item.org_id,
    run.data.template_version_id,
    formFrom(item.answers, csid),
  );
  if (!checked.ok) return refused(csid, checked.message);
  const sent = await deps.submitRun(item.run_id, checked.answers, csid);
  if (!sent.ok) return resultFromFailure(csid, sent.message);
  return { client_submission_id: csid, status: 'ok', id: sent.data } as const;
}

async function syncIncident(item: IncidentItem, personId: string, deps: SyncDeps) {
  const csid = item.client_submission_id;
  const prior = await deps.findIncidentBySubmission(item.org_id, personId, csid);
  if (!prior.ok) return resultFromFailure(csid, prior.message);
  if (prior.data)
    return { client_submission_id: csid, status: 'replayed', id: prior.data } as const;
  const form = formFrom(item.answers, csid);
  // Every incident form has this field. Without it the item is not an incident report (a newer
  // kind sent by an older service worker that knew only checklists and incidents): leave it
  // waiting for the page, which sends it under its own kind.
  if (!form.has('incident_type_id')) return retry(csid);
  const location = z.guid().safeParse(String(form.get('location_id') ?? '').trim());
  if (!location.success) return refused(csid, BAD_PLACE);
  const allowed = await deps.checkPermission(item.org_id, location.data, 'incidents', 'edit');
  if (allowed === 'error') return retry(csid);
  if (allowed === 'no') return refused(csid, NO_INCIDENT_ACCESS);
  const sent = await deps.submitIncident(item.org_id, location.data, form);
  if (!sent.ok) return resultFromFailure(csid, sent.message);
  return { client_submission_id: csid, status: 'ok', id: sent.data } as const;
}

/**
 * A headcount's time from the phone, never later than now: a phone clock a little ahead must not
 * make the count "in the future" (the database refuses that). An older time stays as it is, so a
 * count sent hours later is not an over-capacity alert (the 2-hour window) and the database
 * refuses one more than 7 days old.
 */
/** How far back a queued headcount keeps its phone time; an older one is dated when it arrives. */
export const MAX_QUEUED_HEADCOUNT_AGE_MS = 12 * 60 * 60 * 1000;

/**
 * The time a queued headcount is recorded at: the phone's time, never later than the server's
 * clock, and never more than 12 hours back (an older or unreadable time becomes now, so a
 * hand-made item cannot backdate a count by days or use a stale time to skip the over-capacity
 * alert of a count that arrives now).
 */
export function countedAtNoLaterThanNow(countedAt: string, now = Date.now()): string {
  const at = Date.parse(countedAt);
  if (Number.isNaN(at) || at < now - MAX_QUEUED_HEADCOUNT_AGE_MS)
    return new Date(now).toISOString();
  return new Date(Math.min(at, now)).toISOString();
}

/**
 * How far the server's clock is ahead of the phone's (negative: the phone is ahead), from the
 * phone's own time of sending. Added to a time the phone saved, it cancels a wrong phone clock.
 */
export function phoneClockOffsetMs(sentAt: string | undefined, now = Date.now()): number {
  return sentAt === undefined ? 0 : now - Date.parse(sentAt);
}

function shifted(at: string, offsetMs: number): string {
  const ms = Date.parse(at) + offsetMs;
  // Beyond what a date can hold: leave it as it is, and the checks refuse it.
  return Number.isNaN(new Date(ms).getTime()) ? at : new Date(ms).toISOString();
}

/** The database's clock may be a moment behind this server's: "just now" stays in its past. */
const CLOCK_SLACK_MS = 5000;

/**
 * The phone's time for a reading or a found item, never later than the server's clock. An old time
 * stays old: the database refuses a reading more than 4 hours old and an item more than 30 days
 * old, which is better than a safety record with a time that is not true.
 */
export function savedNoLaterThanNow(at: string, now = Date.now()): string {
  return new Date(Math.min(Date.parse(at), now - CLOCK_SLACK_MS)).toISOString();
}

/** The time that goes with an item, for the kinds that have one. */
function timeOf(item: PlaceItem, offsetMs: number): string | null {
  if (item.kind === 'headcount') return countedAtNoLaterThanNow(shifted(item.counted_at, offsetMs));
  if (item.kind === 'reading' || item.kind === 'lost_item')
    return savedNoLaterThanNow(shifted(item.saved_at, offsetMs));
  return null;
}

async function syncPlace(item: PlaceItem, personId: string, deps: SyncDeps, offsetMs: number) {
  const csid = item.client_submission_id;
  const prior = await deps.findPlaceSubmission(item.kind, item.org_id, personId, csid);
  if (!prior.ok) return resultFromFailure(csid, prior.message);
  if (prior.data)
    return { client_submission_id: csid, status: 'replayed', id: prior.data } as const;
  const form = formFrom(item.answers, csid);
  const location = z.guid().safeParse(String(form.get('location_id') ?? '').trim());
  if (!location.success) return refused(csid, BAD_PLACE);
  const rules = PLACE_RULES[item.kind];
  const allowed = await deps.checkPermission(item.org_id, location.data, rules.module, 'edit');
  if (allowed === 'error') return retry(csid);
  if (allowed === 'no') return refused(csid, rules.noAccess);
  const sent = await deps.submitPlace(
    item.kind,
    item.org_id,
    location.data,
    form,
    timeOf(item, offsetMs),
  );
  if (!sent.ok) return resultFromFailure(csid, sent.message);
  return { client_submission_id: csid, status: 'ok', id: sent.data } as const;
}

function syncOne(
  item: SyncRequest['items'][number],
  personId: string,
  deps: SyncDeps,
  offsetMs: number,
) {
  switch (item.kind) {
    case 'checklist':
      return syncChecklist(item, personId, deps);
    case 'incident':
      return syncIncident(item, personId, deps);
    default:
      return syncPlace(item, personId, deps, offsetMs);
  }
}

/**
 * The answer for every item, in order. Items are sent one by one: one refusal never stops the
 * rest. An unexpected error on one item leaves it to retry.
 */
export async function runOfflineSync(request: SyncRequest, deps: SyncDeps): Promise<SyncResult[]> {
  const results: SyncResult[] = [];
  const seen = new Set<string>();
  const offsetMs = phoneClockOffsetMs(request.sent_at);
  for (const item of request.items) {
    const csid = item.client_submission_id;
    if (seen.has(csid)) continue;
    seen.add(csid);
    if (request.owner !== deps.userId) {
      results.push(refused(csid, NOT_YOURS));
      continue;
    }
    const membership = deps.memberships.find((m) => m.organizationId === item.org_id);
    if (!membership || !membership.personId) {
      results.push(refused(csid, NOT_IN_ORG));
      continue;
    }
    try {
      results.push(await syncOne(item, membership.personId, deps, offsetMs));
    } catch {
      results.push({ client_submission_id: csid, status: 'retry', message: GENERIC_ERROR });
    }
  }
  return results;
}
