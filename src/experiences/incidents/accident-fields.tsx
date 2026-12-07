// The injury part of the accident form. Server component, no state. Left and right are separate
// checkboxes. Nothing typed here is ever put in a URL or a log.
import { INJURY_OPTIONS, TREATMENT_OPTIONS, bodyGroups } from '@/domains/incidents';

export function AccidentFields() {
  return (
    <>
      <fieldset>
        <legend>Who was hurt</legend>
        <p>
          <label>
            Name <input name="injured_name" required maxLength={200} autoComplete="off" />
          </label>
        </p>
        <p>
          <label>
            Age (optional){' '}
            <input name="injured_age" type="number" inputMode="numeric" min={0} max={120} />
          </label>
        </p>
        <p>
          <label>
            <input type="checkbox" name="is_minor" value="yes" /> Under 18
          </label>
        </p>
        <p>If they are under 18, we need a parent or guardian.</p>
        <p>
          <label>
            Guardian name <input name="guardian_name" maxLength={200} autoComplete="off" />
          </label>
        </p>
        <p>
          <label>
            Guardian phone <input name="guardian_phone" type="tel" maxLength={40} />
          </label>
        </p>
      </fieldset>

      <fieldset>
        <legend>Where they were hurt</legend>
        <ul>
          {bodyGroups().map((g) => (
            <li key={g.label}>
              {g.label}:{' '}
              {g.single ? (
                <label>
                  <input type="checkbox" name="body_part" value={g.single} /> Yes
                </label>
              ) : (
                <>
                  <label>
                    <input type="checkbox" name="body_part" value={g.left ?? ''} /> Left
                  </label>{' '}
                  <label>
                    <input type="checkbox" name="body_part" value={g.right ?? ''} /> Right
                  </label>
                </>
              )}
            </li>
          ))}
        </ul>
      </fieldset>

      <fieldset>
        <legend>What kind of injury</legend>
        {INJURY_OPTIONS.map((o) => (
          <p key={o.value}>
            <label>
              <input type="checkbox" name="injury_type" value={o.value} /> {o.label}
            </label>
          </p>
        ))}
      </fieldset>

      <fieldset>
        <legend>Care</legend>
        <p>
          <label>
            What was done{' '}
            <select name="treatment_level" required defaultValue="first_aid">
              {TREATMENT_OPTIONS.map((o) => (
                <option key={o.value} value={o.value}>
                  {o.label}
                </option>
              ))}
            </select>
          </label>
        </p>
        <p>
          <label>
            <input type="checkbox" name="ems_called" value="yes" /> EMS was called
          </label>
        </p>
        <p>
          <label>
            <input type="checkbox" name="aed_used" value="yes" /> An AED was used
          </label>
        </p>
        <p>
          <label>
            <input type="checkbox" name="care_refused" value="yes" /> They refused care
          </label>
        </p>
        <p>
          <label>
            Describe the injury and care{' '}
            <textarea name="description" required maxLength={4000} rows={4} />
          </label>
        </p>
      </fieldset>

      <fieldset>
        <legend>If a staff member was hurt</legend>
        <p>
          <label>
            <input type="checkbox" name="is_staff_injury" value="yes" /> A staff member was hurt
            (workers&apos; comp)
          </label>
        </p>
        <p>
          <label>
            Which staff member{' '}
            <select name="employee" defaultValue="">
              <option value="">Not named</option>
              <option value="me">Me</option>
            </select>
          </label>
        </p>
        <p>
          <label>
            Told a supervisor at (optional){' '}
            <input type="datetime-local" name="reported_to_supervisor_at" />
          </label>
        </p>
        <p>
          <label>
            <input type="checkbox" name="lost_time" value="yes" /> They missed work
          </label>
        </p>
      </fieldset>
    </>
  );
}
