import { describe, expect, it } from 'vitest';
import {
  BODY_PARTS,
  INJURY_TYPES,
  TREATMENT_LEVELS,
  accidentDetailsSchema,
  accidentSubmitSchema,
  incidentSubmitSchema,
  lookupReorderSchema,
  lookupSaveSchema,
  noteSchema,
  partiesSchema,
  transitionSchema,
} from './schemas';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';
const ok = (s: { safeParse: (v: unknown) => { success: boolean } }, v: unknown) =>
  s.safeParse(v).success;
const hourAgo = () => new Date(Date.now() - 3600_000).toISOString();

const incident = () => ({
  location_id: ID,
  occurred_at: hourAgo(),
  summary: 'A child slipped near the pool steps.',
  incident_type_id: ID,
  severity_id: ID2,
  client_submission_id: ID2,
});
const details = () => ({
  injured_name: 'Sam Example',
  is_minor: false,
  body_parts: ['knee_left'],
  injury_types: ['scrape'],
  treatment_level: 'first_aid',
  description: 'Scraped knee.',
});

describe('allowlists match the database lists', () => {
  it('has 30 body parts, 11 injury types and 5 treatment levels', () => {
    expect(BODY_PARTS).toHaveLength(30);
    expect(INJURY_TYPES).toHaveLength(11);
    expect(TREATMENT_LEVELS).toEqual([
      'none',
      'first_aid',
      'referred_to_doctor',
      'ems_called',
      'hospital',
    ]);
  });
  it('has left and right for each paired part', () => {
    for (const p of BODY_PARTS.filter((x) => x.endsWith('_left'))) {
      expect(BODY_PARTS).toContain(p.replace('_left', '_right'));
    }
  });
});

describe('incidentSubmitSchema', () => {
  it('accepts a normal report', () => {
    expect(ok(incidentSubmitSchema, incident())).toBe(true);
  });
  it('needs a type and a severity', () => {
    expect(ok(incidentSubmitSchema, { ...incident(), incident_type_id: undefined })).toBe(false);
    expect(ok(incidentSubmitSchema, { ...incident(), severity_id: null })).toBe(false);
  });
  it('limits the summary to 1 to 4000 characters', () => {
    expect(ok(incidentSubmitSchema, { ...incident(), summary: '   ' })).toBe(false);
    expect(ok(incidentSubmitSchema, { ...incident(), summary: 'a'.repeat(4000) })).toBe(true);
    expect(ok(incidentSubmitSchema, { ...incident(), summary: 'a'.repeat(4001) })).toBe(false);
  });
  it('refuses a time in the future or over a year back', () => {
    expect(
      ok(incidentSubmitSchema, {
        ...incident(),
        occurred_at: new Date(Date.now() + 3600_000).toISOString(),
      }),
    ).toBe(false);
    expect(
      ok(incidentSubmitSchema, {
        ...incident(),
        occurred_at: new Date(Date.now() - 400 * 86400_000).toISOString(),
      }),
    ).toBe(false);
    expect(ok(incidentSubmitSchema, { ...incident(), occurred_at: 'soon' })).toBe(false);
  });
  it('needs a form and its answers together, and rejects unknown keys', () => {
    expect(ok(incidentSubmitSchema, { ...incident(), form_version_id: ID })).toBe(false);
    expect(ok(incidentSubmitSchema, { ...incident(), form_version_id: ID, answers: {} })).toBe(
      true,
    );
    expect(ok(incidentSubmitSchema, { ...incident(), extra: 1 })).toBe(false);
  });
});

describe('partiesSchema', () => {
  const p = { role: 'witness', name: 'Pat' };
  it('accepts up to 20 people and no more', () => {
    expect(
      ok(
        partiesSchema,
        Array.from({ length: 20 }, () => p),
      ),
    ).toBe(true);
    expect(
      ok(
        partiesSchema,
        Array.from({ length: 21 }, () => p),
      ),
    ).toBe(false);
  });
  it('checks role, name, phone and email', () => {
    expect(ok(partiesSchema, [{ ...p, role: 'victim' }])).toBe(false);
    expect(ok(partiesSchema, [{ ...p, name: ' ' }])).toBe(false);
    expect(ok(partiesSchema, [{ ...p, phone: '1'.repeat(41) }])).toBe(false);
    expect(ok(partiesSchema, [{ ...p, email: 'nope' }])).toBe(false);
    expect(ok(partiesSchema, [{ ...p, email: 'a@b.c', phone: '555', is_minor: true }])).toBe(true);
    expect(ok(partiesSchema, [{ ...p, extra: 1 }])).toBe(false);
  });
});

