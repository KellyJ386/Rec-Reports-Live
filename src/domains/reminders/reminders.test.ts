import { readFileSync } from 'node:fs';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';

const calls: { name: string; args: Record<string, unknown> }[] = [];
vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return { data: ID, error: null };
    },
  }),
}));

import { SCREEN_LABELS, repeatText, screenPath } from './logic';
import { SCREENS, reminderSaveSchema } from './schemas';
import { saveReminder } from './service';
import { NOTIFY_CHUNK, REMINDER_KIND, createReminderHandlers } from './worker/handlers';
import type { ReminderMessage } from './worker/types';

const ID = '11111111-1111-4111-8111-111111111111';
const BASE = {
  location_id: ID,
  reminder_id: null,
  title: 'Test the AED',
  body: '',
  audience: 'on_shift' as const,
  job_title_id: null,
  repeats: 'weekly' as const,
  days_of_week: [1],
  day_of_month: null,
  at_time: '09:00',
  screen: 'checklists' as const,
};

beforeEach(() => {
  calls.length = 0;
});

describe('reminder input', () => {
  const ok = (over: Record<string, unknown>) =>
    reminderSaveSchema.safeParse({ ...BASE, ...over }).success;
  it('needs days for a weekly one, a day for a monthly one and a title for a job title one', () => {
    expect(ok({})).toBe(true);
    expect(ok({ days_of_week: [] })).toBe(false);
    expect(ok({ days_of_week: [8] })).toBe(false);
    expect(ok({ repeats: 'monthly' })).toBe(false);
    expect(ok({ repeats: 'monthly', day_of_month: 31 })).toBe(true);
    expect(ok({ audience: 'job_title' })).toBe(false);
    expect(ok({ audience: 'job_title', job_title_id: ID })).toBe(true);
    expect(ok({ at_time: '24:00' })).toBe(false);
    expect(ok({ screen: 'admin' })).toBe(false);
  });
  it('offers exactly the screens the database allows', () => {
    const sql = readFileSync('supabase/migrations/20261227000500_recurring_reminders.sql', 'utf8');
    const list = /function private\.reminder_screens\(\)[\s\S]*?array\[([^\]]*)\]/.exec(sql)?.[1];
    const keys = [...(list ?? '').matchAll(/'([^']+)'/g)].map((m) => m[1]);
    expect(keys).toEqual([...SCREENS]);
  });
});

describe('reminder words and links', () => {
  it('says when it repeats', () => {
    const r = { repeats: 'weekly', days_of_week: [3, 1], day_of_month: null, at_time: '09:00:00' };
    expect(repeatText(r)).toBe('Mon, Wed at 9:00 AM');
    expect(repeatText({ ...r, days_of_week: [1, 2, 3, 4, 5, 6, 7] })).toBe('Every day at 9:00 AM');
    expect(repeatText({ ...r, days_of_week: [5, 4, 3, 2, 1] })).toBe('Monday to Friday at 9:00 AM');
    expect(repeatText({ ...r, repeats: 'monthly', day_of_month: 31 })).toBe(
      'Day 31 of the month (or the last day) at 9:00 AM',
    );
  });
  it('only ever links to a staff screen that is on the list', () => {
    for (const s of Object.keys(SCREEN_LABELS)) expect(screenPath(s)).toBe(`/app/${s}`);
    expect(screenPath(null)).toBe('/app');
    expect(screenPath('admin/people')).toBe('/app');
    expect(screenPath('toString')).toBe('/app');
  });
});

describe('saveReminder', () => {
  it('sends only the fields that belong to the choice made', async () => {
    await saveReminder({ ...BASE, day_of_month: 5, job_title_id: ID });
    expect(calls[0]?.args).toMatchObject({
      p_days_of_week: [1],
      p_day_of_month: null,
      p_job_title_id: null,
      p_body: null,
    });
    await saveReminder({ ...BASE, repeats: 'monthly', day_of_month: 5 });
    expect(calls[1]?.args).toMatchObject({ p_days_of_week: null, p_day_of_month: 5 });
  });
});

describe('the reminder handler', () => {
  const event = { id: 'ev1', type: 'reminder.due' } as OutboxEvent;
  const ctx: HandlerContext = { checkpoint: async () => {} };
  const run = async (people: string[], message: ReminderMessage | null) => {
    const notes: Record<string, unknown>[] = [];
    const [h] = createReminderHandlers({
      reminders: {
        emitDue: async () => 0,
        recipients: async () => people,
        message: async () => message,
      },
      notifier: {
        createNotifications: async (input) => {
          notes.push(input);
          return input.personIds.length;
        },
      },
    });
    await h?.handler.run(event, ctx);
    return notes;
  };
  const MESSAGE = {
    locationName: 'Lakeside',
    title: 'Test the AED',
    body: null,
    screen: 'readings',
  };

  it('writes one notification each, with the place and the screen', async () => {
    expect(await run(['a', 'b', 'a'], MESSAGE)).toEqual([
      {
        eventId: 'ev1',
        personIds: ['a', 'b'],
        kind: REMINDER_KIND,
        title: 'Reminder: Test the AED',
        body: 'Lakeside',
        linkPath: '/app/readings',
      },
    ]);
  });
  it('sends nothing for a reminder that is gone, or to nobody', async () => {
    expect(await run(['a'], null)).toEqual([]);
    expect(await run([], MESSAGE)).toEqual([]);
  });
  it('goes in chunks and stays inside the database limits', async () => {
    const many = Array.from({ length: NOTIFY_CHUNK + 1 }, (_, i) => `p${i}`);
    const notes = await run(many, { ...MESSAGE, title: 'x'.repeat(100), body: 'y'.repeat(500) });
    expect(notes).toHaveLength(2);
    expect(String(notes[0]?.title).length).toBeLessThanOrEqual(200);
    expect(String(notes[0]?.body).length).toBeLessThanOrEqual(500);
  });
});
