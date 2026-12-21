import { describe, expect, it } from 'vitest';

import {
  confirmRemovalSchema,
  daysmartSecretSchema,
  feedSecretSchema,
  fileFormatOf,
  kindRuleSaveSchema,
  placeRuleSaveSchema,
  sourceSaveSchema,
  sourceStatusSchema,
  testFeedSchema,
  uploadFileSchema,
} from './schemas';

const ID = '3b0a5b6e-1c2d-4e5f-8a9b-0c1d2e3f4a5b';
const ID2 = '4c1b6c7f-2d3e-4f60-9bac-1d2e3f4a5b6c';

function firstMessage(r: { success: boolean; error?: { issues: { message: string }[] } }) {
  return r.error?.issues[0]?.message;
}

const source = {
  location_id: ID,
  name: 'Town arena calendar',
  provider: 'ical_feed',
  default_kind: 'other',
  window_past_days: 7,
  window_future_days: 180,
} as const;

describe('sourceSaveSchema', () => {
  it('accepts a feed source and a DaySmart source with its company code', () => {
    expect(sourceSaveSchema.safeParse(source).success).toBe(true);
    expect(
      sourceSaveSchema.safeParse({ ...source, provider: 'daysmart', daysmart_company: 'stamford' })
        .success,
    ).toBe(true);
    expect(sourceSaveSchema.safeParse({ ...source, provider: 'file' }).success).toBe(true);
  });
  it('limits the name, the window, the kind and the provider', () => {
    expect(firstMessage(sourceSaveSchema.safeParse({ ...source, name: '   ' }))).toBe(
      'A name needs 1 to 100 characters',
    );
    expect(sourceSaveSchema.safeParse({ ...source, name: 'x'.repeat(101) }).success).toBe(false);
    expect(sourceSaveSchema.safeParse({ ...source, name: 'x'.repeat(100) }).success).toBe(true);
    expect(sourceSaveSchema.safeParse({ ...source, window_past_days: 32 }).success).toBe(false);
    expect(sourceSaveSchema.safeParse({ ...source, window_past_days: 0 }).success).toBe(true);
    expect(sourceSaveSchema.safeParse({ ...source, window_future_days: 0 }).success).toBe(false);
    expect(sourceSaveSchema.safeParse({ ...source, window_future_days: 401 }).success).toBe(false);
    expect(sourceSaveSchema.safeParse({ ...source, window_future_days: 400 }).success).toBe(true);
    expect(sourceSaveSchema.safeParse({ ...source, window_future_days: 1.5 }).success).toBe(false);
    expect(sourceSaveSchema.safeParse({ ...source, default_kind: 'party' }).success).toBe(false);
    expect(sourceSaveSchema.safeParse({ ...source, provider: 'activenet' }).success).toBe(false);
    expect(sourceSaveSchema.safeParse({ ...source, extra: 1 }).success).toBe(false);
  });
  it('requires the company code for DaySmart only', () => {
    expect(sourceSaveSchema.safeParse({ ...source, provider: 'daysmart' }).success).toBe(false);
    expect(
      sourceSaveSchema.safeParse({ ...source, provider: 'daysmart', daysmart_company: 'a&b' })
        .success,
    ).toBe(false);
    expect(sourceSaveSchema.safeParse({ ...source, daysmart_company: 'stamford' }).success).toBe(
      false,
    );
    expect(sourceSaveSchema.safeParse({ ...source, daysmart_company: '  ' }).success).toBe(true);
  });
});

