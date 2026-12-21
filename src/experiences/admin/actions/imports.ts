'use server';

// Outside schedule imports (facility_schedule = admin at the source's location). The location
// comes from a hidden field the server checks against the caller's access, and every source or
// rule must belong to that location; the database checks again. A feed link, a DaySmart key and
// a secret are read from the form, sent to the database and dropped: never echoed back into the
// form (the state returned after a refusal leaves those fields out), never logged.
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import type { Result } from '@/lib/db-errors';
import {
  BAD_ID,
  activeOrgId,
  bad,
  fromResult,
  good,
  guid,
  optionalGuid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import { getLocationsWithPermission } from '../access';
import {
  confirmRemoval,
  confirmRemovalSchema,
  deleteKindRule,
  deletePlaceRule,
  getSource,
  listKindRules,
  listPlaceRules,
  saveKindRule,
  savePlaceRule,
  saveSource,
  setDaysmartKeys,
  setFeedLink,
  setSourceStatus,
  syncNow,
  testFeed,
  uploadFile,
  type PreviewResult,
  type SourceRow,
  type SyncSummary,
} from '@/domains/schedule-imports';

const PATH = '/app/admin/facility/imports';

/** Fields that hold a credential: never sent back to the form after a refusal. */
const SECRET_FIELDS = new Set(['feed_url', 'api_key', 'api_secret']);

/** A refusal that leaves credentials out of the values the form restores. */
function refuse(formData: FormData, message: string): AdminFormState {
  const state = bad(formData, message);
  if (state.values) {
    for (const key of SECRET_FIELDS) delete state.values[key];
  }
  return state;
}

function answer(
  formData: FormData,
  result: Result<unknown>,
  successMessage: string,
): AdminFormState {
  const state = fromResult(formData, result, successMessage);
  if (!state.ok && state.values) {
    for (const key of SECRET_FIELDS) delete state.values[key];
  }
  return state;
}

/** A whole number from a text box; NaN (refused by the schema) for anything else. */
function wholeNumber(text: string): number {
  const t = text.trim();
  return /^\d{1,5}$/.test(t) ? Number(t) : Number.NaN;
}

/** The admin check and the source, which must belong to the location in the form. */
async function sourceAt(
  formData: FormData,
): Promise<
  | { ok: true; orgId: string; locationId: string; source: SourceRow }
  | { ok: false; state: AdminFormState }
> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const sourceId = guid(formData, 'source_id');
  if (!locationId || !sourceId) return { ok: false, state: refuse(formData, BAD_ID) };
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'admin');
  const found = await getSource(orgId, sourceId);
  if (!found.ok) return { ok: false, state: refuse(formData, found.message) };
  if (!found.data || found.data.location_id !== locationId) {
    return { ok: false, state: refuse(formData, BAD_ID) };
  }
  return { ok: true, orgId, locationId, source: found.data };
}

function revalidate(sourceId?: string) {
  revalidatePath(PATH);
  revalidatePath('/app/admin');
  revalidatePath('/app/facility');
  if (sourceId) revalidatePath(`${PATH}/${sourceId}`);
}

// ---- sources ----

/** Add a source (no `source_id`) or change one: name, default space and kind, window. */
export async function saveSourceAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return refuse(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'admin');
  const sourceId = optionalGuid(formData, 'source_id');
  const spaceId = optionalGuid(formData, 'default_space_id');
  if (sourceId === undefined || spaceId === undefined) return refuse(formData, BAD_ID);
  const company = str(formData, 'daysmart_company').trim();
  const result = await saveSource({
    source_id: sourceId,
    location_id: locationId,
    name: str(formData, 'name'),
    provider: str(formData, 'provider'),
    default_space_id: spaceId,
    default_kind: str(formData, 'default_kind'),
    window_past_days: wholeNumber(str(formData, 'window_past_days')),
    window_future_days: wholeNumber(str(formData, 'window_future_days')),
    daysmart_company: company === '' ? null : company,
  });
  if (result.ok) revalidate();
  return answer(
    formData,
    result,
    sourceId ? 'Saved.' : 'Added. Now add the feed link or keys, and a place rule.',
  );
}

