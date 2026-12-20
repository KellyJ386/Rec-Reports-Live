import { beforeEach, describe, expect, it, vi } from 'vitest';

const getPublicSchedule = vi.fn();
vi.mock('@/domains/scheduling', async () => {
  const links = await import('@/domains/scheduling/public-links');
  const ics = await import('@/domains/scheduling/ics');
  return { ...links, ...ics, getPublicSchedule: (...a: unknown[]) => getPublicSchedule(...a) };
});

const { GET } = await import('./route');

const TOKEN = 'T'.repeat(43);
const SPACE = '22222222-2222-4222-8222-222222222222';
const answer = {
  location: 'A1 Arena',
  time_zone: 'America/New_York',
  kind: 'feed',
  from: '2026-12-13T05:00:00+00:00',
  to: '2027-03-20T04:00:00+00:00',
  generated_at: '2026-12-20T21:47:08+00:00',
  truncated: false,
  spaces: [],
  bookings: [
    {
      uid: 'a'.repeat(64),
      space_key: null,
      space: 'Gym',
      start_at: '2026-12-21T23:00:00+00:00',
      end_at: '2026-12-22T00:00:00+00:00',
      title: 'Booked',
    },
  ],
};

function call(path: string) {
  const file = decodeURIComponent(path.split('/feeds/')[1]?.split('?')[0] ?? '');
  return GET(new Request(`https://x.example${path}`), { params: Promise.resolve({ file }) });
}

describe('GET /feeds/<token>.ics', () => {
  beforeEach(() => getPublicSchedule.mockReset());

  it('serves the feed for a good token', async () => {
    getPublicSchedule.mockResolvedValue({ status: 'ok', data: answer });
    const r = await call(`/feeds/${TOKEN}.ics`);
    expect(r.status).toBe(200);
    expect(getPublicSchedule).toHaveBeenCalledWith(TOKEN, 'feed', null);
    const body = await r.text();
    expect(body).toContain('BEGIN:VEVENT');
    expect(body).toContain('SUMMARY:Booked');
  });
  it('passes a space filter', async () => {
    getPublicSchedule.mockResolvedValue({ status: 'ok', data: answer });
    await call(`/feeds/${TOKEN}.ics?space=${SPACE}`);
    expect(getPublicSchedule).toHaveBeenCalledWith(TOKEN, 'feed', SPACE);
  });
  it('answers 404 without asking the database for a bad name or space', async () => {
    expect((await call(`/feeds/${TOKEN}`)).status).toBe(404);
    expect((await call(`/feeds/short.ics`)).status).toBe(404);
    expect((await call(`/feeds/${TOKEN}.ics?space=nope`)).status).toBe(404);
    expect(getPublicSchedule).not.toHaveBeenCalled();
  });
  it('answers 404 for a token that does not work, 429 when slowed down, 503 on an error', async () => {
    getPublicSchedule.mockResolvedValueOnce({ status: 'not_found' });
    expect((await call(`/feeds/${TOKEN}.ics`)).status).toBe(404);
    getPublicSchedule.mockResolvedValueOnce({ status: 'slow_down' });
    expect((await call(`/feeds/${TOKEN}.ics`)).status).toBe(429);
    getPublicSchedule.mockResolvedValueOnce({ status: 'error' });
    expect((await call(`/feeds/${TOKEN}.ics`)).status).toBe(503);
  });
});
