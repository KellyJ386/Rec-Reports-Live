// The booking handlers join the registry after the workflow rules handler, once per event type.
// The domain indexes pull in code that imports server-only modules, so those are stubbed.
import { describe, expect, it, vi } from 'vitest';

vi.mock('server-only', () => ({}));
vi.mock('@/lib/supabase/server', () => ({ createClient: vi.fn() }));

import { buildHandlerRegistry } from '@/domains/workflows';
import { createBookingHandlers } from '@/domains/scheduling';
import { InMemoryDb } from './testing/in-memory-db';

describe('booking events in the handler registry', () => {
  it('runs the rules first, then the booking handler of the type', () => {
    const db = new InMemoryDb();
    const registry = buildHandlerRegistry({
      workflows: db,
      tasks: db,
      notifier: db,
      external: createBookingHandlers({
        bookings: {
          createTasks: async () => 0,
          moveTasks: async () => 0,
          cancelTasks: async () => 0,
          coverageRecipients: async () => [],
          booking: async () => null,
          emitCoverageGaps: async () => 0,
        },
        notifier: db,
      }),
    });
    const names = (type: string) => (registry.get(type) ?? []).map((h) => h.name);
    expect(names('booking.confirmed')).toEqual(['workflow_rules', 'create_booking_tasks']);
    expect(names('booking.rescheduled')).toEqual(['workflow_rules', 'move_booking_tasks']);
    expect(names('booking.cancelled')).toEqual(['workflow_rules', 'cancel_booking_tasks']);
    expect(names('booking.coverage_gap')).toEqual(['notify_coverage_gap']);
  });
});
