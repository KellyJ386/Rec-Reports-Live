// Accidents keep nothing on the phone (slice 5d, docs/SECURITY.md "Offline"): no draft, no
// offline queue, no cache. Injury details must never be stored on a device.
//
// This test follows every import of the accident screens (staff and admin), their form fields
// and the restricted section, through the whole source tree, and refuses any file on that path
// that touches browser storage (IndexedDB, localStorage, sessionStorage, Cache Storage, the
// service worker) or the offline modules. It also checks that the service worker and the
// X-Offline-Cache header can never keep an accident, incident or admin page.
import { describe, expect, it } from 'vitest';
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { createContext, runInContext } from 'node:vm';

const SRC = join(__dirname, '..');
const ROOT = join(SRC, '..');

// The accident screens, plus the pages that show or start one: an incident page shows an
// accident's restricted section, and /app/report starts either kind.
const ENTRY_DIRS = [
  'app/app/accidents',
  'app/app/admin/accidents',
  'app/app/incidents/[id]',
  'app/app/report',
];
// Pages inside those folders that are not about accidents and may work offline (Phase 14). They
// are not entries: they are scanned anyway if any accident file imports them (reachable() follows
// every import), and the last test below proves they never reach accident code.
const NOT_ACCIDENT_DIRS = ['app/app/report/problem'];
const ENTRY_FILES = [
  'experiences/incidents/accident-fields.tsx',
  'experiences/incidents/restricted-section.tsx',
  'experiences/employee/actions/reports.ts',
];

const FORBIDDEN: readonly [string, RegExp][] = [
  ['IndexedDB', /\bindexedDB\b|\bIDB[A-Z]\w+/],
  ['localStorage', /\blocalStorage\b/],
  ['sessionStorage', /\bsessionStorage\b/],
  ['Cache Storage', /\bcaches\s*\.|\bCacheStorage\b/],
  ['the service worker', /\bserviceWorker\b|sw\.js/],
  ['the offline modules', /@\/lib\/offline|lib\/offline\/|experiences\/offline/],
  ['a dynamic import of offline code', /import\s*\(\s*[^)]*offline/],
];

const excluded = new Set(NOT_ACCIDENT_DIRS.map((d) => join(SRC, d)));

function filesIn(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) return excluded.has(full) ? [] : filesIn(full);
    return /\.(ts|tsx)$/.test(name) && !name.endsWith('.test.ts') ? [full] : [];
  });
}

function resolveImport(from: string, spec: string): string | null {
  let base: string;
  if (spec.startsWith('@/')) base = join(SRC, spec.slice(2));
  else if (spec.startsWith('.')) base = resolve(dirname(from), spec);
  else return null; // a package
  for (const candidate of [
    base,
    `${base}.ts`,
    `${base}.tsx`,
    join(base, 'index.ts'),
    join(base, 'index.tsx'),
  ]) {
    if (existsSync(candidate) && statSync(candidate).isFile()) return candidate;
  }
  return null;
}

