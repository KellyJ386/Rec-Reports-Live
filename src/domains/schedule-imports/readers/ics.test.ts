import { readFileSync } from 'node:fs';

import { describe, expect, it } from 'vitest';

import { IMPORT_LIMITS, ImportReadError } from '../types';
import { MAX_UNREADABLE_UIDS, parseIcs } from './ics';

const fixture = (name: string) =>
  readFileSync(new URL(`./__fixtures__/${name}`, import.meta.url), 'utf8');

const win = (start: string, end: string) => ({
  windowStart: new Date(start),
  windowEnd: new Date(end),
});

const NY = 'America/New_York';

describe('parseIcs — single events', () => {
  const r = parseIcs(fixture('single.ics'), {
    timeZone: NY,
    ...win('2027-03-01T00:00:00Z', '2027-03-31T00:00:00Z'),
  });

  it('reads UTC, TZID and Windows-named zones, and drops events outside the window', () => {
    expect(r.itemCount).toBe(4);
    expect(r.complete).toBe(true);
    expect(r.events.map((e) => [e.uid, e.start, e.end])).toEqual([
      ['single-utc@test', '2027-03-05T23:00:00.000Z', '2027-03-06T00:30:00.000Z'],
      ['single-tzid@test', '2027-03-06T14:00:00.000Z', '2027-03-06T15:30:00.000Z'],
      ['single-windows@test', '2027-03-07T17:00:00.000Z', '2027-03-07T18:00:00.000Z'],
    ]);
  });

  it('unescapes text, keeps the place, and sets occurrenceStart = start', () => {
    const e = r.events[0]!;
    expect(e.title).toBe('Public Skate, Evening');
    expect(e.place).toBe('Main Rink');
    expect(e.allDay).toBe(false);
    expect(e.occurrenceStart).toBe(e.start);
  });

  it('uses DURATION when there is no DTEND', () => {
    const e = r.events.find((x) => x.uid === 'single-windows@test')!;
    expect(new Date(e.end).getTime() - new Date(e.start).getTime()).toBe(3_600_000);
  });

  it('treats the window as [start, end): the boundary instant is in on the left, out on the right', () => {
    const at = parseIcs(fixture('single.ics'), {
      timeZone: NY,
      ...win('2027-03-05T23:00:00Z', '2027-03-06T14:00:00Z'),
    });
    expect(at.events.map((e) => e.uid)).toEqual(['single-utc@test']);
  });
});

describe('parseIcs — weekly recurrence with EXDATE and overrides', () => {
  const r = parseIcs(fixture('weekly-exceptions.ics'), {
    timeZone: NY,
    ...win('2027-03-01T00:00:00Z', '2027-04-20T00:00:00Z'),
  });

  it('expands inside the window only, honours EXDATE, overrides and cancellations', () => {
    expect(r.events.map((e) => [e.title, e.start])).toEqual([
      ['Thursday League', '2027-03-05T00:00:00.000Z'], // 7 pm EST Thu 4 Mar
      // Thu 11 Mar is EXDATE'd (given in UTC, while DTSTART is TZID — compared as instants)
      ['Thursday League (late start)', '2027-03-19T01:00:00.000Z'], // moved 7 pm -> 9 pm EDT
      // Thu 25 Mar is a cancelled override
      ['Thursday League (moved to Friday)', '2027-04-02T22:00:00.000Z'], // Thu 1 Apr -> Fri 2 Apr 6 pm EDT
      ['Thursday League', '2027-04-08T23:00:00.000Z'], // 7 pm EDT
      ['Thursday League', '2027-04-15T23:00:00.000Z'],
      // Thu 22 Apr is past the window
    ]);
    expect(r.skippedCounts.cancelled).toBe(1);
  });

  it('keys an overridden occurrence by its ORIGINAL start, so a later move updates the same row', () => {
    const late = r.events.find((e) => e.title.endsWith('(late start)'))!;
    expect(late.occurrenceStart).toBe('2027-03-18T23:00:00.000Z'); // RECURRENCE-ID 7 pm EDT
    expect(late.start).toBe('2027-03-19T01:00:00.000Z');
    const moved = r.events.find((e) => e.title.endsWith('(moved to Friday)'))!;
    expect(moved.occurrenceStart).toBe('2027-04-01T23:00:00.000Z');
  });

  it("inherits the master's location when an override has none", () => {
    expect(r.events.find((e) => e.title.endsWith('(late start)'))!.place).toBe('Rink A');
  });

  it('does not expand beyond the window (a tiny window yields only what is in it)', () => {
    const one = parseIcs(fixture('weekly-exceptions.ics'), {
      timeZone: NY,
      ...win('2027-04-07T00:00:00Z', '2027-04-09T00:00:00Z'),
    });
    expect(one.events).toHaveLength(1);
    expect(one.events[0]!.start).toBe('2027-04-08T23:00:00.000Z');
  });

  it('brings an override INTO the window even when its original slot is outside it', () => {
    // Window covers Fri 2 Apr only; the master slot (Thu 1 Apr) is before it.
    const moved = parseIcs(fixture('weekly-exceptions.ics'), {
      timeZone: NY,
      ...win('2027-04-02T00:00:00Z', '2027-04-03T00:00:00Z'),
    });
    expect(moved.events.map((e) => e.title)).toEqual(['Thursday League (moved to Friday)']);
  });
});

