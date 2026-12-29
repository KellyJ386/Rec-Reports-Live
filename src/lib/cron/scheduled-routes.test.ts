// Every job path that Supabase Cron (private.install_job_schedule, in the migrations) or the
// vercel.json backups call must have a route. /api/cron/coverage was scheduled for a week with no
// route, and every call got a 404 that nothing flagged.
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { describe, expect, it } from 'vitest';

const root = process.cwd();
const PATH = /\/api\/cron\/([a-z][a-z0-9-]*)/g;

function pathsIn(text: string): string[] {
  return [...text.matchAll(PATH)].map((m) => m[1] ?? '').filter(Boolean);
}

const migrationsDir = path.join(root, 'supabase', 'migrations');
const scheduled = new Set(
  readdirSync(migrationsDir)
    .filter((f) => f.endsWith('.sql'))
    .flatMap((f) => pathsIn(readFileSync(path.join(migrationsDir, f), 'utf8'))),
);
const vercel = JSON.parse(readFileSync(path.join(root, 'vercel.json'), 'utf8')) as {
  crons: { path: string }[];
};
const backups = new Set(vercel.crons.flatMap((c) => pathsIn(c.path)));

const hasRoute = (name: string) =>
  existsSync(path.join(root, 'src', 'app', 'api', 'cron', name, 'route.ts'));

describe('scheduled job paths', () => {
  it('finds the fifteen scheduled jobs and their fifteen daily backups (retention, records, report emails since 20261222000600; billing since 20261223000100; schedule imports since 20261224000100; readings since 20261225000300; rink link since 20261228000100)', () => {
    expect(scheduled.size).toBeGreaterThanOrEqual(15);
    expect(backups.size).toBe(15);
  });

  it('has a route for every path the database schedules', () => {
    expect([...scheduled].filter((n) => !hasRoute(n))).toEqual([]);
  });

  it('has a route for every vercel.json backup', () => {
    expect([...backups].filter((n) => !hasRoute(n))).toEqual([]);
  });

  it('backs up every scheduled job once a day', () => {
    expect([...scheduled].sort()).toEqual([...backups].sort());
  });
});
