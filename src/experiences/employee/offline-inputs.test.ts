// The form readers shared by the Server Actions and the offline sync (Phase 14): a log entry, a
// headcount and a problem report are read the same way whether typed now or sent from the
// phone's queue later.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

// The readers use the plain helpers of the admin actions, which sit next to session code.
vi.mock('server-only', () => ({}));
vi.mock('@/lib/auth', () => ({}));

import { BAD_ID } from '@/experiences/admin/actions/helpers';
import { CORRECTION_NEEDS_CONNECTION, logEntryFromForm } from './log-input';
import { CHOOSE_WHERE, headcountFromForm } from './headcount-input';
import { problemFromForm } from './problem-input';
import { NOTE_NEEDED, readingInputFromForm } from './reading-input';
import { BAD_FOUND_AT, lostItemFromForm } from './lost-item-input';
import {
  READING_CORRECTION_ONLINE,
  READING_TOO_OLD,
  readingProblem,
} from '@/lib/offline/reading-check';
import { noteRequired, parseNumber, type ReadingTypeRow } from '@/domains/readings';

const LOC = '11111111-1111-4111-8111-111111111111';
const CAT = '22222222-2222-4222-8222-222222222222';
const SPACE = '33333333-3333-4333-8333-333333333333';
const POINT = '44444444-4444-4444-8444-444444444444';
const SUB = '55555555-5555-4555-8555-555555555555';
const ENTRY = '66666666-6666-4666-8666-666666666666';

function form(values: Record<string, string>): FormData {
  const f = new FormData();
  for (const [k, v] of Object.entries(values)) f.append(k, v);
  return f;
}

describe('logEntryFromForm', () => {
  const base = { category_id: CAT, body: '  Door sticks  ', client_submission_id: SUB };

  it('reads an entry and a handoff', () => {
    expect(logEntryFromForm(form(base), { locationId: LOC, allowCorrection: false })).toEqual({
      ok: true,
      value: {
        location_id: LOC,
        category_id: CAT,
        body: '  Door sticks  ',
        client_submission_id: SUB,
        space_id: null,
        is_handoff: false,
        corrects_entry_id: null,
      },
    });
    const handoff = logEntryFromForm(form({ ...base, is_handoff: 'yes', space_id: SPACE }), {
      locationId: LOC,
      allowCorrection: false,
    });
    expect(handoff.ok && handoff.value.is_handoff).toBe(true);
    expect(handoff.ok && handoff.value.space_id).toBe(SPACE);
  });

  it('takes a correction only online', () => {
    const f = form({ ...base, corrects_entry_id: ENTRY });
    const online = logEntryFromForm(f, { locationId: LOC, allowCorrection: true });
    expect(online.ok && online.value.corrects_entry_id).toBe(ENTRY);
    expect(logEntryFromForm(f, { locationId: LOC, allowCorrection: false })).toEqual({
      ok: false,
      message: CORRECTION_NEEDS_CONNECTION,
    });
  });

  it('refuses bad ids and an empty body without repeating what was typed', () => {
    expect(
      logEntryFromForm(form({ ...base, space_id: 'x' }), {
        locationId: LOC,
        allowCorrection: true,
      }),
    ).toEqual({ ok: false, message: BAD_ID });
    const empty = logEntryFromForm(form({ ...base, body: '   ' }), {
      locationId: LOC,
      allowCorrection: false,
    });
    expect(empty).toEqual({ ok: false, message: 'An entry needs 1 to 2000 characters' });
    const secret = logEntryFromForm(form({ ...base, category_id: 'Jane Doe' }), {
      locationId: LOC,
      allowCorrection: false,
    });
    expect(secret.ok).toBe(false);
    expect(JSON.stringify(secret)).not.toContain('Jane');
  });
});

