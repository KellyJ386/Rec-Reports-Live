// Pure helpers for the forms domain: labels and the conversion of the plain field editor's
// rows into field definitions. No database, no React.
import { keyFromName } from '@/lib/text';
import type { FieldType, FormKind, FormPushRow } from './schemas';

export const FIELD_TYPE_LABELS: Record<FieldType, string> = {
  text: 'Short text',
  long_text: 'Long text',
  number: 'Number',
  yes_no: 'Yes or no',
  pass_fail: 'Pass or fail',
  choice: 'Pick one',
  multi_choice: 'Pick several',
  date: 'Date',
  time: 'Time',
};

export const FORM_KIND_LABELS: Record<FormKind, string> = {
  checklist: 'Checklist',
  incident: 'Incident report',
  daily_log: 'Daily log',
};

export function fieldTypeLabel(type: string): string {
  return FIELD_TYPE_LABELS[type as FieldType] ?? type;
}

export function formKindLabel(kind: string): string {
  return FORM_KIND_LABELS[kind as FormKind] ?? kind;
}

/** One row of the field editor, as typed (all text). */
export type FieldRow = {
  /** The key of a field that already exists; blank for a new row. */
  key: string;
  label: string;
  type: string;
  required: boolean;
  /** One option per line. */
  options: string;
  min: string;
  max: string;
  help: string;
  failCreatesTask: boolean;
  /** Phase 5b: a failed item opens a work order (checklists). */
  failCreatesWorkOrder: boolean;
  /** The asset of that work order (an asset id), or blank. */
  assetId: string;
  /** Where the row goes in the form; rows sort by this, then by their place in the list. */
  position: string;
  remove: boolean;
};

export const EMPTY_FIELD_ROW: FieldRow = {
  key: '',
  label: '',
  type: 'text',
  required: false,
  options: '',
  min: '',
  max: '',
  help: '',
  failCreatesTask: false,
  failCreatesWorkOrder: false,
  assetId: '',
  position: '',
  remove: false,
};

function numberOrNull(text: string): number | null | undefined {
  const t = text.trim();
  if (t === '') return null;
  if (!/^-?\d+(\.\d+)?$/.test(t)) return undefined;
  return Number(t);
}

/**
 * Field definitions (not yet validated) from the editor rows. Rows with no label are skipped
 * (the spare blank rows), removed rows are dropped, rows are put in order, and a new row gets a
 * key made from its label that no other field uses. Numbers that are not numbers stay as the
 * typed text so that validation names them. Only the properties that belong to the type are
 * set, so a type change never leaves a stray option or limit behind.
 */
export function fieldsFromRows(rows: readonly FieldRow[]): Record<string, unknown>[] {
  const kept = rows
    .map((row, index) => ({ row, index }))
    .filter(({ row }) => !row.remove && row.label.trim() !== '');
  const order = (r: { row: FieldRow; index: number }) => {
    const n = Number(r.row.position);
    return r.row.position.trim() !== '' && Number.isFinite(n) ? n : r.index + 1;
  };
  kept.sort((a, b) => order(a) - order(b) || a.index - b.index);

  const used = new Set(kept.map((k) => k.row.key).filter((k) => k !== ''));
  const fields: Record<string, unknown>[] = [];
  for (const { row } of kept) {
    let key = row.key;
    if (key === '') {
      const base = keyFromName(row.label);
      key = base;
      for (let n = 2; used.has(key); n += 1) key = `${base.slice(0, 60)}_${n}`;
      used.add(key);
    }
    const type = row.type;
    const field: Record<string, unknown> = { key, label: row.label.trim(), type };
    if (row.required) field.required = true;
    if (row.help.trim() !== '') field.help = row.help.trim();
    if (type === 'choice' || type === 'multi_choice') {
      field.options = row.options
        .split('\n')
        .map((o) => o.trim())
        .filter((o) => o !== '');
    }
    if (type === 'number') {
      const min = numberOrNull(row.min);
      const max = numberOrNull(row.max);
      if (min !== null) field.min = min === undefined ? row.min.trim() : min;
      if (max !== null) field.max = max === undefined ? row.max.trim() : max;
    }
    if (type === 'pass_fail' && row.failCreatesTask) field.fail_creates_task = true;
    if (type === 'pass_fail' && row.failCreatesWorkOrder) {
      field.fail_creates_work_order = true;
      if (row.assetId.trim() !== '') field.asset_id = row.assetId.trim();
    }
    fields.push(field);
  }
  return fields;
}

