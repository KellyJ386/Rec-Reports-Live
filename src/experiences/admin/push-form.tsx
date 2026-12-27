// Shared pieces of the "push to other locations" screens. Step 1 is a plain GET form (choose the
// locations), step 2 shows the preview and a button. Works without JavaScript.
import type { ReactNode } from 'react';
import { z } from 'zod';

export type PushPlace = { id: string; name: string };

/** The chosen location ids of ?to=a&to=b, only those the person may push to. */
export function chosenPlaces(
  value: string | string[] | undefined,
  places: readonly PushPlace[],
): string[] {
  const wanted = new Set(value === undefined ? [] : Array.isArray(value) ? value : [value]);
  return places.filter((p) => wanted.has(p.id)).map((p) => p.id);
}

/** "Pushed to 2 locations. 1 left alone." from ?pushed=2&left=1, or null. Pure, unit tested. */
export function pushedText(pushed: string | undefined, left: string | undefined): string | null {
  const count = (v: string | undefined) => (v && /^[0-9]{1,2}$/.test(v) ? Number(v) : null);
  const n = count(pushed);
  if (n === null) return null;
  const alone = count(left) ?? 0;
  return `Pushed to ${n} ${n === 1 ? 'location' : 'locations'}.${alone > 0 ? ` ${alone} left alone.` : ''}`;
}

/** The preview's stamps for the hidden "expect" field: {"<location id>": "<stamp>"}. */
export function expectText(rows: readonly { location_id: string; stamp: string }[]): string {
  return JSON.stringify(Object.fromEntries(rows.map((r) => [r.location_id, r.stamp])));
}

/** Reads it back; null for anything else. */
export function readExpect(text: string): Record<string, string> | null {
  try {
    const parsed = z
      .record(z.guid(), z.string().regex(/^[0-9a-f]{32}$/))
      .safeParse(JSON.parse(text));
    return parsed.success ? parsed.data : null;
  } catch {
    return null;
  }
}

export function ChooseLocations({
  places,
  chosen,
  children,
}: {
  places: readonly PushPlace[];
  chosen: readonly string[];
  children?: ReactNode;
}) {
  return (
    <form method="get" className="card p-4">
      <fieldset>
        <legend>Push it to</legend>
        {places.map((p) => (
          <p key={p.id}>
            <label>
              <input
                type="checkbox"
                name="to"
                value={p.id}
                defaultChecked={chosen.includes(p.id)}
              />{' '}
              {p.name}
            </label>
          </p>
        ))}
      </fieldset>
      {children}
      <button type="submit" className="btn btn-secondary">
        Show the preview
      </button>
    </form>
  );
}
