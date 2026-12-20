import { describe, expect, it } from 'vitest';
import { documentCreateSchema, documentUpdateSchema } from './schemas';

const ID = '00000000-0000-4000-8000-000000000001';

describe('document schemas', () => {
  it('accepts a document and turns blanks into nulls', () => {
    const r = documentCreateSchema.parse({
      organization_id: ID,
      location_id: null,
      client_submission_id: ID,
      category_id: ID,
      title: '  Pool permit ',
      description: '',
      audience: 'everyone',
      expires_on: '',
    });
    expect(r).toMatchObject({ title: 'Pool permit', description: null, expires_on: null });
  });

  it('refuses a bad title, audience or date', () => {
    const base = {
      document_id: ID,
      category_id: ID,
      description: null,
      audience: 'admins',
      expires_on: '2027-01-31',
    };
    expect(documentUpdateSchema.safeParse({ ...base, title: '' }).success).toBe(false);
    expect(documentUpdateSchema.safeParse({ ...base, title: 'x'.repeat(201) }).success).toBe(false);
    expect(documentUpdateSchema.safeParse({ ...base, title: 'A', audience: 'staff' }).success).toBe(
      false,
    );
    expect(
      documentUpdateSchema.safeParse({ ...base, title: 'A', expires_on: '2027-02-30' }).success,
    ).toBe(false);
    expect(documentUpdateSchema.safeParse({ ...base, title: 'A' }).success).toBe(true);
  });
});
