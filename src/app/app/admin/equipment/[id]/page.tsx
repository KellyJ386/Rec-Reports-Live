import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ActionForm } from '@/experiences/admin/action-form';
import { hasPermission, requireAdminArea } from '@/experiences/admin/access';
import { archiveAssetAction, setAssetStatusAction } from '@/experiences/admin/actions/equipment';
import { guidParam } from '@/experiences/admin/page-params';
import { ArchivedMark, ErrorMessage, ViewOnlyNote } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { getLocationMap } from '@/experiences/employee/access';
import { AssetForm } from '@/experiences/maintenance/asset-form';
import { loadLookups } from '@/experiences/maintenance/lookups';
import { buildHref } from '@/lib/paging';
import { formatInZone } from '@/lib/time';
import {
  assetStatusLabel,
  formatDateOnly,
  getAsset,
  isOverdue,
  listCategories,
  listWorkOrders,
  localDate,
  priorityLabel,
  workOrderStatusLabel,
} from '@/domains/maintenance';

export const metadata = { title: 'Asset | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function AssetPage({ params }: { params: Promise<{ id: string }> }) {
  const id = guidParam((await params).id);
  const { orgId, access } = await requireAdminArea('canEquipment');
  const res = await getAsset(orgId, id);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  if (!res.data) notFound();
  const asset = res.data;
  const [isAdmin, categories, lookups, locations, orders] = await Promise.all([
    hasPermission(orgId, asset.location_id, 'equipment', 'admin'),
    listCategories(orgId, true),
    loadLookups(orgId, asset.location_id),
    getLocationMap(orgId),
    access.canMaintenance
      ? listWorkOrders(orgId, { locationId: asset.location_id, assetId: asset.id })
      : Promise.resolve(null),
  ]);
  if (!categories.ok) return <ErrorMessage message={categories.message} />;
  const place = locations.get(asset.location_id);
  const zone = place?.timezone ?? 'UTC';
  const today = localDate(currentTimeMs(), zone);
  const category = categories.data.find((c) => c.id === asset.category_id);
  const archived = asset.archived_at !== null;
  const editable = isAdmin && !archived;
  return (
    <main>
      <h1>
        {asset.name}
        <ArchivedMark archivedAt={asset.archived_at} />
      </h1>
      <p>
        <Link href={buildHref('/app/admin/equipment', { location: asset.location_id })}>
          All equipment
        </Link>
      </p>
      <p>
        {place?.name ?? 'A location'}. {category?.label ?? 'A category'}.{' '}
        {asset.space_id ? `${lookups.spaceName.get(asset.space_id) ?? 'A space'}. ` : ''}
        {asset.tag ? `Tag ${asset.tag}. ` : ''}
        {[asset.make, asset.model].filter(Boolean).join(' ')}
        {asset.serial ? ` Serial ${asset.serial}.` : ''}
        {asset.installed_on ? ` Installed ${formatDateOnly(asset.installed_on)}.` : ''}
      </p>
      <p>
        <strong>{assetStatusLabel(asset.status)}</strong>
        {asset.status === 'out_of_service' && asset.out_of_service_reason
          ? `: ${asset.out_of_service_reason}`
          : ''}
        {asset.status_changed_at ? `. Since ${formatInZone(asset.status_changed_at, zone)}` : ''}.
      </p>
      {!isAdmin ? <ViewOnlyNote /> : null}

      {editable ? (
        <>
          <h2>Status</h2>
          {asset.status === 'in_service' ? (
            <ActionForm action={setAssetStatusAction} submitLabel="Mark out of service">
              <input type="hidden" name="asset_id" value={asset.id} />
              <input type="hidden" name="status" value="out_of_service" />
              <p>
                <label>
                  Why (1 to 500 characters){' '}
                  <input name="reason" required maxLength={500} size={40} />
                </label>
              </p>
            </ActionForm>
          ) : null}
          {asset.status === 'out_of_service' ? (
            <ActionForm action={setAssetStatusAction} submitLabel="Back in service">
              <input type="hidden" name="asset_id" value={asset.id} />
              <input type="hidden" name="status" value="in_service" />
            </ActionForm>
          ) : null}
          {asset.status === 'retired' ? (
            <ActionForm action={setAssetStatusAction} submitLabel="Back in service">
              <input type="hidden" name="asset_id" value={asset.id} />
              <input type="hidden" name="status" value="in_service" />
            </ActionForm>
          ) : (
            <details>
              <summary>Retire this asset</summary>
              <ActionForm action={setAssetStatusAction} submitLabel="Retire">
                <input type="hidden" name="asset_id" value={asset.id} />
                <input type="hidden" name="status" value="retired" />
                <p>
                  <label>
                    <input type="checkbox" name="confirm" value="yes" required /> Yes, it is retired
                    (no new reports or work orders can name it)
                  </label>
                </p>
              </ActionForm>
            </details>
          )}

          <h2>Change the details</h2>
          <AssetForm
            locationId={asset.location_id}
            categories={categories.data.filter(
              (c) => c.archived_at === null || c.id === asset.category_id,
            )}
            spaces={lookups.spaces.filter((s) => s.archived_at === null)}
            asset={asset}
          />
        </>
      ) : null}

      {isAdmin ? (
        <ActionForm action={archiveAssetAction} submitLabel={archived ? 'Restore' : 'Archive'}>
          <input type="hidden" name="asset_id" value={asset.id} />
          <input type="hidden" name="archived" value={archived ? 'no' : 'yes'} />
          {archived ? null : (
            <p>
              <label>
                <input type="checkbox" name="confirm" value="yes" required /> Yes, archive this
                asset
              </label>
            </p>
          )}
        </ActionForm>
      ) : null}

      {orders ? (
        <>
          <h2>Work orders</h2>
          {!orders.ok ? <ErrorMessage message={orders.message} /> : null}
          {orders.ok && orders.data.length === 0 ? <p>No work orders for this asset.</p> : null}
          {orders.ok ? (
            <ul>
              {orders.data.map((o) => (
                <li key={o.id}>
                  <Link href={`/app/admin/maintenance/orders/${o.id}`}>{o.title}</Link>
                  <br />
                  {workOrderStatusLabel(o.status)}. {priorityLabel(o.priority)} priority.{' '}
                  {o.due_on
                    ? `Due ${formatDateOnly(o.due_on)}${isOverdue(o, today) ? ' (overdue)' : ''}.`
                    : 'No due date.'}
                </li>
              ))}
            </ul>
          ) : null}
        </>
      ) : null}
    </main>
  );
}
