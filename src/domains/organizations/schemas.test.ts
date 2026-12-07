import { describe, expect, it } from 'vitest';
import {
  CORE_MODULE_KEYS,
  isCoreModule,
  locationCreateSchema,
  locationModuleSchema,
  locationUpdateSchema,
  organizationSettingsUpdateSchema,
  organizationUpdateSchema,
} from './schemas';

const ORG = '00000000-0000-4000-8000-000000000001';

describe('locationCreateSchema', () => {
  const valid = {
    organization_id: ORG,
    name: '  Lakeside Community Center ',
    timezone: 'America/New_York',
  };

  it('accepts a valid location and trims the name', () => {
    const out = locationCreateSchema.parse(valid);
    expect(out.name).toBe('Lakeside Community Center');
  });

  it('accepts UTC as a timezone', () => {
    expect(locationCreateSchema.safeParse({ ...valid, timezone: 'UTC' }).success).toBe(true);
  });

  it('rejects a blank name', () => {
    expect(locationCreateSchema.safeParse({ ...valid, name: '   ' }).success).toBe(false);
  });

  it('rejects legacy or POSIX timezone names', () => {
    expect(locationCreateSchema.safeParse({ ...valid, timezone: 'EST' }).success).toBe(false);
    expect(locationCreateSchema.safeParse({ ...valid, timezone: 'UTC+5' }).success).toBe(false);
  });

  it('rejects an unknown timezone', () => {
    expect(locationCreateSchema.safeParse({ ...valid, timezone: 'America/Atlantis' }).success).toBe(
      false,
    );
  });

  it('rejects a code with spaces', () => {
    expect(locationCreateSchema.safeParse({ ...valid, code: 'LAKE 1' }).success).toBe(false);
  });

  it('rejects fields a tenant may not set (id, created_at)', () => {
    expect(locationCreateSchema.safeParse({ ...valid, id: ORG }).success).toBe(false);
    expect(
      locationCreateSchema.safeParse({ ...valid, created_at: '2027-01-01T00:00:00Z' }).success,
    ).toBe(false);
  });
});

describe('locationUpdateSchema', () => {
  it('accepts a partial update', () => {
    expect(locationUpdateSchema.safeParse({ phone: '555-0100' }).success).toBe(true);
  });

  it('rejects an empty update', () => {
    expect(locationUpdateSchema.safeParse({}).success).toBe(false);
  });

  it('rejects organization_id on update', () => {
    expect(locationUpdateSchema.safeParse({ organization_id: ORG, name: 'X' }).success).toBe(false);
  });
});

describe('organizationUpdateSchema', () => {
  it('allows only name', () => {
    expect(organizationUpdateSchema.safeParse({ name: 'Lakeside Parks (Mock)' }).success).toBe(
      true,
    );
    expect(organizationUpdateSchema.safeParse({ slug: 'other' }).success).toBe(false);
  });
});

describe('organizationSettingsUpdateSchema', () => {
  it('accepts a valid week start and timezone', () => {
    expect(
      organizationSettingsUpdateSchema.safeParse({
        week_starts_on: 1,
        default_timezone: 'America/Denver',
      }).success,
    ).toBe(true);
  });

  it('rejects week_starts_on outside 0-6', () => {
    expect(organizationSettingsUpdateSchema.safeParse({ week_starts_on: 7 }).success).toBe(false);
  });

  it('rejects a non-object settings value through the record check', () => {
    expect(organizationSettingsUpdateSchema.safeParse({ settings: 'nope' }).success).toBe(false);
  });
});

describe('locationModuleSchema', () => {
  const LOC = '00000000-0000-4000-8000-000000000002';
  it('accepts turning a module on or off', () => {
    expect(
      locationModuleSchema.safeParse({ location_id: LOC, module_key: 'checklists', enabled: false })
        .success,
    ).toBe(true);
    expect(
      locationModuleSchema.safeParse({ location_id: LOC, module_key: 'forms', enabled: true })
        .success,
    ).toBe(true);
  });
  it('never turns a core module off, but may turn it on', () => {
    expect(CORE_MODULE_KEYS).toEqual(['locations_spaces', 'people_roles', 'audit_log']);
    for (const key of CORE_MODULE_KEYS) {
      expect(isCoreModule(key)).toBe(true);
      expect(
        locationModuleSchema.safeParse({ location_id: LOC, module_key: key, enabled: false })
          .success,
      ).toBe(false);
      expect(
        locationModuleSchema.safeParse({ location_id: LOC, module_key: key, enabled: true })
          .success,
      ).toBe(true);
    }
    expect(isCoreModule('checklists')).toBe(false);
  });
  it('refuses a bad key, a missing choice and unknown fields', () => {
    for (const module_key of ['', 'Forms', 'a-b', '1a', 'x'.repeat(41)]) {
      expect(
        locationModuleSchema.safeParse({ location_id: LOC, module_key, enabled: true }).success,
      ).toBe(false);
    }
    expect(locationModuleSchema.safeParse({ location_id: LOC, module_key: 'forms' }).success).toBe(
      false,
    );
    expect(
      locationModuleSchema.safeParse({ location_id: LOC, module_key: 'forms', enabled: 'on' })
        .success,
    ).toBe(false);
    expect(
      locationModuleSchema.safeParse({ location_id: 'x', module_key: 'forms', enabled: true })
        .success,
    ).toBe(false);
    expect(
      locationModuleSchema.safeParse({
        location_id: LOC,
        module_key: 'forms',
        enabled: true,
        organization_id: LOC,
      }).success,
    ).toBe(false);
  });
});
