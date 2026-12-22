import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import { localDateOf, whenText } from '../logic';
import type { ReadingPlace, ReadingsNotifier, ReadingsPort } from './types';

/** Ledger names (stored in outbox_event_handlers: add, never rename). */
export const OUT_OF_RANGE_HANDLER_NAME = 'notify_reading_out_of_range';
export const READING_MISSED_HANDLER_NAME = 'notify_reading_missed';
export const CHECKLIST_MISSED_HANDLER_NAME = 'notify_checklist_missed';

export const READINGS_EVENT_TYPES = [
  'reading.out_of_range',
  'reading.missed',
  'checklist.missed',
] as const;

export const OUT_OF_RANGE_KIND = 'reading_out_of_range';
export const READING_MISSED_KIND = 'reading_missed';
export const CHECKLIST_MISSED_KIND = 'checklist_missed';

/** People per create_notifications call. */
export const NOTIFY_CHUNK = 200;

/** Used when the database has no place for the event: no name, no time. */
export const OUT_OF_RANGE_TITLE = 'A reading is out of range';
export const READING_MISSED_TITLE = 'A reading was missed';
export const CHECKLIST_MISSED_TITLE = 'A checklist was missed';

/**
 * "<Prefix>: <type>, <location>, <local time>". Never the value, the note or a person: the admins
 * who get it open the readings screen to see more.
 */
function placeTitle(prefix: string, fallback: string, place: ReadingPlace | null): string {
  if (!place) return fallback;
  const parts = [
    place.subjectName.trim(),
    place.locationName.trim(),
    whenText(place.at, place.timezone),
  ].filter((p) => p !== '');
  return parts.length === 0 ? fallback : clip(`${prefix}: ${parts.join(', ')}`, 120);
}

export function outOfRangeTitle(place: ReadingPlace | null): string {
  return placeTitle('Out of range', OUT_OF_RANGE_TITLE, place);
}

export function readingMissedTitle(place: ReadingPlace | null): string {
  return placeTitle('Missed reading', READING_MISSED_TITLE, place);
}

export function checklistMissedTitle(place: ReadingPlace | null): string {
  return placeTitle('Missed checklist', CHECKLIST_MISSED_TITLE, place);
}

/** The admin readings screen at the location, on the local day of the event. */
export function readingsLink(place: ReadingPlace | null, locationId: string | null): string {
  const params = new URLSearchParams();
  const loc = place?.locationId ?? locationId;
  if (loc) params.set('location', loc);
  if (place) {
    const date = localDateOf(Date.parse(place.at), place.timezone);
    if (date) params.set('date', date);
  }
  const query = params.toString();
  return query === '' ? '/app/admin/readings' : `/app/admin/readings?${query}`;
}

/** One notification per person (event + person + kind), so a re-run creates nothing new. */
function createHandler(
  name: string,
  kind: string,
  title: (place: ReadingPlace | null) => string,
  deps: { readings: ReadingsPort; notifier: ReadingsNotifier },
): EventHandler {
  return {
    name,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.readings.recipients(event.id);
      if (recipients.length === 0) return;
      const place = await deps.readings.place(event.id);
      const people = [...new Set(recipients.map((r) => r.personId))];
      for (const personIds of chunk(people, NOTIFY_CHUNK)) {
        await ctx.checkpoint();
        await deps.notifier.createNotifications({
          eventId: event.id,
          personIds,
          kind,
          title: title(place),
          body: null,
          linkPath: readingsLink(place, event.locationId),
        });
      }
    },
  };
}

/**
 * reading.out_of_range tells the readings admins at the location (not the person who took it);
 * reading.missed tells them while no reading covers the slot; checklist.missed tells the
 * checklists admins while the run is still missed (worker_reading_recipients decides).
 */
export function createReadingsHandlers(deps: {
  readings: ReadingsPort;
  notifier: ReadingsNotifier;
}): { type: string; handler: EventHandler }[] {
  return [
    {
      type: 'reading.out_of_range',
      handler: createHandler(OUT_OF_RANGE_HANDLER_NAME, OUT_OF_RANGE_KIND, outOfRangeTitle, deps),
    },
    {
      type: 'reading.missed',
      handler: createHandler(
        READING_MISSED_HANDLER_NAME,
        READING_MISSED_KIND,
        readingMissedTitle,
        deps,
      ),
    },
    {
      type: 'checklist.missed',
      handler: createHandler(
        CHECKLIST_MISSED_HANDLER_NAME,
        CHECKLIST_MISSED_KIND,
        checklistMissedTitle,
        deps,
      ),
    },
  ];
}
