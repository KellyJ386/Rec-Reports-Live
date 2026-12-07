// Pure helpers for the incidents domain: plain labels, the body picture for the accident form,
// which status moves to offer, and the conversion of a filled-in form (text from the browser)
// into the objects the schemas check. Nothing here logs or returns a value in an error.
import {
  BODY_PARTS,
  INJURY_TYPES,
  TREATMENT_LEVELS,
  type BodyPart,
  type InjuryType,
  type ReportStatus,
  type TreatmentLevel,
} from './schemas';

export const STATUS_LABELS: Record<ReportStatus, string> = {
  submitted: 'Sent',
  in_review: 'Being reviewed',
  resolved: 'Resolved',
  archived: 'Archived',
};

export function statusLabel(status: string): string {
  return STATUS_LABELS[status as ReportStatus] ?? 'Unknown';
}

export function kindLabel(kind: string): string {
  return kind === 'accident' ? 'Accident' : 'Incident';
}

export const TREATMENT_LABELS: Record<TreatmentLevel, string> = {
  none: 'No treatment',
  first_aid: 'First aid on site',
  referred_to_doctor: 'Told to see a doctor',
  ems_called: 'EMS called',
  hospital: 'Went to hospital',
};

export const INJURY_LABELS: Record<InjuryType, string> = {
  cut: 'Cut',
  scrape: 'Scrape',
  bruise: 'Bruise',
  sprain: 'Sprain or strain',
  fracture_suspected: 'Possible broken bone',
  head_injury: 'Head injury',
  burn: 'Burn',
  drowning_near_miss: 'Near drowning',
  allergic_reaction: 'Allergic reaction',
  breathing_problem: 'Trouble breathing',
  other: 'Other',
};

const PART_NAMES: Record<string, string> = {
  head: 'Head',
  face: 'Face',
  eye: 'Eye',
  mouth_teeth: 'Mouth or teeth',
  neck: 'Neck',
  shoulder: 'Shoulder',
  arm: 'Arm',
  elbow: 'Elbow',
  wrist: 'Wrist',
  hand: 'Hand',
  chest: 'Chest',
  abdomen: 'Stomach',
  back: 'Back',
  hip: 'Hip',
  leg: 'Leg',
  knee: 'Knee',
  ankle: 'Ankle',
  foot: 'Foot',
  other: 'Other',
};

export type BodyGroup = {
  /** Plain name: "Knee". */
  label: string;
  /** The code when there is no left or right. */
  single: BodyPart | null;
  left: BodyPart | null;
  right: BodyPart | null;
};

/** The body parts in list order, with left and right pairs joined: "Knee: left, right". */
export function bodyGroups(): BodyGroup[] {
  const groups: BodyGroup[] = [];
  const byBase = new Map<string, BodyGroup>();
  for (const code of BODY_PARTS) {
    const m = /^(.*)_(left|right)$/.exec(code);
    const base = m ? (m[1] as string) : code;
    let g = byBase.get(base);
    if (!g) {
      g = { label: PART_NAMES[base] ?? base, single: null, left: null, right: null };
      byBase.set(base, g);
      groups.push(g);
    }
    if (!m) g.single = code;
    else if (m[2] === 'left') g.left = code;
    else g.right = code;
  }
  return groups;
}

export function bodyPartLabel(code: string): string {
  const m = /^(.*)_(left|right)$/.exec(code);
  if (!m) return PART_NAMES[code] ?? 'Other';
  return `${m[2] === 'left' ? 'Left' : 'Right'} ${(PART_NAMES[m[1] as string] ?? '').toLowerCase()}`.trim();
}

export function injuryLabel(code: string): string {
  return INJURY_LABELS[code as InjuryType] ?? 'Other';
}

export function treatmentLabel(code: string): string {
  return TREATMENT_LABELS[code as TreatmentLevel] ?? 'Unknown';
}

export const TREATMENT_OPTIONS = TREATMENT_LEVELS.map((value) => ({
  value,
  label: TREATMENT_LABELS[value],
}));
export const INJURY_OPTIONS = INJURY_TYPES.map((value) => ({
  value,
  label: INJURY_LABELS[value],
}));

export type StatusAction = { to: ReportStatus; label: string };

