import 'server-only';
// The real dependencies of the offline sync (./core.ts): the caller's own session, the domain
// services and the same form readers as the online Server Actions. RLS applies to every read and
// the RPCs check permission, limits and replays again.
import { getSessionContext } from '@/lib/auth';
import { checkPermission } from '@/experiences/admin/access';
import { optionalGuid } from '@/experiences/admin/actions/helpers';
import { incidentFromForm } from '@/experiences/employee/report-input';
import { logEntryFromForm } from '@/experiences/employee/log-input';
import { headcountFromForm } from '@/experiences/employee/headcount-input';
import { problemFromForm } from '@/experiences/employee/problem-input';
import { readingInputFromForm } from '@/experiences/employee/reading-input';
import { lostItemFromForm } from '@/experiences/employee/lost-item-input';
import { findEntryBySubmission, postEntry } from '@/domains/daily-log';
import { findCountBySubmission, listPoints, recordCount } from '@/domains/headcounts';
import { findProblemBySubmission, reportProblem } from '@/domains/maintenance';
import { answersFromForm, findRunBySubmission, getRun, submitRun } from '@/domains/checklists';
import { buildAnswersSchema, getFormVersionsByIds } from '@/domains/forms';
import { findIncidentBySubmission, submitIncident } from '@/domains/incidents';
import { findReadingBySubmission, listReadingTypes, recordReading } from '@/domains/readings';
import { recordLostItem } from '@/domains/lost-found';
import { getLocation } from '@/domains/organizations';
import { ok } from '@/lib/db-errors';
import type { PlaceKind, SyncDeps } from './core';

const FORM_GONE = 'This checklist form could not be found. Fill it in again online.';
const BAD_CHOICE = 'Reload the page and try again.';

async function submitPlace(
  kind: PlaceKind,
  orgId: string,
  locationId: string,
  form: FormData,
  at: string | null,
) {
  switch (kind) {
    case 'log_entry': {
      // A correction is online only (the phone never queues one; refused here as well).
      const parsed = logEntryFromForm(form, { locationId, allowCorrection: false });
      return parsed.ok ? postEntry(parsed.value) : parsed;
    }
    case 'headcount': {
      const parsed = await headcountFromForm(form, {
        locationId,
        countedAt: at,
        loadPoints: () => listPoints(orgId, locationId),
      });
      return parsed.ok ? recordCount(parsed.value) : parsed;
    }
    case 'problem_report': {
      const parsed = problemFromForm(form, { locationId });
      return parsed.ok ? reportProblem(parsed.value) : parsed;
    }
    case 'reading': {
      const place = await getLocation(orgId, locationId);
      if (!place.ok) return place;
      if (!place.data) return { ok: false as const, message: BAD_CHOICE };
      const nowMs = Date.now();
      const parsed = await readingInputFromForm(form, {
        timeZone: place.data.timezone,
        nowMs,
        savedAt: at ?? new Date(nowMs).toISOString(),
        loadTypes: () => listReadingTypes(orgId, locationId, { activeOnly: true }),
      });
      return parsed.ok ? recordReading(parsed.value) : parsed;
    }
    case 'lost_item': {
      const place = await getLocation(orgId, locationId);
      if (!place.ok) return place;
      if (!place.data) return { ok: false as const, message: BAD_CHOICE };
      const parsed = lostItemFromForm(form, {
        locationId,
        timeZone: place.data.timezone,
        savedAt: at,
      });
      return parsed.ok ? recordLostItem(parsed.value) : parsed;
    }
  }
}

export async function realSyncDeps(): Promise<SyncDeps> {
  const ctx = await getSessionContext();
  return {
    userId: ctx.userId,
    memberships: ctx.memberships.map((m) => ({
      organizationId: m.organizationId,
      personId: m.personId,
    })),
    checkPermission: (orgId, locationId, module, level) =>
      checkPermission(orgId, locationId, module, level),
    findRunBySubmission,
    async getRun(orgId, runId) {
      const run = await getRun(orgId, runId);
      if (!run.ok) return run;
      return ok(
        run.data
          ? {
              location_id: run.data.location_id,
              template_version_id: run.data.template_version_id,
            }
          : null,
      );
    },
    async checkRunAnswers(orgId, versionId, form) {
      const versions = await getFormVersionsByIds(orgId, [versionId]);
      const version = versions.ok ? versions.data[0] : undefined;
      if (!version) return { ok: false, message: FORM_GONE };
      const parsed = buildAnswersSchema(version.fields).safeParse(
        answersFromForm(version.fields, form),
      );
      return parsed.success
        ? { ok: true, answers: parsed.data as Record<string, unknown> }
        : {
            ok: false,
            message: parsed.error.issues[0]?.message ?? 'Check your answers and try again.',
          };
    },
    submitRun,
    findIncidentBySubmission,
    async submitIncident(orgId, locationId, form) {
      const spaceId = optionalGuid(form, 'space_id');
      const activityId = optionalGuid(form, 'activity_id');
      if (spaceId === undefined || activityId === undefined)
        return { ok: false, message: BAD_CHOICE };
      const place = await getLocation(orgId, locationId);
      if (!place.ok) return place;
      if (!place.data) return { ok: false, message: BAD_CHOICE };
      const parsed = incidentFromForm(
        form,
        { locationId, spaceId, activityId },
        place.data.timezone,
      );
      if (!parsed.ok) return parsed;
      return submitIncident(parsed.value);
    },
    findPlaceSubmission(kind, orgId, personId, csid) {
      if (kind === 'log_entry') return findEntryBySubmission(orgId, personId, csid);
      if (kind === 'headcount') return findCountBySubmission(orgId, personId, csid);
      if (kind === 'reading') return findReadingBySubmission(orgId, personId, csid);
      // The submission id of a found item is not readable: record_lost_item itself answers a
      // repeat with the first one's id.
      if (kind === 'lost_item') return Promise.resolve(ok(null));
      return findProblemBySubmission(orgId, personId, csid);
    },
    submitPlace,
  };
}
