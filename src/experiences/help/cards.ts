// The how-to cards of the in-app Help (/app/help), as typed data. Plain language for a front-line
// worker on a phone: short numbered steps, the words that are on the screen.
//
// A label from the screen (a button, a field, a heading) is written in straight double quotes in a
// step, like "Clock in". cards.test.ts reads every such label and fails when it is no longer in the
// source of the card's pages or the components they use, when a route has no page, or when a built
// module has no card. So a card goes stale loudly, not quietly.
//
// Never put sensitive data in a card: no names, no injury or medical details, no example notes.
import type { AdminAccess } from '@/experiences/admin/access';
import type { StaffAccess } from '@/experiences/employee/access';
import type { MODULE_KEYS } from '@/domains/identity';

export type ModuleKey = (typeof MODULE_KEYS)[number];

/**
 * Who can open what a card is about. A card shows when any one of its needs is met.
 * `everyone`: every signed-in member (Notifications); `anyAdmin`: someone with any admin screen.
 */
export type HelpNeed =
  | { kind: 'everyone' }
  | { kind: 'anyAdmin' }
  | { kind: 'staff'; flag: keyof StaffAccess }
  | { kind: 'admin'; flag: keyof AdminAccess };

export type HelpAudience = 'staff' | 'manager';

export type HelpCard = {
  /** In the address: /app/help/<slug>. Lower case and dashes. */
  slug: string;
  title: string;
  /** One line under the title in the list. */
  summary: string;
  audience: HelpAudience;
  /** The permission modules the card is about (empty for Notifications and the admin home). */
  modules: readonly ModuleKey[];
  needs: readonly HelpNeed[];
  /** The app pages the card is about. The first one without a [segment] is the "Open" link. */
  routes: readonly string[];
  /** Numbered steps. Labels from the screen go in straight double quotes. */
  steps: readonly string[];
  /** An optional line after the steps, for a rule to remember. */
  note?: string;
};

const staff = (flag: keyof StaffAccess): HelpNeed => ({ kind: 'staff', flag });
const admin = (flag: keyof AdminAccess): HelpNeed => ({ kind: 'admin', flag });