describe('headcountFromForm', () => {
  const points = vi.fn(async () => ({
    ok: true as const,
    data: [{ id: POINT, space_id: SPACE }],
  }));

  it('reads a count at a space, now (online) or at the time it was counted (offline)', async () => {
    const f = form({ where: `space:${SPACE}`, count: '42', client_submission_id: SUB, note: ' ' });
    expect(
      await headcountFromForm(f, { locationId: LOC, countedAt: null, loadPoints: points }),
    ).toEqual({
      ok: true,
      value: {
        location_id: LOC,
        space_id: SPACE,
        count: 42,
        client_submission_id: SUB,
        point_id: null,
        note: null,
      },
    });
    const at = new Date(Date.now() - 60 * 60 * 1000).toISOString();
    const offline = await headcountFromForm(f, {
      locationId: LOC,
      countedAt: at,
      loadPoints: points,
    });
    expect(offline.ok && offline.value.counted_at).toBe(at);
  });

  it('takes the space of a counting point from the server', async () => {
    const f = form({ where: `point:${POINT}`, count: '3', client_submission_id: SUB });
    const r = await headcountFromForm(f, { locationId: LOC, countedAt: null, loadPoints: points });
    expect(r.ok && [r.value.space_id, r.value.point_id]).toEqual([SPACE, POINT]);
    const unknown = form({ where: `point:${CAT}`, count: '3', client_submission_id: SUB });
    expect(
      await headcountFromForm(unknown, { locationId: LOC, countedAt: null, loadPoints: points }),
    ).toEqual({ ok: false, message: BAD_ID });
  });

  it('keeps the message of a failed point lookup (the sync retries it)', async () => {
    const f = form({ where: `point:${POINT}`, count: '3', client_submission_id: SUB });
    expect(
      await headcountFromForm(f, {
        locationId: LOC,
        countedAt: null,
        loadPoints: async () => ({ ok: false, message: 'Something went wrong. Try again.' }),
      }),
    ).toEqual({ ok: false, message: 'Something went wrong. Try again.' });
  });

  it('refuses a missing place, a bad count and a count older than 7 days', async () => {
    const opts = { locationId: LOC, countedAt: null, loadPoints: points };
    expect(await headcountFromForm(form({ count: '1', client_submission_id: SUB }), opts)).toEqual({
      ok: false,
      message: CHOOSE_WHERE,
    });
    expect(
      (
        await headcountFromForm(
          form({ where: `space:${SPACE}`, count: '-1', client_submission_id: SUB }),
          opts,
        )
      ).ok,
    ).toBe(false);
    const old = new Date(Date.now() - 8 * 24 * 60 * 60 * 1000).toISOString();
    expect(
      await headcountFromForm(
        form({ where: `space:${SPACE}`, count: '1', client_submission_id: SUB }),
        {
          ...opts,
          countedAt: old,
        },
      ),
    ).toEqual({ ok: false, message: 'The count time is more than 7 days ago' });
  });
});

describe('problemFromForm', () => {
  it('reads a report, normal urgency by default', () => {
    expect(
      problemFromForm(form({ summary: 'Light out', client_submission_id: SUB, space_id: SPACE }), {
        locationId: LOC,
      }),
    ).toEqual({
      ok: true,
      value: {
        location_id: LOC,
        summary: 'Light out',
        urgency: 'normal',
        space_id: SPACE,
        asset_id: null,
        client_submission_id: SUB,
      },
    });
  });

  it('refuses a bad asset id, an empty summary and an unknown urgency', () => {
    const opts = { locationId: LOC };
    expect(
      problemFromForm(form({ summary: 'x', client_submission_id: SUB, asset_id: 'nope' }), opts),
    ).toEqual({ ok: false, message: BAD_ID });
    expect(problemFromForm(form({ summary: ' ', client_submission_id: SUB }), opts)).toEqual({
      ok: false,
      message: 'Describe the problem in 1 to 2000 characters',
    });
    expect(
      problemFromForm(form({ summary: 'x', urgency: 'now!', client_submission_id: SUB }), opts).ok,
    ).toBe(false);
  });
});

