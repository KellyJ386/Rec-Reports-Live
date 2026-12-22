import { z } from 'zod';
import { requireAdminArea } from '@/experiences/admin/access';
import { adminNavGroups } from '@/experiences/admin/admin-nav';
import { attentionItems } from '@/experiences/admin/attention';
import { AdminHomeView, type SetupStep } from '@/experiences/admin/admin-home-view';
import { loadScheduleLookups } from '@/experiences/schedule/lookups';
import { getAdminAttention, listAllLocations } from '@/domains/organizations';
import { listPeople } from '@/domains/identity';
import {
  getSchedule,
  listPositions,
  listTemplates,
  todayIn,
  weekStartOf,
} from '@/domains/staffing';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Admin | Rec Reports' };
export const dynamic = 'force-dynamic';

// The admin home, laid out like Rink Reports Pro's Admin Control Center: a setup checklist until
// the basics are in, what needs attention at a location, and a card for every module console you
// may open. Every card's screen checks access itself; a count that cannot be read is left out.
type Step = SetupStep;

export default async function AdminIndexPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, orgName, access } = await requireAdminArea();
  const groups = adminNavGroups(access);
  const modules = groups.find((g) => g.label === 'Module admin')?.items ?? [];
  const setup = groups.find((g) => g.label === 'Setup')?.items ?? [];
  const system = groups.find((g) => g.label === 'System')?.items ?? [];
  const locations = await listAllLocations(orgId);
  const places = locations.ok ? locations.data : [];
  const asked = z.guid().safeParse(firstParam((await searchParams).location));
  const place = (asked.success ? places.find((l) => l.id === asked.data) : undefined) ?? places[0];
  // One call per page view. A refusal (a location the caller does not reach) shows no block.
  const attention = place ? await getAdminAttention(place.id) : null;
  const items = place && attention && attention.ok ? attentionItems(attention.data, place.id) : [];
  const steps = place ? await setupSteps(orgId, place, access, places.length) : [];

  return (
    <main className="max-w-5xl">
      <AdminHomeView
        orgName={orgName}
        places={places}
        place={place}
        steps={steps}
        attention={attention}
        items={items}
        modules={modules}
        setup={setup}
        system={system}
      />
    </main>
  );
}

/** The basics, in the order you need them. Only steps this person can do are listed. */
async function setupSteps(
  orgId: string,
  place: { id: string; name: string; timezone: string },
  access: Awaited<ReturnType<typeof requireAdminArea>>['access'],
  locationCount: number,
): Promise<Step[]> {
  const lookups = await loadScheduleLookups(orgId);
  const week =
    weekStartOf(todayIn(place.timezone), lookups.weekStartsOn) ?? todayIn(place.timezone);
  const [people, positions, templates, schedule] = await Promise.all([
    access.canPeople
      ? listPeople(orgId, { page: 1, words: [], locationId: place.id, status: 'active' })
      : null,
    access.canScheduleAdmin ? listPositions(orgId, { locationId: place.id }) : null,
    access.canSchedule ? listTemplates(orgId, place.id) : null,
    access.canSchedule ? getSchedule(orgId, place.id, week) : null,
  ]);
  const steps: (Step | null)[] = [
    access.canLocations
      ? {
          label: 'Add your locations',
          done: locationCount > 0,
          href: '/app/admin/locations',
          cta: 'Locations',
        }
      : null,
    people && people.ok
      ? {
          label: `Add the people who work at ${place.name}`,
          done: people.data.total > 1,
          href: '/app/admin/people',
          cta: 'Add people',
        }
      : null,
    positions && positions.ok
      ? {
          label: 'Add the positions you schedule',
          done: positions.data.length > 0,
          href: '/app/admin/positions',
          cta: 'Positions',
        }
      : null,
    templates && templates.ok
      ? {
          label: 'Save a week as a shift template',
          done: templates.data.length > 0,
          href: '/app/admin/shift-templates',
          cta: 'Templates',
        }
      : null,
    schedule && schedule.ok
      ? {
          label: "Publish this week's schedule",
          done: schedule.data?.status === 'published',
          href: `/app/admin/schedule?location=${place.id}`,
          cta: 'Open schedule',
        }
      : null,
  ];
  return steps.filter((s): s is Step => s !== null);
}
