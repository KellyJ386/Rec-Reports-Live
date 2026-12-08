// The wall (Rink Reports rule, Dec 2, 2026): incidents and accidents never create, link to or show
// a maintenance request or a work order. The database side is checked by
// supabase/tests/database/490_maintenance_requests_work_orders.test.sql (no foreign key path, no
// function that mentions the other side). This test reads the source of every incident and
// accident screen, domain and action and refuses any reference to maintenance code or routes.
import { describe, expect, it } from 'vitest';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';

const SRC = join(__dirname, '..');
const WALLED = [
  'domains/incidents',
  'app/app/incidents',
  'app/app/accidents',
  'app/app/admin/incidents',
  'app/app/admin/accidents',
  'experiences/incidents',
];
const WALLED_FILES = ['experiences/employee/actions/reports.ts'];
// What no walled file may contain: the word, the domain, the routes, the tables and the RPCs.
const FORBIDDEN: readonly [string, RegExp][] = [
  ['the word maintenance', /maintenance/i],
  ['work order', /work[\s_-]?orders?/i],
  ['the maintenance domain', /@\/domains\/maintenance/],
  ['a maintenance route', /\/app\/(admin\/)?(maintenance|equipment)/],
  ['a report-a-problem link', /report\/problem|reportProblem|reportProblemHref/i],
  ['an asset', /\bassets?\b|asset_id/i],
];

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) return files(full);
    return /\.(ts|tsx|sql)$/.test(name) && !name.endsWith('incident-accident-wall.test.ts')
      ? [full]
      : [];
  });
}

const walled = [
  ...WALLED.flatMap((d) => files(join(SRC, d))),
  ...WALLED_FILES.map((f) => join(SRC, f)),
];

describe('incident and accident wall', () => {
  it('scans real files (the folders exist and hold code)', () => {
    expect(walled.length).toBeGreaterThan(10);
    for (const d of WALLED) expect(statSync(join(SRC, d)).isDirectory()).toBe(true);
  });

  it('no walled file mentions maintenance, work orders, assets or their routes', () => {
    const hits: string[] = [];
    for (const file of walled) {
      const text = readFileSync(file, 'utf8');
      for (const [what, pattern] of FORBIDDEN) {
        if (pattern.test(text)) hits.push(`${relative(SRC, file).split('\\').join('/')}: ${what}`);
      }
    }
    expect(hits).toEqual([]);
  });

  it('the maintenance code never reaches into incidents or accidents', () => {
    const maintenance = [
      ...files(join(SRC, 'domains/maintenance')),
      ...files(join(SRC, 'experiences/maintenance')),
      ...files(join(SRC, 'app/app/maintenance')),
      ...files(join(SRC, 'app/app/admin/maintenance')),
      ...files(join(SRC, 'app/app/admin/equipment')),
    ];
    const hits = maintenance.filter((f) =>
      /@\/domains\/incidents|\/app\/(admin\/)?(incidents|accidents)|get_accident_details|incident_sensitive/.test(
        readFileSync(f, 'utf8'),
      ),
    );
    expect(hits.map((f) => relative(SRC, f))).toEqual([]);
  });
});
