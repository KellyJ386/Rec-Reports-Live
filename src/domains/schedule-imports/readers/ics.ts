import ICAL from 'ical.js';

import { isValidTimeZone, resolveTimeZone, wallToUtcMs } from './zones';
import {
  DEFAULT_TITLE,
  IMPORT_LIMITS,
  ImportReadError,
  type NormalizedEvent,
  type ReadResult,
  type SkipReason,
  type SkippedEvent,
} from '../types';
import { cleanText } from './text';

// iCalendar -> normalised events.
//
// Library: ical.js (Mozilla Calendar's parser, MPL-2.0, used unmodified, no
// dependencies). Chosen over node-ical because it handles RRULE expansion,
// EXDATE, RECURRENCE-ID overrides and DST-correct recurrence by wall clock
// without pulling in rrule + moment-timezone, and it runs the same in Node and
// edge runtimes. We use it for PARSING and RECURRENCE EXPANSION only.
//
// TIME MODEL. ical.js is not given any VTIMEZONE, so a value with a TZID comes
// back as bare wall-clock fields; we convert each concrete occurrence to a UTC
// instant ourselves (zones.ts, Intl-based), which is what keeps a 7 pm weekly
// event at 7 pm local across a DST change. Three cases per event:
//   * UTC (trailing Z)  -> the instant, as is.
//   * TZID=<zone>       -> wall clock in that zone (IANA, a common Windows
//                          name, or - failing both - the LOCATION zone, with a
//                          warning). VTIMEZONE rules are deliberately not read.
//   * floating          -> wall clock in the LOCATION zone.
//   * DATE (all-day)    -> location-local midnight to location-local midnight.
//
// WINDOW. An occurrence is in scope iff its START is in [windowStart,
// windowEnd). RRULEs are expanded only as far as the window needs.
//
// EXDATE is applied by us, not by ical.js, because feeds mix zones between
// DTSTART and EXDATE (a TZID DTSTART with UTC EXDATEs is common) and ical.js
// compares them as raw wall-clock fields. Comparing UTC instants is correct.

type ZoneCtx = { kind: 'utc' } | { kind: 'zone'; tz: string };

export type ParseOptions = {
  /** The location's IANA zone: used for floating times and all-day events. */
  timeZone: string;
  windowStart: Date;
  windowEnd: Date;
  maxEvents?: number;
  /** Wall-clock budget; defaults to IMPORT_LIMITS.maxParseMs. */
  maxParseMs?: number;
};

const DAY_MS = 86_400_000;
const SKIPPED_SAMPLE_CAP = IMPORT_LIMITS.skippedSample;
/** Total RRULE iterations across one feed; past this the parse is incomplete. */
const MAX_TOTAL_ITERATIONS = IMPORT_LIMITS.maxTotalIterations;
/**
 * Unreadable UIDs reported per feed (external_sync_apply accepts up to 1000).
 * One more than this makes the parse incomplete: an unreported unreadable UID
 * would otherwise read as a removed event.
 */
export const MAX_UNREADABLE_UIDS = IMPORT_LIMITS.maxUnreadableUids;

const clean = cleanText;

function isUtc(t: ICAL.Time): boolean {
  return t.zone === ICAL.Timezone.utcTimezone || t.zone?.tzid === 'UTC';
}

function fieldsMs(t: ICAL.Time): number {
  return Date.UTC(t.year, t.month - 1, t.day, t.hour, t.minute, t.second);
}

type Ctx = {
  locationTz: string;
  warnings: Set<string>;
};

/** Where a DATE-TIME property's wall-clock fields live. */
function zoneCtxOf(prop: ICAL.Property, t: ICAL.Time, fallbackTz: string, ctx: Ctx): ZoneCtx {
  if (t.isDate) return { kind: 'zone', tz: ctx.locationTz };
  if (isUtc(t)) return { kind: 'utc' };
  const tzid = prop.getParameter('tzid');
  if (typeof tzid === 'string' && tzid) {
    const r = resolveTimeZone(tzid, fallbackTz);
    if (r.fallbackUsed) {
      ctx.warnings.add(
        `Time zone "${clean(tzid, 60)}" is not a recognised zone name; times using it were read in the location's time zone.`,
      );
    }
    return { kind: 'zone', tz: r.timeZone };
  }
  return { kind: 'zone', tz: fallbackTz };
}