/** Set (or replace) the feed link of a calendar feed source. The link is never shown again. */
export async function setFeedLinkAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await sourceAt(formData);
  if (!at.ok) return at.state;
  if (at.source.provider !== 'ical_feed')
    return refuse(formData, 'This source does not use a link.');
  const result = await setFeedLink({
    source_id: at.source.id,
    feed_url: str(formData, 'feed_url'),
  });
  if (result.ok) revalidate(at.source.id);
  return answer(formData, result, 'Link saved.');
}

/** Set (or replace) the DaySmart key and secret. They are never shown again. */
export async function setDaysmartKeysAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await sourceAt(formData);
  if (!at.ok) return at.state;
  if (at.source.provider !== 'daysmart') return refuse(formData, 'This source does not use keys.');
  const result = await setDaysmartKeys({
    source_id: at.source.id,
    api_key: str(formData, 'api_key'),
    api_secret: str(formData, 'api_secret'),
  });
  if (result.ok) revalidate(at.source.id);
  return answer(formData, result, 'Keys saved.');
}

/** Pause, resume or archive. Archiving removes the future imported bookings and needs the box ticked. */
export async function setSourceStatusAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await sourceAt(formData);
  if (!at.ok) return at.state;
  const status = str(formData, 'status');
  if (status === 'archived' && formData.get('confirm') !== 'yes') {
    return refuse(formData, 'Tick the box to confirm.');
  }
  const result = await setSourceStatus({ source_id: at.source.id, status });
  if (result.ok) revalidate(at.source.id);
  return answer(
    formData,
    result,
    status === 'archived'
      ? 'Archived. Its future bookings were removed.'
      : status === 'paused'
        ? 'Paused.'
        : 'Turned on.',
  );
}

/** "Confirm removal of N bookings": a one-time waiver for the count the admin saw. */
export async function confirmRemovalAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await sourceAt(formData);
  if (!at.ok) return at.state;
  const parsed = confirmRemovalSchema.safeParse({
    source_id: at.source.id,
    max_removals: wholeNumber(str(formData, 'max_removals')),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  if (formData.get('confirm') !== 'yes') return refuse(formData, 'Tick the box to confirm.');
  const result = await confirmRemoval(parsed.data);
  if (result.ok) revalidate(at.source.id);
  return answer(
    formData,
    result,
    'Confirmed. Now press "Sync now" within 15 minutes to remove them.',
  );
}

// ---- sync, test, upload ----

export type SyncState = AdminFormState & { summary?: SyncSummary };

/** "Sync now": the person's own session starts the run (admin and rate limit checked there). */
export async function syncNowAction(_previous: SyncState, formData: FormData): Promise<SyncState> {
  const at = await sourceAt(formData);
  if (!at.ok) return at.state;
  if (at.source.provider === 'file') return refuse(formData, 'Upload a file for this source.');
  const result = await syncNow({ source_id: at.source.id });
  revalidate(at.source.id);
  if (!result.ok) return refuse(formData, result.message);
  const summary = result.data;
  return summary.kind === 'ok'
    ? { ...good(summary.message), summary }
    : { ok: false, message: summary.message, summary };
}

export type TestState = {
  ok?: boolean;
  message?: string;
  preview?: Extract<PreviewResult, { ok: true }>;
};

/**
 * "Test connection" for a typed link: shows the first events and the place names found, saves
 * nothing. With a `source_id` the source's rules and defaults are used. The link is not echoed.
 */
export async function testConnectionAction(
  _previous: TestState,
  formData: FormData,
): Promise<TestState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const sourceId = optionalGuid(formData, 'source_id');
  if (!locationId || sourceId === undefined) return { ok: false, message: BAD_ID };
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'admin');
  const places = await getLocationsWithPermission(orgId, 'facility_schedule', 'admin');
  const location = places.ok ? places.data.find((l) => l.id === locationId) : undefined;
  if (!location) return { ok: false, message: 'That location could not be found.' };
  const result = await testFeed(
    orgId,
    { id: location.id, timezone: location.timezone },
    { location_id: locationId, source_id: sourceId, feed_url: str(formData, 'feed_url') },
  );
  if (!result.ok) return { ok: false, message: result.message };
  if (!result.data.ok) return { ok: false, message: result.data.message };
  return { ok: true, message: 'The link works. Nothing was saved.', preview: result.data };
}

/** The most a Server Action takes (next.config.ts serverActions.bodySizeLimit is 3 MB). */
const UPLOAD_ACTION_MAX_BYTES = 2_900_000;

