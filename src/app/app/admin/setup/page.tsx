import Link from 'next/link';
import { z } from 'zod';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import { applyQuickSetupAction } from '@/experiences/admin/actions/quick-setup';
import { ErrorMessage } from '@/experiences/admin/ui';
import { LocationLinks } from '@/experiences/facility/ui';
import {
  STARTER_KEYS as CHECKLIST_KEYS,
  STARTER_LABELS as CHECKLIST_LABELS,
} from '@/domains/forms';
import { listModules } from '@/domains/identity';
import { isCoreModule, listAllLocations, listDisabledModules } from '@/domains/organizations';
import {
  EXTRA_SPACE_ROWS,
  PRESETS,
  PRESET_KEYS,
  SPACE_KINDS,
  SPACE_KIND_LABELS,
  parseResultParam,
  presetFor,
  resultText,
  type PresetKey,
} from '@/domains/quick-setup';
import { STARTER_KEYS as READING_KEYS, STARTER_LABELS as READING_LABELS } from '@/domains/readings';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Quick setup | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/setup';
const INVITE_NOTES: Record<string, string> = {
  sent: 'The customer is added and the first admin has been emailed an invite.',
  later: 'The customer is added. Send the first admin their invite when you are ready.',
  failed: 'The customer is added, but the invite was not sent. Try again on the admin’s page.',
};

export default async function QuickSetupPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, orgName } = await requireAdminArea('isOrgAdmin');
  const sp = await searchParams;
  const locations = await listAllLocations(orgId);
  const places = locations.ok ? locations.data : [];
  const asked = z.guid().safeParse(firstParam(sp.location));
  const place = (asked.success ? places.find((l) => l.id === asked.data) : undefined) ?? places[0];
  const preset = presetFor(firstParam(sp.type));
  const invite = firstParam(sp.invite);
  const inviteNote =
    invite && Object.hasOwn(INVITE_NOTES, invite) ? INVITE_NOTES[invite] : undefined;
  const done = parseResultParam(firstParam(sp.done));
  const person = z.guid().safeParse(firstParam(sp.person));

  return (
    <main>
      <h1>Quick setup</h1>
      <p>Set up a building for {orgName} in one go. You can change everything later.</p>
      {!locations.ok ? <ErrorMessage message={locations.message} /> : null}
      {inviteNote ? (
        <p role="status">
          {inviteNote}{' '}
          {person.success ? (
            <Link href={`/app/admin/people/${person.data}`}>Open the first admin</Link>
          ) : null}
        </p>
      ) : null}
      {done ? <p role="status">{resultText(done)}</p> : null}
      {locations.ok && !place ? (
        <p>
          <Link href="/app/admin/locations/new">Add a location</Link> first.
        </p>
      ) : null}
      {place ? (
        <>
          <LocationLinks
            places={places}
            currentId={place.id}
            path={PATH}
            params={{ type: preset ?? undefined }}
          />
          <h2>1. What kind of building is {place.name}?</h2>
          <ul>
            {PRESET_KEYS.map((key) => (
              <li key={key}>
                {key === preset ? (
                  <strong>{PRESETS[key].label}</strong>
                ) : (
                  <Link href={buildHref(PATH, { location: place.id, type: key })}>
                    {PRESETS[key].label}
                  </Link>
                )}
                : {PRESETS[key].about}
              </li>
            ))}
          </ul>
          {preset ? (
            <PlanForm orgId={orgId} locationId={place.id} preset={preset} key={place.id + preset} />
          ) : null}
          {done ? <NextSteps locationId={place.id} /> : null}
        </>
      ) : null}
    </main>
  );
}

