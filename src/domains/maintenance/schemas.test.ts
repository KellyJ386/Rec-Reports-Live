import { describe, expect, it } from 'vitest';
import {
  assetSaveSchema,
  assetStatusSchema,
  categorySaveSchema,
  planSaveSchema,
  problemReportSchema,
  requestAcceptSchema,
  requestDeclineSchema,
  spaceWarningsSchema,
  workOrderCancelSchema,
  workOrderCreateSchema,
  workOrderNoteSchema,
  workOrderUpdateSchema,
} from './schemas';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

function firstMessage(r: { success: boolean; error?: { issues: { message: string }[] } }) {
  return r.error?.issues[0]?.message;
}

describe('problemReportSchema', () => {
  const report = {
    location_id: ID,
    summary: 'The hand dryer will not start',
    urgency: 'normal',
    client_submission_id: ID2,
  };
  it('accepts a report with or without a space and an asset', () => {
    expect(problemReportSchema.safeParse(report).success).toBe(true);
    expect(problemReportSchema.safeParse({ ...report, space_id: ID, asset_id: ID2 }).success).toBe(
      true,
    );
    expect(
      problemReportSchema.safeParse({ ...report, space_id: null, asset_id: null }).success,
    ).toBe(true);
  });
  it('holds the summary to 1 to 2000 characters after trimming, without repeating it', () => {
    expect(problemReportSchema.safeParse({ ...report, summary: '   ' }).success).toBe(false);
    expect(problemReportSchema.safeParse({ ...report, summary: 'x'.repeat(2000) }).success).toBe(
      true,
    );
    const long = problemReportSchema.safeParse({ ...report, summary: 'SECRET'.repeat(400) });
    expect(long.success).toBe(false);
    expect(firstMessage(long)).toBe('Describe the problem in 1 to 2000 characters');
    expect(firstMessage(long)).not.toMatch(/SECRET/);
  });
  it('needs one of the three urgencies, a submission id and refuses unknown keys', () => {
    expect(problemReportSchema.safeParse({ ...report, urgency: 'high' }).success).toBe(false);
    expect(problemReportSchema.safeParse({ ...report, client_submission_id: 'x' }).success).toBe(
      false,
    );
    expect(problemReportSchema.safeParse({ ...report, extra: 1 }).success).toBe(false);
  });
});

describe('requestDeclineSchema and requestAcceptSchema', () => {
  it('needs a reason of 1 to 500 characters', () => {
    expect(requestDeclineSchema.safeParse({ request_id: ID, reason: 'Not ours' }).success).toBe(
      true,
    );
    expect(requestDeclineSchema.safeParse({ request_id: ID, reason: ' ' }).success).toBe(false);
    expect(
      requestDeclineSchema.safeParse({ request_id: ID, reason: 'x'.repeat(501) }).success,
    ).toBe(false);
  });
  it('accepts an optional priority, due date and owner, and refuses a bad date', () => {
    const base = { request_id: ID, title: 'Fix dryer' };
    expect(requestAcceptSchema.safeParse(base).success).toBe(true);
    expect(
      requestAcceptSchema.safeParse({
        ...base,
        priority: 'high',
        due_on: '2026-12-20',
        assigned_person_id: ID2,
        description: 'Check the fuse',
      }).success,
    ).toBe(true);
    expect(requestAcceptSchema.safeParse({ ...base, due_on: '2026-02-30' }).success).toBe(false);
    expect(requestAcceptSchema.safeParse({ ...base, priority: 'critical' }).success).toBe(false);
    expect(requestAcceptSchema.safeParse({ ...base, title: '' }).success).toBe(false);
  });
});

describe('work order schemas', () => {
  const create = { location_id: ID, title: 'Replace filter', priority: 'normal' };
  it('creates with the database limits', () => {
    expect(workOrderCreateSchema.safeParse(create).success).toBe(true);
    expect(workOrderCreateSchema.safeParse({ ...create, title: 'x'.repeat(201) }).success).toBe(
      false,
    );
    expect(
      workOrderCreateSchema.safeParse({ ...create, description: 'x'.repeat(2001) }).success,
    ).toBe(false);
    expect(workOrderCreateSchema.safeParse({ ...create, priority: 'urgentest' }).success).toBe(
      false,
    );
  });
  it('updates with a working status only (cancel is its own call)', () => {
    const update = {
      work_order_id: ID,
      title: 'T',
      priority: 'low',
      status: 'on_hold',
    };
    expect(workOrderUpdateSchema.safeParse(update).success).toBe(true);
    expect(workOrderUpdateSchema.safeParse({ ...update, status: 'cancelled' }).success).toBe(false);
  });
  it('needs a note, a status or the parts used', () => {
    const base = { work_order_id: ID, client_submission_id: ID };
    const none = workOrderNoteSchema.safeParse({ ...base, note: '  ', parts_used: null });
    expect(none.success).toBe(false);
    expect(firstMessage(none)).toBe('Add a note, a status or the parts used');
    expect(workOrderNoteSchema.safeParse({ ...base, status: 'done' }).success).toBe(true);
    expect(workOrderNoteSchema.safeParse({ ...base, parts_used: '2 belts' }).success).toBe(true);
    expect(workOrderNoteSchema.safeParse({ ...base, parts_used: 'x'.repeat(501) }).success).toBe(
      false,
    );
    expect(workOrderNoteSchema.safeParse({ ...base, note: 'x'.repeat(2001) }).success).toBe(false);
    expect(workOrderNoteSchema.safeParse({ ...base, status: 'cancelled' }).success).toBe(false);
  });
  it("needs the form's submission id (a retry is one note)", () => {
    expect(workOrderNoteSchema.safeParse({ work_order_id: ID, status: 'done' }).success).toBe(
      false,
    );
    expect(
      workOrderNoteSchema.safeParse({
        work_order_id: ID,
        status: 'done',
        client_submission_id: 'not-an-id',
      }).success,
    ).toBe(false);
  });
  it('cancels with an optional note up to 2000 characters', () => {
    expect(workOrderCancelSchema.safeParse({ work_order_id: ID }).success).toBe(true);
    expect(
      workOrderCancelSchema.safeParse({ work_order_id: ID, note: 'x'.repeat(2001) }).success,
    ).toBe(false);
  });
});

