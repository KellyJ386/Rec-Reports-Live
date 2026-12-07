// Plain inputs for a form's fields, and the read-only view of saved answers. Server components:
// no state. Every input is named a_<key>; the Server Action reads them back by the form's own
// fields, never by what the browser says the fields are.
import { answerName } from '@/domains/checklists';
import { formatAnswer, type FormField } from '@/domains/forms';

export function FieldInputs({ fields }: { fields: readonly FormField[] }) {
  return (
    <>
      {fields.map((f) => (
        <FieldInput key={f.key} field={f} />
      ))}
    </>
  );
}

function FieldInput({ field: f }: { field: FormField }) {
  const name = answerName(f.key);
  const required = f.required === true;
  return (
    <fieldset>
      <legend>
        {f.label}
        {required ? ' (required)' : ''}
      </legend>
      {f.help ? <p>{f.help}</p> : null}
      {f.type === 'text' ? <input name={name} maxLength={4000} required={required} /> : null}
      {f.type === 'long_text' ? (
        <textarea name={name} rows={3} maxLength={4000} required={required} />
      ) : null}
      {f.type === 'number' ? (
        <input
          name={name}
          type="number"
          inputMode="decimal"
          step="any"
          min={typeof f.min === 'number' ? f.min : undefined}
          max={typeof f.max === 'number' ? f.max : undefined}
          required={required}
        />
      ) : null}
      {f.type === 'yes_no' ? (
        <>
          <label>
            <input type="radio" name={name} value="yes" required={required} /> Yes
          </label>{' '}
          <label>
            <input type="radio" name={name} value="no" /> No
          </label>
        </>
      ) : null}
      {f.type === 'pass_fail' ? (
        <>
          <label>
            <input type="radio" name={name} value="pass" required={required} /> Pass
          </label>{' '}
          <label>
            <input type="radio" name={name} value="fail" /> Fail
          </label>
        </>
      ) : null}
      {f.type === 'choice'
        ? (f.options ?? []).map((o, i) => (
            <p key={o}>
              <label>
                <input type="radio" name={name} value={o} required={required && i === 0} /> {o}
              </label>
            </p>
          ))
        : null}
      {f.type === 'multi_choice'
        ? (f.options ?? []).map((o) => (
            <p key={o}>
              <label>
                <input type="checkbox" name={name} value={o} /> {o}
              </label>
            </p>
          ))
        : null}
      {f.type === 'date' ? <input name={name} type="date" required={required} /> : null}
      {f.type === 'time' ? <input name={name} type="time" required={required} /> : null}
    </fieldset>
  );
}

/** Saved answers, one line per field, with failed items marked. */
export function AnswerList({
  fields,
  answers,
  failed,
}: {
  fields: readonly FormField[];
  answers: Record<string, unknown>;
  failed: readonly string[];
}) {
  return (
    <dl>
      {fields.map((f) => {
        const text = formatAnswer(f, answers[f.key]);
        return (
          <div key={f.key}>
            <dt>
              {f.label}
              {failed.includes(f.key) ? ' (failed)' : ''}
            </dt>
            <dd>{text === '' ? 'No answer' : text}</dd>
          </div>
        );
      })}
    </dl>
  );
}