const IMPORT = /(?:import|export)\s+(?:type\s+)?(?:[^'";]*?\sfrom\s+)?['"]([^'"]+)['"]/g;
// import('...') and next/dynamic(() => import('...')) are followed too.
const DYNAMIC_IMPORT = /\bimport\s*\(\s*['"`]([^'"`]+)['"`]\s*\)/g;

function reachable(entries: string[]): string[] {
  const seen = new Set<string>();
  const stack = [...entries];
  while (stack.length) {
    const file = stack.pop() as string;
    if (seen.has(file)) continue;
    seen.add(file);
    const text = readFileSync(file, 'utf8');
    for (const m of [...text.matchAll(IMPORT), ...text.matchAll(DYNAMIC_IMPORT)]) {
      const target = resolveImport(file, m[1] as string);
      if (target && /\.(ts|tsx)$/.test(target) && !seen.has(target)) stack.push(target);
    }
  }
  return [...seen];
}

const entries = [
  ...ENTRY_DIRS.flatMap((d) => filesIn(join(SRC, d))),
  ...ENTRY_FILES.map((f) => join(SRC, f)),
];
const scanned = reachable(entries);

describe('accidents keep nothing on the phone', () => {
  it('scans real files', () => {
    expect(entries.length).toBeGreaterThanOrEqual(5);
    expect(scanned.length).toBeGreaterThan(entries.length);
    // The accident form's own pieces are on the path.
    for (const f of [
      'experiences/checklists/fill-form.tsx',
      'experiences/incidents/parties-editor.tsx',
      'experiences/incidents/connection-notice.tsx',
    ]) {
      expect(scanned).toContain(join(SRC, f));
    }
  });

  it('no file reachable from the accident screens touches browser storage or offline code', () => {
    const hits: string[] = [];
    for (const file of scanned) {
      const text = readFileSync(file, 'utf8');
      for (const [what, pattern] of FORBIDDEN) {
        if (pattern.test(text)) hits.push(`${relative(SRC, file).split('\\').join('/')}: ${what}`);
      }
    }
    expect(hits).toEqual([]);
  });

  it('the only folders left out of the scan exist and hold no accident file', () => {
    for (const d of NOT_ACCIDENT_DIRS) {
      const full = join(SRC, d);
      expect(existsSync(full), d).toBe(true);
      expect(
        entries.some((e) => e.startsWith(full)),
        d,
      ).toBe(false);
      const text = readdirSync(full)
        .map((n) => readFileSync(join(full, n), 'utf8'))
        .join('\n');
      expect(text, d).not.toMatch(/accident/i);
    }
  });

  it('the guard would catch storage in an accident file', () => {
    const sample = "await indexedDB.open('x'); localStorage.setItem('a', 'b'); caches.open('c')";
    const caught = FORBIDDEN.filter(([, p]) => p.test(sample)).map(([w]) => w);
    expect(caught).toEqual(['IndexedDB', 'localStorage', 'Cache Storage']);
  });

  it('the guard would catch a dynamic import of offline code, and follows dynamic imports', () => {
    for (const sample of [
      "const m = await import('@/lib/offline/store');",
      "const Form = dynamic(() => import('../offline/offline-fill-form'));",
      'const m = await import(`@/experiences/offline/queue-panel`);',
    ]) {
      const caught = FORBIDDEN.filter(([, p]) => p.test(sample)).map(([w]) => w);
      expect(caught, sample).toContain('a dynamic import of offline code');
    }
    expect(
      [..."x = import('./a'); y = import(`./b`)".matchAll(DYNAMIC_IMPORT)].map((m) => m[1]),
    ).toEqual(['./a', './b']);
  });
});

describe('the Phase 14 offline forms never reach accident code', () => {
  // The log, headcount and problem report pages queue on the phone, and so do their form readers
  // and the sync route. None of them may pull in the accident form, the restricted section or the
  // accident Server Actions, or a file under the accident screens.
  const offlineEntries = [
    'app/app/log/page.tsx',
    'app/app/headcounts/page.tsx',
    'app/app/report/problem/page.tsx',
    'app/app/readings/page.tsx',
    'app/app/lost-found/page.tsx',
    'app/app/schedule/mine/page.tsx',
    'experiences/employee/reading-input.ts',
    'experiences/employee/lost-item-input.ts',
    'lib/offline/reading-check.ts',
    'experiences/employee/log-input.ts',
    'experiences/employee/headcount-input.ts',
    'experiences/employee/problem-input.ts',
    'experiences/offline/offline-fill-form.tsx',
    'experiences/offline/queue-panel.tsx',
    'lib/offline/queue-logic.ts',
  ].map((f) => join(SRC, f));
  const reached = reachable(offlineEntries);
  const accidentFiles = [
    'experiences/incidents/accident-fields.tsx',
    'experiences/incidents/restricted-section.tsx',
    'experiences/employee/actions/reports.ts',
  ].map((f) => join(SRC, f));
  const accidentDirs = ['app/app/accidents', 'app/app/admin/accidents'].map((d) => join(SRC, d));

  it('scans real files', () => {
    for (const f of offlineEntries) expect(existsSync(f), f).toBe(true);
    expect(reached).toContain(join(SRC, 'experiences/offline/offline-fill-form.tsx'));
    expect(reached).toContain(join(SRC, 'experiences/employee/actions/log.ts'));
  });

  it('reaches no accident file', () => {
    const hits = reached.filter(
      (f) => accidentFiles.includes(f) || accidentDirs.some((d) => f.startsWith(d)),
    );
    expect(hits.map((f) => relative(SRC, f))).toEqual([]);
  });

  it('the accident screens reach none of the Phase 14 offline pages', () => {
    for (const f of offlineEntries.slice(0, 6)) expect(scanned).not.toContain(f);
  });
});

describe('the service worker never keeps an accident page', () => {
  const source = readFileSync(join(ROOT, 'public/sw.js'), 'utf8');
  const sandbox = {
    self: { addEventListener: () => undefined, location: { origin: 'https://x' } },
  };
  createContext(sandbox);
  runInContext(source, sandbox);
  const isCacheablePage = (sandbox as unknown as { isCacheablePage: (p: string) => boolean })
    .isCacheablePage;

  it("keeps only home, the checklist list, a checklist run and the person's own shifts", () => {
    expect(isCacheablePage('/app')).toBe(true);
    expect(isCacheablePage('/app/checklists')).toBe(true);
    expect(isCacheablePage('/app/schedule/mine')).toBe(true);
    expect(isCacheablePage('/app/checklists/11111111-1111-4111-8111-111111111111')).toBe(true);
    for (const path of [
      '/app/accidents/new',
      '/app/accidents',
      '/app/admin/accidents/11111111-1111-4111-8111-111111111111',
      '/app/incidents/new',
      '/app/incidents/11111111-1111-4111-8111-111111111111',
      '/app/admin',
      // Phase 14: these forms queue on the phone, but their pages are never kept.
      '/app/log',
      '/app/headcounts',
      '/app/readings',
      '/app/lost-found',
      // These show coworkers.
      '/app/schedule',
      '/app/schedule/team',
      '/app/schedule/open',
      '/app/report',
      '/app/report/problem',
      '/app/checklists/now',
      '/app/checklists/now/11111111-1111-4111-8111-111111111111',
      '/api/offline-sync',
      '/app/checklists/11111111-1111-4111-8111-111111111111/x',
    ]) {
      expect(isCacheablePage(path), path).toBe(false);
    }
  });

  it('the X-Offline-Cache header is set only on those pages', () => {
    const config = readFileSync(join(ROOT, 'next.config.ts'), 'utf8');
    const m = /\[([^\]]*)\]\.map\(\s*\(source\) => \(\{[^]*?X-Offline-Cache/.exec(config);
    expect(m).not.toBeNull();
    const sources = [...(m?.[1] ?? '').matchAll(/'([^']+)'/g)].map((x) => x[1]);
    expect(sources).toEqual([
      '/app',
      '/app/checklists',
      '/app/checklists/:runId',
      '/app/schedule/mine',
    ]);
  });
});

describe('the kept shifts page shows no one else', () => {
  it('reads only the own shifts: no names, no notes, no team list and no form', () => {
    const text = readFileSync(join(SRC, 'app/app/schedule/mine/page.tsx'), 'utf8');
    expect(text).toContain('listMyUpcomingShifts');
    expect(text).not.toMatch(
      /loadNames|nameOf|getPersonNames|listSwapCandidates|listScheduleShifts|\.notes?\b|<form|ActionForm/,
    );
  });
});
