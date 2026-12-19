import { describe, expect, it } from 'vitest';
import {
  buildAnswersSchema,
  charLength,
  failedKeys,
  formDraftSaveSchema,
  formFieldSchema,
  formFieldsSchema,
  formTemplateSaveSchema,
  isBlankAnswer,
  isCalendarDate,
  jsonbBytes,
  type FormField,
} from './schemas';

const ID = '11111111-1111-4111-8111-111111111111';
const ok = (s: { safeParse: (v: unknown) => { success: boolean } }, v: unknown) =>
  s.safeParse(v).success;

describe('form field definitions (private.form_fields_problem)', () => {
  const text = { key: 'note', label: 'Note', type: 'text' };

  it('accepts every type with the properties that belong to it', () => {
    expect(ok(formFieldSchema, text)).toBe(true);
    expect(ok(formFieldSchema, { ...text, type: 'long_text', required: true, help: 'x' })).toBe(
      true,
    );
    expect(ok(formFieldSchema, { key: 'n', label: 'N', type: 'number', min: 0, max: 10 })).toBe(
      true,
    );
    expect(
      ok(formFieldSchema, { key: 'n', label: 'N', type: 'number', min: null, max: null }),
    ).toBe(true);
    expect(ok(formFieldSchema, { key: 'n', label: 'N', type: 'number', min: 5, max: 5 })).toBe(
      true,
    );
    expect(ok(formFieldSchema, { key: 'y', label: 'Y', type: 'yes_no' })).toBe(true);
    expect(
      ok(formFieldSchema, { key: 'p', label: 'P', type: 'pass_fail', fail_creates_task: true }),
    ).toBe(true);
    expect(
      ok(formFieldSchema, { key: 'p', label: 'P', type: 'pass_fail', fail_creates_task: false }),
    ).toBe(true);
    expect(ok(formFieldSchema, { key: 'c', label: 'C', type: 'choice', options: ['a', 'b'] })).toBe(
      true,
    );
    expect(
      ok(formFieldSchema, { key: 'm', label: 'M', type: 'multi_choice', options: ['a'] }),
    ).toBe(true);
    expect(ok(formFieldSchema, { key: 'd', label: 'D', type: 'date' })).toBe(true);
    expect(ok(formFieldSchema, { key: 't', label: 'T', type: 'time' })).toBe(true);
  });

  it('refuses properties the database does not know, and a type that is not listed', () => {
    expect(ok(formFieldSchema, { ...text, extra: 1 })).toBe(false);
    expect(ok(formFieldSchema, { ...text, type: 'photo' })).toBe(false);
    expect(ok(formFieldSchema, { key: 'x', label: 'X' })).toBe(false);
    expect(ok(formFieldSchema, 'text')).toBe(false);
  });

  it('checks the key pattern: lowercase, starts with a letter, at most 63 characters', () => {
    expect(ok(formFieldSchema, { ...text, key: 'a' })).toBe(true);
    expect(ok(formFieldSchema, { ...text, key: 'a'.repeat(63) })).toBe(true);
    expect(ok(formFieldSchema, { ...text, key: 'a'.repeat(64) })).toBe(false);
    for (const key of ['', '1a', '_a', 'A', 'a-b', 'a b', 'a.b', 'é']) {
      expect(ok(formFieldSchema, { ...text, key })).toBe(false);
    }
    expect(ok(formFieldSchema, { ...text, key: 'a_b2' })).toBe(true);
    expect(ok(formFieldSchema, { ...text, key: 7 })).toBe(false);
  });

  it('needs a label of 1 to 200 characters once spaces are trimmed', () => {
    expect(ok(formFieldSchema, { ...text, label: '' })).toBe(false);
    expect(ok(formFieldSchema, { ...text, label: '   ' })).toBe(false);
    expect(ok(formFieldSchema, { ...text, label: ' x ' })).toBe(true);
    expect(ok(formFieldSchema, { ...text, label: 'x'.repeat(200) })).toBe(true);
    expect(ok(formFieldSchema, { ...text, label: 'x'.repeat(201) })).toBe(false);
    expect(ok(formFieldSchema, { ...text, label: ` ${'x'.repeat(200)} ` })).toBe(true);
    expect(ok(formFieldSchema, { ...text, label: '😀'.repeat(200) })).toBe(true);
    expect(ok(formFieldSchema, { ...text, label: 7 })).toBe(false);
  });

  it('counts characters, not UTF-16 units, as the database does', () => {
    expect(charLength('😀😀')).toBe(2);
    expect('😀😀'.length).toBe(4);
  });

  it('requires boolean required and fail_creates_task, and a help of at most 500 characters', () => {
    expect(ok(formFieldSchema, { ...text, required: 'yes' })).toBe(false);
    expect(ok(formFieldSchema, { ...text, required: null })).toBe(false);
    expect(ok(formFieldSchema, { ...text, help: '' })).toBe(true);
    expect(ok(formFieldSchema, { ...text, help: 'h'.repeat(500) })).toBe(true);
    expect(ok(formFieldSchema, { ...text, help: 'h'.repeat(501) })).toBe(false);
    expect(ok(formFieldSchema, { ...text, help: 5 })).toBe(false);
    expect(
      ok(formFieldSchema, { key: 'p', label: 'P', type: 'pass_fail', fail_creates_task: 'yes' }),
    ).toBe(false);
  });

  it('allows fail_creates_task on pass_fail only', () => {
    expect(ok(formFieldSchema, { ...text, fail_creates_task: true })).toBe(false);
    expect(ok(formFieldSchema, { ...text, fail_creates_task: false })).toBe(false);
    expect(
      ok(formFieldSchema, { key: 'y', label: 'Y', type: 'yes_no', fail_creates_task: true }),
    ).toBe(false);
  });

  it('allows fail_creates_work_order on pass_fail only, with an optional asset that goes with it', () => {
    const pf = { key: 'p', label: 'P', type: 'pass_fail' };
    expect(ok(formFieldSchema, { ...pf, fail_creates_work_order: true })).toBe(true);
    expect(
      ok(formFieldSchema, { ...pf, fail_creates_work_order: true, fail_creates_task: true }),
    ).toBe(true);
    expect(ok(formFieldSchema, { ...pf, fail_creates_work_order: true, asset_id: ID })).toBe(true);
    expect(ok(formFieldSchema, { ...pf, fail_creates_work_order: 'yes' })).toBe(false);
    expect(ok(formFieldSchema, { ...text, fail_creates_work_order: true })).toBe(false);
    expect(ok(formFieldSchema, { ...pf, asset_id: ID })).toBe(false);
    expect(ok(formFieldSchema, { ...pf, fail_creates_work_order: false, asset_id: ID })).toBe(
      false,
    );
    expect(ok(formFieldSchema, { ...pf, fail_creates_work_order: true, asset_id: 'x' })).toBe(
      false,
    );
  });

  it('needs 1 to 50 distinct options of 1 to 200 characters on choice types, and none elsewhere', () => {
    const choice = { key: 'c', label: 'C', type: 'choice' };
    expect(ok(formFieldSchema, choice)).toBe(false);
    expect(ok(formFieldSchema, { ...choice, options: [] })).toBe(false);
    expect(ok(formFieldSchema, { ...choice, options: ['a'] })).toBe(true);
    expect(
      ok(formFieldSchema, { ...choice, options: Array.from({ length: 50 }, (_, i) => `o${i}`) }),
    ).toBe(true);
    expect(
      ok(formFieldSchema, { ...choice, options: Array.from({ length: 51 }, (_, i) => `o${i}`) }),
    ).toBe(false);
    expect(ok(formFieldSchema, { ...choice, options: ['a', 'a'] })).toBe(false);
    expect(ok(formFieldSchema, { ...choice, options: ['a', 'A'] })).toBe(true);
    expect(ok(formFieldSchema, { ...choice, options: [''] })).toBe(false);
    expect(ok(formFieldSchema, { ...choice, options: ['  '] })).toBe(false);
    expect(ok(formFieldSchema, { ...choice, options: ['x'.repeat(200)] })).toBe(true);
    expect(ok(formFieldSchema, { ...choice, options: ['x'.repeat(201)] })).toBe(false);
    expect(ok(formFieldSchema, { ...choice, options: [1] })).toBe(false);
    expect(ok(formFieldSchema, { ...choice, options: 'a' })).toBe(false);
    expect(ok(formFieldSchema, { ...choice, type: 'multi_choice', options: ['a', 'b'] })).toBe(
      true,
    );
    expect(ok(formFieldSchema, { ...text, options: ['a'] })).toBe(false);
    expect(ok(formFieldSchema, { key: 'n', label: 'N', type: 'number', options: ['a'] })).toBe(
      false,
    );
  });

  it('allows min and max on number only, and min at most max', () => {
    const num = { key: 'n', label: 'N', type: 'number' };
    expect(ok(formFieldSchema, { ...num, min: 6, max: 5 })).toBe(false);
    expect(ok(formFieldSchema, { ...num, min: -1.5, max: 2.5 })).toBe(true);
    expect(ok(formFieldSchema, { ...num, min: 'a' })).toBe(false);
    expect(ok(formFieldSchema, { ...num, max: '5' })).toBe(false);
    expect(ok(formFieldSchema, { ...text, min: 1 })).toBe(false);
    expect(ok(formFieldSchema, { ...text, max: null })).toBe(false);
  });
});