describe('parseIcs — cancelled events', () => {
  it('skips cancelled singles and cancelled series, keeps the rest', () => {
    const r = parseIcs(fixture('cancelled.ics'), {
      timeZone: NY,
      ...win('2027-03-01T00:00:00Z', '2027-03-31T00:00:00Z'),
    });
    expect(r.events.map((e) => e.uid)).toEqual(['confirmed@test']);
    expect(r.skippedCounts.cancelled).toBe(2);
    expect(r.skipped.map((s) => s.uid).sort()).toEqual([
      'cancelled-series@test',
      'cancelled-single@test',
    ]);
  });
});

const cal = (...lines: string[]) =>
  ['BEGIN:VCALENDAR', 'VERSION:2.0', 'BEGIN:VEVENT', ...lines, 'END:VEVENT', 'END:VCALENDAR'].join(
    '\r\n',
  );

describe('parseIcs — all-day events', () => {
  const r = parseIcs(fixture('all-day.ics'), {
    timeZone: NY,
    ...win('2027-03-01T00:00:00Z', '2027-03-31T00:00:00Z'),
  });

  it('skips an all-day event longer than 24 hours (too_long), keeping its id out of the removals', () => {
    expect(r.events.find((e) => e.uid === 'tournament@test')).toBeUndefined();
    expect(r.skippedCounts.too_long).toBe(1);
    expect(r.unreadableUids).not.toContain('tournament@test');
  });

  it('a one-day all-day event spans location-local midnight to midnight (DTEND is exclusive)', () => {
    const one = parseIcs(
      cal(
        'UID:one@test',
        'DTSTART;VALUE=DATE:20270320',
        'DTEND;VALUE=DATE:20270321',
        'SUMMARY:One day',
      ),
      { timeZone: NY, ...win('2027-03-01T00:00:00Z', '2027-03-31T00:00:00Z') },
    );
    expect(one.events[0]!.allDay).toBe(true);
    expect(one.events[0]!.start).toBe('2027-03-20T04:00:00.000Z'); // 00:00 EDT
    expect(one.events[0]!.end).toBe('2027-03-21T04:00:00.000Z');
  });

  it('a one-day all-day event on the 25-hour fall-back day is kept to 24 hours', () => {
    const fall = parseIcs(
      cal('UID:fall@test', 'DTSTART;VALUE=DATE:20271107', 'SUMMARY:Fall back day'),
      { timeZone: NY, ...win('2027-11-01T00:00:00Z', '2027-11-30T00:00:00Z') },
    );
    expect(fall.events).toHaveLength(1);
    expect(Date.parse(fall.events[0]!.end) - Date.parse(fall.events[0]!.start)).toBe(86_400_000);
  });

  it('expands recurring all-day events as one day each, across DST', () => {
    const closed = r.events.filter((e) => e.uid === 'closed-weekly@test');
    expect(closed.map((e) => [e.start, e.end])).toEqual([
      ['2027-03-02T05:00:00.000Z', '2027-03-03T05:00:00.000Z'], // EST
      ['2027-03-09T05:00:00.000Z', '2027-03-10T05:00:00.000Z'], // EST
      ['2027-03-16T04:00:00.000Z', '2027-03-17T04:00:00.000Z'], // EDT (after 14 Mar)
    ]);
  });

  it('an all-day event follows the LOCATION zone', () => {
    const la = parseIcs(fixture('all-day.ics'), {
      timeZone: 'America/Los_Angeles',
      ...win('2027-03-01T00:00:00Z', '2027-03-31T00:00:00Z'),
    });
    expect(la.events.find((e) => e.uid === 'closed-weekly@test')!.start).toBe(
      '2027-03-02T08:00:00.000Z',
    ); // 00:00 PST
  });
});

