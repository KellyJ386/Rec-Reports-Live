import { readFileSync } from 'node:fs';
import { beforeEach, describe, expect, it, vi } from 'vitest';

const calls: { name: string; args: Record<string, unknown> }[] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };
vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
  }),
}));

import {
  PRESETS,
  PRESET_KEYS,
  isEmptyPlan,
  parseResultParam,
  resultParam,
  parseLines,
  planFromForm,
  presetFor,
  resultText,
} from './logic';
import { MAX_PER_LIST, SPACE_KINDS, customerSchema, quickSetupSchema } from './schemas';
import { applyQuickSetup, createCustomerOrganization } from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const CUSTOMER = {
  name: 'Town Recreation',
  location_name: 'Main building',
  timezone: 'America/New_York',
  first_name: 'Ann',
  last_name: 'Admin',
  email: 'ann@example.com',
};

const form = (fields: Record<string, string | string[]>) => ({
  get: (n: string) => ([fields[n] ?? ''].flat()[0] ?? '') as string,
  all: (n: string) => (fields[n] === undefined ? [] : [fields[n] as string | string[]].flat()),
});

beforeEach(() => {
  calls.length = 0;
  rpcResult = { data: null, error: null };
});

describe('presets', () => {
  it('are each a plan the database takes, with no name twice', () => {
    for (const key of PRESET_KEYS) {
      const p = PRESETS[key];
      const plan = {
        spaces: [...p.spaces],
        job_titles: [...p.jobTitles],
        positions: [...p.jobTitles],
        checklists: [...p.checklists],
        readings: [...p.readings],
        modules_off: [],
      };
      expect(quickSetupSchema.safeParse({ location_id: ID, plan }).success, key).toBe(true);
      for (const names of [p.spaces.map((s) => s.name), p.jobTitles, p.checklists, p.readings]) {
        expect(new Set(names.map((n) => n.toLowerCase())).size, key).toBe(names.length);
      }
    }
  });
  it('use the space kinds every organization starts with', () => {
    const sql = readFileSync(
      'supabase/migrations/20261111000100_organizations_and_resources.sql',
      'utf8',
    );
    for (const k of SPACE_KINDS) expect(sql).toContain(`(new.id, '${k}'`);
  });
  it('ignores a type that is not on the list', () => {
    expect(presetFor('ice_rink')).toBe('ice_rink');
    expect(presetFor('toString')).toBeNull();
    expect(presetFor(undefined)).toBeNull();
  });
});

describe('the quick setup form', () => {
  it('takes one name per line, once', () => {
    expect(parseLines('Lifeguard\r\n\n lifeguard \nFront desk')).toEqual([
      'Lifeguard',
      'Front desk',
    ]);
  });
  it('sends only ticked spaces with a name, and turns off only modules it showed', () => {
    const plan = planFromForm(
      form({
        space_rows: '4',
        space_on_0: 'yes',
        space_name_0: 'Pool',
        space_kind_0: 'pool',
        space_count_0: 'yes',
        space_name_1: 'Not ticked',
        space_kind_1: 'room',
        space_on_2: 'yes',
        space_name_2: ' ',
        space_kind_2: 'room',
        space_on_3: 'yes',
        space_name_3: 'Room 1',
        space_kind_3: 'room',
        job_titles: 'Lifeguard',
        checklists: ['pool_opening'],
        module_shown: ['billing', 'tasks'],
        module_on: ['tasks'],
      }),
    );
    expect(plan).toEqual({
      spaces: [
        { kind: 'pool', name: 'Pool', count: true },
        { kind: 'room', name: 'Room 1', count: false },
      ],
      job_titles: ['Lifeguard'],
      positions: [],
      checklists: ['pool_opening'],
      readings: [],
      modules_off: ['billing'],
    });
    expect(isEmptyPlan(plan)).toBe(false);
    expect(isEmptyPlan(planFromForm(form({})))).toBe(true);
  });
  it('refuses more than the database takes', () => {
    const plan = {
      ...planFromForm(form({})),
      job_titles: Array.from({ length: MAX_PER_LIST + 1 }, (_, i) => `Title ${i}`),
    };
    expect(quickSetupSchema.safeParse({ location_id: ID, plan }).success).toBe(false);
  });
  it('carries only known counts in the address', () => {
    const rows = [
      { item: 'spaces', added: 2, kept: 1 },
      { item: 'modules_off', added: 0, kept: 3 },
    ];
    expect(resultParam(rows)).toBe('spaces.2.1-modules_off.0.3');
    expect(parseResultParam(resultParam(rows))).toEqual(rows);
    for (const bad of [undefined, '', 'hello', 'spaces.2', 'toString.1.1', 'spaces.1.1-<b>.1.1']) {
      expect(parseResultParam(bad)).toBeNull();
    }
  });
  it('says what was added and what was there', () => {
    expect(
      resultText([
        { item: 'spaces', added: 2, kept: 1 },
        { item: 'job_titles', added: 1, kept: 2 },
        { item: 'readings', added: 0, kept: 0 },
      ]),
    ).toBe('Done: 2 spaces, 1 job title. 3 were already there.');
    expect(resultText([{ item: 'spaces', added: 0, kept: 1 }])).toBe(
      'Nothing new to add. 1 was already there.',
    );
  });
});

describe('quick setup services', () => {
  it('creates a customer in one call and names the three ids', async () => {
    rpcResult = {
      data: [{ organization_id: 'o', location_id: 'l', person_id: 'p' }],
      error: null,
    };
    expect(await createCustomerOrganization(CUSTOMER)).toEqual({
      ok: true,
      data: { organizationId: 'o', locationId: 'l', personId: 'p' },
    });
    expect(calls.map((c) => c.name)).toEqual(['create_customer_organization']);
    expect(customerSchema.safeParse(CUSTOMER).success).toBe(true);
    expect(customerSchema.safeParse({ ...CUSTOMER, email: 'ann' }).success).toBe(false);
    expect(customerSchema.safeParse({ ...CUSTOMER, timezone: 'Mars/One' }).success).toBe(false);
  });
  it('answers a refusal in plain words', async () => {
    rpcResult = { data: null, error: { code: '42501', message: 'not allowed' } };
    const plan = planFromForm(form({ job_titles: 'Lifeguard' }));
    expect(await applyQuickSetup({ location_id: ID, plan })).toEqual({
      ok: false,
      message: 'You are not allowed to do that.',
    });
  });
});
