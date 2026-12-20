// Thumbnails of finished photos. Each image is loaded from the app's own photo route
// (`${basePath}/<photo id>`), which checks the person on every request and never lets a browser
// keep the file. Server component: the remove button is a Server Action form.
import { ActionForm } from '@/experiences/admin/action-form';
import type { AdminFormState } from '@/experiences/admin/actions/helpers';

type Photo = { id: string };

type Props = {
  photos: readonly Photo[];
  /** The photo route, e.g. /app/incidents/photos. */
  basePath: string;
  /** Shown when there is none. */
  empty?: string;
  remove?: (previous: AdminFormState, formData: FormData) => Promise<AdminFormState>;
  /** Hidden fields sent with a remove (besides photo_id). */
  removeFields?: Record<string, string>;
};

export function PhotoGrid({
  photos,
  basePath,
  empty = 'No photos yet.',
  remove,
  removeFields = {},
}: Props) {
  if (photos.length === 0) return <p>{empty}</p>;
  return (
    <ul
      style={{ display: 'flex', flexWrap: 'wrap', gap: '0.75rem', listStyle: 'none', padding: 0 }}
    >
      {photos.map((p, i) => (
        <li key={p.id}>
          <a href={`${basePath}/${p.id}`} target="_blank" rel="noopener noreferrer">
            {/* eslint-disable-next-line @next/next/no-img-element -- private, per-request photos; no image optimizer */}
            <img
              src={`${basePath}/${p.id}`}
              alt={`Photo ${i + 1}`}
              width={160}
              height={120}
              loading="lazy"
              style={{ objectFit: 'cover', display: 'block' }}
            />
          </a>
          {remove ? (
            <ActionForm action={remove} submitLabel="Remove photo">
              <input type="hidden" name="photo_id" value={p.id} />
              {Object.entries(removeFields).map(([name, value]) => (
                <input key={name} type="hidden" name={name} value={value} />
              ))}
            </ActionForm>
          ) : null}
        </li>
      ))}
    </ul>
  );
}
