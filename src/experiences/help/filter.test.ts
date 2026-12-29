import { describe, expect, it } from 'vitest';
import type { AdminAccess } from '@/experiences/admin/access';
import type { StaffAccess } from '@/experiences/employee/access';
import { NO_STAFF_ACCESS } from '@/experiences/employee/home-logic';
import { HELP_CARDS, type HelpCard } from './cards';
import { canSeeCard, findVisibleCard, groupByAudience, visibleCards } from './filter';

const NO_ADMIN: AdminAccess = {
  isOrgAdmin: false,
  canLocations: false,
  canSpaces: false,
  canSpaceKinds: false,
  canPeople: false,
  canPeopleAdmin: false,
  canAudit: false,
  canTasks: false,
  canNotices: false,
  canSchedule: false,
  canScheduleAdmin: false,
  canScheduleRequests: false,
  canForms: false,
  canChecklists: false,
  canIncidents: false,
  canAccidents: false,
  canIncidentChoices: false,
  canLogCategories: false,
  canHeadcountPoints: false,
  canFacility: false,
  canEquipment: false,
  canAssetCategories: false,
  canMaintenance: false,
  canTimeClock: false,
  canRetention: false,
  canLegalHold: false,
  canDocuments: false,
  canCertifications: false,
  canReportEmails: false,
  canBilling: false,
  canBillingAdmin: false,
  canReadings: false,
  canLostFound: false,
  canCheckout: false,
  canRinkLink: false,
  isPlatformAdmin: false,
};

const staffWith = (flags: Partial<StaffAccess>): StaffAccess => ({ ...NO_STAFF_ACCESS, ...flags });
const adminWith = (flags: Partial<AdminAccess>): AdminAccess => ({ ...NO_ADMIN, ...flags });
const slugs = (cards: readonly HelpCard[]) => cards.map((c) => c.slug);

describe('visibleCards', () => {
  it('shows only the notifications card to someone with no access', () => {
    expect(slugs(visibleCards({ staff: NO_STAFF_ACCESS, admin: NO_ADMIN }))).toEqual([
      'notifications',
    ]);
    expect(slugs(visibleCards({ staff: null, admin: null }))).toEqual(['notifications']);
  });

  it('shows the time clock cards only with time clock access', () => {
    const shown = slugs(visibleCards({ staff: staffWith({ timeClock: true }), admin: NO_ADMIN }));
    expect(shown).toContain('clock-in-and-out');
    expect(shown).toContain('my-time');
    expect(shown).not.toContain('my-schedule');
    expect(shown).not.toContain('fix-a-punch');
  });

  it('keeps the incident and accident cards apart', () => {
    const incidents = slugs(
      visibleCards({ staff: staffWith({ incidentsEdit: true, report: true }), admin: NO_ADMIN }),
    );
    expect(incidents).toContain('report-incident');
    expect(incidents).not.toContain('report-accident');
    const accidents = slugs(
      visibleCards({ staff: staffWith({ accidentsEdit: true, report: true }), admin: NO_ADMIN }),
    );
    expect(accidents).toContain('report-accident');
    expect(accidents).not.toContain('report-incident');
  });

  it('shows a booking card only to someone who may book', () => {
    const viewer = slugs(visibleCards({ staff: staffWith({ facility: true }), admin: NO_ADMIN }));
    expect(viewer).toContain('facility-schedule');
    expect(viewer).toContain('find-a-free-space');
    expect(viewer).not.toContain('book-a-space');
    expect(viewer).not.toContain('weekly-booking');
    const editor = slugs(
      visibleCards({ staff: staffWith({ facility: true, facilityEdit: true }), admin: NO_ADMIN }),
    );
    expect(editor).toContain('book-a-space');
  });

  it('shows manager cards only for the admin screens the person has', () => {
    const shown = slugs(
      visibleCards({ staff: NO_STAFF_ACCESS, admin: adminWith({ canMaintenance: true }) }),
    );
    expect(shown).toContain('needs-attention');
    expect(shown).toContain('maintenance-queue');
    expect(shown).toContain('work-orders');
    expect(shown).not.toContain('equipment');
    expect(shown).not.toContain('review-accidents');
    expect(shown).not.toContain('publish-schedule');
  });

  it('shows the admin home card only to someone with an admin screen', () => {
    expect(slugs(visibleCards({ staff: NO_STAFF_ACCESS, admin: NO_ADMIN }))).not.toContain(
      'needs-attention',
    );
  });

  it('shows every card when everything is allowed', () => {
    const all = visibleCards({
      staff: Object.fromEntries(Object.keys(NO_STAFF_ACCESS).map((k) => [k, true])) as StaffAccess,
      admin: Object.fromEntries(Object.keys(NO_ADMIN).map((k) => [k, true])) as AdminAccess,
    });
    expect(all.length).toBe(HELP_CARDS.length);
  });
});

describe('canSeeCard', () => {
  it('needs any one of a card’s needs', () => {
    const card: HelpCard = {
      slug: 'x',
      title: 'X',
      summary: 'X',
      audience: 'staff',
      modules: [],
      needs: [
        { kind: 'staff', flag: 'log' },
        { kind: 'staff', flag: 'headcounts' },
      ],
      routes: ['/app'],
      steps: ['a', 'b'],
    };
    expect(canSeeCard(card, { staff: staffWith({ log: true }), admin: null })).toBe(true);
    expect(canSeeCard(card, { staff: staffWith({ headcounts: true }), admin: null })).toBe(true);
    expect(canSeeCard(card, { staff: NO_STAFF_ACCESS, admin: null })).toBe(false);
  });
});

describe('groupByAudience', () => {
  it('puts staff first and leaves out an empty group', () => {
    const groups = groupByAudience(
      visibleCards({ staff: staffWith({ log: true }), admin: adminWith({ canAudit: true }) }),
    );
    expect(groups.map((g) => g.title)).toEqual(['For staff', 'For managers']);
    expect(groupByAudience(visibleCards({ staff: null, admin: null })).map((g) => g.title)).toEqual(
      ['For staff'],
    );
  });
});

describe('findVisibleCard', () => {
  it('finds a card the person may see and hides one they may not', () => {
    const access = { staff: staffWith({ log: true }), admin: NO_ADMIN };
    expect(findVisibleCard('daily-log', access)?.title).toBe('Add to the daily log');
    expect(findVisibleCard('fix-a-punch', access)).toBeNull();
    expect(findVisibleCard('no-such-card', access)).toBeNull();
  });
});