describe('accidentDetailsSchema', () => {
  it('accepts a normal set of details', () => {
    expect(ok(accidentDetailsSchema, details())).toBe(true);
  });
  it('needs a guardian name and phone for a minor', () => {
    const minor = { ...details(), is_minor: true, injured_age: 9 };
    expect(ok(accidentDetailsSchema, minor)).toBe(false);
    expect(ok(accidentDetailsSchema, { ...minor, guardian_name: 'G', guardian_phone: '555' })).toBe(
      true,
    );
    expect(ok(accidentDetailsSchema, { ...minor, guardian_name: 'G' })).toBe(false);
  });
  it('needs the minor flag to agree with the age', () => {
    expect(
      ok(accidentDetailsSchema, {
        ...details(),
        injured_age: 30,
        is_minor: true,
        guardian_name: 'G',
        guardian_phone: '5',
      }),
    ).toBe(false);
    expect(ok(accidentDetailsSchema, { ...details(), injured_age: 12, is_minor: false })).toBe(
      false,
    );
    expect(ok(accidentDetailsSchema, { ...details(), injured_age: 121 })).toBe(false);
    expect(ok(accidentDetailsSchema, { ...details(), injured_age: 4.5 })).toBe(false);
  });
  it('checks body parts, injury types and treatment against the lists', () => {
    expect(ok(accidentDetailsSchema, { ...details(), body_parts: [] })).toBe(false);
    expect(ok(accidentDetailsSchema, { ...details(), body_parts: ['knee'] })).toBe(false);
    expect(
      ok(accidentDetailsSchema, { ...details(), body_parts: ['knee_left', 'knee_left'] }),
    ).toBe(false);
    expect(
      ok(accidentDetailsSchema, { ...details(), body_parts: ['knee_left', 'knee_right'] }),
    ).toBe(true);
    expect(ok(accidentDetailsSchema, { ...details(), body_parts: [...BODY_PARTS] })).toBe(true);
    expect(ok(accidentDetailsSchema, { ...details(), injury_types: ['ouch'] })).toBe(false);
    expect(ok(accidentDetailsSchema, { ...details(), treatment_level: 'surgery' })).toBe(false);
  });
  it('needs ems_called when EMS was the treatment', () => {
    expect(ok(accidentDetailsSchema, { ...details(), treatment_level: 'ems_called' })).toBe(false);
    expect(
      ok(accidentDetailsSchema, { ...details(), treatment_level: 'ems_called', ems_called: true }),
    ).toBe(true);
  });
  it('allows the staff injury fields only on a staff injury', () => {
    expect(ok(accidentDetailsSchema, { ...details(), lost_time: true })).toBe(false);
    expect(ok(accidentDetailsSchema, { ...details(), employee_person_id: ID })).toBe(false);
    expect(
      ok(accidentDetailsSchema, {
        ...details(),
        is_staff_injury: true,
        lost_time: true,
        employee_person_id: ID,
        reported_to_supervisor_at: '2026-12-01T10:00:00Z',
      }),
    ).toBe(true);
    expect(
      ok(accidentDetailsSchema, {
        ...details(),
        is_staff_injury: true,
        reported_to_supervisor_at: 'later',
      }),
    ).toBe(false);
  });
  it('limits the description and rejects unknown keys', () => {
    expect(ok(accidentDetailsSchema, { ...details(), description: '' })).toBe(false);
    expect(ok(accidentDetailsSchema, { ...details(), description: 'x'.repeat(4001) })).toBe(false);
    expect(ok(accidentDetailsSchema, { ...details(), insurance: 'x' })).toBe(false);
  });
  it('never puts a typed value into an error message', () => {
    const secret = 'ZEBRA-SECRET-123';
    const res = accidentDetailsSchema.safeParse({
      ...details(),
      injured_name: secret,
      injured_age: secret,
      body_parts: [secret],
      injury_types: [secret],
      treatment_level: secret,
      guardian_name: secret.repeat(40),
      reported_to_supervisor_at: secret,
      is_staff_injury: true,
      employee_person_id: secret,
      description: secret.repeat(400),
    });
    expect(res.success).toBe(false);
    expect(JSON.stringify(res.error?.issues)).not.toContain(secret);
  });
});

describe('accidentSubmitSchema', () => {
  const base = () => ({
    location_id: ID,
    occurred_at: hourAgo(),
    summary: 'Fell.',
    details: details(),
    client_submission_id: ID2,
  });
  it('needs details, takes an optional severity, and has no type', () => {
    expect(ok(accidentSubmitSchema, base())).toBe(true);
    expect(ok(accidentSubmitSchema, { ...base(), severity_id: ID })).toBe(true);
    expect(ok(accidentSubmitSchema, { ...base(), details: undefined })).toBe(false);
    expect(ok(accidentSubmitSchema, { ...base(), incident_type_id: ID })).toBe(false);
  });
});

describe('status, note and choice schemas', () => {
  it('checks the status and note length', () => {
    expect(ok(transitionSchema, { incident_id: ID, status: 'resolved' })).toBe(true);
    expect(ok(transitionSchema, { incident_id: ID, status: 'deleted' })).toBe(false);
    expect(
      ok(transitionSchema, { incident_id: ID, status: 'resolved', note: 'x'.repeat(2001) }),
    ).toBe(false);
    expect(ok(noteSchema, { incident_id: ID, body: ' ' })).toBe(false);
    expect(ok(noteSchema, { incident_id: ID, body: 'x'.repeat(2000) })).toBe(true);
  });
  it('checks choices', () => {
    expect(ok(lookupSaveSchema, { organization_id: ID, kind: 'activity', label: 'Open gym' })).toBe(
      true,
    );
    expect(ok(lookupSaveSchema, { organization_id: ID, kind: 'color', label: 'x' })).toBe(false);
    expect(
      ok(lookupSaveSchema, { organization_id: ID, kind: 'activity', label: 'x'.repeat(101) }),
    ).toBe(false);
    expect(
      ok(lookupReorderSchema, { organization_id: ID, kind: 'severity', lookup_ids: [ID, ID2] }),
    ).toBe(true);
    expect(
      ok(lookupReorderSchema, { organization_id: ID, kind: 'severity', lookup_ids: [ID, ID] }),
    ).toBe(false);
  });
});
