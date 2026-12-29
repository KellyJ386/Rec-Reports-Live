import { notFound } from 'next/navigation';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import {
  issueShiftFeedAction,
  turnOffShiftFeedAction,
} from '@/experiences/employee/actions/shift-feed';
import { ShiftFeedPanel } from '@/experiences/schedule/shift-feed-panel';
import { ScheduleNav } from '@/experiences/schedule/ui';
import { getMyShiftFeed } from '@/domains/staffing';

export const metadata = { title: 'My calendar | Rec Reports' };

export default async function ShiftCalendarPage() {
  const { orgId, personId, access } = await requireStaffArea();
  if (!personId) notFound();
  const feed = await getMyShiftFeed(orgId, personId);
  const on = feed.ok && feed.data?.turned_on === true;
  // Without schedule access the page stays only to turn off an address that still works.
  if (!access.schedule && !on) notFound();

  return (
    <main>
      <h1>My calendar</h1>
      <ScheduleNav />
      <p>
        See your own shifts in Google Calendar, Apple Calendar or Outlook. It shows the shifts you
        are on in published schedules: the job, the place and the time.
      </p>
      {feed.ok ? (
        <>
          <p>{on ? <strong>On.</strong> : <strong>Off.</strong>}</p>
          {access.schedule ? <ShiftFeedPanel action={issueShiftFeedAction} turnedOn={on} /> : null}
          {on ? (
            <ConfirmAction
              action={turnOffShiftFeedAction}
              label="Turn off"
              question="Yes, turn it off. The address stops working at once."
              fields={{}}
            />
          ) : null}
        </>
      ) : (
        <ErrorMessage message={feed.message} />
      )}
      <h2>How to add it</h2>
      <ol>
        <li>Copy the address when it shows.</li>
        <li>
          In your calendar app, choose to add a calendar from a web address (Google calls it
          &quot;From URL&quot;, Apple calls it a subscription).
        </li>
        <li>Paste the address and save.</li>
      </ol>
      <p>
        Your calendar app decides how often it checks for changes, often every few hours. For a
        change today, look at the schedule here. Keep the address private: anyone who has it can see
        when and where you work.
      </p>
    </main>
  );
}
