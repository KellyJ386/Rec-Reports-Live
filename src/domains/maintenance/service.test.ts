import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const filters: [string, unknown][] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };
let rows: unknown[] = [];

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
    from: (table: string) => ({
      select: (columns: string) => {
        filters.push(['from', [table, columns]]);
        const chain: Record<string, unknown> = {};
        for (const m of ['eq', 'is', 'in', 'lt', 'order']) {
          chain[m] = (...a: unknown[]) => {
            filters.push([m, a]);
            return chain;
          };
        }
        chain.range = async () => ({ data: rows, error: null });
        chain.maybeSingle = async () => ({ data: rows[0] ?? null, error: null });
        return chain;
      },
    }),
  }),
}));

import {
  acceptRequest,
  addWorkOrderUpdate,
  archiveAsset,
  archiveCategory,
  archivePlan,
  bookingSpaceWarnings,
  cancelWorkOrder,
  createWorkOrder,
  declineRequest,
  findProblemBySubmission,
  getAsset,
  getRequest,
  getWorkOrder,
  listAssets,
  listCategories,
  listPlans,
  listRequests,
  listWorkOrderUpdates,
  listWorkOrders,
  reportProblem,
  saveAsset,
  saveCategory,
  savePlan,
  setAssetStatus,
  updateWorkOrder,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  filters.length = 0;
  rows = [];
  rpcResult = { data: null, error: null };
});

describe('maintenance service: writes call the RPC with every argument', () => {
  it('report_maintenance_problem trims the summary and sends the submission id', async () => {
    rpcResult = { data: ID2, error: null };
    const res = await reportProblem({
      location_id: ID,
      summary: '  Dryer will not start ',
      urgency: 'urgent',
      space_id: null,
      asset_id: ID2,
      client_submission_id: ID,
    });
    expect(res).toEqual({ ok: true, data: ID2 });
    expect(calls[0]).toEqual({
      name: 'report_maintenance_problem',
      args: {
        p_location_id: ID,
        p_summary: 'Dryer will not start',
        p_client_submission_id: ID,
        p_urgency: 'urgent',
        p_space_id: undefined,
        p_asset_id: ID2,
      },
    });
  });

  it('decline and accept pass the reason, owner, priority and due date', async () => {
    await declineRequest({ request_id: ID, reason: ' Not ours ' });
    rpcResult = { data: ID2, error: null };
    const res = await acceptRequest({
      request_id: ID,
      title: ' Fix dryer ',
      priority: 'high',
      due_on: '2026-12-20',
      assigned_person_id: ID2,
      description: '  ',
    });
    expect(res).toEqual({ ok: true, data: ID2 });
    expect(calls[0]).toEqual({
      name: 'decline_maintenance_request',
      args: { p_request_id: ID, p_reason: 'Not ours' },
    });
    expect(calls[1]).toEqual({
      name: 'create_work_order_from_request',
      args: {
        p_request_id: ID,
        p_title: 'Fix dryer',
        p_priority: 'high',
        p_due_on: '2026-12-20',
        p_assigned_person_id: ID2,
        p_description: undefined,
      },
    });
  });

  it('create, update, note and cancel a work order', async () => {
    rpcResult = { data: ID2, error: null };
    await createWorkOrder({ location_id: ID, title: ' Belt ', priority: 'low' });
    await updateWorkOrder({
      work_order_id: ID,
      title: 'Belt',
      description: ' ',
      priority: 'normal',
      due_on: null,
      assigned_person_id: null,
      status: 'in_progress',
    });
    await addWorkOrderUpdate({
      work_order_id: ID,
      note: ' done ',
      status: 'done',
      parts_used: null,
      client_submission_id: ID2,
    });
    await cancelWorkOrder({ work_order_id: ID, note: null });
    expect(calls.map((c) => c.name)).toEqual([
      'create_work_order',
      'update_work_order',
      'add_work_order_update',
      'cancel_work_order',
    ]);
    // update_work_order is a full replace: blank text and no owner are sent as null.
    expect(calls[1]?.args).toEqual({
      p_work_order_id: ID,
      p_title: 'Belt',
      p_description: null,
      p_priority: 'normal',
      p_due_on: null,
      p_assigned_person_id: null,
      p_status: 'in_progress',
    });
    expect(calls[2]?.args).toMatchObject({
      p_note: 'done',
      p_status: 'done',
      p_parts_used: undefined,
      p_client_submission_id: ID2,
    });
  });

  it('assets: save, status and archive', async () => {
    rpcResult = { data: ID2, error: null };
    await saveAsset({
      location_id: ID,
      category_id: ID2,
      name: ' Pump ',
      tag: ' ',
      make: 'Acme',
      installed_on: '2024-05-01',
    });
    await setAssetStatus({ asset_id: ID, status: 'out_of_service', reason: ' Leaking ' });
    await archiveAsset(ID, true);
    expect(calls[0]?.args).toMatchObject({
      p_location_id: ID,
      p_category_id: ID2,
      p_name: 'Pump',
      p_tag: undefined,
      p_make: 'Acme',
      p_installed_on: '2024-05-01',
    });
    expect(calls[1]).toEqual({
      name: 'set_asset_status',
      args: { p_asset_id: ID, p_status: 'out_of_service', p_reason: 'Leaking' },
    });
    expect(calls[2]).toEqual({ name: 'archive_asset', args: { p_asset_id: ID, p_archived: true } });
  });

  it('categories and plans', async () => {
    rpcResult = { data: ID2, error: null };
    await saveCategory({ organization_id: ID, label: ' Lifts ', sort_order: 5 });
    await archiveCategory(ID, false);
    await savePlan({
      asset_id: ID,
      title: ' Filters ',
      interval_count: 3,
      interval_unit: 'month',
      next_due_on: '2027-01-15',
      priority: 'normal',
    });
    await archivePlan(ID, true);
    expect(calls.map((c) => c.name)).toEqual([
      'save_asset_category',
      'archive_asset_category',
      'save_maintenance_plan',
      'archive_maintenance_plan',
    ]);
    expect(calls[0]?.args).toMatchObject({ p_label: 'Lifts', p_sort_order: 5 });
    expect(calls[2]?.args).toMatchObject({
      p_title: 'Filters',
      p_interval_count: 3,
      p_interval_unit: 'month',
      p_next_due_on: '2027-01-15',
      p_default_assignee_person_id: undefined,
    });
  });

  it('booking_space_warnings returns the rows and an empty list for none', async () => {
    rpcResult = { data: null, error: null };
    const none = await bookingSpaceWarnings({
      location_id: ID,
      space_id: ID2,
      start_at: '2026-12-12T10:00:00Z',
      end_at: '2026-12-12T11:00:00Z',
    });
    expect(none).toEqual({ ok: true, data: [] });
    expect(calls[0]).toEqual({
      name: 'booking_space_warnings',
      args: {
        p_location_id: ID,
        p_space_id: ID2,
        p_start: '2026-12-12T10:00:00Z',
        p_end: '2026-12-12T11:00:00Z',
      },
    });
  });

  it('a refusal becomes a plain sentence', async () => {
    rpcResult = {
      data: null,
      error: { code: '22023', message: 'this request was already handled' },
    };
    expect(await declineRequest({ request_id: ID, reason: 'x' })).toEqual({
      ok: false,
      message: 'Someone already handled this request. Reload the page.',
    });
    rpcResult = { data: null, error: { code: '42501', message: 'not allowed' } };
    expect(await setAssetStatus({ asset_id: ID, status: 'in_service' })).toEqual({
      ok: false,
      message: 'You are not allowed to do that.',
    });
    rpcResult = { data: null, error: { code: 'PT429', message: 'slow down' } };
    expect(
      (
        await reportProblem({
          location_id: ID,
          summary: 'x',
          urgency: 'low',
          client_submission_id: ID,
        })
      ).ok,
    ).toBe(false);
  });
});

