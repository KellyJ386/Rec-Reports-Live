import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { z } from 'zod';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import {
  approveBookingRequestAction,
  declineBookingRequestAction,
} from '@/experiences/admin/actions/facility-requests';
import { listLocationPeople } from '@/experiences/schedule/people';
import { displayName } from '@/domains/identity';
import {
  archiveBookingTaskAction,
  archiveCoverageRuleAction,
  saveBookingTaskAction,
  saveCoverageRuleAction,
} from '@/experiences/admin/actions/facility';
import {
  issuePublicLinkAction,
  savePublicLinkOptionsAction,
  turnOffPublicLinkAction,
} from '@/experiences/admin/actions/public-links';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { PublicLinkPanel } from '@/experiences/admin/public-link-panel';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { KindSelect, LocationLinks, SpaceSelect } from '@/experiences/facility/ui';
import { listSpaceKinds, listSpaces } from '@/domains/resources';
import { listPositions } from '@/domains/staffing';
import { listTemplateChoices } from '@/domains/workflows';
import {
  anchorLabel,
  coverageGaps,
  formatBookingSpan,
  getBookingRequestContact,
  kindLabel,
  listBookingTaskTemplates,
  listCoverageRules,
  listPublicLinks,
  BOARD_DAYS,
  DEFAULT_DAYS_AHEAD,
  PUBLIC_LINK_KINDS,
  type PublicLinkKind,
  type PublicLinkRow,
  listPendingBookingRequests,
} from '@/domains/scheduling';
import { formatInZone } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Facility bookings | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/facility';
const HOURS_48 = 48 * 3_600_000;
/** Requests shown in the queue at once (each reads its contact once). */
const QUEUE_LIMIT = 50;

