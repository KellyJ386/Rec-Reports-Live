import { ModuleConsole } from '@/experiences/admin/module-console';
import { requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import {
  archiveCategoryAction,
  moveCategoryAction,
  saveCategoryAction,
} from '@/experiences/admin/actions/log';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { listCategories } from '@/domains/daily-log';

export const metadata = { title: 'Log categories | Rec Reports' };

export default async function LogCategoriesPage() {
  const { orgId } = await requireAdminArea('canLogCategories');
  const categories = await listCategories(orgId, true);
  if (!categories.ok) return <ErrorMessage message={categories.message} />;
  return (
    <main>
      <ModuleConsole name="log" />
      <p>
        The categories staff pick from when they add to the daily log. Old entries keep their
        category. At most 50, and at least one stays active.
      </p>
      <ul>
        {categories.data.map((c) => (
          <li key={c.id}>
            <p>
              {c.label}
              <ArchivedMark archivedAt={c.archived_at} />
            </p>
            {c.archived_at ? null : (
              <>
                <ActionForm action={saveCategoryAction} submitLabel="Rename">
                  <input type="hidden" name="category_id" value={c.id} />
                  <p>
                    <label>
                      New name{' '}
                      <input name="label" required maxLength={100} defaultValue={c.label} />
                    </label>
                  </p>
                </ActionForm>
                <ActionForm action={moveCategoryAction} submitLabel="Move up">
                  <input type="hidden" name="category_id" value={c.id} />
                  <input type="hidden" name="direction" value="up" />
                </ActionForm>
                <ActionForm action={moveCategoryAction} submitLabel="Move down">
                  <input type="hidden" name="category_id" value={c.id} />
                  <input type="hidden" name="direction" value="down" />
                </ActionForm>
              </>
            )}
            <ActionForm
              action={archiveCategoryAction}
              submitLabel={c.archived_at ? 'Restore' : 'Archive'}
            >
              <input type="hidden" name="category_id" value={c.id} />
              <input type="hidden" name="archived" value={c.archived_at ? 'no' : 'yes'} />
            </ActionForm>
          </li>
        ))}
      </ul>
      <h2>Add a category</h2>
      <ActionForm action={saveCategoryAction} submitLabel="Add">
        <p>
          <label>
            Name <input name="label" required maxLength={100} />
          </label>
        </p>
      </ActionForm>
    </main>
  );
}