/** UTC epoch ms of a time value under its zone context, or null if invalid. */
function instantOf(t: ICAL.Time, z: ZoneCtx): number | null {
  if (z.kind === 'utc') return fieldsMs(t);
  return wallToUtcMs(t.year, t.month, t.day, t.hour, t.minute, t.second, z.tz);
}

/** The zone a master's wall-clock fields live in (UTC masters report the location's zone). */
function tzOf(z: ZoneCtx, locationTz: string): string {
  return z.kind === 'zone' ? z.tz : locationTz;
}

type TimeBits = {
  /** The DTSTART/RECURRENCE-ID time under its zone context. */
  startZone: ZoneCtx;
  allDay: boolean;
  /** For all-day events: whole days spanned. For timed: unused. */
  spanDays: number;
  /** For timed events: duration in ms. */
  durationMs: number;
};

const UNREADABLE = new Set<SkipReason>(['invalid_time', 'missing_start', 'too_complex']);

function skip(state: State, reason: SkipReason, uid: string | null, title?: string): void {
  state.skippedCounts[reason] = (state.skippedCounts[reason] ?? 0) + 1;
  // Present in the feed but unreadable: the sync must not treat it as removed.
  if (uid && UNREADABLE.has(reason) && !state.unreadable.has(uid)) {
    if (state.unreadable.size < MAX_UNREADABLE_UIDS) {
      state.unreadable.add(uid);
    } else {
      // Past the cap this UID cannot be reported, so the sync would take its
      // rows for removed events. Call the read partial: nothing is removed.
      state.complete = false;
      state.unreadableCapped = true;
    }
  }
  if (state.skipped.length < SKIPPED_SAMPLE_CAP) {
    state.skipped.push({ uid, reason, ...(title ? { title } : {}) } as SkippedEvent);
  }
}

type State = {
  events: NormalizedEvent[];
  seen: Set<string>;
  skipped: SkippedEvent[];
  skippedCounts: Partial<Record<SkipReason, number>>;
  complete: boolean;
  iterations: number;
  maxEvents: number;
  deadline: number;
  /** Set when the parse budget ran out: stop reading further groups. */
  stopped: boolean;
  unreadable: Set<string>;
  /** More unreadable UIDs than MAX_UNREADABLE_UIDS: the read is incomplete. */
  unreadableCapped: boolean;
};

function dtProp(ve: ICAL.Component, name: string): { prop: ICAL.Property; time: ICAL.Time } | null {
  const prop = ve.getFirstProperty(name);
  if (!prop) return null;
  const v = prop.getFirstValue();
  return v instanceof ICAL.Time ? { prop, time: v } : null;
}

/** Duration/end of one VEVENT, given where its start lives. */
function timeBits(
  ve: ICAL.Component,
  start: { prop: ICAL.Property; time: ICAL.Time },
  startZone: ZoneCtx,
  ctx: Ctx,
): TimeBits | 'invalid' {
  const allDay = start.time.isDate;
  const startMs = instantOf(start.time, startZone);
  if (startMs === null) return 'invalid';

  const end = dtProp(ve, 'dtend') ?? dtProp(ve, 'due');
  const dur = ve.getFirstPropertyValue('duration');
  const durSeconds = dur instanceof ICAL.Duration ? dur.toSeconds() : null;

  if (allDay) {
    let span = 1;
    if (end && end.time.isDate) {
      span = Math.round((fieldsMs(end.time) - fieldsMs(start.time)) / DAY_MS);
    } else if (durSeconds !== null) {
      span = Math.max(1, Math.ceil(durSeconds / 86_400));
    }
    return { startZone, allDay: true, spanDays: span, durationMs: 0 };
  }

  let durationMs = 0;
  if (end) {
    const endZone = zoneCtxOf(end.prop, end.time, tzOf(startZone, ctx.locationTz), ctx);
    const endMs = instantOf(end.time, endZone);
    if (endMs === null) return 'invalid';
    durationMs = endMs - startMs;
  } else if (durSeconds !== null) {
    durationMs = durSeconds * 1000;
  }
  return { startZone, allDay: false, spanDays: 0, durationMs };
}

