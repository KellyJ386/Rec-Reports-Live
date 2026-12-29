// Input validation for equipment checkout. Mirrors set_asset_lending, check_out_asset,
// extend_checkout and return_asset in
// supabase/migrations/20261227000400_lost_found_and_checkout.sql: same limits. The database stays
// the authority. Strict objects: unknown keys are rejected.
import { z } from 'zod';

export const BORROWER_KINDS = ['guest', 'staff'] as const;
export const RETURN_CONDITIONS = ['ok', 'damaged', 'lost'] as const;
export type ReturnCondition = (typeof RETURN_CONDITIONS)[number];
export const MAX_BORROWER = 200;
export const MAX_CONTACT = 200;
export const MAX_RETURN_NOTE = 500;
export const MIN_LOAN_MINUTES = 15;
export const MAX_LOAN_MINUTES = 30 * 24 * 60;
export const DEFAULT_LOAN_MINUTES = 120;

const ID = z.guid('Reload the page and try again');
const dueAt = z.iso.datetime({ message: 'Enter when it is due back' });

export const checkOutSchema = z.strictObject({
  asset_id: ID,
  borrower_kind: z.enum(BORROWER_KINDS, 'Choose guest or staff'),
  borrower_name: z
    .string()
    .trim()
    .min(1, "Enter the borrower's name")
    .max(MAX_BORROWER, `Use at most ${MAX_BORROWER} characters for the name`),
  borrower_contact: z
    .string()
    .trim()
    .max(MAX_CONTACT, `Use at most ${MAX_CONTACT} characters for the phone or email`)
    .nullable(),
  /** A UTC ISO string; null means the usual loan time of this piece of equipment. */
  due_at: dueAt.nullable(),
  client_submission_id: ID,
});
export type CheckOut = z.infer<typeof checkOutSchema>;

export const extendSchema = z.strictObject({ checkout_id: ID, due_at: dueAt });

export const returnSchema = z.strictObject({
  checkout_id: ID,
  condition: z.enum(RETURN_CONDITIONS, 'Choose fine, damaged or lost'),
  note: z
    .string()
    .trim()
    .max(MAX_RETURN_NOTE, `A note has at most ${MAX_RETURN_NOTE} characters`)
    .nullable(),
});
export type AssetReturn = z.infer<typeof returnSchema>;

export const lendingSchema = z.strictObject({
  asset_id: ID,
  lendable: z.boolean(),
  loan_minutes: z
    .number()
    .int()
    .min(MIN_LOAN_MINUTES, 'A loan is 15 minutes to 30 days')
    .max(MAX_LOAN_MINUTES, 'A loan is 15 minutes to 30 days')
    .nullable(),
});
export type Lending = z.infer<typeof lendingSchema>;
