// Architecture guard (slice 5e, Phase 8): the cookie-less anon client is for the shared kiosk and
// the public schedule views only. Only src/app/kiosk/**, the kiosk service and the public schedule
// service (and, since 20261227000100, the staff shift feed service; since 20261228000100, the RinkReports pass swap) may import it, nothing may reach it dynamically or
// re-export it, it never touches the service-role key, and the PIN and device token are never
// written to a log, storage or a URL in the kiosk files.
import { describe, expect, it } from 'vitest';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';

const SRC = join(__dirname, '..', '..');

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) return files(full);
    return /\.(ts|tsx)$/.test(name) && !/\.test\.tsx?$/.test(name) ? [full] : [];
  });
}
const rel = (f: string) => relative(SRC, f).split('\\').join('/');
const all = files(SRC);

describe('anon client usage', () => {
  it('is imported only by the kiosk, public schedule and shift feed services and the kiosk files', () => {
    const importers = all
      .filter((f) => /@\/lib\/supabase\/anon['"]/.test(readFileSync(f, 'utf8')))
      .map(rel)
      .sort();
    const allowed = (f: string) =>
      f === 'domains/time-clock/kiosk-service.ts' ||
      f === 'domains/scheduling/public-service.ts' ||
      f === 'domains/staffing/shift-feed-service.ts' ||
      f === 'domains/rink-link/swap-service.ts' ||
      f.startsWith('app/kiosk/');
    expect(importers.filter((f) => !allowed(f))).toEqual([]);
    expect(importers).toContain('domains/scheduling/public-service.ts');
    expect(importers).toContain('domains/staffing/shift-feed-service.ts');
    expect(importers).toContain('domains/time-clock/kiosk-service.ts');
    expect(importers).toContain('domains/rink-link/swap-service.ts');
  });

  it('is not imported dynamically or re-exported', () => {
    const loose = all.filter((f) =>
      /(import\(\s*['"]@\/lib\/supabase\/anon|export\s[^;]*from\s+['"]@\/lib\/supabase\/anon)/.test(readFileSync(f, 'utf8')),
    );
    expect(loose.map(rel)).toEqual([]);
  });

  it('uses no cookies and no service-role key', () => {
    const text = readFileSync(join(SRC, 'lib/supabase/anon.ts'), 'utf8');
    expect(text).not.toMatch(/next\/headers|cookies\(|SERVICE_ROLE|supabase\/admin/);
    expect(text).toMatch(/persistSession:\s*false/);
  });

  it('keeps the PIN and the token out of logs, storage and URLs in the kiosk files', () => {
    const kiosk = all.filter((f) => rel(f).startsWith('app/kiosk/') || rel(f) === 'domains/time-clock/kiosk-service.ts');
    expect(kiosk.length).toBeGreaterThan(3);
    for (const f of kiosk) {
      const text = readFileSync(f, 'utf8').replace(/\/\/.*$/gm, '').replace(/\/\*[\s\S]*?\*\//g, '');
      expect(text, rel(f)).not.toMatch(/console\.\w+\(/);
      expect(text, rel(f)).not.toMatch(/localStorage|sessionStorage|indexedDB|document\.cookie|router\.(push|replace)|searchParams/);
    }
  });
});