export default async function AdminFacilityPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canFacility');
  const places = await getLocationsWithPermission(orgId, 'facility_schedule', 'admin');
  if (!places.ok) return <ErrorMessage message={places.message} />;
  if (places.data.length === 0)
    return <p>You do not manage the facility schedule at any location.</p>;
  const asked = z.guid().safeParse(firstParam((await searchParams).location));
  const location =
    (asked.success ? places.data.find((l) => l.id === asked.data) : undefined) ?? places.data[0];
  if (!location) return <p>You do not manage the facility schedule at any location.</p>;

  const now = currentTimeMs();
  const [templates, rules, gaps, spaces, kinds, positions, taskChoices, links, pending, people] =
    await Promise.all([
      listBookingTaskTemplates(orgId, location.id, true),
      listCoverageRules(orgId, location.id, true),
      coverageGaps(location.id, {
        from: new Date(now).toISOString(),
        to: new Date(now + HOURS_48).toISOString(),
      }),
      listSpaces(orgId, location.id),
      listSpaceKinds(orgId),
      listPositions(orgId, { locationId: location.id }),
      listTemplateChoices(orgId),
      listPublicLinks(orgId, location.id),
      listPendingBookingRequests(orgId, location.id, now),
      listLocationPeople(orgId, location.id),
    ]);
  const queue = pending.ok ? pending.data.slice(0, QUEUE_LIMIT) : [];
  // The contact of each request in the queue: once per page view, for the editors who approve.
  const contacts = await Promise.all(queue.map((r) => getBookingRequestContact(r.id)));
  const personName = new Map(people.map((p) => [p.id, displayName(p)]));
  if (!templates.ok) return <ErrorMessage message={templates.message} />;
  if (!rules.ok) return <ErrorMessage message={rules.message} />;

  const spaceList = spaces.ok ? spaces.data : [];
  const spaceName = new Map(spaceList.map((s) => [s.id, s.name]));
  const kindName = new Map((kinds.ok ? kinds.data : []).map((k) => [k.id, k.name]));
  const positionName = new Map((positions.ok ? positions.data : []).map((p) => [p.id, p.name]));
  const choices = (taskChoices.ok ? taskChoices.data : []).filter(
    (t) => t.archived_at === null && (t.location_id === null || t.location_id === location.id),
  );
  const taskTitle = new Map((taskChoices.ok ? taskChoices.data : []).map((t) => [t.id, t.title]));
  const zone = location.timezone;

  return (
    <main>
      <ModuleConsole name="facility" />
      <LocationLinks places={places.data} currentId={location.id} path={PATH} />
      <p>
        <Link href={buildHref('/app/facility', { location: location.id })}>
          See the facility schedule
        </Link>
      </p>

      <p>
        <Link href={buildHref('/app/admin/facility/imports', { location: location.id })}>
          Schedule imports (read another system&apos;s schedule)
        </Link>
      </p>

      <section id="requests">
        <h2>Space requests</h2>
        <p>
          Approve books the space with every booking rule. Decline needs a reason; the person who
          asked reads it.
        </p>
        {!pending.ok ? <ErrorMessage message={pending.message} /> : null}
        {pending.ok && queue.length === 0 ? <p>No requests are waiting.</p> : null}
        <ul>
          {queue.map((r, i) => {
            const contact = contacts[i];
            return (
              <li key={r.id}>
                <p className="font-bold">{r.title}</p>
                <p>
                  {spaceName.get(r.space_id) ?? 'A space'},{' '}
                  {formatBookingSpan(r.start_at, r.end_at, zone)}. {kindLabel(r.kind)}. Asked by{' '}
                  {personName.get(r.requested_by_person_id) ?? 'a team member'}.
                </p>
                {contact?.ok && (contact.data.contact_name || contact.data.contact_note) ? (
                  <p>
                    Contact:{' '}
                    {[contact.data.contact_name, contact.data.contact_note]
                      .filter(Boolean)
                      .join(', ')}
                  </p>
                ) : null}
                <ActionForm action={approveBookingRequestAction} submitLabel="Approve">
                  <input type="hidden" name="request_id" value={r.id} />
                </ActionForm>
                <ActionForm action={declineBookingRequestAction} submitLabel="Decline">
                  <input type="hidden" name="request_id" value={r.id} />
                  <label>
                    Reason <input name="reason" required maxLength={500} />
                  </label>
                </ActionForm>
              </li>
            );
          })}
        </ul>
        {pending.ok && pending.data.length > QUEUE_LIMIT ? (
          <p>
            Showing the first {QUEUE_LIMIT} of {pending.data.length}.
          </p>
        ) : null}
      </section>

      <section>
        <h2>Bookings short of staff in the next 48 hours</h2>
        <p>
          Times are in the time zone of {location.name} ({zone}).
        </p>
        {!gaps.ok ? <ErrorMessage message={gaps.message} /> : null}
        {gaps.ok && gaps.data.length === 0 ? <p>No booking is short of staff.</p> : null}
        {gaps.ok ? (
          <ul>
            {gaps.data.map((g) => (
              <li key={`${g.booking_id}:${g.position_id}`}>
                <Link href={`/app/facility/bookings/${g.booking_id}`}>
                  {kindLabel(g.kind)}, {spaceName.get(g.space_id) ?? 'A space'},{' '}
                  {formatBookingSpan(g.start_at, g.end_at, zone)}
                </Link>
                <br />
                {positionName.get(g.position_id) ?? 'A position'}: needs {g.required}, scheduled{' '}
                {g.scheduled}.
              </li>
            ))}
          </ul>
        ) : null}
        <p>
          <Link href={buildHref('/app/admin/schedule', { location: location.id })}>
            Open the staff schedule
          </Link>
        </p>
      </section>

      <section>
        <h2>Tasks made for each booking</h2>
        <p>
          When a booking is made, each task here is made too, due this many minutes before the start
          or after the end. Moving a booking moves them; cancelling cancels the ones not done. At
          most 5 per kind of booking.
        </p>
        {templates.data.length === 0 ? <p>No booking tasks yet.</p> : null}
        <ul>
          {templates.data.map((t) => (
            <li key={t.id}>
              <p>
                {kindLabel(t.booking_kind)}:{' '}
                {taskTitle.get(t.task_template_id) ?? 'A task template'}, {t.offset_minutes} minutes{' '}
                {anchorLabel(t.anchor)}
                <ArchivedMark archivedAt={t.archived_at} />
              </p>
              {t.archived_at ? null : (
                <ActionForm action={saveBookingTaskAction} submitLabel="Save">
                  <input type="hidden" name="location_id" value={location.id} />
                  <input type="hidden" name="booking_task_template_id" value={t.id} />
                  <input type="hidden" name="booking_kind" value={t.booking_kind} />
                  <input type="hidden" name="task_template_id" value={t.task_template_id} />
                  <AnchorFields anchor={t.anchor} offset={t.offset_minutes} />
                </ActionForm>
              )}
              <ActionForm
                action={archiveBookingTaskAction}
                submitLabel={t.archived_at ? 'Restore' : 'Archive'}
              >
                <input type="hidden" name="location_id" value={location.id} />
                <input type="hidden" name="booking_task_template_id" value={t.id} />
                <input type="hidden" name="archived" value={t.archived_at ? 'no' : 'yes'} />
              </ActionForm>
            </li>
          ))}
        </ul>
        <h3>Add a booking task</h3>
        {choices.length === 0 ? (
          <p>
            There are no task templates to use yet.{' '}
            <Link href="/app/admin/task-templates">Add a task template</Link> first.
          </p>
        ) : (
          <ActionForm action={saveBookingTaskAction} submitLabel="Add">
            <input type="hidden" name="location_id" value={location.id} />
            <p>
              <label>
                Kind of booking <KindSelect name="booking_kind" />
              </label>
            </p>
            <p>
              <label>
                Task template{' '}
                <select name="task_template_id" required defaultValue="">
                  <option value="" disabled>
                    Choose one
                  </option>
                  {choices.map((t) => (
                    <option key={t.id} value={t.id}>
                      {t.title}
                    </option>
                  ))}
                </select>
              </label>
            </p>
            <AnchorFields anchor="before_start" offset={60} />
          </ActionForm>
        )}
      </section>

      <section>
        <h2>Staff each booking needs</h2>
        <p>
          A coverage rule asks for at least this many people in a position on the staff schedule
          while a matching booking runs. Leave the space and kind blank to match every booking.
        </p>
        {rules.data.length === 0 ? <p>No coverage rules yet.</p> : null}
        <ul>
          {rules.data.map((r) => (
            <li key={r.id}>
              <p>
                {positionName.get(r.position_id) ?? 'A position'}: at least {r.min_staff}.{' '}
                {r.booking_kind ? kindLabel(r.booking_kind) : 'Every kind'}.{' '}
                {r.space_id
                  ? (spaceName.get(r.space_id) ?? 'A space')
                  : r.space_kind_id
                    ? `Every ${kindName.get(r.space_kind_id) ?? 'kind of space'}`
                    : 'Every space'}
                <ArchivedMark archivedAt={r.archived_at} />
              </p>
              <ActionForm
                action={archiveCoverageRuleAction}
                submitLabel={r.archived_at ? 'Restore' : 'Archive'}
              >
                <input type="hidden" name="location_id" value={location.id} />
                <input type="hidden" name="rule_id" value={r.id} />
                <input type="hidden" name="archived" value={r.archived_at ? 'no' : 'yes'} />
              </ActionForm>
            </li>
          ))}
        </ul>
        <h3>Add a coverage rule</h3>
        {(positions.ok ? positions.data : []).length === 0 ? (
          <p>
            This location has no positions yet. <Link href="/app/admin/positions">Add one</Link>{' '}
            first.
          </p>
        ) : (
          <ActionForm action={saveCoverageRuleAction} submitLabel="Add">
            <input type="hidden" name="location_id" value={location.id} />
            <p>
              <label>
                Position{' '}
                <select name="position_id" required defaultValue="">
                  <option value="" disabled>
                    Choose one
                  </option>
                  {(positions.ok ? positions.data : []).map((p) => (
                    <option key={p.id} value={p.id}>
                      {p.name}
                    </option>
                  ))}
                </select>
              </label>
            </p>
            <p>
              <label>
                At least this many people{' '}
                <input
                  name="min_staff"
                  type="text"
                  inputMode="numeric"
                  pattern="[0-9]*"
                  required
                  maxLength={2}
                  size={3}
                  defaultValue="1"
                />
              </label>
            </p>
            <p>
              <label>
                Kind of booking{' '}
                <KindSelect name="booking_kind" required={false} anyLabel="Every kind" />
              </label>
            </p>
            <p>
              <label>
                Space <SpaceSelect spaces={spaceList} required={false} />
              </label>
            </p>
            <p>
              <label>
                or kind of space{' '}
                <select name="space_kind_id" defaultValue="">
                  <option value="">Any kind of space</option>
                  {(kinds.ok ? kinds.data : []).map((k) => (
                    <option key={k.id} value={k.id}>
                      {k.name}
                    </option>
                  ))}
                </select>
              </label>
              <br />
              <small>Choose a space or a kind of space, not both.</small>
            </p>
          </ActionForm>
        )}
      </section>

      <section>
        <h2>Public schedule</h2>
        <p>
          Share when spaces are booked, without signing in: a schedule link for a web page, a
          calendar feed for calendar apps, and a display board for a lobby screen. They show the
          space, the time and the public name, or &quot;Booked&quot;. Never the title, the contact
          or the note.
        </p>
        <p>
          Public names are off until you turn them on for a link. A public name is the
          booking&apos;s &quot;Public name&quot;, which anyone who can edit bookings can fill in.
          Changes show on the public pages within a minute.
        </p>
        {!links.ok ? <ErrorMessage message={links.message} /> : null}
        {PUBLIC_LINK_KINDS.map((kind) => (
          <PublicLinkSection
            key={kind}
            kind={kind}
            locationId={location.id}
            zone={zone}
            row={links.ok ? (links.data.find((l) => l.kind === kind) ?? null) : null}
            spaces={spaceList
              .filter((sp) => sp.archived_at === null)
              .map((sp) => ({ id: sp.id, name: sp.name }))}
          />
        ))}
      </section>
    </main>
  );
}