/**
 * The rows of a form for every location (no location) name no asset: the database refuses one
 * there (20261212000200), and the editor offers no asset picker, so an asset id that came back
 * from an older draft is dropped rather than sent again.
 */
export function rowsForFormScope(rows: readonly FieldRow[], hasLocation: boolean): FieldRow[] {
  return hasLocation ? [...rows] : rows.map((r) => ({ ...r, assetId: '' }));
}

/** The editor row for a saved field. */
export function rowFromField(
  field: {
    key: string;
    label: string;
    type: string;
    required?: boolean;
    options?: string[];
    min?: number | null;
    max?: number | null;
    help?: string;
    fail_creates_task?: boolean;
    fail_creates_work_order?: boolean;
    asset_id?: string;
  },
  position: number,
): FieldRow {
  return {
    key: field.key,
    label: field.label,
    type: field.type,
    required: field.required === true,
    options: (field.options ?? []).join('\n'),
    min: typeof field.min === 'number' ? String(field.min) : '',
    max: typeof field.max === 'number' ? String(field.max) : '',
    help: field.help ?? '',
    failCreatesTask: field.fail_creates_task === true,
    failCreatesWorkOrder: field.fail_creates_work_order === true,
    assetId: field.asset_id ?? '',
    position: String(position),
    remove: false,
  };
}

/**
 * The first problem in a field list, in plain words that name the field: "Field 2 (Floor clean):
 * A label needs 1 to 200 characters". `fields` is what was validated, in the same order.
 */
export function describeFieldsProblem(
  issues: readonly { path: readonly PropertyKey[]; message: string }[],
  fields: readonly unknown[],
): string {
  const issue = issues[0];
  if (!issue) return 'Check the fields and try again.';
  const index = issue.path[0];
  if (typeof index !== 'number') return issue.message;
  const field = fields[index] as { label?: unknown } | undefined;
  const label = typeof field?.label === 'string' && field.label !== '' ? ` (${field.label})` : '';
  return `Field ${index + 1}${label}: ${issue.message}`;
}

/** A saved answer in plain words ("Pass", "Yes", "red, blue"); empty text for no answer. */
export function formatAnswer(field: { type: string }, value: unknown): string {
  if (value === undefined || value === null) return '';
  switch (field.type) {
    case 'pass_fail':
      return value === 'pass' ? 'Pass' : value === 'fail' ? 'Fail' : '';
    case 'yes_no':
      return value === true ? 'Yes' : value === false ? 'No' : '';
    case 'multi_choice':
      return Array.isArray(value) ? value.join(', ') : '';
    default:
      return typeof value === 'string' || typeof value === 'number' ? String(value) : '';
  }
}

// ---- push to other locations ----

/** What a push does (or did) to the form at one location, in plain words. */
export function formPushText(row: FormPushRow, publish: boolean): string {
  const count = (n: number) => `${n} ${n === 1 ? 'field' : 'fields'}`;
  switch (row.outcome) {
    case 'new':
      return `New form with ${count(row.fields_after)}${publish ? '' : ', as a draft'}.`;
    case 'change':
      return `Changes the form there: ${row.fields_before} to ${count(row.fields_after)}${publish ? '' : ', as a draft'}.`;
    case 'same':
      return 'Already the same.';
    case 'has_draft':
      return 'Left alone: someone there has a draft that is not published yet.';
  }
}

/** The extra lines worth reading before pushing: equipment links and the schedule. */
export function formPushNotes(row: FormPushRow): string[] {
  const notes: string[] = [];
  if (row.assets_dropped > 0) {
    notes.push(
      `${row.assets_dropped} equipment ${row.assets_dropped === 1 ? 'link is' : 'links are'} not copied. Pick the equipment there.`,
    );
  }
  if (row.schedule_added > 0) {
    notes.push(
      `${row.schedule_added} ${row.schedule_added === 1 ? 'schedule entry' : 'schedule entries'} added. Days and times already there stay.`,
    );
  }
  if (row.schedule_no_space.length > 0) {
    notes.push(`Not scheduled, no space with this name: ${row.schedule_no_space.join(', ')}.`);
  }
  if (row.schedule_left_out > 0) {
    notes.push(
      `${row.schedule_left_out} schedule ${row.schedule_left_out === 1 ? 'entry is' : 'entries are'} not copied: the space or job title is archived.`,
    );
  }
  return notes;
}

/** True when pressing the button would change something somewhere. */
export function formPushDoesSomething(rows: readonly FormPushRow[]): boolean {
  return rows.some((r) => r.outcome === 'new' || r.outcome === 'change' || r.schedule_added > 0);
}
