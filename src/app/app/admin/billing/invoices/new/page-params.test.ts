import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

// The "Show their bookings" form is a GET form: its customer picker must submit the same
// query parameter the page reads, or the page can never list a customer's bookings.
describe('Make an invoice page', () => {
  const source = readFileSync(join(__dirname, 'page.tsx'), 'utf8');

  it('reads ?customer and its GET form submits customer', () => {
    expect(source).toContain('firstParam(sp.customer)');
    expect(source).toMatch(/<CustomerSelect\s+name="customer"/);
  });
});
