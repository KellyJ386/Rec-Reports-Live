// POST /api/offline-sync: replays what a phone queued while offline (slice 5d). This file holds
// the validation and the per-item decisions; ./deps.ts wires them to the domains and
// src/app/api/offline-sync/route.ts to the request. Pure apart from the deps, so vitest tests it.
//
// Every item is checked again as if it were typed now: the organization must be one of the
// caller's, the person's permission at the location is asked of the database, answers are read
// against the form the server holds (never a form from the phone), and the RPC decides the rest
// (closed or missed runs, limits, replays). Nothing typed is ever logged or sent back.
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

/** The request body. Accidents are not a kind: they are never queued. */
export const syncRequestSchema = z.strictObject({
  owner: z.uuid(),
  items: z
    .array(z.discriminatedUnion('kind', [checklistItem, incidentItem]))
    .min(1)
    .max(SYNC_BATCH),
});

export type SyncRequest = z.infer<typeof syncRequestSchema>;
export type ChecklistItem = z.infer<typeof checklistItem>;
export type IncidentItem = z.infer<typeof incidentItem>;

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
    module: 'checklists' | 'incidents',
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
};

export const NOT_YOURS = 'This was saved by someone else on this phone.';
export const NOT_IN_ORG = 'You are no longer a member of that organization.';
export const RUN_GONE = 'This checklist is not available any more.';
export const NO_CHECKLIST_ACCESS = 'You cannot fill in this checklist any more.';
export const NO_INCIDENT_ACCESS = 'You cannot report an incident at this location any more.';
export const BAD_PLACE = 'This report has no valid location. Fill it in again.';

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
 * The answer for every item, in order. Items are sent one by one: one refusal never stops the
 * rest. An unexpected error on one item leaves it to retry.
 */
export async function runOfflineSync(request: SyncRequest, deps: SyncDeps): Promise<SyncResult[]> {
  const results: SyncResult[] = [];
  const seen = new Set<string>();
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
      results.push(
        item.kind === 'checklist'
          ? await syncChecklist(item, membership.personId, deps)
          : await syncIncident(item, membership.personId, deps),
      );
    } catch {
      results.push({ client_submission_id: csid, status: 'retry', message: GENERIC_ERROR });
    }
  }
  return results;
}
