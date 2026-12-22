// Review fix L1: the public views never reach the session refresh, the idle check or the
// admin-tier lookup, so they neither read nor write an auth or activity cookie.
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { NextRequest, NextResponse } from 'next/server';

const updateSession = vi.fn();
const loadAdminTier = vi.fn();
vi.mock('@/lib/supabase/proxy', () => ({
  updateSession: (...a: unknown[]) => updateSession(...a),
}));
vi.mock('@/lib/auth/admin-tier-loader', () => ({
  loadAdminTier: (...a: unknown[]) => loadAdminTier(...a),
}));
vi.mock('@/lib/env', () => ({ getSessionSecret: () => 's'.repeat(32) }));

const { proxy } = await import('./proxy');

const TOKEN = 'T'.repeat(43);
// A signed-in admin's browser with a long-stale activity stamp: anything that looked would sign out.
function request(path: string) {
  return new NextRequest(`https://rec.example${path}`, {
    headers: { cookie: 'sb-x-auth-token=abc; rr_activity=1.stale' },
  });
}

beforeEach(() => {
  updateSession.mockReset();
  loadAdminTier.mockReset();
  const signOut = vi.fn();
  updateSession.mockImplementation(async () => ({
    userId: '11111111-1111-4111-8111-111111111111',
    signedIn: true,
    supabase: { auth: { signOut } },
    response: NextResponse.next(),
  }));
  loadAdminTier.mockResolvedValue(true);
});

describe('proxy and the public views', () => {
  for (const path of [
    `/board/${TOKEN}`,
    `/p/schedule/${TOKEN}`,
    `/feeds/${TOKEN}.ics`,
    `/feeds/${TOKEN}.ics?space=22222222-2222-4222-8222-222222222222`,
  ]) {
    it(`${path.split('/')[1]}: no session work, no cookies, no redirect`, async () => {
      const r = await proxy(request(path));
      expect(updateSession).not.toHaveBeenCalled();
      expect(loadAdminTier).not.toHaveBeenCalled();
      expect(r.status).toBe(200);
      expect(r.headers.get('location')).toBeNull();
      expect(r.headers.get('set-cookie')).toBeNull();
    });
  }

  it('twin: an /app page of the same idle admin is signed out to /sign-in', async () => {
    const r = await proxy(request('/app'));
    expect(updateSession).toHaveBeenCalledTimes(1);
    expect(loadAdminTier).toHaveBeenCalledTimes(1);
    expect(r.headers.get('location')).toContain('/sign-in?reason=idle');
  });

  it('a path that only looks alike still goes through the session', async () => {
    await proxy(request('/pricing'));
    await proxy(request('/boards'));
    expect(updateSession).toHaveBeenCalledTimes(2);
  });
});