describe('form field lists', () => {
  const f = (key: string) => ({ key, label: key, type: 'text' });

  it('needs 1 to 200 fields', () => {
    expect(ok(formFieldsSchema, [])).toBe(false);
    expect(ok(formFieldsSchema, [f('a')])).toBe(true);
    expect(
      ok(
        formFieldsSchema,
        Array.from({ length: 200 }, (_, i) => f(`k${i}`)),
      ),
    ).toBe(true);
    expect(
      ok(
        formFieldsSchema,
        Array.from({ length: 201 }, (_, i) => f(`k${i}`)),
      ),
    ).toBe(false);
    expect(ok(formFieldsSchema, { a: 1 })).toBe(false);
    expect(ok(formFieldsSchema, null)).toBe(false);
  });

  it('refuses a repeated key and names it', () => {
    const r = formFieldsSchema.safeParse([f('a'), f('b'), f('a')]);
    expect(r.success).toBe(false);
    if (!r.success) expect(r.error.issues[0]?.path).toEqual([2, 'key']);
  });

  it('refuses a form over 256 kB', () => {
    const big = Array.from({ length: 200 }, (_, i) => ({
      key: `k${i}`,
      label: 'x',
      type: 'text',
      help: 'h'.repeat(500),
    }));
    expect(ok(formFieldsSchema, big)).toBe(true);
    const wide = Array.from({ length: 200 }, (_, i) => ({
      key: `k${i}`,
      label: 'x',
      type: 'choice',
      options: Array.from({ length: 50 }, (_, j) => `${'o'.repeat(190)}${j}`),
    }));
    expect(ok(formFieldsSchema, wide)).toBe(false);
  });

  it('measures size the way jsonb prints it (a space after : and ,)', () => {
    expect(jsonbBytes({ a: 1, b: [1, 2] })).toBe('{"a": 1, "b": [1, 2]}'.length);
    expect(jsonbBytes('é')).toBe(4);
  });

  it('a draft save needs a form id and valid fields', () => {
    expect(ok(formDraftSaveSchema, { template_id: ID, fields: [f('a')] })).toBe(true);
    expect(ok(formDraftSaveSchema, { template_id: ID, fields: [] })).toBe(false);
    expect(ok(formDraftSaveSchema, { template_id: 'x', fields: [f('a')] })).toBe(false);
    expect(ok(formDraftSaveSchema, { template_id: ID, fields: [f('a')], extra: 1 })).toBe(false);
  });
});

