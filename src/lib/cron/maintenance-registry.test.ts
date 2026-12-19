// The maintenance handlers join the registry after the workflow rules handler, once per event type.
// The domain indexes pull in code that imports server-only modules, so those are stubbed.
import { describe, expect, it, vi } from 'vitest';

vi.mock('server-only', () => ({}));
vi.mock('@/lib/supabase/server', () => ({ createClient: vi.fn() }));

import { buildHandlerRegistry } from '@/domains/workflows';
import { createMaintenanceHandlers } from '@/domains/maintenance';
import { createBookingHandlers } from '@/domains/scheduling';
import { InMemoryDb } from './testing/in-memory-db';

describe('maintenance events in the handler registry', () => {
  it('runs the maintenance handler of each type, beside the booking handlers', () => {
    const db = new InMemoryDb();
    const registry = buildHandlerRegistry({
      workflows: db,
      tasks: db,
      notifier: db,
      external: [
        ...createBookingHandlers({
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
        ...createMaintenanceHandlers({
          maintenance: {
            createFromChecklist: async () => null,
            requestRecipients: async () => [],
            request: async () => null,
            workOrderRecipients: async () => [],
            workOrder: async () => null,
            openPreventive: async () => 0,
            openMissedChecklist: async () => 0,
          },
          notifier: db,
        }),
      ],
    });
    const names = (type: string) => (registry.get(type) ?? []).map((h) => h.name);
    expect(names('checklist.item_failed_maintenance')).toEqual([
      'create_work_order_from_checklist',
    ]);
    expect(names('maintenance.requested')).toEqual(['notify_maintenance_requested']);
    expect(names('work_order.assigned')).toEqual(['notify_work_order_assigned']);
    expect(names('work_order.completed')).toEqual(['notify_work_order_completed']);
    expect(names('booking.confirmed')).toEqual(['workflow_rules', 'create_booking_tasks']);
  });
});
