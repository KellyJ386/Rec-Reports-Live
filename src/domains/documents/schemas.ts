// Server-side validation of document changes (slice 7c), mirroring the database limits of
// migration 20261222000300. The database checks everything again.
import { z } from 'zod';
import { AUDIENCES } from './logic';

const isoDate = z.iso.date({ message: 'Enter a date.' });

const fields = {
  category_id: z.guid({ message: 'Choose a category.' }),
  title: z
    .string()
    .trim()
    .min(1, { message: 'Enter a title.' })
    .max(200, { message: 'A title is at most 200 characters.' }),
  description: z
    .string()
    .trim()
    .max(2000, { message: 'The description is at most 2000 characters.' })
    .transform((v) => (v === '' ? null : v))
    .nullable(),
  audience: z.enum(AUDIENCES, { message: 'Choose who can see it.' }),
  expires_on: z
    .union([z.literal(''), isoDate])
    .nullable()
    .transform((v) => (v === '' || v === null ? null : v)),
};

export const documentCreateSchema = z.object({
  organization_id: z.guid(),
  location_id: z.guid().nullable(),
  client_submission_id: z.guid(),
  ...fields,
});
export type DocumentCreate = z.infer<typeof documentCreateSchema>;

export const documentUpdateSchema = z.object({
  document_id: z.guid(),
  ...fields,
});
export type DocumentUpdate = z.infer<typeof documentUpdateSchema>;
