// Plain shared pieces of the facility schedule screens. Server components with no state. A
// booking's contact is never shown here (lists and the day view carry titles and times only).
import Link from 'next/link';
import type { CSSProperties } from 'react';
import {
  BOOKING_KIND_OPTIONS,
  formatTimeSpan,
  kindLabel,
  orderSpaces,
  type DayLayout,
  type SpaceInfo,
} from '@/domains/scheduling';
import { buildHref } from '@/lib/paging';

/** "Location: A | B": a link for every place but the one shown. */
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
    return only ? <p>Location: {only.name}</p> : null;
  }
  return (
    <p>
      Location:{' '}
      {places.map((l, i) => (
        <span key={l.id}>
          {i > 0 ? ' | ' : ''}
          {l.id === currentId ? (
            <strong>{l.name}</strong>
          ) : (
            <Link href={buildHref(path, { ...params, location: l.id })}>{l.name}</Link>
          )}
        </span>
      ))}
    </p>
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

const GRID_HEIGHT = '48rem';
const GUTTER = '3rem';
const COLUMN = '8rem';

const blockStyle = (top: number, height: number, held: boolean): CSSProperties => ({
  position: 'absolute',
  left: '2px',
  right: '2px',
  top: `${top}%`,
  height: `${height}%`,
  overflow: 'hidden',
  border: held ? '1px dashed currentColor' : '1px solid currentColor',
  background: held ? 'rgba(128,128,128,0.08)' : 'rgba(128,128,128,0.22)',
  borderRadius: '4px',
  padding: '2px 4px',
  fontSize: '0.8rem',
  lineHeight: 1.2,
});

/**
 * One day: the hours down the side, a column for each space (a sub-space right after its parent)
 * and a block for each booking. Scrolls sideways on a phone. A sub-space's column shows its
 * parent's bookings dashed, because booking the whole space holds its parts. The list under the
 * grid (on the page) says the same in words.
 */
export function DayGrid({ layout, timeZone }: { layout: DayLayout; timeZone: string }) {
  if (layout.columns.length === 0) return <p>This location has no spaces yet.</p>;
  return (
    <div style={{ overflowX: 'auto' }} role="group" aria-label="Day view">
      <div style={{ display: 'flex', minWidth: 'min-content' }}>
        <div style={{ flex: `0 0 ${GUTTER}` }}>
          <div style={{ height: '3rem' }} />
          <div style={{ position: 'relative', height: GRID_HEIGHT }} aria-hidden="true">
            {layout.hours.map((h) => (
              <span
                key={h.topPct}
                style={{
                  position: 'absolute',
                  top: `${h.topPct}%`,
                  fontSize: '0.7rem',
                  transform: 'translateY(-50%)',
                }}
              >
                {h.label}
              </span>
            ))}
          </div>
        </div>
        {layout.columns.map((c) => (
          <div key={c.spaceId} style={{ flex: `0 0 ${COLUMN}`, borderLeft: '1px solid gray' }}>
            <div style={{ height: '3rem', padding: '2px 4px', fontSize: '0.85rem' }}>
              <strong>
                {c.depth === 1 ? '- ' : ''}
                {c.name}
              </strong>
              {c.parentName ? (
                <>
                  <br />
                  <small>part of {c.parentName}</small>
                </>
              ) : null}
            </div>
            <div style={{ position: 'relative', height: GRID_HEIGHT }}>
              {layout.hours.map((h) => (
                <div
                  key={h.topPct}
                  aria-hidden="true"
                  style={{
                    position: 'absolute',
                    top: `${h.topPct}%`,
                    left: 0,
                    right: 0,
                    borderTop: '1px solid rgba(128,128,128,0.25)',
                  }}
                />
              ))}
              {c.blocks.map((b) => (
                <Link
                  key={`${b.bookingId}:${c.spaceId}`}
                  href={`/app/facility/bookings/${b.bookingId}`}
                  style={{
                    ...blockStyle(b.holdTopPct, b.holdHeightPct, b.held),
                    display: 'block',
                    textDecoration: 'none',
                    color: 'inherit',
                  }}
                  title={`${b.title}, ${formatTimeSpan(b.startAt, b.endAt, timeZone)}`}
                >
                  <strong>{b.title}</strong>
                  <br />
                  {formatTimeSpan(b.startAt, b.endAt, timeZone)}
                  {b.held ? <em> (whole space)</em> : null}
                </Link>
              ))}
            </div>
          </div>
        ))}
      </div>
    </div>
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
