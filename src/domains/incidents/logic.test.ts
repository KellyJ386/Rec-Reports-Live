import { describe, expect, it } from 'vitest';
import {
  bodyGroups,
  bodyPartLabel,
  detailsFromForm,
  historyLine,
  partiesFromForm,
  statusActions,
  statusChangeTakesNote,
  statusLabel,
} from './logic';
import { BODY_PARTS, accidentDetailsSchema, partiesSchema } from './schemas';

function form(entries: [string, string][]) {
  const fd = new FormData();
  for (const [k, v] of entries) fd.append(k, v);
  return fd;
}

describe('bodyGroups', () => {
  it('covers every body part exactly once, with left and right joined', () => {
    const codes = bodyGroups().flatMap((g) => [g.single, g.left, g.right].filter(Boolean));
    expect([...codes].sort()).toEqual([...BODY_PARTS].sort());
    const knee = bodyGroups().find((g) => g.label === 'Knee');
    expect(knee).toMatchObject({ left: 'knee_left', right: 'knee_right', single: null });
  });
  it('labels a side in plain words', () => {
    expect(bodyPartLabel('knee_left')).toBe('Left knee');
    expect(bodyPartLabel('abdomen')).toBe('Stomach');
  });
});

describe('statusChangeTakesNote', () => {
  it('lets only an incident status change carry a note', () => {
    expect(statusChangeTakesNote('incident')).toBe(true);
    expect(statusChangeTakesNote('accident')).toBe(false);
  });
});

describe('statusActions', () => {
  it('offers only the moves the database allows', () => {
    expect(statusActions('submitted').map((a) => a.label)).toEqual(['Start review']);
    expect(statusActions('in_review').map((a) => a.label)).toEqual(['Resolve']);
    expect(statusActions('resolved').map((a) => a.label)).toEqual(['Reopen', 'Archive']);
    expect(statusActions('archived')).toEqual([]);
  });
  it('labels statuses and history without free text', () => {
    expect(statusLabel('in_review')).toBe('Being reviewed');
    expect(historyLine({ kind: 'note', from_status: null, to_status: null })).toBe('Note added');
    expect(historyLine({ kind: 'review', from_status: 'submitted', to_status: 'in_review' })).toBe(
      'Status: Being reviewed',
    );
  });
});

describe('partiesFromForm', () => {
  it('reads rows in number order, skips empty rows and keeps a row missing its name', () => {
    const rows = partiesFromForm(
      form([
        ['party_name_5', 'Later'],
        ['party_role_5', 'involved'],
        ['party_name_2', 'First'],
        ['party_role_2', 'witness'],
        ['party_phone_2', '555'],
        ['party_name_3', ' '],
        ['party_role_3', 'witness'],
        ['party_email_4', 'a@b.c'],
        ['party_role_4', 'witness'],
        ['party_minor_5', 'yes'],
      ]),
    );
    expect(rows.map((r) => r.name)).toEqual(['First', '', 'Later']);
    expect(rows[0]).toEqual({ role: 'witness', name: 'First', is_minor: false, phone: '555' });
    expect(partiesSchema.safeParse(rows).success).toBe(false);
    expect(partiesSchema.safeParse([rows[0], rows[2]]).success).toBe(true);
  });
});

const ID = '11111111-1111-4111-8111-111111111111';

describe('detailsFromForm', () => {
  const opts = {
    toUtc: (l: string) => (l.startsWith('2026') ? '2026-12-01T15:00:00.000Z' : null),
    me: ID,
  };
  it('builds details the schema accepts', () => {
    const d = detailsFromForm(
      form([
        ['injured_name', 'Sam'],
        ['injured_age', '9'],
        ['is_minor', 'yes'],
        ['guardian_name', 'Gail'],
        ['guardian_phone', '555'],
        ['body_part', 'knee_left'],
        ['body_part', 'knee_right'],
        ['injury_type', 'scrape'],
        ['treatment_level', 'ems_called'],
        ['ems_called', 'yes'],
        ['description', 'Fell'],
        ['is_staff_injury', 'yes'],
        ['employee', 'me'],
        ['reported_to_supervisor_at', '2026-12-01T10:00'],
      ]),
      opts,
    );
    expect(d.employee_person_id).toBe(ID);
    expect(d.lost_time).toBe(false);
    expect(accidentDetailsSchema.safeParse(d).success).toBe(true);
  });
  it('leaves staff fields out when it is not a staff injury', () => {
    const d = detailsFromForm(
      form([
        ['injured_name', 'Sam'],
        ['employee', 'me'],
        ['reported_to_supervisor_at', '2026-12-01T10:00'],
      ]),
      opts,
    );
    expect(d).not.toHaveProperty('employee_person_id');
    expect(d).not.toHaveProperty('reported_to_supervisor_at');
  });
  it('turns a bad age into a value the schema refuses', () => {
    const d = detailsFromForm(form([['injured_age', 'abc']]), opts);
    expect(accidentDetailsSchema.safeParse(d).success).toBe(false);
  });
});