describe('readingInputFromForm', () => {
  const PH = '77777777-7777-4777-8777-777777777777';
  const NOW = Date.parse('2026-12-20T17:00:00Z'); // noon in New York
  const types = [{ id: PH, min_value: 7, max_value: 7.8, decimals: 1 }] as ReadingTypeRow[];
  const ctx = {
    timeZone: 'America/New_York',
    nowMs: NOW,
    savedAt: null as string | null,
    loadTypes: async () => ({ ok: true as const, data: types }),
  };
  // The schema and the database look at the clock too.
  beforeEach(() => void vi.useFakeTimers({ now: NOW }));
  afterEach(() => void vi.useRealTimers());
  const base = { reading_type_id: PH, value: '7,4', client_submission_id: SUB };

  it('sent now: no time, so the database uses its own', async () => {
    const r = await readingInputFromForm(form(base), ctx);
    expect(r.ok && r.value.taken_at).toBeNull();
    expect(r.ok && r.value.value).toBe(7.4);
  });

  it('kept on the phone: taken when Save was pressed, or at the time typed that day', async () => {
    const savedAt = '2026-12-20T15:30:00.000Z';
    const r = await readingInputFromForm(form(base), { ...ctx, savedAt });
    expect(r.ok && r.value.taken_at).toBe(savedAt);
    const typed = await readingInputFromForm(form({ ...base, taken_time: '10:15' }), {
      ...ctx,
      savedAt,
    });
    expect(typed.ok && Date.parse(typed.value.taken_at ?? '')).toBe(
      Date.parse('2026-12-20T15:15:00Z'),
    );
    // Saved just after midnight and sent two hours later: still the time before midnight.
    vi.setSystemTime(Date.parse('2026-12-20T07:00:00Z'));
    const night = await readingInputFromForm(form({ ...base, taken_time: '23:50' }), {
      ...ctx,
      nowMs: Date.now(),
      savedAt: '2026-12-20T05:10:00.000Z',
    });
    expect(night.ok && Date.parse(night.value.taken_at ?? '')).toBe(
      Date.parse('2026-12-20T04:50:00Z'),
    );
  });

  it('a typed time a few minutes after Save means Save, not the day before', async () => {
    // Saved 10:01:57 (after the clocks are compared), typed 10:02 from the clock on the wall.
    const savedAt = '2026-12-20T15:01:57.000Z';
    const taken = async (taken_time: string, saved = savedAt) => {
      const r = await readingInputFromForm(form({ ...base, taken_time }), {
        ...ctx,
        savedAt: saved,
      });
      return r.ok ? r.value.taken_at : r.message;
    };
    expect(await taken('10:02')).toBe(savedAt);
    expect(await taken('10:11')).toBe(savedAt);
    expect(await taken('10:12')).toBe('The reading time is more than 4 hours ago.');
    // Just before midnight, with a wall clock that is already past it.
    vi.setSystemTime(Date.parse('2026-12-20T05:30:00Z'));
    const r = await readingInputFromForm(form({ ...base, taken_time: '00:03' }), {
      ...ctx,
      nowMs: Date.now(),
      savedAt: '2026-12-20T04:58:00.000Z',
    });
    expect(r.ok && r.value.taken_at).toBe('2026-12-20T04:58:00.000Z');
  });

  it('is never dated later than now, and an old one is refused, not made newer', async () => {
    const ahead = await readingInputFromForm(form(base), {
      ...ctx,
      savedAt: '2026-12-20T17:09:00.000Z',
    });
    expect(ahead.ok && ahead.value.taken_at).toBe(new Date(NOW - 5000).toISOString());
    const old = await readingInputFromForm(form(base), {
      ...ctx,
      savedAt: '2026-12-19T17:00:00.000Z',
    });
    expect(old).toEqual({ ok: false, message: 'The reading time is more than 4 hours ago.' });
  });

  it('needs a note out of range, a type in use, and a connection for a correction', async () => {
    const out = form({ ...base, value: '8.1' });
    expect(await readingInputFromForm(out, ctx)).toEqual({ ok: false, message: NOTE_NEEDED });
    const other = form({ ...base, reading_type_id: SPACE });
    expect((await readingInputFromForm(other, ctx)).ok).toBe(false);
    const fix = form({ ...base, corrects_reading_id: ENTRY });
    expect((await readingInputFromForm(fix, ctx)).ok).toBe(true);
    expect(
      await readingInputFromForm(fix, { ...ctx, savedAt: '2026-12-20T16:00:00.000Z' }),
    ).toEqual({ ok: false, message: READING_CORRECTION_ONLINE });
  });

  it('a failed lookup keeps its own message, so it is tried again', async () => {
    expect(
      await readingInputFromForm(form(base), {
        ...ctx,
        loadTypes: async () => ({ ok: false as const, message: 'x' }),
      }),
    ).toEqual({ ok: false, message: 'x' });
  });

  it('the phone asks for a note exactly when the server would', () => {
    const clock = { nowMs: NOW, timeZone: 'America/New_York' };
    const ranges = {
      a: { min: 7, max: 7.8, decimals: 1 },
      b: { min: null, max: 0.4, decimals: 2 },
      c: { min: -5, max: null, decimals: 0 },
      d: { min: null, max: null, decimals: 0 },
    };
    const typed = ['7', '6.95', '6.94', '7.84', '7,85', '0.404', '0.405', '-5.4', '-5.5', '99'];
    for (const [id, range] of Object.entries(ranges)) {
      for (const value of typed) {
        const f = { reading_type_id: id, value } as Record<string, string>;
        const phone = readingProblem((n) => f[n] ?? '', ranges, clock) !== null;
        expect(phone, `${id} ${value}`).toBe(noteRequired(parseNumber(value) as number, range));
        f.action_note = 'Added chlorine';
        expect(readingProblem((n) => f[n] ?? '', ranges, clock)).toBeNull();
      }
    }
    for (const bad of [{ value: '7' }, { reading_type_id: 'a', value: 'x' }] as Record<
      string,
      string
    >[]) {
      expect(readingProblem((n) => bad[n] ?? '', ranges, clock)).not.toBeNull();
    }
    expect(readingProblem((n) => (n === 'reading_type_id' ? 'toString' : '7'), ranges, clock)).toBe(
      READING_CORRECTION_ONLINE,
    );
  });

  it('the phone refuses a typed time the server would refuse, on the location clock', () => {
    const ranges = { a: { min: null, max: null, decimals: 0 } };
    // Noon in New York; ten past midnight there for the second one.
    const at = (taken_time: string, nowMs = NOW) => {
      const f: Record<string, string> = { reading_type_id: 'a', value: '7', taken_time };
      return readingProblem((n) => f[n] ?? '', ranges, { nowMs, timeZone: 'America/New_York' });
    };
    const midnight = Date.parse('2026-12-20T05:10:00Z');
    expect(['', '12:00', '08:01', '12:10'].map((t) => at(t))).toEqual([null, null, null, null]);
    expect(['08:00', '12:11'].map((t) => at(t))).toEqual([READING_TOO_OLD, READING_TOO_OLD]);
    expect([at('23:50', midnight), at('19:00', midnight)]).toEqual([null, READING_TOO_OLD]);
  });
});

