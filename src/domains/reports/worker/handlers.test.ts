import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  PERIOD_REPORT_EVENT_TYPE,
  PERIOD_REPORT_HANDLER_NAME,
  createPeriodReportHandlers,
} from './handlers';
import type { PeriodReportPort, PeriodReportRecipient, PeriodReportRun } from './types';

const ctx: HandlerContext = { checkpoint: async () => {} };
const RUN: PeriodReportRun = {
  runId: 'run-1',
  locationId: 'loc-1',
  locationName: 'A1 Arena',
  timezone: 'America/New_York',
  period: 'week',
  startDate: '2026-12-14',
  endDate: '2026-12-20',
  sentAt: null,
};
const event: OutboxEvent = {
  id: 'ev1',
  organizationId: 'org-1',
  locationId: 'loc-1',
  type: PERIOD_REPORT_EVENT_TYPE,
  schemaVersion: 1,
  entityTable: 'period_report_runs',
  entityId: 'run-1',
  payload: {},
  correlationId: 'c1',
  attempts: 1,
};

type Send = Parameters<PeriodReportPort['send']>[0];

function setup(recipients: PeriodReportRecipient[], run: PeriodReportRun | null = RUN) {
  const sent: Send[] = [];
  const delivered = new Set<string>();
  const port: PeriodReportPort = {
    emitDue: async () => 0,
    run: async () => run,
    recipients: async () => recipients,
    summary: async () => ({
      checklists: { on_time: 10, late: 1, missed: 0, on_the_spot: 2 },
      accidents: { total: 1 },
    }),
    send: async (input) => {
      sent.push(input);
      for (const p of input.personIds) delivered.add(`${input.eventId}:${p}`);
      return input.personIds.length;
    },
  };
  const [pair] = createPeriodReportHandlers({ reports: port });
  return { handler: pair!.handler, type: pair!.type, sent, delivered };
}

describe('period_report.due', () => {
  it('is registered under its ledger name', () => {
    const { handler, type } = setup([]);
    expect(type).toBe('period_report.due');
    expect(handler.name).toBe(PERIOD_REPORT_HANDLER_NAME);
  });

  it('sends one email per person, grouped by what each may see', async () => {
    const { handler, sent } = setup([
      { personId: 'p1', modules: ['checklists', 'accidents'] },
      { personId: 'p2', modules: ['accidents', 'checklists'] },
      { personId: 'p3', modules: ['checklists'] },
      { personId: 'p1', modules: ['checklists', 'accidents'] },
    ]);
    await handler.run(event, ctx);
    expect(sent).toHaveLength(2);
    expect(sent.every((s) => s.title === 'Weekly report for A1 Arena: Dec 14 to 20, 2026')).toBe(
      true,
    );
    expect(
      sent.every((s) => s.linkPath === '/app/reports?location=loc-1&from=2026-12-14&to=2026-12-20'),
    ).toBe(true);
    const both = sent.find((s) => s.personIds.includes('p1'))!;
    expect(both.personIds).toEqual(['p1', 'p2']);
    expect(both.body).toBe(
      'At a glance:\n- Checklists: 10 on time, 1 late, 0 missed\n- Accidents: 1',
    );
    const only = sent.find((s) => s.personIds.includes('p3'))!;
    expect(only.body).not.toContain('Accidents');
  });

  it('marks the run sent even with nobody to send to', async () => {
    const { handler, sent } = setup([]);
    await handler.run(event, ctx);
    expect(sent).toEqual([expect.objectContaining({ personIds: [] })]);
  });

  it('does nothing for an unknown run', async () => {
    const { handler, sent } = setup([{ personId: 'p1', modules: [] }], null);
    await handler.run(event, ctx);
    expect(sent).toHaveLength(0);
  });

  it('sends the same calls again on a re-run (the database keeps one per person)', async () => {
    const { handler, sent, delivered } = setup([{ personId: 'p1', modules: ['checklists'] }]);
    await handler.run(event, ctx);
    await handler.run(event, ctx);
    expect(sent).toHaveLength(2);
    expect(delivered.size).toBe(1);
  });
});