export const HELP_CARDS: readonly HelpCard[] = [
  // ---- For staff ----------------------------------------------------------------------------
  {
    slug: 'clock-in-and-out',
    title: 'Clock in and out',
    summary: 'Start and end your shift with the big button.',
    audience: 'staff',
    modules: ['time_clock'],
    needs: [staff('timeClock')],
    routes: ['/app', '/app/time'],
    steps: [
      'Open "Home". The "Time clock" card is at the top.',
      'If you work at more than one place, pick it under "Where".',
      'Tap "Clock in". You see "You are clocked in."',
      'At the end of your shift, type your unpaid break in "Break (minutes)". Leave 0 if you had none.',
      'Tap "Clock out".',
    ],
    note: 'Tap once and wait. A double tap still makes one punch.',
  },
  {
    slug: 'my-time',
    title: 'Check your hours',
    summary: 'Your punches for the last 14 days.',
    audience: 'staff',
    modules: ['time_clock'],
    needs: [staff('timeClock')],
    routes: ['/app/time'],
    steps: [
      'Tap "My time" in the menu.',
      'Each day shows when you clocked in and out, and the time worked.',
      'Something wrong? Ask a manager to fix it. Fixed punches say "Fixed by a manager".',
    ],
  },
  {
    slug: 'take-a-reading',
    title: 'Take a reading',
    summary: 'Log a pool, spa or food temperature reading.',
    audience: 'staff',
    modules: ['readings'],
    needs: [staff('readingsEdit')],
    routes: ['/app/readings'],
    steps: [
      'Tap "Readings" in the menu. Pick the location if you work at more than one.',
      'Under "Take a reading", choose the "Reading" and type the "Value".',
      'Out of the safe range? Write what you did in "What was done (needed if out of range)".',
      'Took it a while ago? Open "Taken earlier?" and set the "Time taken" (up to 4 hours back).',
      'Tap "Save reading". It shows under "Today\'s readings".',
      'Typed it wrong? Take it again and use "Fixing a wrong reading?" to pick the one it replaces.',
    ],
    note: 'An out of range reading is flagged for the managers. "Due" lists when each reading is expected.',
  },
  {
    slug: 'my-schedule',
    title: 'See your schedule',
    summary: 'Your next shifts and the week at your location.',
    audience: 'staff',
    modules: ['staff_schedule'],
    needs: [staff('schedule')],
    routes: ['/app/schedule'],
    steps: [
      'Tap "Schedule".',
      '"My next shifts" lists the shifts you are on.',
      '"The week at my location" shows everyone. Pick a "Location" and tap "Show".',
      'Use "Earlier week" and "Later week" to move between weeks.',
    ],
  },
  {
    slug: 'availability',
    title: 'Tell managers when you can work',
    summary: 'Add the days and times you can or cannot work.',
    audience: 'staff',
    modules: ['availability_time_off'],
    needs: [staff('schedule')],
    routes: ['/app/schedule/availability'],
    steps: [
      'Tap "Schedule", then "Availability".',
      'Under "Add a time", pick the "Day" and the times.',
      'Tap "Save".',
      'To take one off the list, tap "Remove" next to it.',
    ],
    note: 'This is a note for your managers. It does not block a shift.',
  },
  {
    slug: 'time-off',
    title: 'Ask for time off',
    summary: 'Send a time off request to a manager.',
    audience: 'staff',
    modules: ['availability_time_off'],
    needs: [staff('schedule')],
    routes: ['/app/schedule/time-off'],
    steps: [
      'Tap "Schedule", then "Time off".',
      'Pick the "First day". Pick a "Last day" only if it is more than one day.',
      'Add a reason if you want to. It is optional.',
      'Tap "Ask for time off".',
      'A manager decides. See the answer under "My requests". To take it back, tap "Cancel".',
    ],
  },
  {
    slug: 'swap-or-drop',
    title: 'Swap or drop a shift',
    summary: 'Offer a shift to someone, or ask to drop it.',
    audience: 'staff',
    modules: ['shift_swaps'],
    needs: [staff('schedule')],
    routes: ['/app/schedule', '/app/schedule/swaps'],
    steps: [
      'Tap "Schedule". Under the shift, open "Swap or drop this shift".',
      'To swap: pick a person under "Offer it to", then tap "Offer swap".',
      'To drop: tap "Ask to drop it". The shift is still yours until a manager says yes.',
      'Someone offered you a shift? Open "Swaps and drops". Under "Offered to me", tap "Accept" or "Decline".',
    ],
  },
  {
    slug: 'open-shifts',
    title: 'Pick up an open shift',
    summary: 'Ask for a shift that has nobody on it.',
    audience: 'staff',
    modules: ['shift_swaps'],
    needs: [staff('schedule')],
    routes: ['/app/schedule/open'],
    steps: [
      'Tap "Schedule", then "Open shifts".',
      'Find a shift you can work and tap "Ask for this shift".',
      'A manager decides. Your asks are under "My requests".',
      'Changed your mind? Tap "Cancel request".',
    ],
  },
  {
    slug: 'checklists',
    title: 'Fill in a checklist',
    summary: 'Do the checklists that are due on your shift.',
    audience: 'staff',
    modules: ['checklists'],
    needs: [staff('checklists')],
    routes: ['/app/checklists', '/app/checklists/[runId]', '/app/checklists/now'],
    steps: [
      'Tap "Checklists". "Open now" lists what is due.',
      'Tap "Start" on a checklist.',
      'Answer each question, then tap "Submit". You see "Saved."',
      'Running late? You can still send it for 60 minutes after the due time. After that it shows as missed.',
      'Need one that is not on the list? Tap "Do a checklist now" and pick it.',
    ],
  },
  {
    slug: 'checklists-offline',
    title: 'Checklists with no signal',
    summary: 'Fill in a checklist offline. It sends later.',
    audience: 'staff',
    modules: ['checklists'],
    needs: [staff('checklistsEdit')],
    routes: ['/app/checklists/[runId]', '/app'],
    steps: [
      'Open "Checklists" while you still have signal. The phone keeps the checklists you open.',
      'With no signal, fill it in and tap "Submit".',
      'You see "Saved on this phone. It will send when you\'re back online."',
      '"Home" shows "Offline. Your checklist will send when you\'re back online."',
      'It sends by itself when you are back online. If "Could not be sent" shows, read why, then tap "Discard" or fill it in again.',
    ],
    note: 'Do not sign out while a checklist is waiting to send.',
  },
  {
    slug: 'report-incident',
    title: 'Report an incident',
    summary: 'Something went wrong or was unsafe, and nobody was hurt.',
    audience: 'staff',
    modules: ['incidents'],
    needs: [staff('incidentsEdit')],
    routes: ['/app/report', '/app/incidents/new', '/app/incidents'],
    steps: [
      'Tap "Report", then "Report an incident".',
      'If asked "Where did it happen?", pick the location.',
      'Fill in "When did it happen?", "Type", "How serious" and "What happened?".',
      'Add anyone who saw it or was involved with "Add a person".',
      'Tap "Send report".',
      'No signal? Tap "Save draft on this phone" and send it later, or tap "Send report" and it goes when you are back online.',
      'See your reports and their status under "My reports".',
    ],
    note: 'Someone was hurt? Use "Report an accident" instead.',
  },
  {
    slug: 'report-accident',
    title: 'Report an accident',
    summary: 'Someone was hurt. Needs a connection to send.',
    audience: 'staff',
    modules: ['accidents'],
    needs: [staff('accidentsEdit')],
    routes: ['/app/report', '/app/accidents/new'],
    steps: [
      'Accidents need a connection. Check you have signal or Wi-Fi first.',
      'Tap "Report", then "Report an accident".',
      'If asked "Where did it happen?", pick the location.',
      'Fill in "Who was hurt", "Where they were hurt", "What kind of injury" and "Care".',
      'Tap "Send report".',
      'If you see "You need a connection to send an accident report.", move to signal and tap "Send report" again.',
    ],
    note: 'Nothing about an accident is saved on the phone: no draft and no queue. Keep the form open until it sends.',
  },
  {
    slug: 'daily-log',
    title: 'Add to the daily log',
    summary: 'Write what happened on your shift.',
    audience: 'staff',
    modules: ['daily_log'],
    needs: [staff('log')],
    routes: ['/app/log'],
    steps: [
      'Tap "Log".',
      'Under "Add to log", pick a "Category". Pick a space if it was in one place.',
      'Write it in "What happened".',
      'Tap "Add to log".',
      'Made a mistake? Tap "Correct this" on the entry. It adds a new entry; the old one stays.',
    ],
    note: 'Do not write injury or medical details in the log. Use an accident report.',
  },
  {
    slug: 'handoffs',
    title: 'Hand off to the next shift',
    summary: 'Leave a note the next shift must read.',
    audience: 'staff',
    modules: ['daily_log'],
    needs: [staff('log')],
    routes: ['/app/log'],
    steps: [
      'Tap "Log".',
      'Write your entry under "Add to log".',
      'Tick "This is a handoff for the next shift".',
      'Tap "Add to log".',
      'Starting a shift? Look for "Handoff, not read yet" and tap "Mark read" once you have read it.',
    ],
  },
  {
    slug: 'headcounts',
    title: 'Enter a headcount',
    summary: 'Count the people in a space.',
    audience: 'staff',
    modules: ['headcounts'],
    needs: [staff('headcounts')],
    routes: ['/app/headcounts'],
    steps: [
      'Tap "Headcounts".',
      'Under "Enter a count", pick "Where".',
      'Type the number in "How many people".',
      'Tap "Save count". You see "Count saved."',
      'A count above the limit shows "Over capacity" and tells a manager.',
    ],
  },
  {
    slug: 'report-problem',
    title: 'Report a problem',
    summary: 'Something is broken or needs fixing.',
    audience: 'staff',
    modules: ['maintenance'],
    needs: [staff('maintenanceEdit')],
    routes: ['/app/report', '/app/report/problem', '/app/maintenance'],
    steps: [
      'Tap "Report", then "Report a problem".',
      'Write "What is wrong?".',
      'Pick "How urgent?".',
      'Pick where it is and which equipment, if you know.',
      'Tap "Send report". You see "Sent. Thank you."',
      'Follow it under "Maintenance", in "My problem reports".',
    ],
    note: 'Someone was hurt? Use "Report an accident" instead.',
  },
  {
    slug: 'my-work-orders',
    title: 'Work on a work order',
    summary: 'Update the work orders given to you.',
    audience: 'staff',
    modules: ['maintenance'],
    needs: [staff('maintenanceEdit')],
    routes: ['/app/maintenance', '/app/maintenance/orders/[id]'],
    steps: [
      'Tap "Maintenance". Your jobs are under "My work orders".',
      'Tap a work order to open it.',
      'Under "Add a note or change the status", pick the "Status".',
      'Add a "Note" and the "Parts used" if any.',
      'Tap "Save".',
    ],
  },
  {
    slug: 'tasks',
    title: 'Do your tasks',
    summary: 'Start, finish and comment on tasks.',
    audience: 'staff',
    modules: ['tasks'],
    needs: [staff('tasks')],
    routes: ['/app/my-work', '/app/tasks/[id]', '/app/tasks/new'],
    steps: [
      'Tap "My work" to see your open tasks.',
      'Tap a task. Read "What to do".',
      'Tap "Start" when you begin, and "Done" when it is finished.',
      'Leave a note for others with "Add comment".',
      'To make a task, tap "New task", pick the place, tap "Continue", fill it in, then tap "Make task".',
    ],
  },
  {
    slug: 'notices',
    title: 'Read notices',
    summary: 'News and rules from your managers.',
    audience: 'staff',
    modules: ['communications'],
    needs: [staff('comms')],
    routes: ['/app/notices', '/app/notices/[id]'],
    steps: [
      'Tap "Notices".',
      'A notice marked "Confirm you read it" needs you.',
      'Open it, read it, and tap "I have read this".',
    ],
  },
  {
    slug: 'messages',
    title: 'Send a message',
    summary: 'Private messages to people you work with.',
    audience: 'staff',
    modules: ['communications'],
    needs: [staff('comms')],
    routes: ['/app/messages', '/app/messages/new', '/app/messages/[id]'],
    steps: [
      'Tap "Messages", then "Write a message".',
      'Under "Who it is for", search for a person and tap "Add".',
      'Write your "Message" and tap "Send".',
      'To answer one, open it and tap "Reply".',
    ],
    note: 'Only you and the people on a message can read it. Managers and admins cannot.',
  },
  {
    slug: 'notifications',
    title: 'Notifications and phone alerts',
    summary: 'See alerts here, by email or on your phone.',
    audience: 'staff',
    modules: [],
    needs: [{ kind: 'everyone' }],
    routes: ['/app/notifications'],
    steps: [
      'Tap the bell or "Notifications".',
      'Tap "Mark as read" on one, or "Mark all as read".',
      'Under "Notification settings", tick "Send me notifications by email" or "Send me notifications on my devices". Tap "Save settings".',
      'For alerts on this phone, tap "Turn on notifications on this device" under "This device", then allow them.',
      'On iPhone, first open Safari, tap Share, then "Add to Home Screen". Open Rec Reports from the new icon.',
    ],
  },
  {
    slug: 'facility-schedule',
    title: 'See the facility schedule',
    summary: 'What is booked in each space today.',
    audience: 'staff',
    modules: ['facility_schedule'],
    needs: [staff('facility')],
    routes: ['/app/facility', '/app/facility/bookings/[id]'],
    steps: [
      'Tap "Facility". Each space is a column for the day.',
      'Switch between "Day" and "Week". Tap "Today" to come back.',
      'Tap a booking to see it.',
      'To change it, edit the times and tap "Save changes". To call it off, tap "Cancel this booking".',
    ],
  },
  {
    slug: 'book-a-space',
    title: 'Book a space',
    summary: 'Book a space one time.',
    audience: 'staff',
    modules: ['facility_schedule'],
    needs: [staff('facilityEdit')],
    routes: ['/app/facility', '/app/facility/book'],
    steps: [
      'Tap "Facility", then "Book".',
      'Fill in "Title", "Space" and "Kind".',
      'Pick when it "Starts" and "Ends".',
      'Tap "Book". You see "Booked."',
      'If the space is taken, the screen says so. Pick another time or space.',
    ],
    note: 'Do not enter card or account numbers.',
  },
  {
    slug: 'find-a-free-space',
    title: 'Find a free space',
    summary: 'See which spaces are free at a time.',
    audience: 'staff',
    modules: ['facility_schedule'],
    needs: [staff('facility')],
    routes: ['/app/facility', '/app/facility/free'],
    steps: [
      'Tap "Facility", then "Find a free space".',
      'Pick "From" and "To".',
      'Tap "Find".',
      'Tap "Book it" next to a free space.',
    ],
  },
  {
    slug: 'weekly-booking',
    title: 'Book every week',
    summary: 'Book the same space on the same days each week.',
    audience: 'staff',
    modules: ['facility_schedule'],
    needs: [staff('facilityEdit')],
    routes: ['/app/facility/book', '/app/facility'],
    steps: [
      'Tap "Facility", then "Book". Tap "Every week".',
      'Fill in "Title", "Space" and "Kind". Tick the "Days".',
      'Set the "Start time" and "Length (minutes)".',
      'Pick "Starts on" and "Ends on".',
      'Tick "Skip dates that clash or are closed" to book the other dates when some clash.',
      'Tap "Book every week".',
    ],
    note: 'Without the skip box, nothing is booked if any date clashes.',
  },
  {
    slug: 'public-name',
    title: 'Give a booking a public name',
    summary: 'The name the public schedule, calendar feed and display board show.',
    audience: 'staff',
    modules: ['facility_schedule'],
    needs: [staff('facilityEdit')],
    routes: ['/app/facility/book', '/app/facility/bookings/[id]'],
    steps: [
      'When you book, or on a booking, fill in "Public name (optional)".',
      'Leave it blank to show "Booked".',
      'Tap "Book" or "Save changes".',
    ],
    note: 'The title, the contact name and the note are never shown in public. It shows only on the links where an admin turned public names on.',
  },
  {
    slug: 'ask-for-a-space',
    title: 'Ask for a space',
    summary: 'Ask a manager to book a space for you.',
    audience: 'staff',
    modules: ['facility_schedule'],
    needs: [staff('facility')],
    routes: ['/app/facility/request', '/app/facility/requests', '/app/facility'],
    steps: [
      'Tap "Facility", then "Ask for a space".',
      'Fill in "What for", "Space" and "Kind".',
      'Pick "Starts" and "Ends". Add a contact if there is one.',
      'Tap "Send request".',
      'Check "My requests" for the answer. Tap "Withdraw" to take it back while it waits.',
    ],
    note: 'A declined request shows the reason. Only managers see the contact.',
  },
  {
    slug: 'wait-for-a-space',
    title: 'Wait for a space that is taken',
    summary: 'Get a notice if a booked space frees up.',
    audience: 'staff',
    modules: ['facility_schedule'],
    needs: [staff('facility')],
    routes: ['/app/facility/request', '/app/facility/requests'],
    steps: [
      'Tap "Facility", then "Ask for a space". Tap "Wait for one".',
      'Pick the "Space", "From" and "To".',
      'Tap "Join the waitlist".',
      'If the booking is cancelled or moved, you get a notice. Book it or ask for it then.',
      'To stop waiting, open "My requests" and tap "Leave".',
    ],
    note: 'Nothing is booked for you. The waitlist ends when the time has passed.',
  },

  // ---- For managers -------------------------------------------------------------------------
  {
    slug: 'needs-attention',
    title: 'What needs attention',
    summary: 'The admin home: what is waiting at each location.',
    audience: 'manager',
    modules: [],
    needs: [{ kind: 'anyAdmin' }],
    routes: ['/app/admin'],
    steps: [
      'Tap "Admin".',
      '"Needs attention" shows counts for one location. Tap a location name to switch.',
      'A red number needs you, such as "Overdue work orders" or "No-shows today". Tap it to go there.',
      '"All clear." means nothing is waiting for you.',
    ],
  },
  {
    slug: 'publish-schedule',
    title: 'Build and publish a schedule',
    summary: 'Make a week of shifts and send it to staff.',
    audience: 'manager',
    modules: ['staff_schedule'],
    needs: [admin('canSchedule')],
    routes: ['/app/admin/schedule'],
    steps: [
      'Open "Admin", then "Schedule". Pick the "Location" and tap "Show".',
      'Tap "Start this week". It is a draft: staff do not see it yet.',
      'Under "Add a shift", pick a "Position" and the times. Tap "Add shift".',
      'Or add a ready week under "Use a template".',
      'To put someone on a shift, open "Change this shift", pick the "Person", and tap "Assign".',
      'When the week is ready, tap "Publish" and confirm. Everyone on it is told.',
    ],
  },
  {
    slug: 'schedule-requests',
    title: 'Answer schedule requests',
    summary: 'Swaps, drops, open shift asks and time off.',
    audience: 'manager',
    modules: ['shift_swaps', 'availability_time_off'],
    needs: [admin('canScheduleRequests')],
    routes: ['/app/admin/schedule/requests'],
    steps: [
      'Open "Admin", then "Schedule requests".',
      'Requests are grouped under "Swaps and drops", "Open shift requests" and "Time off".',
      'Tap "Approve" or "Do not approve" on each one.',
    ],
  },
  {
    slug: 'fix-a-punch',
    title: 'Fix a punch',
    summary: 'Correct a clock in or out, or add a missed one.',
    audience: 'manager',
    modules: ['time_clock'],
    needs: [admin('canTimeClock')],
    routes: ['/app/admin/time'],
    steps: [
      'Open "Admin", then "Time clock". Pick the location and day.',
      'Under the punch, open "Fix this punch".',
      'Change "Clock in", "Clock out" or "Break (minutes)".',
      'Write the reason in "Why (required)". Tap "Save fix".',
      'Someone forgot to punch at all? Use "Add a missed punch" and tap "Add punch".',
      'See who is on the clock with "Clocked in now".',
    ],
    note: 'You cannot fix or add your own punches. Ask another manager.',
  },
  {
    slug: 'set-up-readings',
    title: 'Set up readings',
    summary: 'Choose which readings staff take, their safe range and when they are due.',
    audience: 'manager',
    modules: ['readings'],
    needs: [admin('canReadings')],
    routes: ['/app/admin/readings'],
    steps: [
      'Open "Admin", then "Readings". Tap "Set up".',
      'Under "Starter readings", tick the ones you want and tap "Add starters". They arrive as drafts.',
      'Check each draft with "Edit" against your local health code, then tap "Turn on".',
      'Or use "Add a reading": a "Name", the "Lowest safe value" and "Highest safe value", and "When due".',
      'Set the "Grace time (minutes)" a reading may be early or late.',
    ],
    note: 'A reading you stop using can be archived; its past readings stay.',
  },
  {
    slug: 'check-readings',
    title: 'Check readings and missed logs',
    summary: "See the day's readings, what was done, and what was missed.",
    audience: 'manager',
    modules: ['readings'],
    needs: [admin('canReadings')],
    routes: ['/app/admin/readings'],
    steps: [
      'Open "Admin", then "Readings". Pick the location and use "Day before" to go back.',
      '"Readings" lists who took each one. Out of range ones show "What was done".',
      'Tap "Missed" for readings and checklists not done on time, with "Who was on duty".',
    ],
    note: 'You get an alert for each reading out of range and each missed reading.',
  },
  {
    slug: 'review-incidents',
    title: 'Review incident reports',
    summary: 'Read, follow up and close incident reports.',
    audience: 'manager',
    modules: ['incidents'],
    needs: [admin('canIncidents')],
    routes: ['/app/admin/incidents', '/app/admin/incidents/[id]'],
    steps: [
      'Open "Admin", then "Incidents". Filter by "Status" or "Location" and tap "Show".',
      'Open a report. Tap "Start review".',
      'Write follow-up in the note box and tap "Add note".',
      'When it is handled, tap "Resolve".',
      'Need a copy? Tap "Download PDF".',
    ],
    note: 'The person who reported it sees each status change. Put your thoughts in a note.',
  },
  {
    slug: 'review-accidents',
    title: 'Review accident reports',
    summary: 'Follow up on accidents. Injury details are private.',
    audience: 'manager',
    modules: ['accidents'],
    needs: [admin('canAccidents')],
    routes: ['/app/admin/accidents', '/app/admin/accidents/[id]'],
    steps: [
      'Open "Admin", then "Accidents".',
      'Open a report. "Injury details" show only for accident admins, and each view is recorded.',
      'Tap "Start review", add notes with "Add note", and tap "Resolve" when it is handled.',
      'Tap "Download PDF" only when you need a copy. It has the injury details: keep it safe.',
    ],
    note: 'Staff need a connection to send an accident report. Nothing about an accident is kept on a phone.',
  },
  {
    slug: 'maintenance-queue',
    title: 'Handle problem reports',
    summary: 'Turn a problem report into a work order, or decline it.',
    audience: 'manager',
    modules: ['maintenance'],
    needs: [admin('canMaintenance')],
    routes: ['/app/admin/maintenance'],
    steps: [
      'Open "Admin", then "Maintenance". Tap "Problem reports".',
      'To fix it: open "Accept into a work order", check the title and priority, then tap "Make the work order".',
      'Not a job? Open "Decline", write why, and tap "Decline". The person who reported it reads your reason.',
    ],
  },
  {
    slug: 'work-orders',
    title: 'Manage work orders',
    summary: 'Give work orders an owner and track them to done.',
    audience: 'manager',
    modules: ['maintenance'],
    needs: [admin('canMaintenance')],
    routes: ['/app/admin/maintenance', '/app/admin/maintenance/orders/[id]'],
    steps: [
      'Open "Admin", then "Maintenance". Tap "Work orders".',
      'Filter by "Status" or "Owner" and tap "Show".',
      'Start a new one under "Make a work order".',
      'Open a work order. Under "Change the work order", pick the "Owner" and tap "Save changes".',
      'Repeat jobs go under "Preventive plans". Tap "Add a plan".',
    ],
  },
  {
    slug: 'equipment',
    title: 'Equipment',
    summary: 'Add assets and mark them out of service.',
    audience: 'manager',
    modules: ['equipment'],
    needs: [admin('canEquipment')],
    routes: ['/app/admin/equipment', '/app/admin/equipment/[id]'],
    steps: [
      'Open "Admin", then "Equipment". Pick the location.',
      'Under "Add an asset", fill in "Name" and "Category", then tap "Add".',
      'Broken? Open the asset, write why, and tap "Mark out of service". Bookings in its space show a warning.',
      'Fixed? Tap "Back in service".',
      'Gone for good? Open "Retire this asset".',
    ],
  },
  {
    slug: 'form-builder',
    title: 'Build a form or checklist',
    summary: 'Write the questions staff answer.',
    audience: 'manager',
    modules: ['forms'],
    needs: [admin('canForms')],
    routes: ['/app/admin/forms', '/app/admin/forms/[templateId]'],
    steps: [
      'Open "Admin", then "Forms".',
      'Under "Add a form", pick the "Kind" and "Where", then tap "Add form". Or tap "Add starter checklists".',
      'Open the form. Under "Fields", write the "Question" and pick the "Answer type". Tick "Must be answered" if needed.',
      'For a pass or fail question, tick "Make a task when this fails" or "Open a work order if failed".',
      'Tap "Save draft". When it is right, tap "Publish draft". Staff use the published version.',
    ],
  },
  {
    slug: 'checklist-schedule',
    title: 'Schedule a checklist',
    summary: 'Choose the days and time a checklist is due.',
    audience: 'manager',
    modules: ['checklists'],
    needs: [admin('canChecklists')],
    routes: ['/app/admin/checklists'],
    steps: [
      'Publish the checklist first under "Forms".',
      'Open "Admin", then "Checklist schedule". Pick the location.',
      'Under "Add to the schedule", pick the "Checklist", tick the "Days", and set "Due at".',
      'Tap "Add".',
    ],
  },
  {
    slug: 'workflow-rules',
    title: 'Make tasks by themselves',
    summary: 'Workflow rules turn events into tasks.',
    audience: 'manager',
    modules: ['tasks'],
    needs: [admin('canTasks')],
    routes: [
      '/app/admin/workflow-rules',
      '/app/admin/workflow-rules/new',
      '/app/admin/workflow-rules/[id]',
    ],
    steps: [
      'Make the task first under "Task templates".',
      'Open "Admin", then "Workflow rules". Tap "New rule".',
      'Pick "When this happens", then "Make this task" and "Where it applies".',
      'Tap "Save rule (switched off)".',
      'Open the rule and tap "Switch on" when you are ready.',
    ],
  },
  {
    slug: 'people-and-invites',
    title: 'Add people and send invites',
    summary: 'Add a person, give them a role, invite them to sign in.',
    audience: 'manager',
    modules: ['people_roles'],
    needs: [admin('canPeople')],
    routes: ['/app/admin/people', '/app/admin/people/new', '/app/admin/people/[personId]'],
    steps: [
      'Open "Admin", then "People". Tap "Add a person".',
      'Fill in "First name" and "Email (optional)". Pick the "Role" and "Where".',
      'Tap "Add person".',
      'Open the person. Under "Login", tap "Send invite". They get an email to set a password.',
      'Invite not used? Tap "Resend invite".',
    ],
  },
  {
    slug: 'module-switches',
    title: 'Turn a module on or off',
    summary: 'Hide a module at one location.',
    audience: 'manager',
    modules: ['locations_spaces'],
    needs: [admin('canLocations')],
    routes: ['/app/admin/locations', '/app/admin/locations/[locationId]'],
    steps: [
      'Open "Admin", then "Locations". Open the location.',
      'Go to "Modules".',
      'Tap "Turn off" or "Turn on" next to a module.',
    ],
    note: 'Turning a module off keeps its data. Only an organization admin can turn one off.',
  },
  {
    slug: 'write-a-notice',
    title: 'Write a notice',
    summary: 'Tell staff something, and see who has read it.',
    audience: 'manager',
    modules: ['communications'],
    needs: [admin('canNotices')],
    routes: ['/app/admin/notices', '/app/admin/notices/new', '/app/admin/notices/[id]'],
    steps: [
      'Open "Admin", then "Notices". Tap "Write a notice".',
      'Write it and tap "Save". It is a draft.',
      'Open it and tap "Publish".',
      'See who has read it under "Who has confirmed".',
    ],
  },
  {
    slug: 'booking-tasks-and-coverage',
    title: 'Booking tasks and staff coverage',
    summary: 'Tasks for each booking, and staff each booking needs.',
    audience: 'manager',
    modules: ['facility_schedule'],
    needs: [admin('canFacility')],
    routes: ['/app/admin/facility'],
    steps: [
      'Open "Admin", then "Facility bookings".',
      'Under "Tasks made for each booking", tap "Add a booking task".',
      'Under "Staff each booking needs", set how many people a booking needs.',
      'Check "Bookings short of staff in the next 48 hours" and fill the shifts.',
    ],
  },
  {
    slug: 'public-schedule',
    title: 'Share the schedule in public',
    summary: 'A schedule link, a calendar feed and a lobby display board, with no sign-in.',
    audience: 'manager',
    modules: ['facility_schedule'],
    needs: [admin('canFacility')],
    routes: ['/app/admin/facility'],
    steps: [
      'Open "Admin", then "Facility bookings". Go to "Public schedule".',
      'Under "Schedule link", "Calendar feed" or "Display board", tap "Turn on".',
      'Tap "Copy" and share the address. It is shown only once.',
      'Lost it, or shared it with the wrong people? Tick the box and tap "Make a new link". The old address stops working.',
      'Public names are off at first. Tick "Show public names" and tap "Save" to show each booking\'s "Public name".',
      'Tap "Turn off" to stop it. Changes show on the public pages within a minute.',
    ],
    note: 'Only the space, the time and the public name show. Never the title or the contact. Anyone who can edit bookings can set a public name.',
  },
  {
    slug: 'space-requests',
    title: 'Approve or decline space requests',
    summary: 'Answer the space requests your team sends.',
    audience: 'manager',
    modules: ['facility_schedule'],
    needs: [admin('canFacility')],
    routes: ['/app/admin/facility'],
    steps: [
      'Open "Admin", then "Facility bookings".',
      'Under "Space requests", check the space, time and contact.',
      'Tap "Approve" to book it. A clash or a closed time is refused and the request keeps waiting.',
      'Or type a "Reason" and tap "Decline". The person who asked reads the reason.',
    ],
  },
  {
    slug: 'audit-log',
    title: 'Check the audit log',
    summary: 'Who changed what, and when.',
    audience: 'manager',
    modules: ['audit_log'],
    needs: [admin('canAudit')],
    routes: ['/app/admin/audit'],
    steps: [
      'Open "Admin", then "Audit log".',
      'Narrow it with "What changed", "Kind of change" and "Location".',
      'Tap "Show".',
    ],
  },
];

/** The screen labels a step cites: the text in straight double quotes. */
export function stepLabels(step: string): string[] {
  return [...step.matchAll(/"([^"]+)"/g)].map((m) => m[1] as string);
}

/** Every label a card cites, in order, once each. */
export function cardLabels(card: HelpCard): string[] {
  return [...new Set([...card.steps, card.note ?? ''].flatMap(stepLabels))];
}

/** A step cut into plain text and labels, for showing the labels in bold. */
export function stepParts(step: string): { text: string; label: boolean }[] {
  return step
    .split(/("[^"]+")/)
    .filter((p) => p !== '')
    .map((p) =>
      p.startsWith('"') && p.endsWith('"') && p.length > 1
        ? { text: p.slice(1, -1), label: true }
        : { text: p, label: false },
    );
}

/** The card's "Open" link: its first route with no [segment], if any. */
export function openRoute(card: HelpCard): string | null {
  return card.routes.find((r) => !r.includes('[')) ?? null;
}
