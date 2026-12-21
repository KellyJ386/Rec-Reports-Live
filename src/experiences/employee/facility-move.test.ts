import { describe, expect, it } from 'vitest';
import { buildMoveUpdate, moveRefusal, parseMove } from './facility-move';

const BOOKING = '11111111-1111-4111-8111-111111111111';
const SPACE = '22222222-2222-4222-8222-222222222222';
const good = {
  booking_id: BOOKING,
  space_id: SPACE,
  start_at: '2026-12-11T23:00:00.000Z',
  end_at: '2026-12-12T00:15:00.000Z',
};

describe('parseMove', () => {
  it('takes the four values a drop sends', () => {
    expect(parseMove(good)).toEqual({ ok: true, value: good });
    expect(parseMove({ ...good, start_at: '2026-12-11T23:00:00Z' }).ok).toBe(true);
  });
  it('refuses anything else', () => {
    expect(parseMove(null).ok).toBe(false);
    expect(parseMove({ ...good, booking_id: 'nope' }).ok).toBe(false);
    expect(parseMove({ ...good, space_id: undefined }).ok).toBe(false);
    expect(parseMove({ ...good, start_at: 'tomorrow' }).ok).toBe(false);
    // A local time without a zone, or with an offset, is not what the browser sends.
    expect(parseMove({ ...good, start_at: '2026-12-11T18:00' }).ok).toBe(false);
    expect(parseMove({ ...good, start_at: '2026-12-11T18:00:00-05:00' }).ok).toBe(false);
    // No extra keys: a title, a contact or an override cannot ride along.
    expect(parseMove({ ...good, override: true }).ok).toBe(false);
    expect(parseMove({ ...good, title: 'x' }).ok).toBe(false);
    expect(parseMove({ ...good, contact_name: 'x' }).ok).toBe(false);
  });
});

describe('moveRefusal', () => {
  const now = Date.parse('2026-12-11T12:00:00.000Z');
  it('lets a confirmed booking that has not ended move', () => {
    expect(
      moveRefusal({ status: 'confirmed', end_at: good.end_at, source: 'native' }, now),
    ).toBeNull();
  });
  it('refuses an imported booking (changed in the other system)', () => {
    expect(
      moveRefusal({ status: 'confirmed', end_at: good.end_at, source: 'imported' }, now),
    ).toMatch(/outside schedule/);
    expect(
      moveRefusal({ status: 'confirmed', end_at: good.end_at, source: 'native' }, now),
    ).toBeNull();
  });
  it('refuses a cancelled or ended booking', () => {
    expect(
      moveRefusal({ status: 'cancelled', end_at: good.end_at, source: 'native' }, now),
    ).toMatch(/cancelled/);
    expect(
      moveRefusal(
        { status: 'confirmed', end_at: '2026-12-11T11:00:00.000Z', source: 'native' },
        now,
      ),
    ).toMatch(/ended/);
  });
});

describe('buildMoveUpdate', () => {
  const booking = { id: BOOKING, title: 'Practice', setup_minutes: 15, cleanup_minutes: 10 };
  const contact = { contact_name: 'A coach', contact_note: null };
  it('keeps the title, buffers and contact and never overrides', () => {
    const out = buildMoveUpdate(booking, contact, good);
    expect(out).toEqual({
      ok: true,
      value: {
        booking_id: BOOKING,
        space_id: SPACE,
        title: 'Practice',
        start_at: good.start_at,
        end_at: good.end_at,
        setup_minutes: 15,
        cleanup_minutes: 10,
        contact_name: 'A coach',
        contact_note: null,
        override: false,
      },
    });
  });
  it('refuses an end before the start and more than 24 hours', () => {
    expect(buildMoveUpdate(booking, contact, { ...good, end_at: good.start_at }).ok).toBe(false);
    expect(
      buildMoveUpdate(booking, contact, { ...good, end_at: '2026-12-13T00:00:00.000Z' }).ok,
    ).toBe(false);
  });
  it('refuses a drop for another booking', () => {
    expect(buildMoveUpdate({ ...booking, id: SPACE }, contact, good).ok).toBe(false);
  });
});
