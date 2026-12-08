import 'server-only';
// The names a maintenance screen needs for one location: spaces, assets and (for admins) the
// people who can own a work order. A list the caller may not read comes back empty, so a screen
// still opens and shows "A space" or "An asset" instead of a name.
import { listSpaces, type Space } from '@/domains/resources';
import { displayName } from '@/domains/identity';
import { assetOptionLabel, listAssets, type AssetRow } from '@/domains/maintenance';
import { listLocationPeople } from '@/experiences/schedule/people';

export type Lookups = {
  spaces: Space[];
  spaceName: Map<string, string>;
  assets: AssetRow[];
  assetName: Map<string, string>;
  people: { id: string; name: string }[];
  personName: Map<string, string>;
};

export async function loadLookups(
  orgId: string,
  locationId: string,
  options: { people?: boolean } = {},
): Promise<Lookups> {
  const [spacesRes, assetsRes, people] = await Promise.all([
    listSpaces(orgId, locationId),
    listAssets(orgId, locationId, { includeArchived: true }),
    options.people ? listLocationPeople(orgId, locationId) : Promise.resolve([]),
  ]);
  const spaces = spacesRes.ok ? spacesRes.data : [];
  const assets = assetsRes.ok ? assetsRes.data : [];
  const named = people.map((p) => ({ id: p.id, name: displayName(p) }));
  return {
    spaces,
    spaceName: new Map(spaces.map((s) => [s.id, s.name])),
    assets,
    assetName: new Map(assets.map((a) => [a.id, assetOptionLabel(a)])),
    people: named,
    personName: new Map(named.map((p) => [p.id, p.name])),
  };
}

/** Assets that can still be picked for a new request or work order: not archived, not retired. */
export function pickableAssets(assets: readonly AssetRow[]): AssetRow[] {
  return assets.filter((a) => a.archived_at === null && a.status !== 'retired');
}
