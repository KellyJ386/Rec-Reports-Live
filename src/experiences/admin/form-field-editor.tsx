// A plain editor for a form's fields: one box per field, then a few empty boxes for new ones.
// Server component: no state. The row inputs are named f_<n>_<property> and the row count is
// sent as row_count; saveFormDraftAction reads them back and validates with zod on the server.
import {
  EMPTY_FIELD_ROW,
  FIELD_TYPES,
  FIELD_TYPE_LABELS,
  rowFromField,
  type FormField,
} from '@/domains/forms';

const SPARE_ROWS = 3;

export function FormFieldEditor({ fields }: { fields: readonly FormField[] }) {
  const rows = [
    ...fields.map((f, i) => rowFromField(f, i + 1)),
    ...Array.from({ length: SPARE_ROWS }, (_, i) => ({
      ...EMPTY_FIELD_ROW,
      position: String(fields.length + i + 1),
    })),
  ];
  return (
    <>
      <input type="hidden" name="row_count" value={rows.length} />
      {rows.map((row, i) => {
        const n = `f_${i}_`;
        const isNew = row.key === '';
        return (
          <fieldset key={i}>
            <legend>{isNew ? 'New field' : `Field ${i + 1}`}</legend>
            <input type="hidden" name={`${n}key`} value={row.key} />
            <p>
              <label>
                Question <input name={`${n}label`} defaultValue={row.label} maxLength={200} />
              </label>
            </p>
            <p>
              <label>
                Answer type{' '}
                <select name={`${n}type`} defaultValue={row.type}>
                  {FIELD_TYPES.map((t) => (
                    <option key={t} value={t}>
                      {FIELD_TYPE_LABELS[t]}
                    </option>
                  ))}
                </select>
              </label>
            </p>
            <p>
              <label>
                <input
                  type="checkbox"
                  name={`${n}required`}
                  value="yes"
                  defaultChecked={row.required}
                />{' '}
                Must be answered
              </label>
            </p>
            <p>
              <label>
                Choices, one per line (for pick one or pick several){' '}
                <textarea name={`${n}options`} defaultValue={row.options} rows={3} />
              </label>
            </p>
            <p>
              <label>
                Lowest number (for number){' '}
                <input name={`${n}min`} defaultValue={row.min} inputMode="decimal" />
              </label>{' '}
              <label>
                Highest number <input name={`${n}max`} defaultValue={row.max} inputMode="decimal" />
              </label>
            </p>
            <p>
              <label>
                <input
                  type="checkbox"
                  name={`${n}task`}
                  value="yes"
                  defaultChecked={row.failCreatesTask}
                />{' '}
                Make a task when this fails (for pass or fail)
              </label>
            </p>
            <p>
              <label>
                Help text (optional){' '}
                <input name={`${n}help`} defaultValue={row.help} maxLength={500} />
              </label>
            </p>
            <p>
              <label>
                Order{' '}
                <input
                  name={`${n}position`}
                  defaultValue={row.position}
                  inputMode="numeric"
                  size={4}
                />
              </label>
              {isNew ? null : (
                <>
                  {' '}
                  <label>
                    <input type="checkbox" name={`${n}remove`} value="yes" /> Remove
                  </label>
                </>
              )}
            </p>
          </fieldset>
        );
      })}
    </>
  );
}
