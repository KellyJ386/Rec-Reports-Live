// Plain words for "how long until this expires", shared by certification and document expiry
// (slices 7b and 7c). Days are whole local days, as the database computes them
// (expires_on - today in the organization's or location's time zone).

/** "expires today", "expires tomorrow", "expires in 7 days", "expired yesterday", "expired 3 days ago". */
export function expiresPhrase(daysLeft: number): string {
  if (!Number.isFinite(daysLeft)) return 'expires';
  const d = Math.trunc(daysLeft);
  if (d === 0) return 'expires today';
  if (d === 1) return 'expires tomorrow';
  if (d > 1) return `expires in ${d} days`;
  if (d === -1) return 'expired yesterday';
  return `expired ${-d} days ago`;
}

/** The same with a capital letter, for a badge or a list line: "Expires in 7 days". */
export function expiresLabel(daysLeft: number): string {
  const p = expiresPhrase(daysLeft);
  return p.charAt(0).toUpperCase() + p.slice(1);
}

/** Whole days from `today` to `expiresOn` (both YYYY-MM-DD), or null for a bad date. */
export function daysBetween(today: string, expiresOn: string): number | null {
  const a = Date.parse(`${today}T00:00:00Z`);
  const b = Date.parse(`${expiresOn}T00:00:00Z`);
  if (Number.isNaN(a) || Number.isNaN(b)) return null;
  return Math.round((b - a) / 86_400_000);
}

/** The tone of an expiry: expired, soon (within 30 days) or later. */
export function expiryTone(daysLeft: number | null): 'expired' | 'soon' | 'later' | 'none' {
  if (daysLeft === null) return 'none';
  if (daysLeft < 0) return 'expired';
  if (daysLeft <= 30) return 'soon';
  return 'later';
}