function isCancelled(ve: ICAL.Component): boolean {
  const s = ve.getFirstPropertyValue('status');
  return typeof s === 'string' && s.trim().toUpperCase() === 'CANCELLED';
}

type Text = { title: string; place: string };

function textOf(ve: ICAL.Component, fallback?: Text): Text {
  const title = clean(ve.getFirstPropertyValue('summary'), IMPORT_LIMITS.maxTitleChars);
  const place = clean(ve.getFirstPropertyValue('location'), IMPORT_LIMITS.maxPlaceChars);
  return {
    title: title || fallback?.title || DEFAULT_TITLE,
    place: place || fallback?.place || '',
  };
}

function emit(
  state: State,
  uid: string,
  text: Text,
  occurrenceMs: number,
  startMs: number,
  endMs: number,
  allDay: boolean,
  win: { start: number; end: number },
): void {
  if (startMs < win.start || startMs >= win.end) return;
  if (endMs <= startMs) {
    skip(state, 'non_positive_duration', uid, text.title);
    return;
  }
  if (endMs - startMs > IMPORT_LIMITS.maxEventMs) {
    skip(state, 'too_long', uid, text.title);
    return;
  }
  const key = `${uid}\u0000${occurrenceMs}`;
  if (state.seen.has(key)) {
    skip(state, 'duplicate', uid, text.title);
    return;
  }
  if (state.events.length >= state.maxEvents) {
    state.complete = false;
    return;
  }
  state.seen.add(key);
  state.events.push({
    uid,
    occurrenceStart: new Date(occurrenceMs).toISOString(),
    start: new Date(startMs).toISOString(),
    end: new Date(endMs).toISOString(),
    title: text.title,
    place: text.place,
    allDay,
  });
}

/** [startMs, endMs] of one occurrence, from the master's time bits. */
function span(bits: TimeBits, occ: ICAL.Time, ctx: Ctx): { startMs: number; endMs: number } | null {
  const startMs = instantOf(occ, bits.startZone);
  if (startMs === null) return null;
  if (bits.allDay) {
    const endDay = new Date(Date.UTC(occ.year, occ.month - 1, occ.day + bits.spanDays));
    const endMs = wallToUtcMs(
      endDay.getUTCFullYear(),
      endDay.getUTCMonth() + 1,
      endDay.getUTCDate(),
      0,
      0,
      0,
      ctx.locationTz,
    );
    if (endMs === null) return null;
    // A one-day event on a clock-change day is 23 or 25 hours; keep it within the 24-hour cap.
    return { startMs, endMs: bits.spanDays === 1 ? Math.min(endMs, startMs + DAY_MS) : endMs };
  }
  return { startMs, endMs: startMs + bits.durationMs };
}

/** EXDATE instants, each read under its own zone, as UTC ms; null when there are too many. */
function exdateInstants(ve: ICAL.Component, masterZone: ZoneCtx, ctx: Ctx): Set<number> | null {
  const out = new Set<number>();
  let seen = 0;
  for (const prop of ve.getAllProperties('exdate')) {
    for (const v of prop.getValues()) {
      if (++seen > IMPORT_LIMITS.maxDateExceptionsPerEvent) return null;
      if (!(v instanceof ICAL.Time)) continue;
      const z = zoneCtxOf(prop, v, tzOf(masterZone, ctx.locationTz), ctx);
      const ms = instantOf(v, z);
      if (ms !== null) out.add(ms);
    }
  }
  return out;
}

