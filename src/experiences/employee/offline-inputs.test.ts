// The form readers shared by the Server Actions and the offline sync (Phase 14): a log entry, a
// headcount and a problem report are read the same way whether typed now or sent from the
// phone's queue later.
import { describe, expect, it, vi } from 'vitest';

// The readers use the plain helpers of the admin actions, which sit next to session code.
vi.mock('server-only', () => ({}));
vi.mock('@/lib/auth', () => ({}));

import { BAD_ID } from '@/experiences/admin/actions/helpers';
import { CORRECTION_NEEDS_CONNECTION, logEntryFromForm } from './log-input';
import { CHOOSE_WHERE, headcountFromForm } from './headcount-input';
import { problemFromForm } from './problem-input';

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