describe('asset schemas', () => {
  const asset = { location_id: ID, category_id: ID2, name: 'Dehumidifier 2' };
  it('limits the name, tag, make, model, serial and the install date', () => {
    expect(assetSaveSchema.safeParse(asset).success).toBe(true);
    expect(assetSaveSchema.safeParse({ ...asset, name: ' ' }).success).toBe(false);
    expect(assetSaveSchema.safeParse({ ...asset, name: 'x'.repeat(201) }).success).toBe(false);
    expect(assetSaveSchema.safeParse({ ...asset, tag: 'x'.repeat(51) }).success).toBe(false);
    expect(assetSaveSchema.safeParse({ ...asset, make: 'x'.repeat(101) }).success).toBe(false);
    expect(assetSaveSchema.safeParse({ ...asset, serial: 'x'.repeat(101) }).success).toBe(false);
    expect(assetSaveSchema.safeParse({ ...asset, installed_on: '2020-13-01' }).success).toBe(false);
    expect(assetSaveSchema.safeParse({ ...asset, installed_on: '2020-01-31' }).success).toBe(true);
  });
  it('asks for a reason with out of service, and only then', () => {
    const out = assetStatusSchema.safeParse({ asset_id: ID, status: 'out_of_service' });
    expect(out.success).toBe(false);
    expect(firstMessage(out)).toBe('Say why it is out of service (1 to 500 characters)');
    expect(
      assetStatusSchema.safeParse({ asset_id: ID, status: 'out_of_service', reason: 'Belt broke' })
        .success,
    ).toBe(true);
    expect(
      assetStatusSchema.safeParse({
        asset_id: ID,
        status: 'out_of_service',
        reason: 'x'.repeat(501),
      }).success,
    ).toBe(false);
    expect(
      assetStatusSchema.safeParse({ asset_id: ID, status: 'in_service', reason: 'why' }).success,
    ).toBe(false);
    expect(assetStatusSchema.safeParse({ asset_id: ID, status: 'in_service' }).success).toBe(true);
    expect(
      assetStatusSchema.safeParse({ asset_id: ID, status: 'retired', reason: null }).success,
    ).toBe(true);
  });
  it('limits a category label and its order', () => {
    const cat = { organization_id: ID, label: 'Lifts' };
    expect(categorySaveSchema.safeParse(cat).success).toBe(true);
    expect(categorySaveSchema.safeParse({ ...cat, label: 'x'.repeat(101) }).success).toBe(false);
    expect(categorySaveSchema.safeParse({ ...cat, sort_order: 100001 }).success).toBe(false);
    expect(categorySaveSchema.safeParse({ ...cat, sort_order: Number.NaN }).success).toBe(false);
  });
});

describe('planSaveSchema', () => {
  const plan = {
    asset_id: ID,
    title: 'Change filters',
    interval_count: 3,
    interval_unit: 'month',
    next_due_on: '2027-01-15',
    priority: 'normal',
  };
  it('accepts every unit and holds the interval to 1 to 365', () => {
    for (const unit of ['day', 'week', 'month']) {
      expect(planSaveSchema.safeParse({ ...plan, interval_unit: unit }).success).toBe(true);
    }
    expect(planSaveSchema.safeParse({ ...plan, interval_unit: 'year' }).success).toBe(false);
    expect(planSaveSchema.safeParse({ ...plan, interval_count: 0 }).success).toBe(false);
    expect(planSaveSchema.safeParse({ ...plan, interval_count: 366 }).success).toBe(false);
    expect(planSaveSchema.safeParse({ ...plan, interval_count: Number.NaN }).success).toBe(false);
    expect(planSaveSchema.safeParse({ ...plan, next_due_on: '' }).success).toBe(false);
    expect(planSaveSchema.safeParse({ ...plan, default_assignee_person_id: ID2 }).success).toBe(
      true,
    );
  });
});

describe('spaceWarningsSchema', () => {
  it('needs an end after the start', () => {
    const q = {
      location_id: ID,
      space_id: ID2,
      start_at: '2026-12-12T10:00:00Z',
      end_at: '2026-12-12T11:00:00Z',
    };
    expect(spaceWarningsSchema.safeParse(q).success).toBe(true);
    expect(spaceWarningsSchema.safeParse({ ...q, end_at: q.start_at }).success).toBe(false);
  });
});
