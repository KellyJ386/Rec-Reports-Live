// Plain shared pieces of the facility schedule screens. Server components with no state. A
// booking's contact is never shown here (lists and the day view carry titles and times only).
import Link from 'next/link';
import {
  BOOKING_KIND_OPTIONS,
  formatTimeSpan,
  isBookingKind,
  kindLabel,
  orderSpaces,
  type DayLayout,
  type SpaceInfo,
} from '@/domains/scheduling';
import { buildHref } from '@/lib/paging';
import { Icon } from '@/experiences/ui/icons';
import { dayWindow } from './day-window';
import { DragLayer, type DragItem } from './drag-layer';
import { draggableInWindow, windowMs } from './drag-math';

/** The locations as pills: the one shown is filled, the others are links. */
export function LocationLinks({
  places,
  currentId,
  path,
  params = {},
}: {
  places: readonly { id: string; name: string }[];
  currentId: string;
  path: string;
  params?: Record<string, string | undefined>;
}) {
  if (places.length <= 1) {
    const only = places[0];
    return only ? (
      <p className="mb-4 flex items-center gap-1.5 text-sm text-muted">
        <Icon name="pin" className="size-4" />
        {only.name}
      </p>
    ) : null;
  }
  return (
    <nav aria-label="Location" className="-mx-4 mb-4 overflow-x-auto px-4">
      <ul className="flex gap-2">
        {places.map((l) => (
          <li key={l.id} className="shrink-0">
            {l.id === currentId ? (
              <span
                aria-current="page"
                className="flex min-h-9 items-center gap-1.5 rounded-full bg-ink px-3.5 text-sm font-semibold text-surface"
              >
                <Icon name="pin" className="size-4" />
                {l.name}
              </span>
            ) : (
              <Link
                href={buildHref(path, { ...params, location: l.id })}
                className="flex min-h-9 items-center rounded-full border border-line bg-surface px-3.5 text-sm font-semibold text-ink no-underline hover:bg-surface-2"
              >
                {l.name}
              </Link>
            )}
          </li>
        ))}
      </ul>
    </nav>
  );
}

/** A space picker: top-level spaces, each followed by its sub-spaces (indented with a dash). */
export function SpaceSelect({
  spaces,
  name = 'space_id',
  value,
  required = true,
}: {
  spaces: readonly SpaceInfo[];
  name?: string;
  value?: string;
  required?: boolean;
}) {
  return (
    <select name={name} required={required} defaultValue={value ?? ''}>
      <option value="" disabled={required}>
        {required ? 'Choose one' : 'Any space'}
      </option>
      {orderSpaces(spaces).map(({ space, depth }) => (
        <option key={space.id} value={space.id}>
          {depth === 1 ? '- ' : ''}
          {space.name}
        </option>
      ))}
    </select>
  );
}

export function KindSelect({
  name = 'kind',
  value,
  required = true,
  anyLabel,
}: {
  name?: string;
  value?: string;
  required?: boolean;
  /** Offers a blank "any" choice with this label. */
  anyLabel?: string;
}) {
  return (
    <select name={name} required={required} defaultValue={value ?? (anyLabel ? '' : 'practice')}>
      {anyLabel ? <option value="">{anyLabel}</option> : null}
      {BOOKING_KIND_OPTIONS.map((k) => (
        <option key={k.value} value={k.value}>
          {k.label}
        </option>
      ))}
    </select>
  );
}

export type BookingDefaults = {
  title?: string;
  space_id?: string;
  setup_minutes?: number;
  cleanup_minutes?: number;
  contact_name?: string | null;
  contact_note?: string | null;
};

/**
 * Fields of the booking forms that are the same for a one-off, a weekly booking and an edit:
 * title, space, setup and cleanup, contact, and (for a facility schedule admin) the override box.
 */