describe('secrets', () => {
  it('turns webcal:// into https:// and trims, for a feed link', () => {
    const r = feedSecretSchema.safeParse({
      source_id: ID,
      feed_url: ' webcal://cal.example.com/a.ics ',
    });
    expect(r.success && r.data.feed_url).toBe('https://cal.example.com/a.ics');
  });
  it('refuses a bad link without repeating it', () => {
    for (const bad of [
      'http://cal.example.com/a.ics',
      'https://u:p@cal.example.com/a.ics',
      'https://cal.example.com:81/x',
    ]) {
      const r = feedSecretSchema.safeParse({ source_id: ID, feed_url: bad });
      expect(r.success).toBe(false);
      expect(firstMessage(r)).not.toMatch(/cal\.example|u:p|:81/);
    }
  });
  it('takes a DaySmart key and secret, trimmed, with no spaces', () => {
    const r = daysmartSecretSchema.safeParse({
      source_id: ID,
      api_key: ' key-1 ',
      api_secret: 'sec-2',
    });
    expect(r.success && r.data).toEqual({ source_id: ID, api_key: 'key-1', api_secret: 'sec-2' });
    expect(
      daysmartSecretSchema.safeParse({ source_id: ID, api_key: '', api_secret: 'x' }).success,
    ).toBe(false);
    const bad = daysmartSecretSchema.safeParse({ source_id: ID, api_key: 'a b', api_secret: 'x' });
    expect(bad.success).toBe(false);
    expect(firstMessage(bad)).not.toContain('a b');
  });
  it('the test-connection form takes a link and optional settings', () => {
    const r = testFeedSchema.safeParse({
      location_id: ID,
      feed_url: 'webcal://cal.example.com/a.ics',
    });
    expect(r.success && r.data.feed_url).toBe('https://cal.example.com/a.ics');
  });
});

describe('rules', () => {
  const place = {
    source_id: ID,
    match_type: 'prefix',
    pattern: ' Main ',
    space_id: ID2,
    priority: 10,
  } as const;
  const kind = {
    source_id: ID,
    match_type: 'contains',
    pattern: 'game',
    kind: 'game',
    priority: 0,
  } as const;

  it('accepts place and kind rules', () => {
    expect(placeRuleSaveSchema.safeParse(place).success).toBe(true);
    expect(kindRuleSaveSchema.safeParse(kind).success).toBe(true);
  });
  it('limits pattern, priority, match type and kind (no regex)', () => {
    expect(placeRuleSaveSchema.safeParse({ ...place, pattern: ' ' }).success).toBe(false);
    expect(placeRuleSaveSchema.safeParse({ ...place, pattern: 'x'.repeat(201) }).success).toBe(
      false,
    );
    expect(placeRuleSaveSchema.safeParse({ ...place, pattern: 'x'.repeat(200) }).success).toBe(
      true,
    );
    expect(placeRuleSaveSchema.safeParse({ ...place, priority: -1 }).success).toBe(false);
    expect(placeRuleSaveSchema.safeParse({ ...place, priority: 1001 }).success).toBe(false);
    expect(placeRuleSaveSchema.safeParse({ ...place, priority: 1000 }).success).toBe(true);
    expect(placeRuleSaveSchema.safeParse({ ...place, match_type: 'regex' }).success).toBe(false);
    expect(kindRuleSaveSchema.safeParse({ ...kind, kind: 'party' }).success).toBe(false);
    expect(kindRuleSaveSchema.safeParse({ ...kind, space_id: ID }).success).toBe(false);
  });
});

describe('status, confirm and upload', () => {
  it('status is active, paused or archived', () => {
    expect(sourceStatusSchema.safeParse({ source_id: ID, status: 'paused' }).success).toBe(true);
    expect(sourceStatusSchema.safeParse({ source_id: ID, status: 'deleted' }).success).toBe(false);
  });
  it('confirming a removal needs a whole number of bookings', () => {
    expect(confirmRemovalSchema.safeParse({ source_id: ID, max_removals: 30 }).success).toBe(true);
    expect(confirmRemovalSchema.safeParse({ source_id: ID, max_removals: 0 }).success).toBe(false);
    expect(confirmRemovalSchema.safeParse({ source_id: ID, max_removals: 2.5 }).success).toBe(
      false,
    );
  });
  it('an upload is .ics or .csv, not empty, at most 5 MB', () => {
    const f = (name: string, size: number) =>
      uploadFileSchema.safeParse({ source_id: ID, name, size });
    expect(f('Schedule.ICS', 1000).success).toBe(true);
    expect(f('rows.csv', 5 * 1024 * 1024).success).toBe(true);
    expect(firstMessage(f('rows.csv', 5 * 1024 * 1024 + 1))).toBe('That file is larger than 5 MB');
    expect(firstMessage(f('rows.csv', 0))).toBe('That file is empty');
    expect(firstMessage(f('rows.xlsx', 10))).toBe('Choose a .ics or .csv file');
    expect(f('evil.ics.exe', 10).success).toBe(false);
  });
  it('picks the reader from the file name', () => {
    expect(fileFormatOf('a.ICS')).toBe('ics');
    expect(fileFormatOf(' b.csv ')).toBe('csv');
    expect(fileFormatOf('c.txt')).toBeNull();
  });
});