describe('form template save', () => {
  const base = {
    organization_id: ID,
    location_id: null,
    kind: 'checklist',
    name: ' Pool opening ',
  };
  it('trims the name and takes 1 to 100 characters', () => {
    expect(formTemplateSaveSchema.parse(base).name).toBe('Pool opening');
    expect(ok(formTemplateSaveSchema, { ...base, name: '   ' })).toBe(false);
    expect(ok(formTemplateSaveSchema, { ...base, name: 'x'.repeat(100) })).toBe(true);
    expect(ok(formTemplateSaveSchema, { ...base, name: 'x'.repeat(101) })).toBe(false);
  });
  it('takes the three kinds and a location or none', () => {
    for (const kind of ['checklist', 'incident', 'daily_log']) {
      expect(ok(formTemplateSaveSchema, { ...base, kind })).toBe(true);
    }
    expect(ok(formTemplateSaveSchema, { ...base, kind: 'waiver' })).toBe(false);
    expect(ok(formTemplateSaveSchema, { ...base, location_id: ID })).toBe(true);
    expect(ok(formTemplateSaveSchema, { ...base, location_id: 'x' })).toBe(false);
    expect(ok(formTemplateSaveSchema, { ...base, id: ID })).toBe(false);
  });
});

describe('dates', () => {
  it('accepts real calendar dates only', () => {
    expect(isCalendarDate('2026-12-07')).toBe(true);
    expect(isCalendarDate('2028-02-29')).toBe(true);
    expect(isCalendarDate('2026-02-29')).toBe(false);
    expect(isCalendarDate('1900-02-29')).toBe(false);
    expect(isCalendarDate('2000-02-29')).toBe(true);
    expect(isCalendarDate('2026-04-31')).toBe(false);
    expect(isCalendarDate('2026-13-01')).toBe(false);
    expect(isCalendarDate('2026-00-10')).toBe(false);
    expect(isCalendarDate('2026-01-00')).toBe(false);
    expect(isCalendarDate('0000-01-01')).toBe(false);
    expect(isCalendarDate('2026-1-1')).toBe(false);
    expect(isCalendarDate('12/07/2026')).toBe(false);
  });
});

