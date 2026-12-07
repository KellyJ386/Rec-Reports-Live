import 'server-only';
// What the report forms need, loaded through the domains' service functions: the location the
// person is reporting for, its spaces, and the choices. Nothing here reads report data.
import { z } from 'zod';
import { getLocationsWithPermission } from '@/experiences/admin/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { listLookups, type LookupRow } from '@/domains/incidents';
import type { Location } from '@/domains/organizations';
import { listSpaces } from '@/domains/resources';
import { utcToZonedLocal } from '@/lib/time';

export type ReportFormContext =
  | { kind: 'error'; message: string }
  | { kind: 'none' }
  | { kind: 'pick'; places: Location[] }
  | {
      kind: 'ready';
      location: Location;
      moreThanOnePlace: boolean;
      spaces: { id: string; name: string }[];
      types: LookupRow[];
      severities: LookupRow[];
      activities: LookupRow[];
      /** The time it is now at the location, as a datetime-local value. */
      nowLocal: string;
    };

/** Which location, from the one place the person can report for or a ?location= choice. */
export async function loadReportFormContext(
  orgId: string,
  module: 'incidents' | 'accidents',
  wanted: string | undefined,
): Promise<ReportFormContext> {
  const places = await getLocationsWithPermission(orgId, module, 'edit');
  if (!places.ok) return { kind: 'error', message: places.message };
  if (places.data.length === 0) return { kind: 'none' };
  const asked = z.guid().safeParse(wanted);
  const location =
    places.data.length === 1
      ? places.data[0]
      : places.data.find((l) => asked.success && l.id === asked.data);
  if (!location) return { kind: 'pick', places: places.data };
  const [spaces, lookups] = await Promise.all([listSpaces(orgId, location.id), listLookups(orgId)]);
  if (!lookups.ok) return { kind: 'error', message: lookups.message };
  const of = (k: string) => lookups.data.filter((l) => l.kind === k);
  return {
    kind: 'ready',
    location,
    moreThanOnePlace: places.data.length > 1,
    spaces: spaces.ok
      ? spaces.data.filter((s) => !s.archived_at).map((s) => ({ id: s.id, name: s.name }))
      : [],
    types: of('incident_type'),
    severities: of('severity'),
    activities: of('activity'),
    nowLocal: utcToZonedLocal(new Date(currentTimeMs()).toISOString(), location.timezone),
  };
}
