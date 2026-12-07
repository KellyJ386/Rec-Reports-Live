// Fields both report forms share: when, where, what happened. Server component, no state.
import type { LookupRow } from '@/domains/incidents';

export function CommonFields({
  locationName,
  timezone,
  nowLocal,
  spaces,
  activities,
}: {
  locationName: string;
  timezone: string;
  nowLocal: string;
  spaces: { id: string; name: string }[];
  activities: LookupRow[];
}) {
  return (
    <>
      <p>
        <label>
          When did it happen? ({timezone}){' '}
          <input
            type="datetime-local"
            name="occurred_at"
            required
            defaultValue={nowLocal}
            max={nowLocal}
          />
        </label>
      </p>
      <p>Where: {locationName}</p>
      <p>
        <label>
          Which space (optional){' '}
          <select name="space_id" defaultValue="">
            <option value="">Not a particular space</option>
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
          What was going on (optional){' '}
          <select name="activity_id" defaultValue="">
            <option value="">Not sure</option>
            {activities.map((a) => (
              <option key={a.id} value={a.id}>
                {a.label}
              </option>
            ))}
          </select>
        </label>
      </p>
    </>
  );
}

export function SummaryField() {
  return (
    <p>
      <label>
        What happened? <textarea name="summary" required maxLength={4000} rows={5} />
      </label>
    </p>
  );
}
