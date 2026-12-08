import { describe, expect, it } from 'vitest';
import {
  EMPTY_FIELD_ROW,
  describeFieldsProblem,
  fieldTypeLabel,
  formatAnswer,
  fieldsFromRows,
  formKindLabel,
  rowFromField,
  rowsForFormScope,
} from './logic';
import { FIELD_TYPES, formFieldsSchema } from './schemas';

const row = (over: Partial<typeof EMPTY_FIELD_ROW>) => ({ ...EMPTY_FIELD_ROW, ...over });

describe('fieldsFromRows', () => {
  it('skips blank rows and removed rows', () => {
    const fields = fieldsFromRows([
      row({ label: 'Floor clean', type: 'pass_fail' }),
      row({}),
      row({ label: '   ' }),
      row({ label: 'Gone', remove: true, key: 'gone' }),
    ]);
    expect(fields).toEqual([{ key: 'floor_clean', label: 'Floor clean', type: 'pass_fail' }]);
  });

  it('makes a unique key for each new row and keeps the key of a saved one', () => {
    const fields = fieldsFromRows([
      row({ key: 'floor_clean', label: 'Renamed label', type: 'yes_no' }),
      row({ label: 'Floor clean' }),
      row({ label: 'Floor clean!' }),
    ]);
    expect(fields.map((f) => f.key)).toEqual(['floor_clean', 'floor_clean_2', 'floor_clean_3']);
    expect(formFieldsSchema.safeParse(fields).success).toBe(true);
  });

  it('puts rows in the order of their position, then their place in the list', () => {
    const fields = fieldsFromRows([
      row({ label: 'C', position: '3' }),
      row({ label: 'A', position: '1' }),
      row({ label: 'B', position: '' }),
      row({ label: 'D', position: '2' }),
    ]);
    // B has no position: it keeps its place in the list (3rd), so it sorts with position 3 after C.
    expect(fields.map((f) => f.label)).toEqual(['A', 'D', 'C', 'B']);
  });

  it('only sets the properties that belong to the type', () => {
    const [choice, number, passFail, text] = fieldsFromRows([
      row({
        label: 'Pick',
        type: 'choice',
        options: ' red \n\nblue\n',
        min: '1',
        max: '2',
        failCreatesTask: true,
        required: true,
        help: ' tip ',
      }),
      row({
        label: 'Temp',
        type: 'number',
        min: '0',
        max: '10.5',
        options: 'x',
        failCreatesTask: true,
      }),
      row({ label: 'Clean', type: 'pass_fail', failCreatesTask: true, options: 'x', min: '1' }),
      row({ label: 'Note', type: 'text', options: 'x', min: '1', failCreatesTask: true }),
    ]);
    expect(choice).toEqual({
      key: 'pick',
      label: 'Pick',
      type: 'choice',
      required: true,
      help: 'tip',
      options: ['red', 'blue'],
    });
    expect(number).toEqual({ key: 'temp', label: 'Temp', type: 'number', min: 0, max: 10.5 });
    expect(passFail).toEqual({
      key: 'clean',
      label: 'Clean',
      type: 'pass_fail',
      fail_creates_task: true,
    });
    expect(text).toEqual({ key: 'note', label: 'Note', type: 'text' });
  });

  it('leaves a limit that is not a number as text so validation refuses it', () => {
    const fields = fieldsFromRows([row({ label: 'Temp', type: 'number', min: 'cold' })]);
    expect(fields[0]).toMatchObject({ min: 'cold' });
    expect(formFieldsSchema.safeParse(fields).success).toBe(false);
  });

  it('round-trips a saved field through the editor', () => {
    const saved = [
      { key: 'a', label: 'A', type: 'choice', options: ['x', 'y'], required: true, help: 'h' },
      { key: 'b', label: 'B', type: 'number', min: 1, max: 5 },
      { key: 'c', label: 'C', type: 'pass_fail', fail_creates_task: true },
      {
        key: 'd',
        label: 'D',
        type: 'pass_fail',
        fail_creates_work_order: true,
        asset_id: '11111111-1111-4111-8111-111111111111',
      },
    ];
    const rows = saved.map((f, i) => rowFromField(f, i + 1));
    expect(fieldsFromRows(rows)).toEqual(saved);
  });
});