describe('parseIcs — DST', () => {
  const spring = parseIcs(fixture('dst.ics'), {
    timeZone: NY,
    ...win('2027-03-01T00:00:00Z', '2027-04-01T00:00:00Z'),
  });

  it('keeps a weekly 6 pm event at 6 pm local across spring-forward', () => {
    const sundays = spring.events.filter((e) => e.uid === 'spring@test').map((e) => e.start);
    expect(sundays).toEqual([
      '2027-03-07T23:00:00.000Z', // 6 pm EST
      '2027-03-14T22:00:00.000Z', // 6 pm EDT — one hour earlier in UTC
      '2027-03-21T22:00:00.000Z',
    ]);
  });

  it('keeps a weekly 6 pm event at 6 pm local across fall-back', () => {
    const r = parseIcs(fixture('dst.ics'), {
      timeZone: NY,
      ...win('2027-10-25T00:00:00Z', '2027-11-30T00:00:00Z'),
    });
    expect(r.events.filter((e) => e.uid === 'fall@test').map((e) => e.start)).toEqual([
      '2027-10-31T22:00:00.000Z', // 6 pm EDT
      '2027-11-07T23:00:00.000Z', // 6 pm EST — one hour later in UTC
      '2027-11-14T23:00:00.000Z',
    ]);
  });

  it("measures an event's length in real time when it spans the spring-forward gap", () => {
    const e = spring.events.find((x) => x.uid === 'late-night@test')!;
    expect(e.start).toBe('2027-03-14T06:00:00.000Z'); // 01:00 EST
    expect(e.end).toBe('2027-03-14T08:00:00.000Z'); // 04:00 EDT — only two real hours
  });
});

describe('parseIcs — floating times and unknown zones', () => {
  const r = parseIcs(fixture('floating.ics'), {
    timeZone: 'America/Chicago',
    ...win('2027-03-01T00:00:00Z', '2027-03-31T00:00:00Z'),
  });

  it('reads floating times in the location zone', () => {
    const e = r.events.find((x) => x.uid === 'floating@test')!;
    expect(e.start).toBe('2027-03-03T23:00:00.000Z'); // 17:00 CST
    expect(e.end).toBe('2027-03-04T00:00:00.000Z');
  });

  it('falls back to the location zone for an unrecognised TZID, with a warning', () => {
    const e = r.events.find((x) => x.uid === 'unknown-tz@test')!;
    expect(e.start).toBe('2027-03-04T23:00:00.000Z');
    expect(r.warnings.some((w) => w.includes('Rink Standard Time'))).toBe(true);
  });

  it('reads the same floating feed differently in another location zone', () => {
    const la = parseIcs(fixture('floating.ics'), {
      timeZone: 'America/Los_Angeles',
      ...win('2027-03-01T00:00:00Z', '2027-03-31T00:00:00Z'),
    });
    expect(la.events.find((x) => x.uid === 'floating@test')!.start).toBe(
      '2027-03-04T01:00:00.000Z',
    ); // 17:00 PST
  });
});