/** The moves the database allows from a status (transition_incident), as buttons. */
export function statusActions(status: string): StatusAction[] {
  switch (status) {
    case 'submitted':
      return [{ to: 'in_review', label: 'Start review' }];
    case 'in_review':
      return [{ to: 'resolved', label: 'Resolve' }];
    case 'resolved':
      return [
        { to: 'in_review', label: 'Reopen' },
        { to: 'archived', label: 'Archive' },
      ];
    default:
      return [];
  }
}

/**
 * Whether a status change of this kind of report may carry a note. An incident's reporter reads
 * the note on a status change; an accident's reporter would too, so the database refuses one
 * there (20261209000200): admin commentary on an accident is a separate note row.
 */
export function statusChangeTakesNote(kind: string): boolean {
  return kind === 'incident';
}

/** Shown on a report whose alert was held back by the location's hourly cap. */
export const ALERT_HELD_BACK = 'Alert held back';

/** What a history row says, without any text a person typed. */
export function historyLine(row: {
  kind: string;
  from_status: string | null;
  to_status: string | null;
}): string {
  if (row.kind === 'note') return 'Note added';
  if (row.to_status) return `Status: ${statusLabel(row.to_status)}`;
  return 'Update';
}

type RawFields = {
  get(name: string): FormDataEntryValue | null;
  getAll(name: string): FormDataEntryValue[];
  keys(): Iterable<string>;
};

function text(value: FormDataEntryValue | null): string {
  return typeof value === 'string' ? value : '';
}

function blank(value: string): boolean {
  return value.trim() === '';
}

/**
 * The people rows of the form: fields party_role_N, party_name_N, party_phone_N, party_email_N and
 * party_minor_N, where N is any number (rows can be removed). A row with nothing in it is
 * skipped. Rows come out in number order.
 */
export function partiesFromForm(form: RawFields): Record<string, unknown>[] {
  const numbers = new Set<number>();
  for (const key of form.keys()) {
    const m = /^party_(?:role|name|phone|email|minor)_(\d{1,4})$/.exec(key);
    if (m) numbers.add(Number(m[1]));
  }
  const rows: Record<string, unknown>[] = [];
  for (const n of [...numbers].sort((a, b) => a - b)) {
    const name = text(form.get(`party_name_${n}`));
    const phone = text(form.get(`party_phone_${n}`));
    const email = text(form.get(`party_email_${n}`));
    const minor = form.get(`party_minor_${n}`) === 'yes';
    if (blank(name) && blank(phone) && blank(email) && !minor) continue;
    const row: Record<string, unknown> = {
      role: text(form.get(`party_role_${n}`)) || 'witness',
      name,
      is_minor: minor,
    };
    if (!blank(phone)) row.phone = phone;
    if (!blank(email)) row.email = email;
    rows.push(row);
  }
  return rows;
}

function yes(form: RawFields, name: string): boolean {
  return form.get(name) === 'yes';
}

/**
 * The injury details as the schema takes them. `toUtc` converts the supervisor time (local time
 * at the location) to UTC. `me` is the signed-in person, used when the staff member is "me".
 */
export function detailsFromForm(
  form: RawFields,
  opts: { toUtc: (local: string) => string | null; me: string | null },
): Record<string, unknown> {
  const age = text(form.get('injured_age')).trim();
  const staff = yes(form, 'is_staff_injury');
  const out: Record<string, unknown> = {
    injured_name: text(form.get('injured_name')),
    is_minor: yes(form, 'is_minor'),
    body_parts: form.getAll('body_part').filter((v): v is string => typeof v === 'string'),
    injury_types: form.getAll('injury_type').filter((v): v is string => typeof v === 'string'),
    treatment_level: text(form.get('treatment_level')),
    ems_called: yes(form, 'ems_called'),
    aed_used: yes(form, 'aed_used'),
    care_refused: yes(form, 'care_refused'),
    description: text(form.get('description')),
    is_staff_injury: staff,
  };
  if (age !== '') out.injured_age = /^\d{1,3}$/.test(age) ? Number(age) : Number.NaN;
  const gName = text(form.get('guardian_name'));
  const gPhone = text(form.get('guardian_phone'));
  if (!blank(gName)) out.guardian_name = gName;
  if (!blank(gPhone)) out.guardian_phone = gPhone;
  if (staff) {
    if (text(form.get('employee')) === 'me' && opts.me) out.employee_person_id = opts.me;
    const when = text(form.get('reported_to_supervisor_at')).trim();
    if (when !== '') out.reported_to_supervisor_at = opts.toUtc(when) ?? 'bad';
    out.lost_time = yes(form, 'lost_time');
  }
  return out;
}
