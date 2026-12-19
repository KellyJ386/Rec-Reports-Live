import 'server-only';
// Which location a maintenance or equipment screen is about: the places where the person holds a
// module at a level, and the one chosen by ?location= (or the first). Each place is checked with
// the database, so an override that lowers the level is respected.
import { z } from 'zod';
import { getLocationsWithPermission, hasPermission } from '@/experiences/admin/access';
import type { PermissionLevel } from '@/domains/identity';
import type { Location } from '@/domains/organizations';

export type Place =
  | { ok: false; message: string }
  | { ok: true; none: true }
  | {
      ok: true;
      none: false;
      places: Location[];
      location: Location;
      /** The person also holds `admin` on the module at the chosen place. */
      isAdmin: boolean;
    };

export async function choosePlace(
  orgId: string,
  moduleKey: string,
  level: PermissionLevel,
  wanted: string | undefined,
): Promise<Place> {
  const places = await getLocationsWithPermission(orgId, moduleKey, level);
  if (!places.ok) return { ok: false, message: places.message };
  const asked = z.guid().safeParse(wanted);
  const location =
    (asked.success ? places.data.find((l) => l.id === asked.data) : undefined) ?? places.data[0];
  if (!location) return { ok: true, none: true };
  const isAdmin = await hasPermission(orgId, location.id, moduleKey, 'admin');
  return { ok: true, none: false, places: places.data, location, isAdmin };
}