describe('parseIcs — malformed and odd input', () => {
  const opts = { timeZone: NY, ...win('2027-03-01T00:00:00Z', '2027-03-31T00:00:00Z') };

  it('rejects text that is not iCalendar', () => {
    expect(() => parseIcs(fixture('malformed.ics'), opts)).toThrowError(ImportReadError);
    try {
      parseIcs(fixture('malformed.ics'), opts);
    } catch (e) {
      expect((e as ImportReadError).code).toBe('malformed');
    }
  });

  it('rejects a truncated feed (no END:VCALENDAR)', () => {
    expect(() => parseIcs(fixture('truncated.ics'), opts)).toThrowError(/could not be read/);
  });

  it('rejects an empty string and a bad location time zone', () => {
    expect(() => parseIcs('', opts)).toThrowError(ImportReadError);
    expect(() =>
      parseIcs(fixture('single.ics'), { ...opts, timeZone: 'Mars/Olympus' }),
    ).toThrowError(/time zone/);
  });

  it('skips events with no UID, no start, or no length, and cleans titles', () => {
    const r = parseIcs(fixture('quirks.ics'), opts);
    expect(r.skippedCounts).toEqual({ missing_uid: 1, missing_start: 1, non_positive_duration: 1 });
    expect(r.events).toHaveLength(1);
    expect(r.events[0]!.title).toBe('Padded title');
    expect(r.events[0]!.place).toBe('');
  });

  it('titles an event with no SUMMARY "Imported booking", and skips one longer than 24 hours', () => {
    const r = parseIcs(
      [
        'BEGIN:VCALENDAR',
        'VERSION:2.0',
        'BEGIN:VEVENT',
        'UID:nosummary@test',
        'DTSTART:20270303T170000Z',
        'DTEND:20270303T180000Z',
        'END:VEVENT',
        'BEGIN:VEVENT',
        'UID:long@test',
        'DTSTART:20270304T170000Z',
        'DTEND:20270305T170001Z',
        'SUMMARY:Too long',
        'END:VEVENT',
        'BEGIN:VEVENT',
        'UID:exactly24@test',
        'DTSTART:20270306T170000Z',
        'DTEND:20270307T170000Z',
        'SUMMARY:A day',
        'END:VEVENT',
        'END:VCALENDAR',
      ].join('\r\n'),
      opts,
    );
    expect(r.events.map((e) => [e.uid, e.title])).toEqual([
      ['nosummary@test', 'Imported booking'],
      ['exactly24@test', 'A day'],
    ]);
    expect(r.skippedCounts.too_long).toBe(1);
  });

  it('accepts a feed with no events', () => {
    const r = parseIcs('BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n', opts);
    expect(r.events).toEqual([]);
    expect(r.complete).toBe(true);
  });
});

