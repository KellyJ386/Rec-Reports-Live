// The billing wall: the scheduling domain never reads or names a billing table. Money lives in
// the billing domain only; a booking gets its customer and price through billing functions.
import { readdirSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';
import { describe, expect, it } from 'vitest';

const root = path.join(process.cwd(), 'src', 'domains', 'scheduling');
const FORBIDDEN = /\b(invoices?|payments?|booking_charges|customers?|rate_cards?|billing)\b/i;

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const full = path.join(dir, name);
    return statSync(full).isDirectory() ? files(full) : /\.(ts|tsx)$/.test(name) ? [full] : [];
  });
}

describe('billing wall', () => {
  const list = files(root).filter((f) => !f.endsWith('billing-wall.test.ts'));
  it('finds the scheduling files', () => {
    expect(list.length).toBeGreaterThan(5);
  });
  it('no scheduling file mentions invoices, payments, booking_charges, customers or rate_cards', () => {
    const hits = list.filter((f) => FORBIDDEN.test(readFileSync(f, 'utf8')));
    expect(hits.map((f) => path.relative(process.cwd(), f))).toEqual([]);
  });
  it('no scheduling file imports the billing domain', () => {
    const hits = list.filter((f) => /domains\/billing/.test(readFileSync(f, 'utf8')));
    expect(hits).toEqual([]);
  });
});