describe('lostItemFromForm', () => {
  const place = { locationId: LOC, timeZone: 'America/New_York', savedAt: null };
  const base = { category: 'keys', description: 'Red ring', client_submission_id: SUB };

  it('found now, when it was saved on the phone, or at the time typed', () => {
    const at = (f: Record<string, string>, savedAt: string | null) => {
      const r = lostItemFromForm(form({ ...base, ...f }), { ...place, savedAt });
      return r.ok ? r.value.found_at : r.message;
    };
    const saved = '2026-12-20T15:30:00.000Z';
    expect(at({}, null)).toBeNull();
    expect(at({}, saved)).toBe(saved);
    expect(Date.parse(String(at({ found_at: '2026-12-19T10:00' }, saved)))).toBe(
      Date.parse('2026-12-19T15:00:00Z'),
    );
    expect(at({ found_at: '2026-12-20T10:33' }, saved)).toBe(saved);
    expect(at({ found_at: 'yesterday' }, saved)).toBe(BAD_FOUND_AT);
  });

  it('refuses a missing kind or a made-up space', () => {
    expect(lostItemFromForm(form({ ...base, category: '' }), place).ok).toBe(false);
    expect(lostItemFromForm(form({ ...base, space_id: 'x' }), place)).toEqual({
      ok: false,
      message: BAD_ID,
    });
  });
});
