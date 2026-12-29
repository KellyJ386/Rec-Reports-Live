// The fields of a found item, shared by "Log a found item" and "Change". Server component.
import {
  CATEGORIES,
  CATEGORY_LABELS,
  MAX_DESCRIPTION,
  MAX_PLACE,
  type LostItemRow,
} from '@/domains/lost-found';

export function LostItemFields({
  spaces,
  item,
}: {
  spaces: readonly { id: string; name: string }[];
  item?: LostItemRow;
}) {
  return (
    <>
      <p>
        <label>
          Kind{' '}
          <select name="category" required defaultValue={item?.category ?? ''}>
            <option value="" disabled>
              Choose one
            </option>
            {CATEGORIES.map((c) => (
              <option key={c} value={c}>
                {CATEGORY_LABELS[c]}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          What is it?
          <br />
          <textarea
            name="description"
            required
            rows={2}
            maxLength={MAX_DESCRIPTION}
            defaultValue={item?.description ?? ''}
          />
        </label>
      </p>
      <p>
        <label>
          Space{' '}
          <select name="space_id" defaultValue={item?.space_id ?? ''}>
            <option value="">Not sure</option>
            {spaces.map((s) => (
              <option key={s.id} value={s.id}>
                {s.name}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          Where exactly (optional){' '}
          <input name="found_place" maxLength={MAX_PLACE} defaultValue={item?.found_place ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Where is it kept now (optional){' '}
          <input name="kept_at" maxLength={MAX_PLACE} defaultValue={item?.kept_at ?? ''} />
        </label>
      </p>
    </>
  );
}
