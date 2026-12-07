import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const selects: string[] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };
let rows: unknown[] = [];

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
    from: () => ({
      select: (columns: string) => {
        selects.push(columns);
        const chain: Record<string, unknown> = {};
        const self = () => chain;
        for (const m of ['eq', 'is', 'or', 'order', 'in']) chain[m] = self;
        chain.range = async () => ({ data: rows, error: null });
        chain.maybeSingle = async () => ({ data: null, error: null });
        chain.then = (resolve: (v: unknown) => void) => resolve({ data: rows, error: null });
        return chain;
      },
    }),
  }),
}));

import {
  archiveFormTemplate,
  getFormVersionsByIds,
  getLatestPublishedVersions,
  publishFormDraft,
  saveFormDraft,
  saveFormTemplate,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  selects.length = 0;
  rows = [];
  rpcResult = { data: null, error: null };
});

describe('form writes', () => {
  it('create and rename a form through save_form_template', async () => {
    rpcResult = { data: ID2, error: null };
    const created = await saveFormTemplate({
      organization_id: ID,
      location_id: null,
      kind: 'checklist',
      name: 'Pool opening',
    });
    expect(created).toEqual({ ok: true, data: ID2 });
    await saveFormTemplate(
      { organization_id: ID, location_id: null, kind: 'checklist', name: 'New name' },
      ID2,
    );
    expect(calls.map((c) => c.args.p_template_id)).toEqual([null, ID2]);
    expect(calls[0]).toMatchObject({
      name: 'save_form_template',
      args: {
        p_organization_id: ID,
        p_location_id: null,
        p_kind: 'checklist',
        p_name: 'Pool opening',
      },
    });
  });

  it('save, publish and archive call their RPCs with the plain arguments', async () => {
    const fields = [{ key: 'a', label: 'A', type: 'text' as const }];
    await saveFormDraft({ template_id: ID, fields });
    await publishFormDraft(ID);
    await archiveFormTemplate(ID, true);
    expect(calls).toEqual([
      { name: 'save_form_draft', args: { p_template_id: ID, p_fields: fields } },
      { name: 'publish_form_draft', args: { p_template_id: ID } },
      { name: 'archive_form_template', args: { p_template_id: ID, p_archived: true } },
    ]);
  });

  it('maps a refusal to plain words, including the write limit', async () => {
    rpcResult = { data: null, error: { code: 'PT429', message: 'slow down' } };
    const slow = await publishFormDraft(ID);
    expect(slow.ok).toBe(false);
    if (!slow.ok) expect(slow.message).toContain('too fast');
    rpcResult = { data: null, error: { code: '22023', message: 'there is no draft to publish' } };
    const none = await publishFormDraft(ID);
    expect(none.ok).toBe(false);
    if (!none.ok) expect(none.message).toContain('no draft');
    rpcResult = { data: null, error: { code: '42501', message: 'not allowed' } };
    const denied = await archiveFormTemplate(ID, true);
    expect(denied).toEqual({ ok: false, message: 'You are not allowed to do that.' });
  });
});

describe('form reads', () => {
  it('returns the newest published version of each form', async () => {
    rows = [
      { id: 'v2', template_id: ID, version: 2, status: 'published', published_at: 'x', fields: [] },
      { id: 'v1', template_id: ID, version: 1, status: 'published', published_at: 'x', fields: [] },
      {
        id: 'w1',
        template_id: ID2,
        version: 1,
        status: 'published',
        published_at: 'x',
        fields: [],
      },
    ];
    const res = await getLatestPublishedVersions('o', [ID, ID2]);
    expect(res.ok && [...res.data.values()].map((v) => v.id)).toEqual(['v2', 'w1']);
  });

  it('shows fields that do not parse as no fields, and never selects with *', async () => {
    rows = [
      {
        id: 'v1',
        template_id: ID,
        version: 1,
        status: 'published',
        published_at: 'x',
        fields: [{ key: 'Bad Key', label: 'x', type: 'text' }],
        form_templates: { name: 'Pool', kind: 'checklist' },
      },
    ];
    const res = await getFormVersionsByIds('o', ['v1']);
    expect(res.ok && res.data[0]).toMatchObject({ fields: [], template_name: 'Pool' });
    for (const columns of selects) expect(columns).not.toContain('*');
  });

  it('asks for nothing when given no ids', async () => {
    expect(await getFormVersionsByIds('o', [])).toEqual({ ok: true, data: [] });
    expect(selects).toHaveLength(0);
  });
});