/** Upload an .ics or .csv for a `file` source. */
export async function uploadFileAction(
  _previous: SyncState,
  formData: FormData,
): Promise<SyncState> {
  const at = await sourceAt(formData);
  if (!at.ok) return at.state;
  if (at.source.provider !== 'file')
    return refuse(formData, 'This source reads a link, not a file.');
  const file = formData.get('file');
  if (!(file instanceof File) || file.size === 0)
    return refuse(formData, 'Choose a file to import.');
  if (file.size > UPLOAD_ACTION_MAX_BYTES) {
    return refuse(formData, 'That file is larger than 2.9 MB. Split it into two files.');
  }
  let text: string;
  try {
    text = await file.text();
  } catch {
    return refuse(formData, 'The file could not be read.');
  }
  const result = await uploadFile({
    source_id: at.source.id,
    name: file.name,
    size: file.size,
    text,
  });
  revalidate(at.source.id);
  if (!result.ok) return refuse(formData, result.message);
  const summary = result.data;
  return summary.kind === 'ok'
    ? { ...good(summary.message), summary }
    : { ok: false, message: summary.message, summary };
}

// ---- rules ----

type RuleKind = 'place' | 'kind';

/** The rule must belong to the source of this location (the database checks too). */
async function ruleBelongs(
  orgId: string,
  sourceId: string,
  ruleId: string,
  type: RuleKind,
): Promise<boolean> {
  const rows =
    type === 'place' ? await listPlaceRules(orgId, sourceId) : await listKindRules(orgId, sourceId);
  return rows.ok && rows.data.some((r) => r.id === ruleId);
}

export async function savePlaceRuleAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await sourceAt(formData);
  if (!at.ok) return at.state;
  const ruleId = optionalGuid(formData, 'rule_id');
  if (ruleId === undefined) return refuse(formData, BAD_ID);
  if (ruleId && !(await ruleBelongs(at.orgId, at.source.id, ruleId, 'place'))) {
    return refuse(formData, BAD_ID);
  }
  const result = await savePlaceRule({
    rule_id: ruleId,
    source_id: at.source.id,
    match_type: str(formData, 'match_type'),
    pattern: str(formData, 'pattern'),
    space_id: str(formData, 'space_id').trim(),
    priority: str(formData, 'priority').trim() === '' ? 0 : wholeNumber(str(formData, 'priority')),
  });
  if (result.ok) revalidate(at.source.id);
  return answer(formData, result, ruleId ? 'Saved.' : 'Added.');
}

export async function deletePlaceRuleAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await sourceAt(formData);
  if (!at.ok) return at.state;
  const ruleId = guid(formData, 'rule_id');
  if (!ruleId || !(await ruleBelongs(at.orgId, at.source.id, ruleId, 'place'))) {
    return refuse(formData, BAD_ID);
  }
  const result = await deletePlaceRule({ rule_id: ruleId });
  if (result.ok) revalidate(at.source.id);
  return answer(formData, result, 'Deleted.');
}

export async function saveKindRuleAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await sourceAt(formData);
  if (!at.ok) return at.state;
  const ruleId = optionalGuid(formData, 'rule_id');
  if (ruleId === undefined) return refuse(formData, BAD_ID);
  if (ruleId && !(await ruleBelongs(at.orgId, at.source.id, ruleId, 'kind'))) {
    return refuse(formData, BAD_ID);
  }
  const result = await saveKindRule({
    rule_id: ruleId,
    source_id: at.source.id,
    match_type: str(formData, 'match_type'),
    pattern: str(formData, 'pattern'),
    kind: str(formData, 'kind'),
    priority: str(formData, 'priority').trim() === '' ? 0 : wholeNumber(str(formData, 'priority')),
  });
  if (result.ok) revalidate(at.source.id);
  return answer(formData, result, ruleId ? 'Saved.' : 'Added.');
}

export async function deleteKindRuleAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await sourceAt(formData);
  if (!at.ok) return at.state;
  const ruleId = guid(formData, 'rule_id');
  if (!ruleId || !(await ruleBelongs(at.orgId, at.source.id, ruleId, 'kind'))) {
    return refuse(formData, BAD_ID);
  }
  const result = await deleteKindRule({ rule_id: ruleId });
  if (result.ok) revalidate(at.source.id);
  return answer(formData, result, 'Deleted.');
}
