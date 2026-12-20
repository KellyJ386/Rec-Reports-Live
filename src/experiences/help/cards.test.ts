// The stale check for the help cards (roadmap Phase 17: "a test fails when a card is stale").
//
// - Every route a card names must be a page under src/app ([segments] resolve to the dynamic
//   folder there).
// - Every label a card cites (text in straight double quotes in a step or the note) must appear in
//   the source of one of the card's pages, the layouts above it, or the components they import
//   (followed through src/app and src/experiences; a domain import adds that domain's logic.ts,
//   where the status labels live).
// - Every staff menu link and every built module has at least one card.
import { describe, expect, it } from 'vitest';
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { NO_STAFF_ACCESS } from '@/experiences/employee/home-logic';
import type { StaffAccess } from '@/experiences/employee/access';
import { staffNavItems } from '@/experiences/ui/shell';
import { HELP_CARDS, cardLabels, openRoute, stepLabels, stepParts, type HelpCard } from './cards';

const SRC = join(__dirname, '..', '..');
const APP = join(SRC, 'app');

/** The page file for a route and the layouts above it, or an error saying why there is none. */
function resolveRoute(route: string): { page: string; layouts: string[] } | { error: string } {
  const path = route.split(/[?#]/)[0] as string;
  if (!path.startsWith('/')) return { error: `${route} does not start with /` };
  let dir = APP;
  const layouts: string[] = [];
  const addLayout = () => {
    const l = join(dir, 'layout.tsx');
    if (existsSync(l)) layouts.push(l);
  };
  addLayout();
  for (const seg of path.split('/').filter(Boolean)) {
    const exact = join(dir, seg);
    if (existsSync(exact) && statSync(exact).isDirectory()) {
      dir = exact;
    } else {
      const dynamic = readdirSync(dir).filter(
        (n) => /^\[[^.\]]+\]$/.test(n) && statSync(join(dir, n)).isDirectory(),
      );
      if (dynamic.length !== 1) return { error: `${route}: no folder for "${seg}"` };
      dir = join(dir, dynamic[0] as string);
    }
    addLayout();
  }
  const page = join(dir, 'page.tsx');
  if (!existsSync(page)) return { error: `${route}: no page.tsx in ${relative(SRC, dir)}` };
  return { page, layouts };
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
const DYNAMIC_IMPORT = /\bimport\s*\(\s*['"`]([^'"`]+)['"`]\s*\)/g;
const UI_DIRS = [join(SRC, 'app'), join(SRC, 'experiences')];
const HELP_DIR = join(SRC, 'experiences', 'help');

/** The page files and every UI file they import, plus the logic.ts of each domain they use. */
function sourceFiles(entries: readonly string[]): string[] {
  const seen = new Set<string>();
  const stack = [...entries];
  while (stack.length) {
    const file = stack.pop() as string;
    if (seen.has(file)) continue;
    seen.add(file);
    const text = readFileSync(file, 'utf8');
    for (const m of [...text.matchAll(IMPORT), ...text.matchAll(DYNAMIC_IMPORT)]) {
      const target = resolveImport(file, m[1] as string);
      if (!target || !/\.(ts|tsx)$/.test(target) || seen.has(target)) continue;
      // The help cards themselves never count as a screen's source.
      if (target.startsWith(HELP_DIR)) continue;
      if (UI_DIRS.some((d) => target.startsWith(d))) {
        stack.push(target);
        continue;
      }
      const domain = /^domains\/([^/]+)\//.exec(relative(SRC, target).split('\\').join('/'));
      if (domain) {
        const logic = join(SRC, 'domains', domain[1] as string, 'logic.ts');
        if (existsSync(logic)) seen.add(logic);
      }
    }
  }
  return [...seen];
}

/** Source text as it reads on screen: entities decoded, {' '} as a space, whitespace collapsed. */
function normalize(text: string): string {
  return text
    .replace(/\{\s*' '\s*\}/g, ' ')
    .replace(/&apos;|&#39;|&rsquo;/g, "'")
    .replace(/&quot;|&ldquo;|&rdquo;/g, '"')
    .replace(/&amp;/g, '&')
    .replace(/\\'/g, "'")
    .replace(/\s+/g, ' ');
}

function screenText(card: HelpCard): string {
  const entries = card.routes.flatMap((r) => {
    const res = resolveRoute(r);
    return 'error' in res ? [] : [res.page, ...res.layouts];
  });
  return sourceFiles(entries)
    .map((f) => normalize(readFileSync(f, 'utf8')))
    .join('\n');
}

// The module keys, read from the identity domain's list (its index pulls in server-only code).
const MODULE_KEYS: string[] = [
  ...(
    /export const MODULE_KEYS = \[([^\]]*)\]/.exec(
      readFileSync(join(SRC, 'domains', 'identity', 'schemas.ts'), 'utf8'),
    )?.[1] ?? ''
  ).matchAll(/'([a-z_]+)'/g),
].map((m) => m[1] as string);

const ALL_STAFF: StaffAccess = Object.fromEntries(
  Object.keys(NO_STAFF_ACCESS).map((k) => [k, true]),
) as StaffAccess;

describe('help cards: shape', () => {
  it('has unique slugs in lower case and dashes', () => {
    const slugs = HELP_CARDS.map((c) => c.slug);
    expect(new Set(slugs).size).toBe(slugs.length);
    for (const s of slugs) expect(s).toMatch(/^[a-z0-9]+(-[a-z0-9]+)*$/);
  });

  it('keeps every card short enough for a phone', () => {
    for (const c of HELP_CARDS) {
      expect(c.title.length, c.slug).toBeLessThanOrEqual(40);
      expect(c.summary.length, c.slug).toBeLessThanOrEqual(80);
      expect(c.steps.length, c.slug).toBeGreaterThanOrEqual(2);
      expect(c.steps.length, c.slug).toBeLessThanOrEqual(8);
      for (const s of c.steps) expect(s.length, `${c.slug}: ${s}`).toBeLessThanOrEqual(180);
      expect(c.routes.length, c.slug).toBeGreaterThan(0);
      expect(c.needs.length, c.slug).toBeGreaterThan(0);
    }
  });

  it('has an even number of double quotes in every step, so each label is closed', () => {
    for (const c of HELP_CARDS) {
      for (const s of [...c.steps, c.note ?? '']) {
        expect((s.match(/"/g) ?? []).length % 2, `${c.slug}: ${s}`).toBe(0);
      }
    }
  });

  it('gates staff cards on staff access and manager cards on admin access', () => {
    for (const c of HELP_CARDS) {
      for (const n of c.needs) {
        if (c.audience === 'staff') expect(['staff', 'everyone'], c.slug).toContain(n.kind);
        else expect(['admin', 'anyAdmin'], c.slug).toContain(n.kind);
      }
    }
  });

  it('holds no personal data (no email addresses or long numbers)', () => {
    for (const c of HELP_CARDS) {
      const text = [c.title, c.summary, ...c.steps, c.note ?? ''].join(' ');
      expect(text, c.slug).not.toMatch(/@|\d{5,}/);
    }
  });

  it('says on every accident card that an accident needs a connection', () => {
    const accident = HELP_CARDS.filter((c) => c.modules.includes('accidents'));
    expect(accident.length).toBeGreaterThanOrEqual(2);
    for (const c of accident) {
      expect([...c.steps, c.note ?? ''].join(' '), c.slug).toMatch(/connection/i);
    }
  });
});

describe('help cards: the stale check', () => {
  it('names only routes that are pages under src/app', () => {
    const errors = HELP_CARDS.flatMap((c) =>
      c.routes.flatMap((r) => {
        const res = resolveRoute(r);
        return 'error' in res ? [`${c.slug}: ${res.error}`] : [];
      }),
    );
    expect(errors).toEqual([]);
  });

  it('gives each card a page to open', () => {
    for (const c of HELP_CARDS) expect(openRoute(c), c.slug).not.toBeNull();
  });

  it('cites only labels that are on its screens', () => {
    const missing = HELP_CARDS.flatMap((c) => {
      const text = screenText(c);
      return cardLabels(c)
        .filter((l) => !text.includes(normalize(l)))
        .map((l) => `${c.slug}: "${l}" is not on ${c.routes.join(', ')}`);
    });
    expect(missing).toEqual([]);
  });

  it('cites at least one label on every card', () => {
    for (const c of HELP_CARDS) expect(cardLabels(c).length, c.slug).toBeGreaterThan(0);
  });

  it('catches a label that is not on the screen, and a route with no page', () => {
    const card = HELP_CARDS.find((c) => c.slug === 'clock-in-and-out') as HelpCard;
    expect(screenText(card)).toContain('Clock in');
    expect(screenText(card)).not.toContain('Punch the big red lever');
    expect('error' in resolveRoute('/app/no-such-screen')).toBe(true);
    expect('error' in resolveRoute('/app/tasks/123')).toBe(false);
  });

  it('has a card for every link in the staff menu', () => {
    const items = staffNavItems(ALL_STAFF, true).filter((i) => i.key !== 'help');
    const routes = HELP_CARDS.flatMap((c) => c.routes);
    const uncovered = items
      .filter(
        (i) =>
          !routes.some((r) => r === i.href || (i.href !== '/app' && r.startsWith(`${i.href}/`))),
      )
      .map((i) => i.href);
    expect(uncovered).toEqual([]);
  });

  it('has a card for every built module (the modules the access checks ask about)', () => {
    const accessSource = ['experiences/employee/access.ts', 'experiences/admin/access.ts']
      .map((f) => readFileSync(join(SRC, f), 'utf8'))
      .join('\n');
    const built = MODULE_KEYS.filter((k) => accessSource.includes(`'${k}'`));
    expect(MODULE_KEYS.length).toBeGreaterThanOrEqual(22);
    expect(built.length).toBeGreaterThan(10);
    const covered = new Set<string>(HELP_CARDS.flatMap((c) => c.modules));
    expect(built.filter((k) => !covered.has(k))).toEqual([]);
    // And no card is about a module that is not built yet.
    expect([...covered].filter((k) => !built.includes(k))).toEqual([]);
  });

  it('lists Help last in the menu, for everyone', () => {
    const none = staffNavItems(NO_STAFF_ACCESS, false);
    expect(none.at(-1)?.href).toBe('/app/help');
    expect(staffNavItems(ALL_STAFF, true).at(-1)?.href).toBe('/app/help');
  });
});

describe('help cards: label helpers', () => {
  it('reads labels from straight double quotes', () => {
    expect(stepLabels('Tap "Clock in", then "Clock out".')).toEqual(['Clock in', 'Clock out']);
    expect(stepLabels('No labels here.')).toEqual([]);
  });

  it('cuts a step into text and labels', () => {
    expect(stepParts('Tap "Save" now.')).toEqual([
      { text: 'Tap ', label: false },
      { text: 'Save', label: true },
      { text: ' now.', label: false },
    ]);
  });

  it('decodes JSX entities and spaces before comparing', () => {
    expect(normalize("Today&apos;s{' '}\n   log")).toBe("Today's log");
  });
});
