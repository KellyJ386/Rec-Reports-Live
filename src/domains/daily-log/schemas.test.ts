import { describe, expect, it } from 'vitest';
import {
  MAX_CATEGORIES,
  MAX_CATEGORY_LABEL,
  MAX_ENTRY_BODY,
  categoryArchiveSchema,
  categoryReorderSchema,
  categorySaveSchema,
  entryPostSchema,
  markReadSchema,
} from './schemas';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';
const entry = {
  location_id: ID,
  category_id: ID2,
  body: 'Pool pump alarm cleared',
  client_submission_id: ID2,
};

describe('entryPostSchema', () => {
  it('accepts the minimal entry and a handoff correction', () => {
    expect(entryPostSchema.safeParse(entry).success).toBe(true);
    expect(
      entryPostSchema.safeParse({
        ...entry,
        space_id: ID,
        is_handoff: true,
        corrects_entry_id: ID2,
      }).success,
    ).toBe(true);
  });

  it('limits the body to 1 to 2000 characters after trimming', () => {
    expect(entryPostSchema.safeParse({ ...entry, body: '   ' }).success).toBe(false);
    expect(entryPostSchema.safeParse({ ...entry, body: 'a'.repeat(MAX_ENTRY_BODY) }).success).toBe(
      true,
    );
    expect(
      entryPostSchema.safeParse({ ...entry, body: 'a'.repeat(MAX_ENTRY_BODY + 1) }).success,
    ).toBe(false);
    // counted in characters, as Postgres does: 2000 emoji pass
    expect(entryPostSchema.safeParse({ ...entry, body: '😀'.repeat(MAX_ENTRY_BODY) }).success).toBe(
      true,
    );
  });

  it('needs a submission id and ids that are ids, and rejects unknown keys', () => {
    expect(entryPostSchema.safeParse({ ...entry, client_submission_id: 'nope' }).success).toBe(
      false,
    );
    expect(entryPostSchema.safeParse({ ...entry, category_id: 'x' }).success).toBe(false);
    expect(entryPostSchema.safeParse({ ...entry, author_person_id: ID }).success).toBe(false);
  });

  it('never repeats the body in an error', () => {
    const res = entryPostSchema.safeParse({ ...entry, body: 'x'.repeat(2001) });
    expect(JSON.stringify(res)).not.toContain('xxxx');
  });
});

describe('category schemas', () => {
  it('limits the label to 100 characters and the order to 0..100000', () => {
    const base = { organization_id: ID, label: 'Guest' };
    expect(categorySaveSchema.safeParse(base).success).toBe(true);
    expect(categorySaveSchema.safeParse({ ...base, label: ' ' }).success).toBe(false);
    expect(
      categorySaveSchema.safeParse({ ...base, label: 'a'.repeat(MAX_CATEGORY_LABEL + 1) }).success,
    ).toBe(false);
    expect(categorySaveSchema.safeParse({ ...base, sort_order: -1 }).success).toBe(false);
    expect(categorySaveSchema.safeParse({ ...base, sort_order: 100001 }).success).toBe(false);
    expect(categorySaveSchema.safeParse({ ...base, sort_order: 1.5 }).success).toBe(false);
    expect(categorySaveSchema.safeParse({ ...base, sort_order: 100000 }).success).toBe(true);
    expect(MAX_CATEGORIES).toBe(50);
  });

  it('archive and mark-read take ids', () => {
    expect(categoryArchiveSchema.safeParse({ category_id: ID, archived: true }).success).toBe(true);
    expect(categoryArchiveSchema.safeParse({ category_id: ID }).success).toBe(false);
    expect(markReadSchema.safeParse({ entry_id: ID }).success).toBe(true);
    expect(markReadSchema.safeParse({ entry_id: '1' }).success).toBe(false);
  });

  it('reorder takes every id once, at most 50', () => {
    expect(categoryReorderSchema.safeParse({ organization_id: ID, ids: [ID, ID2] }).success).toBe(
      true,
    );
    expect(categoryReorderSchema.safeParse({ organization_id: ID, ids: [ID, ID] }).success).toBe(
      false,
    );
    expect(categoryReorderSchema.safeParse({ organization_id: ID, ids: ['x'] }).success).toBe(
      false,
    );
    const many = Array.from(
      { length: MAX_CATEGORIES + 1 },
      (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`,
    );
    expect(categoryReorderSchema.safeParse({ organization_id: ID, ids: many }).success).toBe(false);
  });
});
