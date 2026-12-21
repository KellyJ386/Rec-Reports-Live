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
  it('finds the eleven scheduled jobs and their eleven daily backups (retention, records, report emails since 20261222000600)', () => {
    expect(scheduled.size).toBeGreaterThanOrEqual(11);
    expect(backups.size).toBe(11);
  it('finds the nine jobs', () => {
    expect(scheduled.size).toBeGreaterThanOrEqual(9);
    expect(scheduled.size).toBeGreaterThanOrEqual(8);
    expect(backups.size).toBe(9);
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