describe('work order settings of a pass or fail field', () => {
  it('sets them only on pass_fail, and the asset only with the work order', () => {
    const asset = '11111111-1111-4111-8111-111111111111';
    const [both, assetOnly, notPassFail] = fieldsFromRows([
      row({
        label: 'Clean',
        type: 'pass_fail',
        failCreatesTask: true,
        failCreatesWorkOrder: true,
        assetId: ` ${asset} `,
      }),
      row({ label: 'Dry', type: 'pass_fail', assetId: asset }),
      row({ label: 'Note', type: 'text', failCreatesWorkOrder: true, assetId: asset }),
    ]);
    expect(both).toMatchObject({
      fail_creates_task: true,
      fail_creates_work_order: true,
      asset_id: asset,
    });
    expect(assetOnly).not.toHaveProperty('asset_id');
    expect(assetOnly).not.toHaveProperty('fail_creates_work_order');
    expect(notPassFail).not.toHaveProperty('fail_creates_work_order');
    expect(notPassFail).not.toHaveProperty('asset_id');
  });
  it('drops the asset of a form for every location, keeps it on a form of one', () => {
    const asset = '11111111-1111-4111-8111-111111111111';
    const rows = [
      row({ label: 'Pump', type: 'pass_fail', failCreatesWorkOrder: true, assetId: asset }),
    ];
    const [orgWide] = fieldsFromRows(rowsForFormScope(rows, false));
    expect(orgWide).toMatchObject({ fail_creates_work_order: true });
    expect(orgWide).not.toHaveProperty('asset_id');
    const [local] = fieldsFromRows(rowsForFormScope(rows, true));
    expect(local).toMatchObject({ fail_creates_work_order: true, asset_id: asset });
  });
});

describe('labels', () => {
  it('has a plain label for every field type and kind', () => {
    for (const t of FIELD_TYPES) expect(fieldTypeLabel(t)).not.toBe(t);
    expect(formKindLabel('checklist')).toBe('Checklist');
    expect(formKindLabel('daily_log')).toBe('Daily log');
    expect(fieldTypeLabel('other')).toBe('other');
  });
});

describe('describeFieldsProblem', () => {
  it('names the field by place and label', () => {
    const fields = [
      { key: 'a', label: 'Fine', type: 'text' },
      { key: 'b', label: 'Floor clean', type: 'choice' },
    ];
    const r = formFieldsSchema.safeParse(fields);
    expect(r.success).toBe(false);
    if (!r.success) {
      expect(describeFieldsProblem(r.error.issues, fields)).toMatch(/^Field 2 \(Floor clean\): /);
    }
  });
  it('says what is wrong with the list as a whole when no field is to blame', () => {
    expect(
      describeFieldsProblem([{ path: [], message: 'A form needs at least one field' }], []),
    ).toBe('A form needs at least one field');
    expect(describeFieldsProblem([], [])).toMatch(/Check the fields/);
  });
});

describe('formatAnswer', () => {
  it('reads answers in plain words', () => {
    expect(formatAnswer({ type: 'pass_fail' }, 'pass')).toBe('Pass');
    expect(formatAnswer({ type: 'pass_fail' }, 'fail')).toBe('Fail');
    expect(formatAnswer({ type: 'yes_no' }, true)).toBe('Yes');
    expect(formatAnswer({ type: 'yes_no' }, false)).toBe('No');
    expect(formatAnswer({ type: 'multi_choice' }, ['red', 'blue'])).toBe('red, blue');
    expect(formatAnswer({ type: 'number' }, 0)).toBe('0');
    expect(formatAnswer({ type: 'text' }, 'ok')).toBe('ok');
    expect(formatAnswer({ type: 'text' }, undefined)).toBe('');
    expect(formatAnswer({ type: 'yes_no' }, 'x')).toBe('');
  });
});