async function PlanForm({
  orgId,
  locationId,
  preset,
}: {
  orgId: string;
  locationId: string;
  preset: PresetKey;
}) {
  const p = PRESETS[preset];
  const [modules, disabled] = await Promise.all([
    listModules(),
    listDisabledModules(orgId, locationId),
  ]);
  if (!modules.ok) return <ErrorMessage message={modules.message} />;
  if (!disabled.ok) return <ErrorMessage message={disabled.message} />;
  const off = new Set(disabled.data);
  const switchable = modules.data.filter((m) => !isCoreModule(m.key) && !off.has(m.key));
  // Rows past the suggestions are blank, for the spaces only this building has.
  const rows = [
    ...p.spaces,
    ...Array.from({ length: EXTRA_SPACE_ROWS }, () => ({
      kind: 'room' as const,
      name: '',
      count: false,
    })),
  ];
  const pickList = (
    name: string,
    keys: readonly string[],
    labels: Record<string, string>,
    ticked: readonly string[],
  ) => (
    <ul>
      {keys.map((key) => (
        <li key={key}>
          <label>
            <input type="checkbox" name={name} value={key} defaultChecked={ticked.includes(key)} />{' '}
            {labels[key]}
          </label>
        </li>
      ))}
    </ul>
  );

  return (
    <>
      <h2>2. Check the list</h2>
      <p>Untick what you do not have. Change any name. Nothing you already have is changed.</p>
      <ActionForm action={applyQuickSetupAction} submitLabel="Set it up">
        <input type="hidden" name="location_id" value={locationId} />
        <input type="hidden" name="space_rows" value={rows.length} />
        <fieldset>
          <legend>Spaces</legend>
          {rows.map((s, i) => (
            <p key={i}>
              {i < p.spaces.length ? (
                <label>
                  <input type="checkbox" name={`space_on_${i}`} value="yes" defaultChecked /> Add
                </label>
              ) : (
                // An empty row counts as soon as it has a name.
                <>
                  <input type="hidden" name={`space_on_${i}`} value="yes" />
                  <span>Another one</span>
                </>
              )}{' '}
              <input
                name={`space_name_${i}`}
                aria-label={`Name of space ${i + 1}`}
                defaultValue={s.name}
                maxLength={200}
              />{' '}
              <select
                name={`space_kind_${i}`}
                aria-label={`Kind of space ${i + 1}`}
                defaultValue={s.kind}
              >
                {SPACE_KINDS.map((k) => (
                  <option key={k} value={k}>
                    {SPACE_KIND_LABELS[k]}
                  </option>
                ))}
              </select>{' '}
              {off.has('headcounts') ? null : (
                <label>
                  <input
                    type="checkbox"
                    name={`space_count_${i}`}
                    value="yes"
                    defaultChecked={s.count}
                  />{' '}
                  Count people here
                </label>
              )}
            </p>
          ))}
        </fieldset>
        <fieldset>
          <legend>Job titles</legend>
          <p>
            <label>
              One on each line
              <br />
              <textarea name="job_titles" rows={7} defaultValue={p.jobTitles.join('\n')} />
            </label>
          </p>
          {off.has('staff_schedule') ? null : (
            <p>
              <label>
                <input type="checkbox" name="positions" value="yes" defaultChecked /> Also use them
                as positions on the staff schedule
              </label>
            </p>
          )}
        </fieldset>
        {off.has('checklists') || off.has('forms') ? null : (
          <fieldset>
            <legend>Checklists</legend>
            <p>
              Each one arrives as a draft. Read it, change it, then publish it under Checklists and
              forms.
            </p>
            {pickList('checklists', CHECKLIST_KEYS, CHECKLIST_LABELS, p.checklists)}
          </fieldset>
        )}
        {off.has('readings') ? null : (
          <fieldset>
            <legend>Readings</legend>
            <p>
              Each one arrives as a draft. Check its safe range against your local health code, then
              turn it on under Readings.
            </p>
            {pickList('readings', READING_KEYS, READING_LABELS, p.readings)}
          </fieldset>
        )}
        <fieldset>
          <legend>Modules this building uses</legend>
          <p>
            Untick a module to turn it off here. You can turn it on again under Locations and
            modules.
          </p>
          <ul>
            {switchable.map((m) => (
              <li key={m.key}>
                <input type="hidden" name="module_shown" value={m.key} />
                <label>
                  <input type="checkbox" name="module_on" value={m.key} defaultChecked /> {m.name}
                </label>
              </li>
            ))}
          </ul>
        </fieldset>
      </ActionForm>
    </>
  );
}

function NextSteps({ locationId }: { locationId: string }) {
  return (
    <>
      <h2>What to do next</h2>
      <ul>
        <li>
          <Link href="/app/admin/people/new">Add your people</Link> and send their invites.
        </li>
        <li>
          <Link href="/app/admin/forms">Read and publish the checklists</Link>.
        </li>
        <li>
          <Link href={buildHref('/app/admin/reminders', { location: locationId })}>
            Set reminders
          </Link>
          .
        </li>
      </ul>
    </>
  );
}
