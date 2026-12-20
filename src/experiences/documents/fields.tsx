// The fields of a document's details, shared by "Add a document" and "Edit details".
import { AUDIENCES, audienceLabel, type DocumentCategory } from '@/domains/documents';

export function DocumentFields({
  categories,
  values,
}: {
  categories: DocumentCategory[];
  values?: {
    category_id: string;
    title: string;
    description: string | null;
    audience: string;
    expires_on: string | null;
  };
}) {
  const active = categories.filter((c) => !c.archived_at || c.id === values?.category_id);
  return (
    <>
      <p>
        <label>
          Title{' '}
          <input name="title" required maxLength={200} size={40} defaultValue={values?.title} />
        </label>
      </p>
      <p>
        <label>
          Category{' '}
          <select name="category_id" required defaultValue={values?.category_id ?? ''}>
            <option value="" disabled>
              Choose a category
            </option>
            {active.map((c) => (
              <option key={c.id} value={c.id}>
                {c.label}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          Who can see it{' '}
          <select name="audience" defaultValue={values?.audience ?? 'everyone'}>
            {AUDIENCES.map((a) => (
              <option key={a} value={a}>
                {audienceLabel(a)}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          Last valid day (optional){' '}
          <input type="date" name="expires_on" defaultValue={values?.expires_on ?? ''} />
        </label>
        <br />
        Admins get a reminder 30, 7 and 1 days before, and on the day.
      </p>
      <p>
        <label>
          Description (optional)
          <br />
          <textarea
            name="description"
            maxLength={2000}
            rows={3}
            cols={40}
            defaultValue={values?.description ?? ''}
          />
        </label>
      </p>
    </>
  );
}
