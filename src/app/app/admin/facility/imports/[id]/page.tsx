import Link from 'next/link';
import { notFound } from 'next/navigation';
import { z } from 'zod';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import {
  deleteKindRuleAction,
  deletePlaceRuleAction,
  saveKindRuleAction,
  savePlaceRuleAction,
} from '@/experiences/admin/actions/imports';
import { UploadFileForm } from '@/experiences/admin/imports-forms';
import { ErrorMessage } from '@/experiences/admin/ui';
import { KindSelect, SpaceSelect } from '@/experiences/facility/ui';
import { listSpaces } from '@/domains/resources';
import { kindLabel } from '@/domains/scheduling';
import {
  RUNS_SHOWN,
  getSource,
  listKindRules,
  listPlaceRules,
  listRuns,
  placeSuggestions,
  type KindRuleRow,
  type PlaceRuleRow,
} from '@/domains/schedule-imports';
import { buildHref } from '@/lib/paging';

export const metadata = { title: 'Schedule source | Rec Reports' };
export const dynamic = 'force-dynamic';

const LIST = '/app/admin/facility/imports';
const MATCH_LABEL: Record<string, string> = {
  exact: 'is',
  prefix: 'starts with',
  contains: 'contains',
};

export default async function ImportSourcePage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  if (!z.guid().safeParse(id).success) notFound();
  const { orgId } = await requireAdminArea('canFacility');
  const found = await getSource(orgId, id);
  if (!found.ok) return <ErrorMessage message={found.message} />;
  const source = found.data;
  if (!source) notFound();
  const places = await getLocationsWithPermission(orgId, 'facility_schedule', 'admin');
  if (!places.ok) return <ErrorMessage message={places.message} />;
  const location = places.data.find((l) => l.id === source.location_id);
  if (!location) notFound();

  const [placeRules, kindRules, runs, spaces] = await Promise.all([
    listPlaceRules(orgId, source.id),
    listKindRules(orgId, source.id),
    listRuns(orgId, source.id, RUNS_SHOWN),
    listSpaces(orgId, location.id),
  ]);
  if (!placeRules.ok) return <ErrorMessage message={placeRules.message} />;
  if (!kindRules.ok) return <ErrorMessage message={kindRules.message} />;
  const spaceList = spaces.ok ? spaces.data : [];
  const spaceName = new Map(spaceList.map((s) => [s.id, s.name]));
  const archived = source.status === 'archived';
  // Place names the last runs could not match, minus the ones a rule now covers exactly.
  const covered = new Set(
    placeRules.data
      .filter((r) => r.match_type === 'exact')
      .map((r) => r.pattern.trim().toLowerCase()),
  );
  const suggestions = (runs.ok ? placeSuggestions(runs.data) : []).filter(
    (s) => !covered.has(s.name.trim().toLowerCase()),
  );
  const hidden = (
    <>
      <input type="hidden" name="location_id" value={location.id} />
      <input type="hidden" name="source_id" value={source.id} />
    </>
  );

  return (
    <main>
      <h1>{source.name}</h1>
      <p>
        <Link href={buildHref(LIST, { location: location.id })}>Back to schedule imports</Link>
      </p>
      {archived ? <p>This source is archived. It cannot be changed.</p> : null}

      {source.provider === 'file' && !archived ? (
        <section>
          <h2>Upload a file</h2>
          <p>
            An .ics file, or a .csv file with the columns title, start, end and location (and
            optionally id). Times are in {location.timezone}. Bookings missing from a new file are
            removed only inside its time window.
          </p>
          <UploadFileForm locationId={location.id} sourceId={source.id} />
        </section>
      ) : null}

      <section>
        <h2>Place rules</h2>
        <p>
          Which space an event goes in, from the place name in the other system. The highest
          priority wins; then &quot;is&quot; before &quot;starts with&quot; before
          &quot;contains&quot;. An event that matches no rule goes in the default space
          {source.default_space_id
            ? ` (${spaceName.get(source.default_space_id) ?? 'a space'})`
            : ', and with no default space it is skipped'}
          .
        </p>
        {placeRules.data.length === 0 ? <p>No place rules yet.</p> : null}
        <ul>
          {placeRules.data.map((r) => (
            <li key={r.id}>
              <PlaceRule rule={r} spaces={spaceList} hidden={hidden} readOnly={archived} />
            </li>
          ))}
        </ul>
        {archived ? null : (
          <>
            <h3>Add a place rule</h3>
            {suggestions.length > 0 ? (
              <>
                <p>Place names seen in the last syncs that match no rule:</p>
                <ul>
                  {suggestions.map((s) => (
                    <li key={s.name}>
                      {s.name} ({s.count})
                    </li>
                  ))}
                </ul>
                <p>
                  <small>Copy a name below, or type part of it.</small>
                </p>
              </>
            ) : null}
            <ActionForm action={savePlaceRuleAction} submitLabel="Add place rule">
              {hidden}
              <input type="hidden" name="rule_id" value="" />
              <PlaceFields spaces={spaceList} suggestions={suggestions.map((s) => s.name)} />
            </ActionForm>
          </>
        )}
      </section>

      <section>
        <h2>Kind rules</h2>
        <p>
          Which kind of booking an event is, from its title. An event that matches no rule gets{' '}
          {kindLabel(source.default_kind)}. A booking keeps the kind it first came in with.
        </p>
        {kindRules.data.length === 0 ? <p>No kind rules yet.</p> : null}
        <ul>
          {kindRules.data.map((r) => (
            <li key={r.id}>
              <KindRule rule={r} hidden={hidden} readOnly={archived} />
            </li>
          ))}
        </ul>
        {archived ? null : (
          <>
            <h3>Add a kind rule</h3>
            <ActionForm action={saveKindRuleAction} submitLabel="Add kind rule">
              {hidden}
              <input type="hidden" name="rule_id" value="" />
              <KindFields />
            </ActionForm>
          </>
        )}
      </section>
    </main>
  );
}

