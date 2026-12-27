import { beforeEach, describe, expect, it, vi } from 'vitest';

const rpc = vi.fn();
vi.mock('server-only', () => ({}));
vi.mock('@/lib/supabase/anon', () => ({ createAnonClient: () => ({ rpc }) }));

const { GET } = await import('./route');

const TOKEN = 'S'.repeat(43);
const answer = {
  generated_at: '2026-12-27T03:00:00+00:00',
  truncated: false,
  shifts: [
    {
      uid: 'a'.repeat(64),
      position: 'Lifeguard',
      area: null,
      location: 'North Pool',
      start_at: '2027-01-05T14:00:00+00:00',
      end_at: '2027-01-05T18:00:00+00:00',
    },
  ],
};
const call = (file: string) =>
  GET(new Request(`https://x.example/feeds/shifts/${file}`), { params: Promise.resolve({ file }) });

describe('GET /feeds/shifts/<token>.ics', () => {
  beforeEach(() => rpc.mockReset());

  it('serves the feed for a good token, for this reader only', async () => {
    rpc.mockResolvedValue({ data: answer, error: null, status: 200 });
    const r = await call(`${TOKEN}.ics`);
    expect(r.status).toBe(200);
    expect(rpc).toHaveBeenCalledWith('staff_shift_feed', { p_token: TOKEN });
    expect(r.headers.get('content-type')).toContain('text/calendar');
    expect(r.headers.get('cache-control')).toContain('private');
    expect(r.headers.get('referrer-policy')).toBe('no-referrer');
    expect(await r.text()).toContain('SUMMARY:Shift: Lifeguard');
  });
  it('answers 404 without asking the database for a bad name', async () => {
    expect((await call(TOKEN)).status).toBe(404);
    expect((await call('short.ics')).status).toBe(404);
    expect(rpc).not.toHaveBeenCalled();
  });
  it('answers the same 404 for a token that does not work', async () => {
    rpc.mockResolvedValue({ data: null, error: null, status: 200 });
    expect((await call(`${TOKEN}.ics`)).status).toBe(404);
  });
  it('says slow down on PT429 and unavailable on another failure', async () => {
    rpc.mockResolvedValue({ data: null, error: { code: 'PT429' }, status: 429 });
    expect((await call(`${TOKEN}.ics`)).status).toBe(429);
    rpc.mockResolvedValue({ data: null, error: { code: 'XX000' }, status: 500 });
    expect((await call(`${TOKEN}.ics`)).status).toBe(503);
  });
  it('never passes on an answer of another shape', async () => {
    rpc.mockResolvedValue({ data: { shifts: 'x' }, error: null, status: 200 });
    expect((await call(`${TOKEN}.ics`)).status).toBe(503);
  });
});