describe('answers (private.form_answers_problem)', () => {
  const fields = [
    { key: 'txt', label: 'Text', type: 'text' },
    { key: 'long', label: 'Long', type: 'long_text' },
    { key: 'num', label: 'Number', type: 'number', min: 0, max: 10 },
    { key: 'yn', label: 'Yes no', type: 'yes_no' },
    { key: 'pf', label: 'Pass fail', type: 'pass_fail', fail_creates_task: true },
    { key: 'pf2', label: 'Other', type: 'pass_fail' },
    { key: 'one', label: 'One', type: 'choice', options: ['red', 'blue'] },
    { key: 'many', label: 'Many', type: 'multi_choice', options: ['a', 'b', 'c'] },
    { key: 'day', label: 'Day', type: 'date' },
    { key: 'at', label: 'At', type: 'time' },
  ] as FormField[];
  const schema = buildAnswersSchema(fields);
  const valid = {
    txt: 'hello',
    long: 'more',
    num: 5,
    yn: true,
    pf: 'pass',
    pf2: 'fail',
    one: 'red',
    many: ['a', 'c'],
    day: '2026-12-07',
    at: '09:30',
  };

  it('accepts a full set of valid answers and an empty set when nothing is required', () => {
    expect(ok(schema, valid)).toBe(true);
    expect(ok(schema, {})).toBe(true);
  });

  it('refuses a key the form does not have', () => {
    expect(ok(schema, { ...valid, other: 'x' })).toBe(false);
    expect(ok(schema, { other: 'x' })).toBe(false);
  });

  it('refuses answers that are not an object', () => {
    for (const bad of [null, [], 'x', 5]) expect(ok(schema, bad)).toBe(false);
  });

  it('treats null, blank text and an empty list as no answer and drops them', () => {
    const out = schema.parse({ ...valid, txt: '   ', long: null, many: [], yn: undefined });
    expect(out).not.toHaveProperty('txt');
    expect(out).not.toHaveProperty('long');
    expect(out).not.toHaveProperty('many');
    expect(out).not.toHaveProperty('yn');
    expect(out.num).toBe(5);
  });

  it('keeps text exactly as typed (no trimming)', () => {
    expect(schema.parse({ txt: ' a ' }).txt).toBe(' a ');
  });

  it('only a space-only string is blank; a newline alone is an answer', () => {
    expect(isBlankAnswer('  ')).toBe(true);
    expect(isBlankAnswer('\n')).toBe(false);
    expect(isBlankAnswer(0)).toBe(false);
    expect(isBlankAnswer(false)).toBe(false);
    expect(isBlankAnswer('')).toBe(true);
    expect(isBlankAnswer([])).toBe(true);
    expect(isBlankAnswer(null)).toBe(true);
    expect(isBlankAnswer(undefined)).toBe(true);
    expect(isBlankAnswer([''])).toBe(false);
  });

  it('requires an answer where the field is required, and names the field', () => {
    const req = buildAnswersSchema([
      { key: 'a', label: 'Floor clean', type: 'pass_fail', required: true },
      { key: 'b', label: 'Note', type: 'text', required: false },
    ] as FormField[]);
    const r = req.safeParse({});
    expect(r.success).toBe(false);
    if (!r.success) {
      expect(r.error.issues[0]?.path).toEqual(['a']);
      expect(r.error.issues[0]?.message).toContain('Floor clean');
    }
    expect(ok(req, { a: '' })).toBe(false);
    expect(ok(req, { a: null })).toBe(false);
    expect(ok(req, { a: 'pass' })).toBe(true);
    const many = buildAnswersSchema([
      { key: 'm', label: 'M', type: 'multi_choice', options: ['a'], required: true },
    ] as FormField[]);
    expect(ok(many, { m: [] })).toBe(false);
    expect(ok(many, { m: ['a'] })).toBe(true);
    const bool = buildAnswersSchema([
      { key: 'y', label: 'Y', type: 'yes_no', required: true },
    ] as FormField[]);
    expect(ok(bool, { y: false })).toBe(true);
    const zero = buildAnswersSchema([
      { key: 'n', label: 'N', type: 'number', required: true },
    ] as FormField[]);
    expect(ok(zero, { n: 0 })).toBe(true);
  });

  it('text and long text: a string of at most 4000 characters', () => {
    expect(ok(schema, { txt: 'x'.repeat(4000) })).toBe(true);
    expect(ok(schema, { txt: 'x'.repeat(4001) })).toBe(false);
    expect(ok(schema, { long: 'x'.repeat(4001) })).toBe(false);
    expect(ok(schema, { txt: '😀'.repeat(4000) })).toBe(true);
    expect(ok(schema, { txt: 5 })).toBe(false);
    expect(ok(schema, { long: true })).toBe(false);
  });

  it('number: a number within min and max, inclusive', () => {
    expect(ok(schema, { num: 0 })).toBe(true);
    expect(ok(schema, { num: 10 })).toBe(true);
    expect(ok(schema, { num: 10.01 })).toBe(false);
    expect(ok(schema, { num: -0.01 })).toBe(false);
    expect(ok(schema, { num: '5' })).toBe(false);
    expect(ok(schema, { num: Number.NaN })).toBe(false);
    expect(ok(schema, { num: Number.POSITIVE_INFINITY })).toBe(false);
    const open = buildAnswersSchema([{ key: 'n', label: 'N', type: 'number' }] as FormField[]);
    expect(ok(open, { n: -1e12 })).toBe(true);
    const nullLimits = buildAnswersSchema([
      { key: 'n', label: 'N', type: 'number', min: null, max: null },
    ] as FormField[]);
    expect(ok(nullLimits, { n: 1e9 })).toBe(true);
  });

  it('yes or no: a boolean only', () => {
    expect(ok(schema, { yn: false })).toBe(true);
    expect(ok(schema, { yn: 'yes' })).toBe(false);
    expect(ok(schema, { yn: 1 })).toBe(false);
  });

  it('pass or fail: "pass" or "fail" only', () => {
    expect(ok(schema, { pf: 'pass' })).toBe(true);
    expect(ok(schema, { pf: 'fail' })).toBe(true);
    for (const bad of ['Pass', 'FAIL', 'ok', true, 1]) expect(ok(schema, { pf: bad })).toBe(false);
  });

  it('choice: exactly one of the options', () => {
    expect(ok(schema, { one: 'blue' })).toBe(true);
    expect(ok(schema, { one: 'Blue' })).toBe(false);
    expect(ok(schema, { one: 'green' })).toBe(false);
    expect(ok(schema, { one: ['red'] })).toBe(false);
  });

  it('multi choice: distinct options from the list', () => {
    expect(ok(schema, { many: ['a'] })).toBe(true);
    expect(ok(schema, { many: ['a', 'a'] })).toBe(false);
    expect(ok(schema, { many: ['a', 'z'] })).toBe(false);
    expect(ok(schema, { many: 'a' })).toBe(false);
    expect(ok(schema, { many: [1] })).toBe(false);
  });

  it('date: YYYY-MM-DD and a real day', () => {
    expect(ok(schema, { day: '2026-12-07' })).toBe(true);
    expect(ok(schema, { day: '2026-02-30' })).toBe(false);
    expect(ok(schema, { day: '12/07/2026' })).toBe(false);
    expect(ok(schema, { day: '2026-12-07T10:00' })).toBe(false);
    expect(ok(schema, { day: 20261207 })).toBe(false);
  });

  it('time: HH:MM or HH:MM:SS, 24-hour', () => {
    for (const good of ['00:00', '09:30', '23:59', '23:59:59', '12:00:00']) {
      expect(ok(schema, { at: good })).toBe(true);
    }
    for (const bad of ['24:00', '9:30', '09:60', '09:30:60', '09:30:5', '0930', '09:30 AM', 930]) {
      expect(ok(schema, { at: bad })).toBe(false);
    }
  });

  it('refuses answers over 256 kB', () => {
    const lots = buildAnswersSchema(
      Array.from({ length: 70 }, (_, i) => ({
        key: `k${i}`,
        label: 'x',
        type: 'long_text',
      })) as FormField[],
    );
    const answers = Object.fromEntries(
      Array.from({ length: 70 }, (_, i) => [`k${i}`, 'x'.repeat(4000)]),
    );
    expect(ok(lots, answers)).toBe(false);
    const fewer = Object.fromEntries(
      Array.from({ length: 60 }, (_, i) => [`k${i}`, 'x'.repeat(4000)]),
    );
    expect(ok(lots, fewer)).toBe(true);
  });

  it('lists the pass_fail keys answered fail, in form order', () => {
    expect(failedKeys(fields, { ...valid, pf: 'fail', pf2: 'fail' })).toEqual(['pf', 'pf2']);
    expect(failedKeys(fields, { ...valid, pf: 'pass', pf2: 'fail' })).toEqual(['pf2']);
    expect(failedKeys(fields, {})).toEqual([]);
    expect(failedKeys(fields, { yn: 'fail' })).toEqual([]);
  });
});
