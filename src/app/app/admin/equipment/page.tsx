import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { z } from 'zod';
import { requireAdminArea } from '@/experiences/admin/access';
import { ArchivedMark, ErrorMessage, ViewOnlyNote } from '@/experiences/admin/ui';
import { LocationLinks, SpaceSelect } from '@/experiences/facility/ui';
import { AssetForm } from '@/experiences/maintenance/asset-form';
import { loadLookups } from '@/experiences/maintenance/lookups';
import { choosePlace } from '@/experiences/maintenance/places';
import { buildHref, firstParam } from '@/lib/paging';
import {
  ASSET_STATUS_OPTIONS,
  assetStatusLabel,
  listAssets,
  listCategories,
} from '@/domains/maintenance';

export const metadata = { title: 'Equipment | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/equipment';

export default async function AdminEquipmentPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireAdminArea('canEquipment');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'equipment', 'view', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You cannot see equipment at any location.</p>;
  const { location, places, isAdmin } = choice;
  const category = z.guid().safeParse(firstParam(sp.category));
  const space = z.guid().safeParse(firstParam(sp.space));
  const statusParam = firstParam(sp.status);
  const status = ASSET_STATUS_OPTIONS.find((o) => o.value === statusParam)?.value;
  const showArchived = firstParam(sp.archived) === '1';
  const [assets, categories, lookups] = await Promise.all([
    listAssets(orgId, location.id, {
      includeArchived: showArchived,
      ...(category.success ? { categoryId: category.data } : {}),
      ...(space.success ? { spaceId: space.data } : {}),
      ...(status ? { status } : {}),
    }),
    listCategories(orgId, true),
    loadLookups(orgId, location.id),
  ]);
  if (!assets.ok) return <ErrorMessage message={assets.message} />;
  if (!categories.ok) return <ErrorMessage message={categories.message} />;
  const categoryName = new Map(categories.data.map((c) => [c.id, c.label]));
  const activeSpaces = lookups.spaces.filter((s) => s.archived_at === null);
  const activeCategories = categories.data.filter((c) => c.archived_at === null);
  return (
    <main>
      <ModuleConsole name="equipment" />
      <LocationLinks places={places} currentId={location.id} path={PATH} />
      <p>
        {access.canMaintenance ? (
          <>
            <Link href={buildHref('/app/admin/maintenance', { location: location.id })}>
              Maintenance
            </Link>{' '}
            |{' '}
          </>
        ) : null}
        <Link href={buildHref(`${PATH}/categories`, { location: location.id })}>Categories</Link>
      </p>
      {!isAdmin ? <ViewOnlyNote /> : null}

      <form method="get" action={PATH}>
        <input type="hidden" name="location" value={location.id} />
        <p>
          <label>
            Category{' '}
            <select name="category" defaultValue={category.success ? category.data : ''}>
              <option value="">Any</option>
              {categories.data.map((c) => (
                <option key={c.id} value={c.id}>
                  {c.label}
                </option>
              ))}
            </select>
          </label>{' '}
          <label>
            Status{' '}
            <select name="status" defaultValue={status ?? ''}>
              <option value="">Any</option>
              {ASSET_STATUS_OPTIONS.map((o) => (
                <option key={o.value} value={o.value}>
                  {o.label}
                </option>
              ))}
            </select>
          </label>{' '}
          <label>
            Space{' '}
            <SpaceSelect
              spaces={activeSpaces}
              value={space.success ? space.data : ''}
              required={false}
            />
          </label>{' '}
          <label>
            <input type="checkbox" name="archived" value="1" defaultChecked={showArchived} /> Show
            archived
          </label>{' '}
          <button type="submit">Show</button>{' '}
          <Link href={buildHref(PATH, { location: location.id })}>Clear</Link>
        </p>
      </form>

      {assets.data.length === 0 ? <p>No assets match.</p> : null}
      <ul>
        {assets.data.map((a) => (
          <li key={a.id}>
            <Link href={`${PATH}/${a.id}`}>{a.name}</Link>
            {a.tag ? ` (${a.tag})` : ''}
            <ArchivedMark archivedAt={a.archived_at} />
            <br />
            {categoryName.get(a.category_id) ?? 'A category'}.{' '}
            {a.space_id ? `${lookups.spaceName.get(a.space_id) ?? 'A space'}. ` : ''}
            {assetStatusLabel(a.status)}
            {a.status === 'out_of_service' && a.out_of_service_reason
              ? `: ${a.out_of_service_reason}`
              : ''}
            .
          </li>
        ))}
      </ul>

      {isAdmin ? (
        <>
          <h2>Add an asset</h2>
          <AssetForm
            locationId={location.id}
            categories={activeCategories}
            spaces={activeSpaces}
            asset={null}
          />
        </>
      ) : null}
    </main>
  );
}
