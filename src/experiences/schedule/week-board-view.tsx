// The admin week board: an "Open shifts" row, then a row per person, a column per day, and a
// chip per shift coloured by position (as in SubItUp and Rink Reports Pro). Tap a chip to open
// it; tap + on the open row to add a shift that day. Scrolls sideways on a phone, names stay put.
import Link from 'next/link';
import { Icon } from '@/experiences/ui/icons';
import { chipClock, positionTone, type BoardRow, type BoardShift } from './week-board';

const TONES = [
  'kind-practice',
  'kind-game',
  'kind-program',
  'kind-event',
  'kind-rental',
  'kind-other',
];

export function weekday(date: string): string {
  return new Intl.DateTimeFormat('en-US', { weekday: 'short', timeZone: 'UTC' }).format(
    new Date(`${date}T12:00:00Z`),
  );
}

export function WeekBoardView<S extends BoardShift>({
  rows,
  dates,
  zone,
  today,
  positionName,
  spaceName,
  selectedId,
  overridden,
  shiftHref,
  addHref,
}: {
  rows: BoardRow<S>[];
  dates: string[];
  zone: string;
  today: string;
  positionName: (id: string) => string;
  /** The area of a shift, when it names one (staffing areas). */
  spaceName?: (id: string) => string | undefined;
  selectedId: string | null;
  overridden: ReadonlySet<string>;
  shiftHref: (id: string) => string;
  addHref: (date: string) => string;
}) {
  const sel = { id: selectedId };
  const here = (x: Record<string, string>) => (x.shift ? shiftHref(x.shift) : addHref(x.add ?? ''));
  return (
    <div className="card mb-6 overflow-x-auto p-0">
      <table className="w-full min-w-[56rem] border-collapse text-sm">
        <thead>
          <tr>
            <th className="sticky left-0 z-10 w-44 border-b border-line bg-surface p-2 text-left text-xs font-bold uppercase tracking-wider text-muted">
              Person
            </th>
            {dates.map((d) => (
              <th
                key={d}
                className={`border-b border-l border-line p-2 text-left font-semibold ${
                  d === today ? 'bg-brand-soft text-brand' : 'bg-surface'
                }`}
              >
                <span className="block text-xs uppercase tracking-wider text-muted">
                  {weekday(d)}
                </span>
                {Number(d.slice(8, 10))}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.personId ?? 'open'} className={r.personId ? '' : 'bg-warn-soft/40'}>
              <th
                scope="row"
                className="sticky left-0 z-10 border-b border-line bg-surface p-2 text-left align-top font-semibold"
              >
                <span className="block truncate">{r.name}</span>
                <span className="text-xs font-normal text-muted">
                  {r.hours > 0 ? `${r.hours} h` : r.personId ? 'No shifts' : 'None open'}
                </span>
              </th>
              {r.days.map((list, i) => (
                <td key={dates[i]} className="h-16 border-b border-l border-line p-1 align-top">
                  <ul className="space-y-1">
                    {list.map((x) => (
                      <li key={x.id}>
                        <Link
                          href={here({ shift: x.id })}
                          aria-current={x.id === sel.id ? 'true' : undefined}
                          className={`${TONES[positionTone(x.position_id)]} block rounded-lg border-l-4 border-[var(--k)] bg-[var(--k-soft)] px-2 py-1 text-xs leading-tight text-ink no-underline hover:brightness-95 ${
                            x.status === 'cancelled' ? 'line-through opacity-50' : ''
                          } ${x.id === sel.id ? 'ring-2 ring-brand' : ''}`}
                        >
                          <span className="block font-semibold">
                            {chipClock(x.starts_at, zone)}–{chipClock(x.ends_at, zone)}
                          </span>
                          <span className="block truncate">{positionName(x.position_id)}</span>
                          {spaceName && 'space_id' in x && typeof x.space_id === 'string' ? (
                            <span className="block truncate text-muted">
                              {spaceName(x.space_id)}
                            </span>
                          ) : null}
                          {overridden.has(x.id) ? (
                            <span className="block text-[0.625rem] text-muted">Override</span>
                          ) : null}
                        </Link>
                      </li>
                    ))}
                  </ul>
                  {r.personId === null && dates[i] ? (
                    <Link
                      href={here({ add: dates[i] })}
                      className="mt-1 flex h-6 items-center justify-center rounded-md text-muted no-underline hover:bg-surface-2"
                    >
                      <Icon name="plus" className="size-4" />
                      <span className="sr-only">Add a shift on {weekday(dates[i])}</span>
                    </Link>
                  ) : null}
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
