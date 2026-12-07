import 'server-only';
// Names the checklist screens need, loaded through the domains' service functions (never by
// querying their tables).
import { getLocationMap, type LocationInfo } from '@/experiences/employee/access';
import { getFormVersionsByIds, type FormVersionSummary } from '@/domains/forms';
import { listSpaces } from '@/domains/resources';

export type RunLookups = {
  locations: Map<string, LocationInfo>;
  spaces: Map<string, string>;
  versions: Map<string, FormVersionSummary>;
};

/** Locations, space names (for the locations given) and form versions for a list of runs. */
export async function loadRunLookups(
  orgId: string,
  runs: readonly { location_id: string; template_version_id: string }[],
): Promise<RunLookups> {
  const locationIds = [...new Set(runs.map((r) => r.location_id))];
  const [locations, versions, spaceLists] = await Promise.all([
    getLocationMap(orgId),
    getFormVersionsByIds(
      orgId,
      runs.map((r) => r.template_version_id),
    ),
    Promise.all(locationIds.map((id) => listSpaces(orgId, id))),
  ]);
  const spaces = new Map<string, string>();
  for (const list of spaceLists) {
    if (list.ok) for (const s of list.data) spaces.set(s.id, s.name);
  }
  return {
    locations,
    spaces,
    versions: new Map(versions.ok ? versions.data.map((v) => [v.id, v]) : []),
  };
}

export function placeName(lookups: RunLookups, locationId: string): string {
  return lookups.locations.get(locationId)?.name ?? 'A location';
}

export function zoneName(lookups: RunLookups, locationId: string): string {
  return lookups.locations.get(locationId)?.timezone ?? 'UTC';
}
