import 'server-only';
// Which location a staff screen is about: the places where the person holds a module at `view`,
// and the one chosen by ?location= (or the only one, or the first). Each place is checked with the
// database, so an override that lowers the level is respected.
import { z } from 'zod';
import { getLocationsWithPermission, hasPermission } from '@/experiences/admin/access';
import type { Location } from '@/domains/organizations';

export type PlaceChoice =
  | { ok: false; message: string }
  | { ok: true; none: true }
  | {
      ok: true;
      none: false;
      places: Location[];
      location: Location;
      /** The person also holds `edit` at the chosen place. */
      canEdit: boolean;
    };

export async function chooseStaffPlace(
  orgId: string,
  moduleKey: string,
  wanted: string | undefined,
): Promise<PlaceChoice> {
  const places = await getLocationsWithPermission(orgId, moduleKey, 'view');
  if (!places.ok) return { ok: false, message: places.message };
  if (places.data.length === 0) return { ok: true, none: true };
  const asked = z.guid().safeParse(wanted);
  const location =
    (asked.success ? places.data.find((l) => l.id === asked.data) : undefined) ?? places.data[0];
  if (!location) return { ok: true, none: true };
  const canEdit = await hasPermission(orgId, location.id, moduleKey, 'edit');
  return { ok: true, none: false, places: places.data, location, canEdit };
}
