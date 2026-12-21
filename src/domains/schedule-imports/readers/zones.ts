// Time-zone resolution for imported events. Sources name zones three ways: IANA
// ("America/New_York"), Windows/Outlook ("Eastern Standard Time"), or a vendor-private TZID
// backed by a VTIMEZONE block. VTIMEZONE rules are NOT read: an unrecognised TZID falls back to
// the location's zone with a warning (a facility's own system almost always publishes in the
// facility's own zone).
import { zonedLocalToUtc } from '@/lib/time';

// Feed-controlled TZIDs repeat thousands of times in one feed and building an
// Intl.DateTimeFormat is slow, so validity is memoised (bounded).
const validityCache = new Map<string, boolean>();

export function isValidTimeZone(tz: string | null | undefined): tz is string {
  if (!tz) return false;
  const hit = validityCache.get(tz);
  if (hit !== undefined) return hit;
  let ok = false;
  try {
    new Intl.DateTimeFormat('en-US', { timeZone: tz });
    ok = true;
  } catch {
    ok = false;
  }
  if (validityCache.size > 1000) validityCache.clear();
  validityCache.set(tz, ok);
  return ok;
}

// Common Windows zone names -> IANA. Not exhaustive: North America first, plus the usual
// Outlook/Exchange spellings.
const WINDOWS_ZONES: Record<string, string> = {
  'eastern standard time': 'America/New_York',
  'eastern time': 'America/New_York',
  'us eastern standard time': 'America/Indiana/Indianapolis',
  'central standard time': 'America/Chicago',
  'central time': 'America/Chicago',
  'canada central standard time': 'America/Regina',
  'mountain standard time': 'America/Denver',
  'mountain time': 'America/Denver',
  'us mountain standard time': 'America/Phoenix',
  'pacific standard time': 'America/Los_Angeles',
  'pacific time': 'America/Los_Angeles',
  'alaskan standard time': 'America/Anchorage',
  'hawaiian standard time': 'Pacific/Honolulu',
  'atlantic standard time': 'America/Halifax',
  'newfoundland standard time': 'America/St_Johns',
  utc: 'UTC',
  'gmt standard time': 'Europe/London',
  'w. europe standard time': 'Europe/Berlin',
  'central europe standard time': 'Europe/Budapest',
  'romance standard time': 'Europe/Paris',
  'aus eastern standard time': 'Australia/Sydney',
  'new zealand standard time': 'Pacific/Auckland',
};

const DISPLAY_NAME_ZONES: [RegExp, string][] = [
  [/eastern time \(us & canada\)/i, 'America/New_York'],
  [/central time \(us & canada\)/i, 'America/Chicago'],
  [/mountain time \(us & canada\)/i, 'America/Denver'],
  [/pacific time \(us & canada\)/i, 'America/Los_Angeles'],
  [/atlantic time \(canada\)/i, 'America/Halifax'],
  [/alaska/i, 'America/Anchorage'],
  [/hawaii/i, 'Pacific/Honolulu'],
];

export type ResolvedZone = { timeZone: string; fallbackUsed: boolean };

/** Resolve an iCalendar TZID to an IANA zone, or fall back to `fallback`. */
export function resolveTimeZone(tzid: string | null | undefined, fallback: string): ResolvedZone {
  if (!tzid) return { timeZone: fallback, fallbackUsed: false };
  const raw = tzid.trim().replace(/^"|"$/g, '');

  // Mozilla-style "/mozilla.org/20050126_1/America/New_York": try the tail.
  const segments = raw.split('/').filter(Boolean);
  const candidates = [raw, segments.slice(-2).join('/'), segments.slice(-1).join('/')];
  for (const c of candidates) {
    if (c && isValidTimeZone(c)) return { timeZone: c, fallbackUsed: false };
  }
  const win = WINDOWS_ZONES[raw.toLowerCase()];
  if (win && isValidTimeZone(win)) return { timeZone: win, fallbackUsed: false };
  // Exact phrases only: a loose match would send "Central America" to Chicago.
  const display = DISPLAY_NAME_ZONES.find(([re]) => re.test(raw));
  if (display) return { timeZone: display[1], fallbackUsed: false };
  return { timeZone: fallback, fallbackUsed: true };
}

const pad = (n: number, w = 2) => String(n).padStart(w, '0');

/**
 * Wall-clock fields in `timeZone` -> UTC epoch milliseconds, or null when the fields are not a
 * real calendar date. A time inside a spring-forward gap moves forward by the gap; an ambiguous
 * fall-back time resolves to one of its two instants (src/lib/time.ts `zonedLocalToUtc`).
 */
export function wallToUtcMs(
  y: number,
  mo: number,
  d: number,
  h: number,
  mi: number,
  s: number,
  timeZone: string,
): number | null {
  // Reject rollover dates (Feb 30) instead of letting Date.UTC normalise them.
  const probe = new Date(Date.UTC(y, mo - 1, d, h, mi, s));
  if (probe.getUTCFullYear() !== y || probe.getUTCMonth() !== mo - 1 || probe.getUTCDate() !== d) {
    return null;
  }
  const iso = zonedLocalToUtc(
    `${pad(y, 4)}-${pad(mo)}-${pad(d)}T${pad(h)}:${pad(mi)}:${pad(s)}`,
    timeZone,
  );
  if (!iso) return null;
  const ms = Date.parse(iso);
  return Number.isNaN(ms) ? null : ms;
}