describe('maintenance service: reads', () => {
  it('lists assets of a location with the filters, never selecting *', async () => {
    rows = [{ id: ID }];
    const res = await listAssets('org', ID, {
      categoryId: ID2,
      status: 'out_of_service',
      spaceId: ID,
    });
    expect(res.ok && res.data).toEqual([{ id: ID }]);
    expect(filters).toContainEqual(['eq', ['organization_id', 'org']]);
    expect(filters).toContainEqual(['eq', ['location_id', ID]]);
    expect(filters).toContainEqual(['is', ['archived_at', null]]);
    expect(filters).toContainEqual(['eq', ['category_id', ID2]]);
    expect(filters).toContainEqual(['eq', ['status', 'out_of_service']]);
    expect(filters).toContainEqual(['eq', ['space_id', ID]]);
    const from = filters.find((f) => f[0] === 'from');
    expect(JSON.stringify(from)).not.toMatch(/\*/);
  });

  it('includes archived assets and categories only when asked', async () => {
    await listAssets('org', ID, { includeArchived: true });
    expect(filters.some((f) => f[0] === 'is')).toBe(false);
    filters.length = 0;
    await listCategories('org');
    expect(filters).toContainEqual(['is', ['archived_at', null]]);
  });

  it('filters work orders by status, owner, asset and due date', async () => {
    await listWorkOrders('org', {
      locationId: ID,
      working: true,
      assignedPersonId: ID2,
      assetId: ID,
      dueBefore: '2026-12-12',
    });
    expect(filters).toContainEqual(['in', ['status', ['open', 'in_progress', 'on_hold']]]);
    expect(filters).toContainEqual(['eq', ['assigned_person_id', ID2]]);
    expect(filters).toContainEqual(['eq', ['asset_id', ID]]);
    expect(filters).toContainEqual(['lt', ['due_on', '2026-12-12']]);
  });

  it('filters requests by reporter and status, newest first', async () => {
    await listRequests('org', { reportedByPersonId: ID, status: 'new' });
    expect(filters).toContainEqual(['eq', ['reported_by_person_id', ID]]);
    expect(filters).toContainEqual(['eq', ['status', 'new']]);
    expect(filters).toContainEqual(['order', ['created_at', { ascending: false }]]);
  });

  it('one row, or null when it is not visible', async () => {
    rows = [];
    expect(await getAsset('org', ID)).toEqual({ ok: true, data: null });
    expect(await getRequest('org', ID)).toEqual({ ok: true, data: null });
    expect(await getWorkOrder('org', ID)).toEqual({ ok: true, data: null });
    rows = [{ id: ID }];
    expect(await getWorkOrder('org', ID)).toEqual({ ok: true, data: { id: ID } });
    await listWorkOrderUpdates('org', ID);
    await listPlans('org', ID, true);
    expect(filters).toContainEqual(['eq', ['work_order_id', ID]]);
  });
});

describe('findProblemBySubmission (offline replays)', () => {
  it("looks up this person's report by submission id", async () => {
    rows = [{ id: ID }];
    expect(await findProblemBySubmission(ID, ID, ID)).toEqual({ ok: true, data: ID });
    expect(filters).toEqual([
      ['from', ['maintenance_requests', 'id']],
      ['eq', ['organization_id', ID]],
      ['eq', ['reported_by_person_id', ID]],
      ['eq', ['client_submission_id', ID]],
    ]);
  });
  it('answers null when nothing arrived yet', async () => {
    rows = [];
    expect(await findProblemBySubmission(ID, ID, ID)).toEqual({ ok: true, data: null });
  });
});