const LINK_TITLE: Record<PublicLinkKind, string> = {
  schedule: 'Schedule link',
  feed: 'Calendar feed',
  board: 'Display board',
};

const LINK_HELP: Record<PublicLinkKind, string> = {
  schedule: 'A web page with the bookings of the next days.',
  feed: 'An address to add to Google Calendar, Outlook or Apple Calendar. It updates about every hour.',
  board: `A big-type page for a lobby screen: now and next for each space, today and the next ${BOARD_DAYS - 1} days. It refreshes every minute.`,
};

function PublicLinkSection({
  kind,
  locationId,
  zone,
  row,
  spaces,
}: {
  kind: PublicLinkKind;
  locationId: string;
  zone: string;
  row: PublicLinkRow | null;
  spaces: { id: string; name: string }[];
}) {
  const on = row?.turned_on === true;
  return (
    <div className="card p-4" style={{ marginBottom: '1rem' }}>
      <h3>{LINK_TITLE[kind]}</h3>
      <p>{LINK_HELP[kind]}</p>
      <p>
        {on ? <strong>On.</strong> : <strong>Off.</strong>}{' '}
        {on && row?.issued_at ? `Made ${formatInZone(row.issued_at, zone)}.` : null}
      </p>
      <PublicLinkPanel
        action={issuePublicLinkAction}
        locationId={locationId}
        kind={kind}
        turnedOn={on}
        spaces={kind === 'feed' ? spaces : []}
      />
      {on ? (
        <ConfirmAction
          action={turnOffPublicLinkAction}
          label="Turn off"
          question="Yes, turn it off. The address stops working at once."
          fields={{ location_id: locationId, kind }}
        />
      ) : null}
      <ActionForm action={savePublicLinkOptionsAction} submitLabel="Save">
        <input type="hidden" name="location_id" value={locationId} />
        <input type="hidden" name="kind" value={kind} />
        <p>
          <label>
            <input
              type="checkbox"
              name="show_public_titles"
              value="yes"
              defaultChecked={row?.show_public_titles ?? false}
            />{' '}
            Show public names (each booking&apos;s &quot;Public name&quot;; when off, every booking
            shows &quot;Booked&quot;)
          </label>
        </p>
        {kind === 'schedule' ? (
          <p>
            <label>
              Days to show (1 to 31){' '}
              <input
                name="days_ahead"
                type="text"
                inputMode="numeric"
                pattern="[0-9]*"
                maxLength={2}
                size={3}
                defaultValue={String(row?.days_ahead ?? DEFAULT_DAYS_AHEAD)}
              />
            </label>
          </p>
        ) : (
          <input
            type="hidden"
            name="days_ahead"
            value={String(row?.days_ahead ?? DEFAULT_DAYS_AHEAD)}
          />
        )}
      </ActionForm>
    </div>
  );
}

function AnchorFields({ anchor, offset }: { anchor: string; offset: number }) {
  return (
    <>
      <p>
        <label>
          Minutes{' '}
          <input
            name="offset_minutes"
            type="text"
            inputMode="numeric"
            pattern="[0-9]*"
            required
            maxLength={4}
            size={5}
            defaultValue={String(offset)}
          />
        </label>{' '}
        <select name="anchor" defaultValue={anchor} aria-label="Before the start or after the end">
          <option value="before_start">before the start</option>
          <option value="after_end">after the end</option>
        </select>
      </p>
    </>
  );
}