export function BookingFields({
  spaces,
  defaults = {},
  canOverride,
}: {
  spaces: readonly SpaceInfo[];
  defaults?: BookingDefaults;
  canOverride: boolean;
}) {
  return (
    <>
      <p>
        <label>
          Title <input name="title" required maxLength={200} defaultValue={defaults.title ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Space <SpaceSelect spaces={spaces} value={defaults.space_id} />
        </label>
      </p>
      <p>
        <label>
          Setup (minutes before){' '}
          <input
            name="setup_minutes"
            type="text"
            inputMode="numeric"
            pattern="[0-9]*"
            maxLength={3}
            size={4}
            defaultValue={String(defaults.setup_minutes ?? 0)}
          />
        </label>
      </p>
      <p>
        <label>
          Cleanup (minutes after){' '}
          <input
            name="cleanup_minutes"
            type="text"
            inputMode="numeric"
            pattern="[0-9]*"
            maxLength={3}
            size={4}
            defaultValue={String(defaults.cleanup_minutes ?? 0)}
          />
        </label>
      </p>
      <p>
        <label>
          Contact name (optional){' '}
          <input name="contact_name" maxLength={200} defaultValue={defaults.contact_name ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Contact note (optional)
          <br />
          <textarea
            name="contact_note"
            maxLength={500}
            rows={3}
            defaultValue={defaults.contact_note ?? ''}
          />
        </label>
        <br />
        <small>Do not enter card or account numbers.</small>
      </p>
      {canOverride ? (
        <p>
          <label>
            <input type="checkbox" name="override" value="yes" /> Book outside opening hours or in a
            closure
          </label>
        </p>
      ) : null}
    </>
  );
}

/** Height of one hour in the day view. */
const HOUR_REM = 3;

/** The class that colours a booking of this kind (globals.css), or "other". */
export function kindClass(kind: string): string {
  return isBookingKind(kind) ? `kind-${kind}` : 'kind-other';
}

/**
 * One day: the hours down the side, a column for each space (a sub-space right after its parent)
 * and a block for each booking, coloured by kind. Scrolls sideways on a phone, with the hours
 * kept in view. Only the hours from the first to the last booking are drawn (at least 6 AM to
 * 10 PM). A sub-space's column shows its parent's bookings striped, because booking the whole
 * space holds its parts. The list under the grid (on the page) says the same in words.
 */
export function DayGrid({
  layout,
  timeZone,
  nowPct,
  drag,
}: {
  layout: DayLayout;
  timeZone: string;
  /** Where "now" falls in the day, in percent, when the day shown is today. */
  nowPct?: number | null;
  /**
   * Only for people with facility_schedule edit: the day's bounds and the bookings they may drag
   * (confirmed, not ended), with their buffers. Blocks of other bookings stay plain links.
   */
  drag?: {
    bounds: { start: string; end: string };
    bookings: readonly { id: string; setup_minutes: number; cleanup_minutes: number }[];
  } | null;
}) {
  if (layout.columns.length === 0) {
    return <p className="card p-4 text-muted">This location has no spaces yet.</p>;
  }
  const win = dayWindow(layout);
  const span = win.endPct - win.startPct;
  const heightRem = (span / 100) * 24 * HOUR_REM;
  // A position in the day (percent of 24 h) as a percent of the drawn window.
  const y = (pct: number) => ((pct - win.startPct) / span) * 100;
  const hours = layout.hours.filter(
    (h) => h.topPct >= win.startPct - 0.01 && h.topPct < win.endPct,
  );
  const showNow = typeof nowPct === 'number' && nowPct >= win.startPct && nowPct <= win.endPct;

  // What can be dragged: a booking's own block (not the striped copy in a sub-space) drawn whole.
  const winMs = drag ? windowMs(drag.bounds, win) : null;
  const buffers = new Map((drag?.bookings ?? []).map((b) => [b.id, b]));
  const items: DragItem[] = [];
  if (winMs) {
    for (const c of layout.columns) {
      for (const b of c.blocks) {
        const own = buffers.get(b.bookingId);
        if (b.held || !own) continue;
        const span = { startMs: Date.parse(b.startAt), endMs: Date.parse(b.endAt) };
        if (!draggableInWindow(span, winMs)) continue;
        items.push({
          id: b.bookingId,
          spaceId: c.spaceId,
          title: b.title,
          startAt: b.startAt,
          endAt: b.endAt,
          setupMinutes: own.setup_minutes,
          cleanupMinutes: own.cleanup_minutes,
        });
      }
    }
  }
  const dragIds = new Set(items.map((i) => i.id));

  const grid = (
    <div className="card overflow-hidden">
      <div className="overflow-x-auto" role="group" aria-label="Day view">
        <div className="flex min-w-min">
          <div className="sticky left-0 z-20 w-14 shrink-0 border-r border-line bg-surface">
            <div className="h-14 border-b border-line" />
            <div className="relative" style={{ height: `${heightRem}rem` }} aria-hidden="true">
              {hours.map((h) => (
                <span
                  key={h.topPct}
                  className="absolute right-2 -translate-y-1/2 text-[0.6875rem] font-medium text-muted first:translate-y-0.5"
                  style={{ top: `${y(h.topPct)}%` }}
                >
                  {h.label}
                </span>
              ))}
            </div>
          </div>
          {layout.columns.map((c) => (
            <div
              key={c.spaceId}
              className="w-32 shrink-0 border-r border-line last:border-r-0 sm:w-40"
            >
              <div className="flex h-14 flex-col justify-center border-b border-line bg-surface-2 px-2.5">
                <span className="truncate text-sm font-bold">{c.name}</span>
                {c.parentName ? (
                  <span className="truncate text-[0.6875rem] text-muted">
                    Part of {c.parentName}
                  </span>
                ) : null}
              </div>
              <div
                className="relative"
                style={{ height: `${heightRem}rem` }}
                data-drag-column={drag ? c.spaceId : undefined}
              >
                {hours.map((h) => (
                  <div
                    key={h.topPct}
                    aria-hidden="true"
                    className="absolute inset-x-0 border-t border-line/70"
                    style={{ top: `${y(h.topPct)}%` }}
                  />
                ))}
                {c.blocks.map((b) => (
                  <Link
                    key={`${b.bookingId}:${c.spaceId}`}
                    href={`/app/facility/bookings/${b.bookingId}`}
                    className={`${kindClass(b.kind)} absolute inset-x-1 overflow-hidden rounded-lg border-l-4 px-2 py-1 text-xs leading-tight no-underline shadow-sm`}
                    style={{
                      top: `${y(b.holdTopPct)}%`,
                      height: `${(b.holdHeightPct / span) * 100}%`,
                      borderLeftColor: 'var(--k)',
                      color: 'var(--ink)',
                      background: b.held
                        ? 'repeating-linear-gradient(135deg, var(--k-soft) 0 6px, var(--surface) 6px 12px)'
                        : 'var(--k-soft)',
                    }}
                    title={`${b.title}, ${formatTimeSpan(b.startAt, b.endAt, timeZone)}`}
                  >
                    <strong className="block truncate">{b.title}</strong>
                    <span className="block truncate text-muted">
                      {formatTimeSpan(b.startAt, b.endAt, timeZone)}
                    </span>
                    {b.held ? <em className="block truncate text-muted">Whole space</em> : null}
                    {b.imported ? (
                      <em className="block truncate text-muted">
                        {b.clash ? 'Imported. Clash' : 'Imported'}
                      </em>
                    ) : null}
                  </Link>
                ))}
                {c.blocks.map((b) => {
                  const movable = !b.held && dragIds.has(b.bookingId);
                  return (
                    <Link
                      key={`${b.bookingId}:${c.spaceId}`}
                      href={`/app/facility/bookings/${b.bookingId}`}
                      data-drag-booking={movable ? b.bookingId : undefined}
                      draggable={movable ? false : undefined}
                      className={`${kindClass(b.kind)} absolute inset-x-1 overflow-hidden rounded-lg border-l-4 px-2 py-1 text-xs leading-tight no-underline shadow-sm ${movable ? 'cursor-grab select-none' : ''}`}
                      style={{
                        ...(movable ? { WebkitTouchCallout: 'none' as const } : {}),
                        top: `${y(b.holdTopPct)}%`,
                        height: `${(b.holdHeightPct / span) * 100}%`,
                        borderLeftColor: 'var(--k)',
                        color: 'var(--ink)',
                        background: b.held
                          ? 'repeating-linear-gradient(135deg, var(--k-soft) 0 6px, var(--surface) 6px 12px)'
                          : 'var(--k-soft)',
                      }}
                      title={`${b.title}, ${formatTimeSpan(b.startAt, b.endAt, timeZone)}`}
                    >
                      <strong className="block truncate">{b.title}</strong>
                      <span className="block truncate text-muted">
                        {formatTimeSpan(b.startAt, b.endAt, timeZone)}
                      </span>
                      {b.held ? <em className="block truncate text-muted">Whole space</em> : null}
                      {movable ? (
                        <span
                          data-drag-handle=""
                          aria-hidden="true"
                          className="absolute inset-x-0 bottom-0 flex h-3 cursor-ns-resize touch-none items-end justify-center pb-0.5"
                        >
                          <span className="h-1 w-6 rounded-full bg-ink/40" />
                        </span>
                      ) : null}
                    </Link>
                  );
                })}
                {showNow ? (
                  <div
                    aria-hidden="true"
                    className="absolute inset-x-0 z-10 border-t-2 border-danger"
                    style={{ top: `${y(nowPct as number)}%` }}
                  />
                ) : null}
              </div>
            </div>
          ))}
        </div>
      </div>
    </div>
  );

  if (!drag || !winMs || items.length === 0) return grid;
  return (
    <>
      <DragLayer
        bounds={drag.bounds}
        startPct={win.startPct}
        endPct={win.endPct}
        timeZone={timeZone}
        items={items}
      >
        {grid}
      </DragLayer>
      <p className="mt-2 text-xs text-muted">
        Drag a booking to move it, or drag its bottom edge to change when it ends. On a phone, press
        and hold it first. Tap a booking to open it.
      </p>
    </>
  );
}

/** The colour key under the day view. */
export function KindLegend() {
  return (
    <ul className="mt-3 flex flex-wrap gap-x-4 gap-y-1.5 text-xs text-muted" aria-label="Colours">
      {BOOKING_KIND_OPTIONS.map((k) => (
        <li key={k.value} className={`${kindClass(k.value)} flex items-center gap-1.5`}>
          <span
            aria-hidden="true"
            className="size-3 rounded-sm border-l-4"
            style={{ background: 'var(--k-soft)', borderLeftColor: 'var(--k)' }}
          />
          {k.label}
        </li>
      ))}
      <li className="kind-other flex items-center gap-1.5">
        <span
          aria-hidden="true"
          className="size-3 rounded-sm"
          style={{
            background:
              'repeating-linear-gradient(135deg, var(--k-soft) 0 3px, var(--surface) 3px 6px)',
          }}
        />
        Whole space booked
      </li>
    </ul>
  );
}

/** "Practice, Court A, 6:00 PM to 7:00 PM" for a list line. */
export function bookingLine(
  b: { kind: string; space_id: string; start_at: string; end_at: string },
  spaceName: (id: string) => string,
  timeZone: string,
): string {
  return `${kindLabel(b.kind)}, ${spaceName(b.space_id)}, ${formatTimeSpan(b.start_at, b.end_at, timeZone)}`;
}
