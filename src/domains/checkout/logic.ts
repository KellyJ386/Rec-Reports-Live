// Pure helpers for equipment checkout: labels, loan lengths and the desk's two lists.
import type { ReturnCondition } from './schemas';

export const CONDITION_LABELS: Record<ReturnCondition, string> = {
  ok: 'Fine',
  damaged: 'Damaged',
  lost: 'Lost',
};

/** The loan lengths a manager picks from. */
export const LOAN_CHOICES: readonly { minutes: number; label: string }[] = [
  { minutes: 30, label: '30 minutes' },
  { minutes: 60, label: '1 hour' },
  { minutes: 120, label: '2 hours' },
  { minutes: 240, label: '4 hours' },
  { minutes: 720, label: '12 hours' },
  { minutes: 1440, label: '1 day' },
  { minutes: 4320, label: '3 days' },
  { minutes: 10080, label: '1 week' },
  { minutes: 20160, label: '2 weeks' },
];

/** "45 minutes", "2 hours", "1 day": whole units only, else the smaller unit. */
export function loanText(minutes: number): string {
  const unit = (n: number, word: string) => `${n} ${word}${n === 1 ? '' : 's'}`;
  if (minutes % 1440 === 0) return unit(minutes / 1440, 'day');
  if (minutes % 60 === 0) return unit(minutes / 60, 'hour');
  return unit(minutes, 'minute');
}

export type DeskRow = {
  asset_id: string;
  asset_name: string;
  tag: string | null;
  category_name: string;
  space_name: string | null;
  asset_status: string;
  lendable: boolean;
  loan_minutes: number;
  checkout_id: string | null;
  borrower_kind: string | null;
  borrower_name: string | null;
  borrower_contact: string | null;
  checked_out_at: string | null;
  due_at: string | null;
  overdue: boolean;
};

/** What is out (the latest first in the database's order), what can be lent now, and what cannot. */
export function splitDesk(rows: readonly DeskRow[]): {
  out: DeskRow[];
  ready: DeskRow[];
  unavailable: DeskRow[];
} {
  return {
    out: rows.filter((r) => r.checkout_id !== null),
    ready: rows.filter((r) => r.checkout_id === null && r.lendable),
    unavailable: rows.filter((r) => r.checkout_id === null && !r.lendable),
  };
}

/** "Basketball 1 (tag 12)". */
export function assetLabel(row: { asset_name: string; tag: string | null }): string {
  return row.tag ? `${row.asset_name} (${row.tag})` : row.asset_name;
}