function MatchSelect({ value }: { value: string }) {
  return (
    <select name="match_type" defaultValue={value} aria-label="How to match">
      <option value="exact">is</option>
      <option value="prefix">starts with</option>
      <option value="contains">contains</option>
    </select>
  );
}

function Priority({ value }: { value: number }) {
  return (
    <label>
      Priority (0 to 1000){' '}
      <input
        name="priority"
        type="text"
        inputMode="numeric"
        pattern="[0-9]*"
        maxLength={4}
        size={5}
        defaultValue={String(value)}
      />
    </label>
  );
}

function PlaceFields({
  rule,
  spaces,
  suggestions = [],
}: {
  rule?: PlaceRuleRow;
  spaces: Parameters<typeof SpaceSelect>[0]['spaces'];
  suggestions?: string[];
}) {
  const listId = rule ? undefined : 'place-suggestions';
  return (
    <>
      <p>
        If the place <MatchSelect value={rule?.match_type ?? 'exact'} />{' '}
        <input
          name="pattern"
          required
          maxLength={200}
          defaultValue={rule?.pattern ?? ''}
          list={listId}
          aria-label="Place name"
        />
        {listId ? (
          <datalist id={listId}>
            {suggestions.map((s) => (
              <option key={s} value={s} />
            ))}
          </datalist>
        ) : null}
      </p>
      <p>
        use the space <SpaceSelect spaces={spaces} name="space_id" value={rule?.space_id} />
      </p>
      <p>
        <Priority value={rule?.priority ?? 0} />
      </p>
    </>
  );
}

function PlaceRule({
  rule,
  spaces,
  hidden,
  readOnly,
}: {
  rule: PlaceRuleRow;
  spaces: Parameters<typeof SpaceSelect>[0]['spaces'];
  hidden: React.ReactNode;
  readOnly: boolean;
}) {
  const name = spaces.find((s) => s.id === rule.space_id)?.name ?? 'a space';
  return (
    <>
      <p>
        Place {MATCH_LABEL[rule.match_type] ?? rule.match_type} &quot;{rule.pattern}&quot; goes in{' '}
        {name}. Priority {rule.priority}.
      </p>
      {readOnly ? null : (
        <details>
          <summary>Edit</summary>
          <ActionForm action={savePlaceRuleAction} submitLabel="Save">
            {hidden}
            <input type="hidden" name="rule_id" value={rule.id} />
            <PlaceFields rule={rule} spaces={spaces} />
          </ActionForm>
          <ActionForm action={deletePlaceRuleAction} submitLabel="Delete">
            {hidden}
            <input type="hidden" name="rule_id" value={rule.id} />
          </ActionForm>
        </details>
      )}
    </>
  );
}

function KindFields({ rule }: { rule?: KindRuleRow }) {
  return (
    <>
      <p>
        If the title <MatchSelect value={rule?.match_type ?? 'contains'} />{' '}
        <input
          name="pattern"
          required
          maxLength={200}
          defaultValue={rule?.pattern ?? ''}
          aria-label="Title text"
        />
      </p>
      <p>
        the kind is <KindSelect name="kind" value={rule?.kind ?? 'other'} />
      </p>
      <p>
        <Priority value={rule?.priority ?? 0} />
      </p>
    </>
  );
}

function KindRule({
  rule,
  hidden,
  readOnly,
}: {
  rule: KindRuleRow;
  hidden: React.ReactNode;
  readOnly: boolean;
}) {
  return (
    <>
      <p>
        Title {MATCH_LABEL[rule.match_type] ?? rule.match_type} &quot;{rule.pattern}&quot; is{' '}
        {kindLabel(rule.kind)}. Priority {rule.priority}.
      </p>
      {readOnly ? null : (
        <details>
          <summary>Edit</summary>
          <ActionForm action={saveKindRuleAction} submitLabel="Save">
            {hidden}
            <input type="hidden" name="rule_id" value={rule.id} />
            <KindFields rule={rule} />
          </ActionForm>
          <ActionForm action={deleteKindRuleAction} submitLabel="Delete">
            {hidden}
            <input type="hidden" name="rule_id" value={rule.id} />
          </ActionForm>
        </details>
      )}
    </>
  );
}
