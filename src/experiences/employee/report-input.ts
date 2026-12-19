// Reading an incident report out of its form. Shared by the Server Action (typed now) and the
// offline sync (typed earlier, sent from the phone's queue), so both build exactly the same
// submit_incident input. Not a 'use server' file. The time zone always comes from the location.
import { firstIssue } from '@/lib/auth/schemas';
import { zonedLocalToUtc } from '@/lib/time';
import { str } from '@/experiences/admin/actions/helpers';
import { incidentSubmitSchema, partiesFromForm, type IncidentSubmit } from '@/domains/incidents';

/** The fields both report kinds share, once the location and its time zone are known. */
export function reportBasics(
  formData: FormData,
  place: { locationId: string; spaceId: string | null; activityId: string | null },
  timezone: string,
) {
  const local = str(formData, 'occurred_at').trim();
  return {
    location_id: place.locationId,
    occurred_at: (local === '' ? null : zonedLocalToUtc(local, timezone)) ?? undefined,
    summary: str(formData, 'summary'),
    space_id: place.spaceId,
    activity_id: place.activityId,
    parties: partiesFromForm(formData),
    client_submission_id: str(formData, 'client_submission_id').trim(),
  };
}

/** An incident report, checked with the same schema as the online form. */
export function incidentFromForm(
  formData: FormData,
  place: { locationId: string; spaceId: string | null; activityId: string | null },
  timezone: string,
): { ok: true; value: IncidentSubmit } | { ok: false; message: string } {
  const parsed = incidentSubmitSchema.safeParse({
    ...reportBasics(formData, place, timezone),
    incident_type_id: str(formData, 'incident_type_id').trim(),
    severity_id: str(formData, 'severity_id').trim(),
  });
  return parsed.success
    ? { ok: true, value: parsed.data }
    : { ok: false, message: firstIssue(parsed.error) };
}