describe('parseIcs — safety limits', () => {
  const opts = { timeZone: NY, ...win('2027-03-01T00:00:00Z', '2027-03-31T00:00:00Z') };

  it('caps the number of events and reports the parse as incomplete', () => {
    const r = parseIcs(fixture('single.ics'), { ...opts, maxEvents: 2 });
    expect(r.events).toHaveLength(2);
    expect(r.complete).toBe(false);
  });

  it('stops a runaway RRULE (FREQ=SECONDLY) instead of looping, and reports it incomplete', () => {
    const ics = [
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'BEGIN:VEVENT',
      'UID:dense@test',
      'DTSTART:20100101T000000Z',
      'DTEND:20100101T000001Z',
      'RRULE:FREQ=SECONDLY',
      'SUMMARY:Dense',
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n');
    const t0 = Date.now();
    const r = parseIcs(ics, opts);
    expect(Date.now() - t0).toBeLessThan(10_000);
    expect(r.complete).toBe(false);
    expect(r.warnings.some((w) => w.includes('repeats too densely'))).toBe(true);
    expect(r.events.length).toBeLessThanOrEqual(IMPORT_LIMITS.maxEvents);
  });

  it('collapses control characters and length-caps text', () => {
    const long = 'A'.repeat(1000);
    const ics = [
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'BEGIN:VEVENT',
      'UID:text@test',
      'DTSTART:20270303T170000Z',
      'DTEND:20270303T180000Z',
      `SUMMARY:Tab\there ${long}`,
      `LOCATION:${long}`,
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n');
    const e = parseIcs(ics, opts).events[0]!;
    expect(e.title.length).toBe(IMPORT_LIMITS.maxTitleChars);
    expect(e.title.startsWith('Tab here ')).toBe(true);
    expect(e.place!.length).toBe(IMPORT_LIMITS.maxPlaceChars);
  });
});

describe('parseIcs — hostile and malformed feeds (security review)', () => {
  const opts = { timeZone: NY, ...win('2027-03-01T00:00:00Z', '2027-03-31T00:00:00Z') };
  const cal = (...vevents: string[]) =>
    ['BEGIN:VCALENDAR', 'VERSION:2.0', ...vevents, 'END:VCALENDAR'].join('\r\n');
  const ve = (...lines: string[]) => ['BEGIN:VEVENT', ...lines, 'END:VEVENT'].join('\r\n');

  it('one event with a malformed DTSTART does not fail the feed, and its UID is reported as unreadable', () => {
    const r = parseIcs(
      cal(
        ve(
          'UID:bad-start@test',
          'DTSTART:2027ZZ01T100000',
          'DTEND:20270303T110000Z',
          'SUMMARY:Broken',
        ),
        ve(
          'UID:bad-dur@test',
          'DTSTART:20270303T100000Z',
          'DURATION:PT-banana',
          'SUMMARY:Broken 2',
        ),
        ve('UID:good@test', 'DTSTART:20270303T120000Z', 'DTEND:20270303T130000Z', 'SUMMARY:Fine'),
      ),
      opts,
    );
    expect(r.events.map((e) => e.uid)).toEqual(['good@test']);
    expect(r.unreadableUids.sort()).toEqual(['bad-dur@test', 'bad-start@test']);
    expect(r.complete).toBe(true);
  });

  it("reports events with no start as unreadable (present in the feed, so not 'removed')", () => {
    const r = parseIcs(cal(ve('UID:nostart@test', 'SUMMARY:x')), opts);
    expect(r.unreadableUids).toEqual(['nostart@test']);
  });

  describe('the unreadable-UID cap', () => {
    const good = ve(
      'UID:good@test',
      'DTSTART:20270303T120000Z',
      'DTEND:20270303T130000Z',
      'SUMMARY:Fine',
    );
    const unreadable = (n: number) =>
      Array.from({ length: n }, (_, i) => ve(`UID:broken-${i}@test`, 'SUMMARY:No start'));

    it(`reports up to ${MAX_UNREADABLE_UIDS} unreadable UIDs and still calls the read complete`, () => {
      const r = parseIcs(cal(good, ...unreadable(MAX_UNREADABLE_UIDS)), opts);
      expect(r.unreadableUids).toHaveLength(MAX_UNREADABLE_UIDS);
      expect(r.complete).toBe(true);
      expect(r.events.map((e) => e.uid)).toEqual(['good@test']);
    });

    it('calls the read incomplete once one more cannot be reported, so the sync removes nothing', () => {
      // Unreported, broken-500 would be "absent from the feed" to the sync, and
      // its booking would be cancelled although the event is still there.
      const r = parseIcs(cal(good, ...unreadable(MAX_UNREADABLE_UIDS + 1)), opts);
      expect(r.unreadableUids).toHaveLength(MAX_UNREADABLE_UIDS);
      expect(r.unreadableUids).not.toContain(`broken-${MAX_UNREADABLE_UIDS}@test`);
      expect(r.skippedCounts.missing_start).toBe(MAX_UNREADABLE_UIDS + 1);
      expect(r.complete).toBe(false);
      expect(r.warnings[0]).toBe(
        `More than ${MAX_UNREADABLE_UIDS} events in the feed could not be read, so the feed was treated as read in part.`,
      );
      // The readable event is still imported.
      expect(r.events.map((e) => e.uid)).toEqual(['good@test']);
    });
  });

  it('does not report cancelled events as unreadable: they SHOULD be removed', () => {
    const r = parseIcs(
      cal(
        ve('UID:c@test', 'DTSTART:20270303T120000Z', 'DTEND:20270303T130000Z', 'STATUS:CANCELLED'),
      ),
      opts,
    );
    expect(r.unreadableUids).toEqual([]);
    expect(r.skippedCounts.cancelled).toBe(1);
  });

  it('refuses an event carrying hundreds of thousands of EXDATEs quickly, as too complex', () => {
    const exdates = Array.from(
      { length: 250_000 },
      (_, i) =>
        `EXDATE:2027${String((i % 12) + 1).padStart(2, '0')}${String((i % 28) + 1).padStart(2, '0')}T100000Z`,
    );
    // (joined, not spread: 250k arguments would overflow the call stack)
    const ics = [
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'BEGIN:VEVENT',
      'UID:ex@test',
      'DTSTART:20270301T100000Z',
      'DTEND:20270301T110000Z',
      'RRULE:FREQ=DAILY;COUNT=10',
      exdates.join('\r\n'),
      'SUMMARY:Flood',
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n');
    const t0 = Date.now();
    const r = parseIcs(ics, opts);
    expect(Date.now() - t0).toBeLessThan(10_000);
    expect(r.events).toEqual([]);
    expect(r.skippedCounts.too_complex).toBe(1);
    expect(r.unreadableUids).toEqual(['ex@test']);
  });

  it('stops after the VEVENT cap and says the parse is incomplete', () => {
    const many = Array.from({ length: IMPORT_LIMITS.maxVevents + 5 }, (_, i) =>
      ve(`UID:e${i}@test`, 'DTSTART:20270303T120000Z', 'DTEND:20270303T130000Z', 'SUMMARY:x'),
    );
    const r = parseIcs(cal(...many), { ...opts, maxEvents: 10 });
    expect(r.complete).toBe(false);
    expect(r.itemCount).toBe(IMPORT_LIMITS.maxVevents + 5);
    expect(r.warnings.some((w) => w.includes('only the first'))).toBe(true);
  }, 60_000);

  it('honours a parse deadline and reports the parse incomplete', () => {
    const many = Array.from({ length: 50 }, (_, i) =>
      ve(`UID:d${i}@test`, 'DTSTART:20270303T120000Z', 'DTEND:20270303T130000Z', 'SUMMARY:x'),
    );
    const r = parseIcs(cal(...many), { ...opts, maxParseMs: -1 });
    expect(r.complete).toBe(false);
    expect(r.events).toEqual([]);
    expect(r.warnings.some((w) => w.includes('took too long'))).toBe(true);
  });

  it('never cuts through a surrogate pair: an emoji straddling the cap leaves well-formed text', () => {
    for (const offset of [0, 1]) {
      const title = 'x'.repeat(IMPORT_LIMITS.maxTitleChars - 1 - offset) + '😀😀😀';
      const e = parseIcs(
        cal(
          ve(
            'UID:emoji@test',
            'DTSTART:20270303T120000Z',
            'DTEND:20270303T130000Z',
            `SUMMARY:${title}`,
          ),
        ),
        opts,
      ).events[0]!;
      expect(e.title).toBe(e.title.toWellFormed());
      expect(JSON.parse(JSON.stringify(e.title))).toBe(e.title);
      expect(Array.from(e.title).length).toBeLessThanOrEqual(IMPORT_LIMITS.maxTitleChars);
    }
  });

  it('replaces a lone surrogate arriving in the feed instead of passing it on', () => {
    const e = parseIcs(
      cal(
        ve(
          'UID:lone@test',
          'DTSTART:20270303T120000Z',
          'DTEND:20270303T130000Z',
          'SUMMARY:bad\ud83dtext',
        ),
      ),
      opts,
    ).events[0]!;
    expect(e.title).toBe(e.title.toWellFormed());
  });

  it('keeps ZWJ emoji sequences but strips bidi overrides, zero-width spaces and the BOM', () => {
    const family = '👨\u200d👩\u200d👧';
    const e = parseIcs(
      cal(
        ve(
          'UID:bidi@test',
          'DTSTART:20270303T120000Z',
          'DTEND:20270303T130000Z',
          `SUMMARY:\u202eevil\u202c a\u200bb \ufeffc ${family}`,
        ),
      ),
      opts,
    ).events[0]!;
    expect(e.title).toBe(`evil ab c ${family}`);
  });

  it('an event in a zone name containing odd characters cannot break the warning text', () => {
    const r = parseIcs(
      cal(
        ve(
          'UID:tz@test',
          'DTSTART;TZID=Evil\u202e\u0000Zone:20270303T120000',
          'DTEND;TZID=Evil\u202e\u0000Zone:20270303T130000',
          'SUMMARY:x',
        ),
      ),
      opts,
    );
    expect(r.warnings.join(' ')).not.toMatch(/[\u0000-\u001f\u202e]/);
  });
});
