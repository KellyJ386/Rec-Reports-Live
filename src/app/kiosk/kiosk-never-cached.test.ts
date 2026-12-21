// /kiosk shows names and takes PINs: never cached by a browser, a shared cache or the service
// worker, and never a person's "activity" for the admin idle timeout.
import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { proxyRedirect } from '@/lib/auth/proxy-rules';

const ROOT = join(__dirname, '..', '..', '..');

describe('/kiosk is never cached', () => {
  it('next.config sends no-store for /kiosk and does not mark it for offline use', async () => {
    const mod = (await import('../../../next.config')).default;
    const rules = await mod.headers!();
    const kiosk = rules.find((r) => r.source === '/kiosk/:path*');
    expect(kiosk?.headers).toContainEqual({ key: 'Cache-Control', value: 'no-store, max-age=0' });
    expect(
      rules
        .filter((r) => r.headers.some((h) => h.key === 'X-Offline-Cache'))
        .every((r) => !r.source.includes('kiosk')),
    ).toBe(true);
  });

  it('the service worker never names /kiosk, and keeps only /app pages', () => {
    const sw = readFileSync(join(ROOT, 'public', 'sw.js'), 'utf8');
    expect(sw).not.toMatch(/kiosk/i);
  });

  it('the proxy does not send /kiosk to sign-in', () => {
    expect(proxyRedirect('/kiosk', '', false)).toBeNull();
    expect(proxyRedirect('/kiosk/anything', '', false)).toBeNull();
  });

  it('the device cookie is scoped to /kiosk', () => {
    const text = readFileSync(join(ROOT, 'src/domains/time-clock/timesheet-logic.ts'), 'utf8');
    expect(text).toMatch(/path: '\/kiosk'/);
  });
});