function processGroup(
  uid: string,
  vevents: ICAL.Component[],
  win: { start: number; end: number },
  state: State,
  ctx: Ctx,
): void {
  const masters = vevents.filter((v) => !v.hasProperty('recurrence-id'));
  const overrides = vevents.filter((v) => v.hasProperty('recurrence-id'));
  const master = masters[0] ?? null;
  if (masters.length > 1) {
    ctx.warnings.add(
      `Event "${clean(uid, 60)}" appears more than once; only the first definition was used.`,
    );
  }

  // ---- Overrides first: the master must skip the occurrences they replace.
  const overriddenKeys = new Set<number>();
  let masterText: Text | undefined;
  let masterZone: ZoneCtx | undefined;
  let masterBits: TimeBits | 'invalid' | undefined;

  if (master) {
    masterText = textOf(master);
    const start = dtProp(master, 'dtstart');
    if (start) {
      masterZone = zoneCtxOf(start.prop, start.time, ctx.locationTz, ctx);
      masterBits = timeBits(master, start, masterZone, ctx);
    }
  }
  const masterTz = masterZone ? tzOf(masterZone, ctx.locationTz) : ctx.locationTz;

  for (const ov of overrides) {
    const rid = dtProp(ov, 'recurrence-id');
    if (!rid) continue;
    if (rid.prop.getParameter('range') === 'THISANDFUTURE') {
      ctx.warnings.add(
        `Event "${clean(uid, 60)}" has a "this and all future" change, which is not supported; it was applied to one occurrence only.`,
      );
    }
    const ridZone = zoneCtxOf(rid.prop, rid.time, masterTz, ctx);
    const ridMs = instantOf(rid.time, ridZone);
    if (ridMs === null) {
      skip(state, 'invalid_time', uid);
      continue;
    }
    overriddenKeys.add(ridMs);

    const text = textOf(ov, masterText);
    if (isCancelled(ov)) {
      skip(state, 'cancelled', uid, text.title);
      continue;
    }
    const start = dtProp(ov, 'dtstart');
    if (!start) {
      skip(state, 'missing_start', uid, text.title);
      continue;
    }
    const zone = zoneCtxOf(start.prop, start.time, masterTz, ctx);
    const bits = timeBits(ov, start, zone, ctx);
    if (bits === 'invalid') {
      skip(state, 'invalid_time', uid, text.title);
      continue;
    }
    const sp = span(bits, start.time, ctx);
    if (!sp) {
      skip(state, 'invalid_time', uid, text.title);
      continue;
    }
    emit(state, uid, text, ridMs, sp.startMs, sp.endMs, bits.allDay, win);
  }

  if (!master || !masterText) return;

  if (isCancelled(master)) {
    skip(state, 'cancelled', uid, masterText.title);
    return;
  }
  const start = dtProp(master, 'dtstart');
  if (!start || !masterZone) {
    skip(state, 'missing_start', uid, masterText.title);
    return;
  }
  if (masterBits === 'invalid' || masterBits === undefined) {
    skip(state, 'invalid_time', uid, masterText.title);
    return;
  }
  if (!masterBits.allDay && masterBits.durationMs <= 0) {
    skip(state, 'non_positive_duration', uid, masterText.title);
    return;
  }

  const ev = new ICAL.Event(master);
  if (!ev.isRecurring()) {
    const sp = span(masterBits, start.time, ctx);
    if (!sp) {
      skip(state, 'invalid_time', uid, masterText.title);
      return;
    }
    emit(state, uid, masterText, sp.startMs, sp.startMs, sp.endMs, masterBits.allDay, win);
    return;
  }

  // ---- Recurring: expand only as far as the window needs.
  const excluded = exdateInstants(master, masterZone, ctx);
  if (
    excluded === null ||
    master.getAllProperties('rdate').length > IMPORT_LIMITS.maxDateExceptionsPerEvent
  ) {
    skip(state, 'too_complex', uid, masterText.title);
    return;
  }
  master.removeAllProperties('exdate');

  let iterator: ICAL.RecurExpansion;
  try {
    iterator = new ICAL.Event(master).iterator();
  } catch {
    skip(state, 'invalid_time', uid, masterText.title);
    return;
  }

  let n = 0;
  for (;;) {
    let occ: ICAL.Time | undefined;
    try {
      occ = iterator.next() ?? undefined;
    } catch {
      ctx.warnings.add(`Event "${clean(uid, 60)}" has a repeat rule that could not be expanded.`);
      state.complete = false;
      break;
    }
    if (!occ) break;
    n++;
    state.iterations++;
    if ((n & 255) === 0 && Date.now() > state.deadline) {
      state.stopped = true;
      state.complete = false;
      break;
    }
    if (n > IMPORT_LIMITS.maxIterationsPerEvent || state.iterations > MAX_TOTAL_ITERATIONS) {
      ctx.warnings.add(
        `Event "${clean(uid, 60)}" repeats too densely to expand completely; the feed was read in part.`,
      );
      state.complete = false;
      break;
    }
    const sp = span(masterBits, occ, ctx);
    if (!sp) continue;
    // Wall-clock order is monotone in UTC except across a DST fold; a day of
    // slack past the window keeps a fold from ending the walk early.
    if (sp.startMs >= win.end + DAY_MS) break;
    if (sp.startMs < win.start) continue;
    if (excluded.has(sp.startMs)) continue;
    if (overriddenKeys.has(sp.startMs)) continue;
    emit(state, uid, masterText, sp.startMs, sp.startMs, sp.endMs, masterBits.allDay, win);
  }
}

