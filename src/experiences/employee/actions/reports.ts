'use server';

// Reporting an incident or an accident. The location comes from a hidden field that the server
// checks against the caller's access; the time zone comes from the location, never the browser.
//
// Injury details are Restricted: nothing here logs them, puts them in a message or a URL, or
// sends them back to the browser after a refusal (refuse() returns a sentence only).
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { firstIssue } from '@/lib/auth/schemas';
import { zonedLocalToUtc } from '@/lib/time';
import {
  BAD_ID,
  activeOrgId,
  bad,
  guid,
  optionalGuid,
  str,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import {
  accidentSubmitSchema,
  addReportNote,
  detailsFromForm,
  incidentSubmitSchema,
  noteSchema,
  partiesFromForm,
  submitAccident,
  submitIncident,
} from '@/domains/incidents';
import { getLocation } from '@/domains/organizations';

function refresh() {
  revalidatePath('/app/incidents', 'layout');
  revalidatePath('/app');
}

/** A refusal that carries a sentence and nothing the person typed. */
function refuse(message: string): AdminFormState {
  return { ok: false, message };
}

type Common = {
  location_id: string;
  occurred_at: string | undefined;
  summary: string;
  space_id: string | null;
  activity_id: string | null;
  parties: Record<string, unknown>[];
  client_submission_id: string;
  timezone: string;
};

async function common(
  orgId: string,
  formData: FormData,
  module: 'incidents' | 'accidents',
): Promise<{ ok: true; value: Common } | { ok: false; state: AdminFormState }> {
  const locationId = guid(formData, 'location_id');
  const spaceId = optionalGuid(formData, 'space_id');
  const activityId = optionalGuid(formData, 'activity_id');
  if (!locationId || spaceId === undefined || activityId === undefined) {
    return { ok: false, state: refuse(BAD_ID) };
  }
  await requireModulePermission(orgId, locationId, module, 'edit');
  const place = await getLocation(orgId, locationId);
  if (!place.ok || !place.data) return { ok: false, state: refuse(BAD_ID) };
  const timezone = place.data.timezone;
  const local = str(formData, 'occurred_at').trim();
  return {
    ok: true,
    value: {
      location_id: locationId,
      occurred_at: (local === '' ? null : zonedLocalToUtc(local, timezone)) ?? undefined,
      summary: str(formData, 'summary'),
      space_id: spaceId,
      activity_id: activityId,
      parties: partiesFromForm(formData),
      client_submission_id: str(formData, 'client_submission_id').trim(),
      timezone,
    },
  };
}

/** Report an incident. A repeat with the same submission id returns the first report. */
export async function submitIncidentAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const c = await common(orgId, formData, 'incidents');
  if (!c.ok) return c.state;
  const { timezone: _timezone, ...rest } = c.value;
  void _timezone;
  const parsed = incidentSubmitSchema.safeParse({
    ...rest,
    incident_type_id: str(formData, 'incident_type_id').trim(),
    severity_id: str(formData, 'severity_id').trim(),
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await submitIncident(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`/app/incidents/${result.data}?sent=1`);
}

/** Report an accident. Only sentences come back on a refusal: never the details. */
export async function submitAccidentAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const c = await common(orgId, formData, 'accidents');
  if (!c.ok) return c.state;
  const { timezone, ...rest } = c.value;
  const membership = await requireModulePermission(orgId, c.value.location_id, 'accidents', 'edit');
  const severity = optionalGuid(formData, 'severity_id');
  if (severity === undefined) return refuse(BAD_ID);
  const parsed = accidentSubmitSchema.safeParse({
    ...rest,
    severity_id: severity,
    details: detailsFromForm(formData, {
      toUtc: (local) => zonedLocalToUtc(local, timezone),
      me: membership.personId,
    }),
  });
  if (!parsed.success) return refuse(firstIssue(parsed.error));
  const result = await submitAccident(parsed.data);
  if (!result.ok) return refuse(result.message);
  refresh();
  redirect(`/app/incidents/${result.data}?sent=1`);
}

/** A note on your own incident report. */
export async function addMyNoteAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const id = guid(formData, 'incident_id');
  if (!id) return bad(formData, BAD_ID);
  const parsed = noteSchema.safeParse({ incident_id: id, body: str(formData, 'body') });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await addReportNote(parsed.data.incident_id, parsed.data.body);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(`/app/incidents/${id}`);
  void orgId;
  return { ok: true, message: 'Note added.' };
}
