import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import { archiveCategoryAction, saveCategoryAction } from '@/experiences/admin/actions/equipment';
import { ArchivedMark, ErrorMessage, ViewOnlyNote } from '@/experiences/admin/ui';
import { buildHref, firstParam } from '@/lib/paging';
import { listCategories } from '@/domains/maintenance';

export const metadata = { title: 'Asset categories | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function AssetCategoriesPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireAdminArea('canEquipment');
  const location = firstParam((await searchParams).location);
  const res = await listCategories(orgId, true);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const canEdit = access.canAssetCategories;
  return (
    <main>
      <ModuleConsole name="equipment" />
      <p>
        <Link href={buildHref('/app/admin/equipment', { location })}>All equipment</Link>
      </p>
      <p>The same categories are used at every location.</p>
      {!canEdit ? <ViewOnlyNote /> : null}
      <ul>
        {res.data.map((c) => (
          <li key={c.id}>
            {canEdit && !c.archived_at ? (
              <ActionForm action={saveCategoryAction} submitLabel="Save">
                <input type="hidden" name="category_id" value={c.id} />
                <label>
                  Label <input name="label" required maxLength={100} defaultValue={c.label} />
                </label>{' '}
                <label>
                  Order{' '}
                  <input
                    name="sort_order"
                    inputMode="numeric"
                    pattern="[0-9]*"
                    maxLength={6}
                    size={6}
                    defaultValue={String(c.sort_order)}
                  />
                </label>
              </ActionForm>
            ) : (
              <p>
                {c.label}
                <ArchivedMark archivedAt={c.archived_at} />
              </p>
            )}
            {canEdit ? (
              <ActionForm
                action={archiveCategoryAction}
                submitLabel={c.archived_at ? 'Restore' : 'Archive'}
              >
                <input type="hidden" name="category_id" value={c.id} />
                <input type="hidden" name="archived" value={c.archived_at ? 'no' : 'yes'} />
              </ActionForm>
            ) : null}
          </li>
        ))}
      </ul>
      {canEdit ? (
        <>
          <h2>Add a category</h2>
          <ActionForm action={saveCategoryAction} submitLabel="Add">
            <p>
              <label>
                Label <input name="label" required maxLength={100} />
              </label>
            </p>
          </ActionForm>
        </>
      ) : null}
    </main>
  );
}