function toComponent(text: string): ICAL.Component {
  let parsed: unknown;
  try {
    parsed = ICAL.parse(text);
  } catch {
    throw new ImportReadError('malformed', 'The feed could not be read as an iCalendar file.');
  }
  // One VCALENDAR -> a jCal array; several -> an array of them.
  const candidates: unknown[] =
    Array.isArray(parsed) && Array.isArray(parsed[0]) ? parsed : [parsed];
  const cal = candidates.find((c) => Array.isArray(c) && c[0] === 'vcalendar');
  if (!cal) throw new ImportReadError('malformed', 'The feed does not contain a calendar.');
  return new ICAL.Component(cal as unknown[]);
}

export function parseIcs(text: string, opts: ParseOptions): ReadResult {
  if (!isValidTimeZone(opts.timeZone)) {
    throw new ImportReadError('invalid_timezone', "The location's time zone is not valid.");
  }
  const root = toComponent(text);
  const allVevents = root.getAllSubcomponents('vevent');
  const vevents =
    allVevents.length > IMPORT_LIMITS.maxVevents
      ? allVevents.slice(0, IMPORT_LIMITS.maxVevents)
      : allVevents;

  const ctx: Ctx = { locationTz: opts.timeZone, warnings: new Set() };
  const state: State = {
    events: [],
    seen: new Set(),
    skipped: [],
    skippedCounts: {},
    complete: true,
    iterations: 0,
    maxEvents: opts.maxEvents ?? IMPORT_LIMITS.maxEvents,
    deadline: Date.now() + (opts.maxParseMs ?? IMPORT_LIMITS.maxParseMs),
    stopped: false,
    unreadable: new Set(),
    unreadableCapped: false,
  };
  const win = { start: opts.windowStart.getTime(), end: opts.windowEnd.getTime() };

  // Group by UID: a master, plus any RECURRENCE-ID overrides.
  const groups = new Map<string, ICAL.Component[]>();
  for (const ve of vevents) {
    const uid = clean(ve.getFirstPropertyValue('uid'), IMPORT_LIMITS.maxUidChars);
    if (!uid) {
      skip(
        state,
        'missing_uid',
        null,
        clean(ve.getFirstPropertyValue('summary'), IMPORT_LIMITS.maxTitleChars),
      );
      continue;
    }
    const list = groups.get(uid);
    if (list) list.push(ve);
    else groups.set(uid, [ve]);
  }

  if (allVevents.length > vevents.length) {
    ctx.warnings.add(
      `The feed has ${allVevents.length} events; only the first ${vevents.length} were read.`,
    );
    state.complete = false;
  }

  for (const [uid, list] of groups) {
    if (Date.now() > state.deadline) {
      state.stopped = true;
      state.complete = false;
      ctx.warnings.add('Reading the feed took too long; it was read in part.');
      break;
    }
    // ical.js value getters throw on malformed values (a bad DTSTART, DURATION
    // or RECURRENCE-ID). One broken event must not fail the whole feed.
    try {
      processGroup(uid, list, win, state, ctx);
    } catch {
      skip(state, 'invalid_time', uid);
    }
  }

  state.events.sort((a, b) =>
    a.start < b.start ? -1 : a.start > b.start ? 1 : a.uid < b.uid ? -1 : 1,
  );

  // First, so the 20-warning cut never drops the reason nothing was removed.
  const warnings = [...ctx.warnings];
  if (state.unreadableCapped) {
    warnings.unshift(
      `More than ${MAX_UNREADABLE_UIDS} events in the feed could not be read, so the feed was treated as read in part.`,
    );
  }

  return {
    events: state.events,
    skipped: state.skipped,
    skippedCounts: state.skippedCounts,
    warnings: warnings.slice(0, 20),
    complete: state.complete,
    itemCount: allVevents.length,
    unreadableUids: [...state.unreadable],
  };
}
