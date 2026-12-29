// Plain-language mapping of database refusals. Pure: no Supabase imports, so it is unit tested.
// The database is the authority (RLS, triggers, constraints). When it says no, the user gets a
// short sentence here, never the raw SQL error.

export type DbErrorLike = {
  code?: string | null;
  message?: string | null;
  details?: string | null;
  hint?: string | null;
  /** HTTP status, when the caller has it (PostgREST answers 429 for a rate limit). */
  status?: number | null;
};

export type Result<T> = { ok: true; data: T } | { ok: false; message: string };

export type ErrorContext = {
  /** Shown for a unique violation (23505), e.g. "A location with that name already exists." */
  unique?: string;
  /** Shown for a foreign key violation (23503). */
  foreignKey?: string;
  /** Shown when no row matched. */
  notFound?: string;
};

/**
 * Row-level security refuses a role assignment without saying why (several rules can apply),
 * so the admin screens work out the likely reasons themselves and use these sentences.
 */
export const GRANT_EXCEEDS_ERROR =
  "That role includes access you don't have yourself, so you can't give it.";
export const NO_ROLES_YET_ERROR =
  'That person has no roles yet. Only an organization admin can give them their first one.';

export const TOO_FAST_ERROR = "You're doing that too fast. Wait a minute and try again.";
export const GENERIC_ERROR = 'Something went wrong. Try again.';
export const DENIED_ERROR = 'You are not allowed to do that.';
export const NO_CHANGE_ERROR =
  'Nothing was changed. It may have been removed, or you may not be allowed to change it.';

// Trigger messages raised by our migrations, matched by a lowercase fragment.
const TRIGGER_MESSAGES: ReadonlyArray<readonly [string, string]> = [
  // RinkReports add-on (20261228000100). No text repeats a secret, a code or a pass.
  [
    'the rinkreports add-on is not turned on for this organization',
    'The RinkReports add-on is not turned on for this organization.',
  ],
  ['rinkreports is turned off at this location', 'RinkReports is turned off at this location.'],
  ['this location is already linked to a rink', 'This location is already linked to a rink.'],
  ['that rink is already linked to a location', 'That rink is already linked to another location.'],
  [
    'rinkreports sent an answer that is not valid',
    'RinkReports sent an answer that is not valid. Try again.',
  ],
  ['this rink is not linked right now', 'This rink is not linked right now.'],
  ['that rink link is not valid', 'That rink link is not valid. Open the tile again.'],
  ['this link has ended', 'This link has ended.'],
  ['choose kinds from the list', 'Choose from the list.'],
  [
    'two-step sign-in is required for this',
    'Set up two-step sign-in and sign in again to do this.',
  ],
  // Lost and found, equipment checkout, reminders and quick setup (20261227000400 to 000600). No
  // text repeats a name, a contact or a description.
  ['choose what kind of item it is', 'Choose what kind of item it is.'],
  ['describe the item in 1 to 500 characters', 'Describe the item in 1 to 500 characters.'],
  ['an item was found in the last 30 days', 'Enter a time in the last 30 days, not in the future.'],
  [
    'a location holds at most 5000 found items',
    'This location is keeping too many items. Close some first.',
  ],
  [
    'this item was reopened too many times',
    'This item was reopened too many times. Log it again as a new item.',
  ],
  ['this item is no longer held', 'This item is already closed. Reload the page.'],
  ['this item is still inside its holding time', 'This item has not been kept long enough yet.'],
  ['say who collected it in 1 to 200 characters', 'Enter who collected it (1 to 200 characters).'],
  [
    'choose donated, thrown out or handed to the police',
    'Choose donated, thrown out or handed to the police.',
  ],
  ['keep found items for 1 to 365 days', 'Keep found items for 1 to 365 days.'],
  ['choose guest or staff', 'Choose guest or staff.'],
  [
    "the borrower's name needs 1 to 200 characters",
    "Enter the borrower's name (1 to 200 characters).",
  ],
  ['a phone or email has at most 200 characters', 'A phone or email has at most 200 characters.'],
  ['a note has at most 500 characters', 'A note has at most 500 characters.'],
  ['has at most 200 characters', 'Use at most 200 characters.'],
  ['a loan needs a submission id', 'Reload the page and try again.'],
  ['an item needs a submission id', 'Reload the page and try again.'],
  ['the admin role is missing', 'The organization could not be set up. Tell support.'],
  ['a loan ends within 30 days, in the future', 'Choose a time after now, at most 30 days away.'],
  ['a loan is 15 minutes to 30 days', 'A loan is 15 minutes to 30 days.'],
  ['this is not on the lending list', 'This is not on the lending list. A manager can add it.'],
  ['this is out of service', 'This is out of service, so it cannot be lent.'],
  ['this is already out on loan', 'Someone has this out already. Reload the page.'],
  ['this is already back', 'This is already back. Reload the page.'],
  ['choose fine, damaged or lost', 'Choose fine, damaged or lost.'],
  ['choose if it can be lent', 'Choose if it can be lent.'],
  [
    'a location lends at most 900 pieces of equipment',
    'A location lends at most 900 pieces of equipment.',
  ],
  ['a reminder needs 1 to 100 characters', 'Enter what to remind people of (1 to 100 characters).'],
  ['the details have at most 500 characters', 'The details have at most 500 characters.'],
  ['choose who gets the reminder', 'Choose who gets the reminder.'],
  [
    'choose a job title only for a job title reminder',
    'Choose a job title only when the reminder is for one job title.',
  ],
  ['choose weekly or monthly', 'Choose weekly or monthly.'],
  ['choose the days of the week', 'Choose the days of the week.'],
  ['choose a day of the month', 'Choose a day of the month (1 to 31).'],
  ['a reminder needs a time of day', 'Enter a time of day.'],
  ['unknown screen', 'Choose a screen from the list.'],
  ['choose on, paused or archived', 'Choose on, paused or deleted.'],
  ['this reminder is archived', 'This reminder was deleted. Reload the page.'],
  [
    'a location holds at most 50 reminders',
    'A location has at most 50 reminders. Delete one first.',
  ],
  [
    'the organization needs a name of 1 to 200 characters',
    'Enter the name of the organization (1 to 200 characters).',
  ],
  [
    'the location needs a name of 1 to 200 characters',
    'Enter the name of the first location (1 to 200 characters).',
  ],
  ['choose a time zone from the list', 'Choose a time zone from the list.'],
  ['the first admin needs a first and a last name', "Enter the first admin's first and last name."],
  ['the first admin needs an email address', "Enter the first admin's email address."],
  [
    'an organization with that name already exists',
    'An organization with that name already exists.',
  ],
  [
    'that setup list is not valid',
    'Something on the list is not right. Reload the page and try again.',
  ],
  ['a space needs a name of 1 to 200 characters', 'Give every space a name (1 to 200 characters).'],
  ['a job title needs 1 to 100 characters', 'A job title has 1 to 100 characters.'],
  // Slices 7b and 7c (20261222000200, 20261222000300): certification expiry and documents. First,
  // because "invalid days" would otherwise match the older "invalid day". No text repeats a title,
  // a file name or a description.
  ['invalid days', 'Choose 0 to 366 days.'],
  ['enter a title (1 to 200 characters)', 'Enter a title (1 to 200 characters).'],
  ['the description is at most 2000 characters', 'The description is at most 2000 characters.'],
  // Push to other locations (20261227000300)
  ['choose at least one location', 'Choose at least one location.'],
  ['choose at most 20 locations at a time', 'Choose at most 20 locations at a time.'],
  ['choose other locations', 'Choose locations other than its own.'],
  [
    'this changed since the preview',
    'This was changed after you opened the preview. Check the preview again.',
  ],
  [
    'publish the form here first',
    'Publish the form here first. Only a published version is pushed.',
  ],
  [
    'publish it there to copy its days and times',
    'Tick "Publish it there too" to copy its days and times.',
  ],
  ['only a checklist has days and times', 'Only a checklist has days and times.'],
  [
    'a form for every location is already at each of them',
    'This form is for all locations, so every location has it already.',
  ],
  [
    'a rule for every location already applies to each of them',
    'This rule is for all locations, so it applies everywhere already.',
  ],
  ['this rule is archived', 'This rule is archived. Restore it first.'],
  [
    'this rule gives its task to an archived job title',
    'This rule gives its task to an archived job title. Change the task template first.',
  ],
  [
    'this rule gives its task to one person',
    'This rule gives its task to one person, who may not work there. Change the task template to a job title or whoever is on shift first.',
  ],
  [
    'this rule is about one record of its own location',
    'This rule is about one item of its own location, so it cannot work anywhere else.',
  ],
  ['unknown payroll file', 'Choose what each line of the file is.'],
  ['choose who can see it', 'Choose who can see it.'],
  [
    'this organization has 5000 documents already',
    'There are 5,000 documents already. Archive some first.',
  ],
  ['this document is archived', 'This document is archived. Restore it first.'],
  [
    'that file type is not allowed',
    'That file type is not allowed. Use PDF, Word, Excel, PowerPoint, text, CSV, PNG or JPEG.',
  ],
  ['a file is at most 4 mb', 'A file is at most 4 MB.'],
  [
    'enter a file name (1 to 200 characters)',
    'Rename the file (1 to 200 characters) and try again.',
  ],
  ['this upload took too long; add the file again', 'That took too long. Add the file again.'],
  ['versions already', 'This document has 200 versions already.'],
  [
    'wait for the other uploads of this document to finish',
    'Another file for this document is still uploading. Wait a minute and try again.',
  ],
  ['the file did not arrive', 'The file did not arrive. Try again.'],
  ['the file is not what was sent; add it again', 'The file did not arrive whole. Add it again.'],
  ['this file has changed since it was added', 'This file has changed since it was added.'],
  // Phase 4b (20261209000100): incidents and accidents. No text here ever holds a value from a
  // report, and none of these sentences repeats one. They come first because a few share a
  // shorter older fragment ("this location is archived", "that change is not allowed").
  ['a report needs a submission id', 'Reload the page and try again.'],
  ['this location is archived', 'This location is archived, so nothing can be added there.'],
  ['a report needs the time it happened', 'Enter the time it happened.'],
  ['the time it happened is in the future', 'The time it happened cannot be in the future.'],
  [
    'the time it happened is more than a year ago',
    'The time it happened is more than a year ago. Check the date.',
  ],
  ['a summary needs 1 to 4000 characters', 'Describe what happened in 1 to 4000 characters.'],
  ['choose a type', 'Choose a type.'],
  ['choose a severity', 'Choose how serious it was.'],
  ['an accident has no incident type', 'An accident report has no incident type.'],
  ['unknown incident type', 'That type is not available.'],
  ['unknown severity', 'That level is not available.'],
  ['unknown activity', 'That activity is not available.'],
  [
    'some people are not valid',
    'Check the people you listed. Each needs a name, and phone and email must be real.',
  ],
  ['send a form and its answers together', 'Send the form and its answers together.'],
  ['unknown incident form at this location', 'That form is not available at this location.'],
  ['not an incident form of this location', 'That form is not available at this location.'],
  ['an accident needs the injury details', 'An accident report needs the injury details.'],
  ['an accident needs its injury details', 'An accident report needs the injury details.'],
  ['some injury details are not valid', 'Check the injury details and try again.'],
  ['an incident has no injury details', 'An incident report has no injury details.'],
  ['invalid status', 'Pick a status from the list.'],
  // Phase 4b review fixes (20261209000200): transition_incident's own texts.
  ['the report already has that status', 'It already has that status. Reload the page.'],
  ['a note can have at most 2,000 characters', 'A note can have at most 2,000 characters.'],
  [
    'an accident status change has no note',
    'An accident status change has no note. Add a note below instead.',
  ],
  ['that change is not allowed', 'That status change is not allowed.'],
  ['a note needs 1 to 2000 characters', 'A note needs 1 to 2000 characters.'],
  ['this report is archived', 'This report is archived. It cannot be changed.'],
  ['invalid limit', 'That is not a valid number of rows.'],
  ['invalid time', 'That time is not valid.'],
  ['a label needs 1 to 100 characters', 'A label needs 1 to 100 characters.'],
  ['invalid order', 'The order is not valid. Reload the page and try again.'],
  ['the kind of a choice cannot change', 'The kind of a choice cannot change.'],
  ['this choice is archived', 'This choice is archived. Restore it first.'],
  ['a choice with that label already exists', 'A choice with that label already exists.'],
  ['list every active choice once', 'The order is out of date. Reload the page and try again.'],
  ['keep at least one choice', 'Keep at least one choice in each list.'],
  ['at most 100 choices of each kind', 'There are already 100 choices in that list. Archive one.'],
  ['a choice of the wrong kind', 'That choice belongs to a different list.'],
  // Phase 4c (20261210000100): daily log, headcounts, starter checklists. None of these texts
  // repeats an entry, a note or a name. The append-only text is a 42501, so it comes before the
  // plain "not allowed" mapping; the first one is a trigger text with a longer fragment.
  [
    'a correction points at an earlier entry of this location',
    'A correction must point at an earlier entry of this location.',
  ],
  ['is append-only', 'Entries and counts cannot be changed or removed. Add a new one instead.'],
  // Phase 4c review fixes (20261210000200). The first is a 42501, so it comes before the plain
  // "not allowed" mapping.
  [
    'only the author or a log admin can correct an entry',
    'Only the person who wrote an entry, or a log admin, can correct it.',
  ],
  ['list every active category once', 'The order is out of date. Reload the page and try again.'],
  ['starter_key cannot be changed', 'A starter checklist cannot change its kind of starter.'],
  ['an entry needs a submission id', 'Reload the page and try again.'],
  ['a count needs a submission id', 'Reload the page and try again.'],
  ['choose a category', 'Choose a category.'],
  ['unknown category', 'That category is not available.'],
  ['this category is archived', 'This category is archived. Restore it first.'],
  ['a category with that label already exists', 'A category with that name already exists.'],
  ['at most 50 categories', 'There are already 50 categories. Archive one first.'],
  ['keep at least one category', 'Keep at least one category.'],
  ['an entry needs 1 to 2000 characters', 'An entry needs 1 to 2000 characters.'],
  ['unknown entry at this location', 'That entry is not at this location.'],
  ['that entry is not a handoff', 'That entry is not a handoff.'],
  [
    'times are 1 to 24 different times of day',
    'Enter 1 to 24 different times, like 09:00, or leave it blank for any time.',
  ],
  ['the space of a counting point cannot change', 'The space of a counting point cannot change.'],
  ['this counting point is archived', 'This counting point is archived. Restore it first.'],
  [
    'a counting point with that label already exists',
    'A counting point with that name already exists.',
  ],
  [
    'a location holds at most 100 counting points',
    'This location already has 100 counting points. Archive one first.',
  ],
  ['unknown counting point at this location', 'That counting point is not at this location.'],
  ['that counting point belongs to another space', 'That counting point belongs to another space.'],
  ['a count is a whole number from 0 to 100000', 'A count is a whole number from 0 to 100000.'],
  ['the count time is in the future', 'The count time cannot be in the future.'],
  ['the count time is more than 7 days ago', 'The count time is more than 7 days ago.'],
  ['a note can have at most 500 characters', 'A note can have at most 500 characters.'],
  [
    'choose starter checklists from the list',
    'Choose one or more starter checklists from the list.',
  ],
  // Staff scheduling texts that contain a shorter older fragment ("cannot be changed", "note is
  // too long") come first.
  // Phase 4a (20261208000100): modules, forms and checklists. The two trigger texts contain
  // "cannot be changed", so they come before the general fragment further down.
  ['a published form cannot be changed', 'A published form cannot be changed. Edit a new draft.'],
  [
    'a submitted or missed checklist cannot be changed',
    'A checklist that was submitted or missed cannot be changed.',
  ],
  ['this module cannot be turned off', 'That module is always on.'],
  // Phase 4a review fixes (20261208000200). The first is a 42501, so it comes before the
  // plain "not allowed" mapping.
  [
    'only an organization admin can turn a module off',
    'Only an organization admin can turn a module off.',
  ],
  [
    'a location holds at most 300 checklist assignments',
    'This location already has 300 checklists set up. Archive one first.',
  ],
  ['a checklist filled in on the spot needs a submission id', 'Reload the page and try again.'],
  ['unknown module', 'That module could not be found.'],
  ['choose on or off', 'Choose on or off.'],
  ['a form with that name already exists', 'A form with that name already exists.'],
  ['the kind of a form cannot change', 'The kind of a form cannot change.'],
  ['the location of a form cannot change', 'The place of a form cannot change.'],
  ['this form is archived', 'This form is archived. Restore it first.'],
  ['invalid form fields', 'The form fields are not valid.'],
  ['a form needs at least one field', 'A form needs at least one field.'],
  ['there is no draft to publish', 'There is no draft to publish. Save the fields first.'],
  ['that form is not a checklist', 'That form is not a checklist.'],
  ['publish the checklist first', 'Publish the checklist first.'],
  ['this checklist is not published yet', 'This checklist is not published yet.'],
  ['a checklist needs a due time', 'Enter the time it is due.'],
  ['the window is 15 minutes to 24 hours', 'The window is 15 minutes to 24 hours.'],
  ['unknown checklist at this location', 'That checklist is not available at this location.'],
  ['the location of an assignment cannot change', 'The location of an assignment cannot change.'],
  ['this assignment is archived', 'This assignment is archived. Restore it first.'],
  [
    'choose a scheduled checklist or a checklist form',
    'Choose a scheduled checklist or a checklist form.',
  ],
  ['this checklist is not open yet', 'This checklist is not open yet.'],
  [
    'this checklist is closed',
    'This checklist is closed. It can be sent up to 60 minutes late, and that time ran out.',
  ],
  ['this checklist was missed', 'This checklist was missed, so it cannot be filled in.'],
  ['this checklist is already done', 'This checklist is already done.'],
  ['some answers are not valid', 'Some answers are not valid. Check them and try again.'],
  [
    'that submission id was already used',
    'That was already sent. Reload the page to see the result.',
  ],
  ['a cancelled shift cannot be', 'A cancelled shift cannot be changed.'],
  ['the note is too long', 'That note is too long. Keep it under 500 characters.'],
  ['the reason is too long', 'That reason is too long. Keep it under 500 characters.'],
  ['a sub-space cannot have its own', 'A sub-space cannot have sub-spaces of its own.'],
  ['cannot become a sub-space', 'This space has sub-spaces, so it cannot become a sub-space.'],
  ['cannot be changed', 'That field cannot be changed once it is saved.'],
  ['invalid iana time zone', 'Pick a time zone from the list.'],
  [
    'only the admin role can be organization scoped',
    'Only the admin role can cover the whole organization. Pick a location.',
  ],
  ['role is archived', 'That role is archived, so it cannot be given to anyone.'],
  ['role belongs to another organization', 'That role is not available in this organization.'],
  ['super_admin is granted', 'That role cannot be given here.'],
  ['not allowed to give that role', 'You are not allowed to give that role in that place.'],
  ['not allowed to add people', 'You are not allowed to add people here.'],
  // Added with the security review migration (20261111000600); fragments match its texts.
  [
    "remove a person's last role",
    "Only an organization admin can remove a person's last role. Archive the person instead.",
  ],
  [
    'archive or restore a location',
    'Only an organization admin can archive or restore a location.',
  ],
  ['must be given at a location', 'That role must be given at a location. Pick one.'],
  ['role cannot be assigned', 'That role cannot be given here.'],
  ['nothing to change', 'Nothing to change: that is already their role there.'],
  ['not a member of this organization', 'That person is not in this organization.'],
  ['not signed in', 'Your session has expired. Sign in again.'],
  ['organization and role are required', 'Choose a role.'],
  // Phase 2 (tasks, notices, messages, jobs): texts raised by the RPCs and triggers in
  // migrations 20261112000200 to 000500. The two "only a manager" texts come first because
  // they are 42501 errors that would otherwise read as a plain "not allowed".
  [
    'only a manager can assign tasks to others',
    'Only a manager can give a task to someone else. You can keep it for yourself or leave it unassigned.',
  ],
  ['only a manager can reopen a cancelled task', 'Only a manager can reopen a cancelled task.'],
  [
    'that person cannot be given tasks at this location',
    'That person cannot be given tasks at this location.',
  ],
  ['unknown job title', 'That job title is not available.'],
  ['unknown space at this location', 'That space is not at this location.'],
  ['invalid priority', 'Pick a priority from the list.'],
  ['only an open task can be started', 'Only a task that has not been started can be started.'],
  ['this task is already closed', 'This task is already closed.'],
  ['only a closed task can be reopened', 'Only a finished or cancelled task can be reopened.'],
  [
    'a closed task cannot be reassigned',
    'A finished or cancelled task cannot be given to someone else.',
  ],
  ['note is too long', 'That note is too long. Keep it under 2000 characters.'],
  ['reason is too long', 'That reason is too long. Keep it under 2000 characters.'],
  ['a comment needs 1 to 2000 characters', 'A comment needs 1 to 2000 characters.'],
  [
    'that task template belongs to a different location',
    'That task template belongs to a different location.',
  ],
  ['that task template is archived', 'That task template is archived, so a rule cannot use it.'],
  ['choose who the notice is for first', 'Choose who the notice is for first.'],
  ['only a draft can be published', 'Only a draft notice can be published.'],
  [
    'the notice would expire before it is shown',
    'The notice would expire before it is shown. Pick a later expiry.',
  ],
  ['this notice is already archived', 'This notice is already archived.'],
  ['choose 1 to 50 people', 'Choose 1 to 50 people.'],
  ['a message needs 1 to 4000 characters', 'A message needs 1 to 4000 characters.'],
  [
    'you cannot message one or more of these people',
    'You cannot message one or more of those people.',
  ],
  ['only failed events can be retried', 'Only a failed job can be retried.'],
  ['too many at once', 'Too many at once. Try fewer.'],
  // Review fixes (20261112000600). The rate limit is matched before the codes below.
  ['slow down', TOO_FAST_ERROR],
  ['invalid due time', 'That due time is not valid. Pick a real date and time.'],
  ['invalid publish time', 'That publish time is not valid. Pick a real date and time.'],
  ['this push service is not supported', "This device's push service is not supported."],
  [
    'event chain is too deep',
    'That rule would trigger too many tasks in a row, so it was stopped.',
  ],
  ['finite_', 'That date or time is not valid. Pick a real one.'],
  [
    'rules can be on for one kind of event',
    'There are already 20 rules turned on for that event. Turn one off first.',
  ],
  [
    'a rule for overdue tasks needs a template',
    'A rule for overdue tasks needs a task template that is due at least 1 minute later.',
  ],
  [
    'a rule for overdue tasks uses this template',
    'A rule for overdue tasks uses this template, so it must be due at least 1 minute later.',
  ],
  ['retried too many times', 'That job was already retried 3 times. Ask support for help.'],

  // Staff scheduling (20261113000100, 20261113000200). Rule refusals first: their messages are stable.
  [
    'you cannot override the rules for yourself',
    'You cannot override the rules for yourself. Ask another schedule admin.',
  ],
  ['you cannot take this shift', 'You cannot take this shift.'],
  [
    'a schedule holds at most 2000 shifts',
    'That week already has the most shifts it can hold (2000). Remove some first.',
  ],
  ['that person cannot work at this location', 'That person cannot work at this location.'],
  ['that person already has a shift at that time', 'That person already has a shift at that time.'],
  ['that person has approved time off then', 'That person has approved time off then.'],
  [
    'that person is missing a required qualification',
    'That person is missing a required qualification.',
  ],
  ['only a schedule admin can override', 'Only a schedule admin can assign anyway.'],
  ['you cannot decide your own', 'You cannot decide your own request.'],
  ['you cannot change your own qualifications', 'You cannot change your own qualifications.'],
  ['you cannot swap with that person', 'You cannot swap with that person.'],
  [
    'the shift changed since the swap was offered',
    'The shift changed after the swap was offered. Start again.',
  ],
  [
    'changed since the drop was requested',
    'The shift changed after the drop was requested. Start again.',
  ],
  ['this shift is no longer open', 'Someone else already took this shift.'],
  [
    'that person has shifts on those days',
    'That person has shifts on those days. Give those shifts to someone else first.',
  ],
  [
    'another schedule already covers part of that week',
    'Another schedule already covers part of that week.',
  ],
  ['a week must start on', "A week must start on the organization's first day of the week."],
  ['invalid week', 'Pick a real week.'],
  ['a shift needs a start and an end', 'A shift needs a start and an end.'],
  [
    'a shift ends after it starts and lasts at most 24 hours',
    'A shift must end after it starts and last at most 24 hours.',
  ],
  ['the shift must start during the schedule week', 'The shift must start during that week.'],
  ['unknown position at this location', 'That position is not available at this location.'],
  ['notes are too long', 'Those notes are too long. Keep them under 1000 characters.'],
  ['a name needs 1 to 100 characters', 'A name needs 1 to 100 characters.'],
  ['a position with that name already exists', 'A position with that name already exists.'],
  [
    'a qualification with that name already exists',
    'A qualification with that name already exists.',
  ],
  ['unknown qualification', 'That qualification is not available.'],
  ['at most 20 qualifications', 'A position can need at most 20 qualifications.'],
  [
    'a position still requires this qualification',
    'A position still needs this qualification. Change the position first.',
  ],
  ['the location of a position cannot change', 'The location of a position cannot change.'],
  ['a template covers 1 day or 7 days', 'A template covers 1 day or 7 days.'],
  ['the length of a template cannot change', 'The length of a template cannot change.'],
  ['that day is outside the template', 'That day is outside the template.'],
  ['that day is outside the week', 'That day is outside the week.'],
  [
    'a shift needs a start time and 15 minutes to 24 hours',
    'A shift needs a start time and 15 minutes to 24 hours.',
  ],
  ['a template holds at most 200 shifts', 'A template holds at most 200 shifts.'],
  ['that template belongs to another location', 'That template belongs to another location.'],
  ['that template is archived', 'That template is archived, so a rule cannot use it.'],
  [
    'a template can only be added to a draft schedule',
    'A template can only be added to a draft schedule.',
  ],
  ['this schedule is already published', 'This schedule is already published.'],
  ['this shift is already cancelled', 'This shift is already cancelled.'],
  ['this shift cannot be swapped now', 'This shift cannot be swapped now.'],
  ['this shift cannot be dropped now', 'This shift cannot be dropped now.'],
  ['that shift cannot be part of this swap', 'That shift cannot be part of this swap.'],
  ['this shift already has an open swap or drop', 'This shift already has an open swap or drop.'],
  ['this swap is no longer open', 'This swap is no longer open.'],
  ['this request is not waiting for a decision', 'This request is not waiting for a decision.'],
  ['this request is already closed', 'This request is already closed.'],
  ['you already asked for this shift', 'You already asked for this shift.'],
  ['accept or decline', 'Choose accept or decline.'],
  ['approve or deny', 'Choose approve or deny.'],
  ['invalid day', 'Pick a day of the week.'],
  ['invalid kind', 'Pick a kind from the list.'],
  ['invalid dates', 'Those dates are not valid.'],
  ['the end must be after the start', 'The end must be after the start.'],
  ['at most 100 availability windows', 'You can save at most 100 availability times.'],
  [
    'choose a first and last day, at most a year apart',
    'Choose a first and last day, at most a year apart.',
  ],
  ['those days are too far in the past or future', 'Those days are too far in the past or future.'],
  ['this request can no longer be cancelled', 'This request can no longer be cancelled.'],
  // Phase 5a (20261211000100): the facility schedule. The clash (23P01) and the hours and
  // space-move refusals (23514 with a DETAIL code) carry their own plain sentence, which names a
  // space and a time but never a title or a contact: they are shown as written, in mapDbError.
  // None of the texts below repeats a title, a contact name or a note.
  [
    'only a facility schedule admin can book outside opening hours',
    'Only a facility schedule admin can book outside opening hours or in a closure.',
  ],
  ['a booking needs a submission id', 'Reload the page and try again.'],
  // Phase 5a review fixes (20261211000200).
  [
    'the space of this booking is archived',
    'The space of this booking is archived. Cancel the booking, or restore the space first.',
  ],
  ['a series needs a submission id', 'Reload the page and try again.'],
  ['a title needs 1 to 200 characters', 'A title needs 1 to 200 characters.'],
  ['choose a kind of booking', 'Choose a kind of booking.'],
  ['a booking ends after it starts', 'A booking must end after it starts.'],
  ['a booking lasts at most 24 hours', 'A booking lasts at most 24 hours.'],
  ['a booking must end in the future', 'A booking must end in the future.'],
  ['a booking starts at most 2 years ahead', 'A booking can start at most 2 years ahead.'],
  ['setup and cleanup are 0 to 240 minutes', 'Setup and cleanup are 0 to 240 minutes.'],
  ['a contact name has at most 200 characters', 'A contact name has at most 200 characters.'],
  ['a contact note has at most 500 characters', 'A contact note has at most 500 characters.'],
  [
    'do not enter card or account numbers',
    'Do not enter card or account numbers. Take them off the contact name and note.',
  ],
  ['this booking is already cancelled', 'This booking is already cancelled.'],
  ['this booking is cancelled', 'This booking is cancelled, so it cannot be changed.'],
  ['a booking that has ended cannot be cancelled', 'A booking that has ended cannot be cancelled.'],
  ['a booking that has ended cannot change', 'A booking that has ended cannot be changed.'],
  ['choose days of the week', 'Choose one or more days of the week.'],
  ['choose a start time', 'Choose a start time.'],
  ['a booking lasts 1 to 1440 minutes', 'A booking lasts 1 to 1440 minutes.'],
  ['a series starts today or later', 'A weekly booking starts today or later.'],
  ['a series ends on or after its first day', 'The last day must be on or after the first day.'],
  ['a series spans at most 52 weeks', 'A weekly booking spans at most 52 weeks.'],
  ['no dates match those days', 'None of those days fall between the first and last day.'],
  ['a series holds at most 400 bookings', 'A weekly booking holds at most 400 bookings.'],
  ['choose a date', 'Choose a date.'],
  ['invalid date', 'That date is not valid.'],
  ['invalid window', 'That window is not valid.'],
  ['look at most 31 days at a time', 'Look at most 31 days at a time.'],
  ['choose before the start or after the end', 'Choose before the start or after the end.'],
  ['the offset is 0 to 1440 minutes', 'The offset is 0 to 1440 minutes.'],
  [
    'the kind and the task template cannot change',
    'The kind of booking and the task template cannot change.',
  ],
  ['this booking task is archived', 'This booking task is archived. Restore it first.'],
  ['unknown task template', 'That task template is not available.'],
  [
    'that task is already made for this kind of booking',
    'That task is already made for this kind of booking.',
  ],
  ['at most 5 tasks per kind of booking', 'There are already 5 tasks for this kind of booking.'],
  ['the minimum is 1 to 20 people', 'The minimum is 1 to 20 people.'],
  ['choose a space or a kind of space, not both', 'Choose a space or a kind of space, not both.'],
  ['unknown position', 'That position is not available at this location.'],
  ['unknown kind of space', 'That kind of space is not available.'],
  ['this coverage rule is archived', 'This coverage rule is archived. Restore it first.'],
  ['a rule like that already exists', 'A rule like that already exists.'],
  [
    'a location holds at most 100 coverage rules',
    'This location already has 100 coverage rules. Archive one first.',
  ],
  // Phase 5b (20261212000100): equipment and maintenance. None of these texts repeats a summary,
  // a note, a reason, a tag or a title. The longer "archived or retired" text comes before the
  // shorter one only because both are different strings; neither contains the other.
  ['a name needs 1 to 200 characters', 'A name needs 1 to 200 characters.'],
  ['a tag has at most 50 characters', 'A tag has at most 50 characters.'],
  [
    'make, model and serial have at most 100 characters each',
    'Make, model and serial have at most 100 characters each.',
  ],
  ['invalid install date', 'That install date is not valid.'],
  ['an asset with that tag already exists', 'An asset with that tag already exists.'],
  [
    'a location holds at most 5000 assets',
    'This location already has 5,000 assets. Archive some first.',
  ],
  ['this asset is archived or retired', 'This asset is archived or retired.'],
  ['this asset is archived', 'This asset is archived. Restore it first.'],
  ['unknown asset at this location', 'That asset is not at this location.'],
  ['choose in service, out of service or retired', 'Choose in service, out of service or retired.'],
  [
    'say why it is out of service (1 to 500 characters)',
    'Say why it is out of service (1 to 500 characters).',
  ],
  ['a reason is only for out of service', 'A reason is only for an asset that is out of service.'],
  ['describe the problem in 1 to 2000 characters', 'Describe the problem in 1 to 2000 characters.'],
  ['choose low, normal or urgent', 'Choose low, normal or urgent.'],
  ['say why (1 to 500 characters)', 'Say why (1 to 500 characters).'],
  ['this request was already handled', 'Someone already handled this request. Reload the page.'],
  ['a description has at most 2000 characters', 'A description has at most 2000 characters.'],
  ['choose a priority', 'Choose a priority.'],
  [
    'that person cannot take work orders at this location',
    'That person cannot take work orders at this location.',
  ],
  ['choose open, in progress, on hold or done', 'Choose open, in progress, on hold or done.'],
  ['this work order is already cancelled', 'This work order is already cancelled.'],
  ['this work order is cancelled', 'This work order is cancelled, so it cannot be changed.'],
  ['this work order is done', 'This work order is done, so it cannot be cancelled.'],
  ['add a note, a status or the parts used', 'Add a note, a status or the parts used.'],
  ['a note has at most 2000 characters', 'A note has at most 2,000 characters.'],
  ['parts used has at most 500 characters', 'Parts used has at most 500 characters.'],
  ['the asset of a plan cannot change', 'The asset of a plan cannot change.'],
  ['this plan is archived', 'This plan is archived. Restore it first.'],
  ['repeat every 1 to 365', 'Repeat every 1 to 365.'],
  ['choose days, weeks or months', 'Choose days, weeks or months.'],
  [
    'the next due date is at most a year back and 5 years ahead',
    'The next due date is at most a year back and 5 years ahead.',
  ],
  [
    'a location holds at most 500 maintenance plans',
    'This location already has 500 maintenance plans. Archive one first.',
  ],
  // Phase 5c (20261213000100): the time clock. None of these texts repeats a reason. The first is
  // a 42501, so it comes before the plain "not allowed" mapping. The two constraint names catch a
  // second punch that raced past the checks (23P01 would otherwise read as a booking clash).
  ['you cannot fix your own punches', 'You cannot fix your own punches. Ask another manager.'],
  // 20261213000200 (L1, L3): the tier rule (a 42501, so before "not allowed") and an overlap with a
  // punch at another location (the database names no location, and neither does this).
  [
    'you can only fix the punches of people below you',
    'You can only fix the punches of people below your level. Ask someone above them.',
  ],
  ['that person already has a punch at that time', 'That person already has a punch at that time.'],
  ['a punch needs a submission id', 'Reload the page and try again.'],
  ['that submission id was already used', 'Reload the page and try again.'],
  ['you are already clocked in', 'You are already clocked in. Reload the page.'],
  ['time_punches_one_open_key', 'You are already clocked in. Reload the page.'],
  ['you are not clocked in', 'You are not clocked in. Reload the page.'],
  ['that overlaps another punch', 'That overlaps another punch of this person.'],
  ['time_punches_no_overlap', 'That overlaps another punch of this person.'],
  ['that is not your shift here', 'That shift is not yours at this location, or not now.'],
  [
    'this punch is over 24 hours long; ask a manager to fix it',
    'You have been clocked in for over 24 hours. Ask a manager to fix your time.',
  ],
  ['enter the clock-in time', 'Enter the clock-in time.'],
  ['enter the clock-out time', 'Enter the clock-out time.'],
  ['a punch cannot be in the future', 'A time cannot be in the future.'],
  ['a punch is at most a year back', 'A time is at most a year back. Check the date.'],
  ['clock-out must be after clock-in', 'Clock-out must be after clock-in.'],
  ['a punch is at most 24 hours long', 'A punch is at most 24 hours long.'],
  ['a break is 0 to 480 minutes', 'A break is 0 to 480 minutes.'],
  ['a break is entered at clock-out', 'A break is entered at clock-out. Leave it at 0.'],
  [
    'the break must be shorter than the time worked',
    'The break must be shorter than the time worked.',
  ],
  ['the punch already has those times', 'Nothing changed: the punch already has those times.'],
  [
    'that person cannot use the time clock here',
    'That person cannot use the time clock at this location.',
  ],
  ['choose at most 31 days', 'Choose at most 31 days.'],
  // Slice 5e (20261221000300): timesheets, payroll, PINs, the shared kiosk and the location check.
  // Texts for the 42501 refusals come first in their group (they must beat the plain "not
  // allowed" mapping). None of these repeats a reason, a PIN or a token.
  ['you cannot approve your own hours', 'You cannot approve your own hours. Ask another manager.'],
  [
    'you can only approve the hours of people below you',
    'You can only approve the hours of people below your level. Ask someone above them.',
  ],
  ['this kiosk is not set up', 'This device is not set up as a kiosk. Ask a manager.'],
  [
    'clock in at the kiosk here',
    'At this location you clock in at the kiosk. Clock-out works here.',
  ],
  [
    'turn on location to clock in here',
    'Turn on location for this website, then try again. This place checks where you are.',
  ],
  ['choose a pay period', 'Choose a pay period.'],
  ['choose the first day of a pay period', 'Choose the first day of a pay period.'],
  ['choose a week start', 'Choose the day the work week starts.'],
  [
    'overtime is 1 to 168 hours a week, or none',
    'Overtime is 1 to 168 hours a week, or leave it blank for none.',
  ],
  ["set the location's map point first", "Set the location's map point first."],
  ['the circle is 25 to 5000 metres', 'The circle is 25 to 5000 metres wide.'],
  [
    'that is not the start of a pay period',
    'That is not the start of a pay period. Pick one from the list.',
  ],
  ['this timesheet is already approved', 'This timesheet is already approved.'],
  [
    'this timesheet is approved; reopen it first',
    'This timesheet is approved. Reopen it first, then fix the punch.',
  ],
  ['this pay period has not ended', 'This pay period has not ended yet.'],
  ['clock out the open punch first', 'Someone is still clocked in. Clock them out first.'],
  ['a pin is 4 to 8 digits', 'A PIN is 4 to 8 digits.'],
  [
    'choose a harder pin',
    'Choose a harder PIN. Not the same digit over and over, and not a run like 1234.',
  ],
  // Slice 4d (20261214000100): photos and the report PDF.
  ['a submission id is required', 'Reload the page and try again.'],
  ['this report has 10 photos already', 'This report has 10 photos already.'],
  ['this work order has 10 photos already', 'This work order has 10 photos already.'],
  ['the photo did not arrive', 'The photo did not arrive. Try again.'],
  ['a photo must be a jpeg of at most 2 mb', 'The photo is too big. Try a smaller one.'],
  ['this upload took too long; add the photo again', 'That took too long. Add the photo again.'],
  ['this photo has changed since it was added', 'This photo has changed since it was added.'],
  // Slice 7a (20261222000100): retention and legal hold.
  ['this record type has a fixed keep period', 'This kind of record has a fixed keep period.'],
  [
    'this record type is set for the whole organization',
    'This kind of record is set for the whole organization, not per location.',
  ],
  ['unknown record type', 'Choose a kind of record.'],
  ['unknown location', 'Choose a location.'],
  ['record not found', 'No record with that id here. Copy the id from the record page.'],
  ['a reason of 3 to 1000 characters is required', 'Say why (3 to 1000 characters).'],
  ['choose a first and a last day', 'Choose a first and a last day.'],
  [
    'a record hold needs a record type and a record, and no dates',
    'Choose a kind of record and paste its id.',
  ],
  ['active legal holds', 'There are already 500 active legal holds. Release one first.'],
  ['this hold was released already', 'This hold was released already. Reload the page.'],
  [
    'this destruction is no longer pending',
    'This deletion is no longer waiting for approval. Reload the page.',
  ],
  ['a second admin must approve', 'You approved already. A second admin must approve.'],
  // Records review fixes (20261222000700).
  [
    'the second approval opens 24 hours after the first',
    'The second approval opens 24 hours after the first. Try again later.',
  ],
  [
    'only an admin who had audit log admin before this deletion was proposed',
    'Only an admin who already had this access when the deletion was proposed can give the second approval.',
  ],
  ['this record is under a legal hold', 'This record is under a legal hold. It cannot be deleted.'],
  [
    'this report is under a legal hold',
    'This report is under a legal hold. Its photos cannot be removed.',
  ],
  [
    'this work order is under a legal hold',
    'This work order is under a legal hold. Its photos cannot be removed.',
  ],
  // Slice 7d: reports and exports (20261222000400).
  ['a report covers at most 400 days', 'A report covers at most 400 days. Pick a shorter range.'],
  ['an export covers at most 366 days', 'An export covers at most 366 days. Pick a shorter range.'],
  ['the end date is before the start date', 'The end date is before the start date.'],
  ['pick a start and an end date', 'Pick a start and an end date.'],
  ['unknown report', 'That report is not available.'],
  ['unknown file type', 'Pick CSV, Excel or PDF.'],
  // Slice 7e: report emails (20261222000500).
  ['pick week, month, quarter or year', 'Pick week, month, quarter or year.'],
  [
    'this person cannot see reports at this location',
    'This person cannot see reports at this location.',
  ],
  // Lane 10 (20261224000100): outside schedule imports. The names of sources and spaces appear
  // only in the two "as written" refusals below (mapDbError); no text repeats a link or a key.
  ['active net is not available yet', 'ACTIVE Net is not available yet.'],
  ['choose where the schedule comes from', 'Choose a feed link, a file or DaySmart.'],
  ['look back 0 to 31 days', 'Days back must be a number from 0 to 31.'],
  ['look ahead 1 to 400 days', 'Days ahead must be a number from 1 to 400.'],
  ['a daysmart company is only for daysmart sources', 'A company code is only for DaySmart.'],
  ['a daysmart company has at most 100 characters', 'The company code has at most 100 characters.'],
  ['this source is archived', 'This source is archived. It cannot be changed.'],
  ['the kind of source cannot change', 'The kind of source cannot change. Add a new source.'],
  [
    'a source with that name already exists here',
    'A source with that name already exists at this location.',
  ],
  ['a file source has no link or key', 'A file source has no link or key. Upload a file instead.'],
  ['a calendar feed takes a link only', 'A calendar feed takes a link only.'],
  [
    'daysmart takes a key and a secret, not a link',
    'DaySmart takes a key and a secret, not a link.',
  ],
  ['enter the daysmart key and secret', 'Enter the DaySmart key and secret.'],
  ['add the calendar link', 'Enter the feed link.'],
  ['the link is at most 2,000 characters', 'That link is too long.'],
  ['the link cannot contain spaces', 'The feed link cannot have spaces or hidden characters.'],
  ['the link must start with https://', 'The feed link must start with https:// (or webcal://).'],
  ['the link has no address', 'That link has no address.'],
  [
    'the link cannot hold a user name or password',
    'The feed link cannot have a user name or password in it.',
  ],
  ['choose is, starts with or contains', 'Choose is, starts with or contains.'],
  ['a pattern needs 1 to 200 characters', 'A pattern needs 1 to 200 characters.'],
  ['the priority is 0 to 1000', 'The priority is a number from 0 to 1000.'],
  [
    'choose how many bookings may be removed (1 to 5,000)',
    'Choose how many bookings may be removed (1 to 5,000).',
  ],
  ['this source reads a link, not a file', 'This source reads a link, not a file.'],
  ['upload a file for this source', 'Upload a file for this source.'],
  ['choose active, paused or archived', 'Choose active, paused or archived.'],
  ['this import run is not running', 'That sync is no longer running.'],
  [
    'the source was paused or archived during the sync',
    'The source was paused or archived during the sync.',
  ],
  // Billing review fixes (20261223000100, L6): a platform admin with no person in the organization.
  [
    'billing changes need a staff profile in this organization',
    'Billing changes need a staff profile in this organization.',
  ],
  // Phase 8 (20261225000100): public names and public links. Never repeats what was typed.
  ['a public name has at most 80 characters', 'A public name has at most 80 characters.'],
  ['choose a kind of public link', 'Choose a kind of public link.'],
  ['choose whether public names show', 'Choose whether public names show.'],
  ['show 1 to 31 days', 'Show 1 to 31 days.'],
  // BEGIN PHASE 8 REQUESTS (20261225000200): booking requests and the waitlist. No text repeats a
  // title, a contact or a decline reason. The clash and hours refusals are booking's own (above).
  ['a request needs a submission id', 'Reload the page and try again.'],
  ['a waitlist entry needs a submission id', 'Reload the page and try again.'],
  ['this request is no longer waiting', 'This request is no longer waiting.'],
  ['a reason needs 1 to 500 characters', 'Give a reason of 1 to 500 characters.'],
  ['a window ends after it starts', 'The time must end after it starts.'],
  ['a window lasts at most 24 hours', 'Wait for at most 24 hours at a time.'],
  ['a window must end in the future', 'That time has passed.'],
  ['a window starts at most 2 years ahead', 'That time is more than 2 years ahead.'],
  [
    'that space is free then: book it or ask for it',
    'That space is free then. Ask for it instead.',
  ],
  ['you are already on the waitlist for that time', 'You are already waiting for that time.'],
  ['you already left this waitlist', 'You already left this waitlist.'],
  // END PHASE 8 REQUESTS
  // Phase 11 (20261225000300): readings. None of these texts repeats a value or a note. The first
  // is a 42501, so it comes before the plain "not allowed" mapping.
  [
    'only the person who took it or a readings admin can correct a reading',
    'Only the person who took it or a manager can correct a reading.',
  ],
  ['a reading needs a submission id', 'Reload the page and try again.'],
  ['this reading is not in use yet', 'This reading is not in use yet. Ask a manager.'],
  ['this reading is archived', 'This reading is archived. Restore it first.'],
  ['a reading with that name already exists', 'A reading with that name already exists here.'],
  [
    'a location has at most 100 readings',
    'This location already has 100 readings. Archive one first.',
  ],
  ['the space of a reading cannot change', 'The space of a reading cannot change. Add a new one.'],
  [
    'say what was done (1 to 500 characters)',
    'Out of range: say what was done (up to 500 characters).',
  ],
  ['the reading time is in the future', 'The reading time cannot be in the future.'],
  ['the reading time is more than 4 hours ago', 'The reading time is more than 4 hours ago.'],
  ['that is not an earlier reading of this kind', 'That is not an earlier reading of this kind.'],
  ['enter a number', 'Enter a number.'],
  ['a unit has at most 20 characters', 'A unit has at most 20 characters.'],
  ['a safe value is between -999999 and 999999', 'A safe value is between -999999 and 999999.'],
  ['the lowest safe value is above the highest', 'The lowest safe value is above the highest.'],
  ['decimals are 0 to 3', 'Decimals are 0 to 3.'],
  ['the grace time is 5 to 240 minutes', 'The grace time is 5 to 240 minutes.'],
  ['choose when readings are due', 'Choose when readings are due.'],
  [
    'a reading with no schedule has no times or days',
    'With no schedule, leave the times and days empty.',
  ],
  ['choose 1 to 7 different days', 'Choose 1 to 7 different days.'],
  ['fixed times have no repeat', 'Fixed times have no repeat. Leave "Every" empty.'],
  ['a repeat has no fixed times', 'A repeat has no fixed times. Leave "Times" empty.'],
  ['repeat every 15 to 720 minutes', 'Repeat every 15 minutes to 12 hours.'],
  ['the first time must be before the last', 'The first time must be before the last.'],
  ['choose in use or draft', 'Choose in use or draft.'],
  ['choose archive or restore', 'Choose archive or restore.'],
  ['choose starter readings from the list', 'Choose starter readings from the list.'],
];

const RULE_DETAIL_TEXT: Readonly<Record<string, string>> = {
  not_member: 'That person cannot work at this location.',
  overlap: 'That person already has a shift at that time.',
  time_off: 'That person has approved time off then.',
  qualification: 'That person is missing a required qualification.',
  stale: 'That changed while you were looking. Reload and try again.',
  unavailable: 'You cannot take this shift.',
  too_many_shifts: 'That week already has the most shifts it can hold (2000). Remove some first.',
  has_shifts: 'That person has shifts on those days. Give those shifts to someone else first.',
  too_many_assignments: 'This location already has 300 checklists set up. Archive one first.',
  too_many_lookups: 'There are already 100 choices in that list. Archive one.',
  too_many_categories: 'There are already 50 categories. Archive one first.',
  too_many_points: 'This location already has 100 counting points. Archive one first.',
  too_many_import_sources: 'This location already has 10 schedule sources. Archive one first.',
  too_many_import_rules: 'This source already has 200 rules of that kind. Delete one first.',
  too_many_booking_tasks: 'There are already 5 tasks for this kind of booking.',
  too_many_coverage_rules: 'This location already has 100 coverage rules. Archive one first.',
  too_many_assets: 'This location already has 5,000 assets. Archive some first.',
  too_many_plans: 'This location already has 500 maintenance plans. Archive one first.',
  invalid_assignee: 'That person cannot take work orders at this location.',
  // Phase 8 requests (20261225000200)
  too_many_requests: 'You have 20 requests waiting already. Withdraw one first.',
  too_many_waitlists: 'You are on 20 waitlists already. Leave one first.',
  waitlist_full: 'The waitlist for that time is full.',
};

/** The clash text when the database gave none we can show (a raw constraint message). */
export const BOOKING_CLASH_ERROR = 'That space is already booked at that time.';

/**
 * 23514 DETAIL codes of the facility schedule whose message is already plain words naming the
 * space and the time ("Court A is closed at that time"): shown as the database wrote it.
 */
const SHOW_AS_WRITTEN_DETAILS: ReadonlySet<string> = new Set([
  'closed',
  'outside_hours',
  'space_has_bookings',
  // Schedule imports: "Court A has 3 bookings made here. Cancel or move them first."
  'native_bookings_on_space',
]);

/**
 * 42501 DETAIL codes of schedule imports: "This booking comes from an outside schedule. Change it
 * there." and "<space> gets its schedule from <source>. Book it there." name a space and a source,
 * never a title or a link; shown as the database wrote them.
 */
/** Schedule imports: confirm_import_removal refusals ("Confirm N or fewer."). */
const IMPORT_WAIVER_DETAILS: ReadonlySet<string> = new Set([
  'no_refused_removal',
  'removal_waiver_too_big',
]);

const SHOW_AS_WRITTEN_DENIALS: ReadonlySet<string> = new Set([
  'imported_booking',
  'imported_space',
]);
const IMPORTED_BOOKING_ERROR = 'This booking comes from an outside schedule. Change it there.';

/**
 * A 23P01 from the booking functions reads "Court A is already booked Fri Dec 11, 6:00 PM to
 * 7:00 PM" (or "... has bookings at the same time as bookings of the whole space"). It names a
 * space and a time, never a title or a contact, so it is shown as written. A raw constraint
 * message (anything else) gets the general sentence.
 */
function clashText(message: string | null | undefined): string {
  const text = (message ?? '').trim();
  const plain =
    text !== '' &&
    text.length <= 300 &&
    !text.toLowerCase().includes('violates') &&
    (/ is already booked /.test(text) || / has bookings at the same time /.test(text));
  return plain ? text : BOOKING_CLASH_ERROR;
}

/** "keep <kind> for at least <n> days": a keep period below the floor (slice 7a). */
const KEEP_FLOOR = /^keep ([a-z ]{1,60}) for at least (\d{1,6}) days$/;

/**
 * 22023 refusals of the billing functions (20261223000100). Their messages are already plain
 * sentences ("that is more than the balance of $50.00", "Court A has no price: ..."). They name an
 * amount, an invoice number or a booking title, never a customer's details, a note or a reason, so
 * they are shown as written, with a capital letter and a full stop. A DETAIL code or a known start
 * of sentence marks them; anything else gets the general "not in the right format" text.
 */
const BILLING_WRITTEN_DETAILS: ReadonlySet<string> = new Set([
  'on_invoice',
  'not_customer',
  'unpriced',
  'duplicate_name',
  'has_contract',
  'rate_card_tie',
  'no_customer',
  'booking_line',
  'number_taken',
  'has_payments',
  'key_reused',
  'overpayment',
  'customer_in_use',
  'nothing_to_bill',
  'not_draft',
  'no_lines',
  'not_active',
  'outside_season',
  'reversal',
  'draft',
  'void',
  'closed',
  'active',
  // Schedule imports (20261224000300): an imported booking is billed by the other system.
  'not_billable',
]);
const BILLING_WRITTEN_START =
  /^(an invoice (prefix|needs|number)|payment terms|a tax (rate|label)|a card or account|a customer needs|a contact has|that email|a rate card needs|a price is|unknown (space|booking kind|customer|booking)|prime time|the last day|this rate card is|choose |notes have|a line needs|a quantity|a unit price|a payment (is|needs|date)|that payment key|issue the invoice|a reference has|a reversal needs|voiding needs|a contract needs|a season ends|a bill day|the season cannot|activate the contract|that submission id|this booking is cancelled|this (invoice|contract) is|a draft is deleted|only a draft)/i;

function billingWritten(error: DbErrorLike): string | null {
  const text = (error.message ?? '').trim();
  if (text === '' || text.length > 300 || text.toLowerCase().includes('violates')) return null;
  const detail = (error.details ?? '').trim();
  if (!BILLING_WRITTEN_DETAILS.has(detail) && !BILLING_WRITTEN_START.test(text)) return null;
  const sentence = text.charAt(0).toUpperCase() + text.slice(1);
  return /[.!?]$/.test(sentence) ? sentence : `${sentence}.`;
}

/** "you need to be at <location> to clock in": the check is on and the phone is outside the circle. */
const NEED_TO_BE_AT = /^you need to be at (.{1,200}) to clock in$/;

/** "you are clocked in at <location>; clock out there": a kiosk clock-out for a punch elsewhere. */
const CLOCKED_IN_ELSEWHERE = /^you are clocked in at (.{1,200}); clock out there$/;

/** "you are already clocked in at <location>": the location of the caller's own open punch. */
const CLOCKED_IN_AT = /^you are already clocked in at (.{1,200})$/;

export function mapDbError(
  error: DbErrorLike | null | undefined,
  context: ErrorContext = {},
): string {
  if (!error) return GENERIC_ERROR;
  const message = (error.message ?? '').toLowerCase();
  const code = error.code ?? '';

  // A form with a work order setting the database refused (the DETAIL names the field number only).
  if (message.includes('invalid form fields')) {
    const detail = (error.details ?? '').toLowerCase();
    if (detail.includes('only a checklist can open work orders')) {
      return 'Only a checklist can open a work order when an item fails.';
    }
    if (detail.includes('unknown asset')) {
      return "The asset on a field is not an active asset of this form's location.";
    }
    if (detail.includes('a form for every location cannot name an asset')) {
      return 'A form for every location cannot name an asset. Save it again without one.';
    }
  }

  // clock_in names the location of the caller's own open punch (20261213000200 L6).
  const clockedIn = CLOCKED_IN_AT.exec((error.message ?? '').trim());
  if (clockedIn) return `You are already clocked in at ${clockedIn[1]}. Clock out there first.`;

  // set_retention_setting names the kind of record and its floor (20261222000100).
  const floor = KEEP_FLOOR.exec((error.message ?? '').trim());
  if (floor)
    return `Keep ${floor[1]} for at least ${Number(floor[2]).toLocaleString('en-US')} days.`;

  const needAt = NEED_TO_BE_AT.exec((error.message ?? '').trim());
  if (needAt) return `You need to be at ${needAt[1]} to clock in.`;
  const elsewhere = CLOCKED_IN_ELSEWHERE.exec((error.message ?? '').trim());
  if (elsewhere) return `You are clocked in at ${elsewhere[1]}. Clock out there.`;

  for (const [fragment, text] of TRIGGER_MESSAGES) {
    if (message.includes(fragment)) return text;
  }
  if (code === '23P01') return clashText(error.message);
  // Schedule imports: the removal waiver's two refusals name only a count; shown as written.
  if (
    (code === '55000' || code === '22023') &&
    IMPORT_WAIVER_DETAILS.has((error.details ?? '').trim()) &&
    (error.message ?? '').trim() !== ''
  ) {
    return (error.message ?? '').trim();
  }
  // A 23514 from the schedule rules carries the rule code in DETAIL.
  if (code === '23514') {
    const detail = (error.details ?? '').trim();
    if (SHOW_AS_WRITTEN_DETAILS.has(detail) && (error.message ?? '').trim() !== '') {
      return (error.message ?? '').trim();
    }
    const rule = RULE_DETAIL_TEXT[detail];
    if (rule) return rule;
  }
  // 22023 with a code in DETAIL (the assignee check of a work order).
  if (code === '22023') {
    const rule = RULE_DETAIL_TEXT[(error.details ?? '').trim()];
    if (rule) return rule;
    const written = billingWritten(error);
    if (written) return written;
  }
  // A billing limit (too many customers, lines or payments), named in DETAIL.
  if (code === '23514' && (error.details ?? '').trim().startsWith('too_many_')) {
    return 'That is over the limit. Remove something and try again.';
  }
  if (code === '42501') {
    const detail = (error.details ?? '').trim();
    const text = (error.message ?? '').trim();
    if (SHOW_AS_WRITTEN_DENIALS.has(detail)) {
      return detail === 'imported_booking' || text === '' || text.length > 300
        ? IMPORTED_BOOKING_ERROR
        : text;
    }
  }
  if (code === 'PT429' || code === '429' || error.status === 429) return TOO_FAST_ERROR;
  if (code === '54000') return 'That is over the limit. Remove something and try again.';
  if (code === '42501' || message.includes('row-level security')) return DENIED_ERROR;
  switch (code) {
    case '23505':
      return context.unique ?? 'That already exists.';
    case '23503':
      return context.foreignKey ?? 'That is missing, or it is still in use.';
    case '23514':
      return 'One of the values is not allowed.';
    case '23502':
      return 'A required value is missing.';
    case '22P02':
    case '22007':
    case '22008':
    case '22003':
    case '22023':
    case '22001':
      return 'A value is not in the right format.';
    case 'PGRST116':
      return context.notFound ?? 'That could not be found.';
    case 'PGRST301':
    case 'PGRST303':
      return 'Your session has expired. Sign in again.';
    default:
      return GENERIC_ERROR;
  }
}

export function ok<T>(data: T): Result<T> {
  return { ok: true, data };
}

/** A failed Result for a database error. Logs only the error code, never row data. */
export function failure(
  error: DbErrorLike | null | undefined,
  context: ErrorContext = {},
): { ok: false; message: string } {
  const text = mapDbError(error, context);
  if (text === GENERIC_ERROR) console.error('database error', error?.code ?? '');
  return { ok: false, message: text };
}

export function fail(message: string): { ok: false; message: string } {
  return { ok: false, message };
}

/**
 * Turns the rows a write returned into a Result. A write that touched zero rows is a
 * failure: RLS hides rows it refuses, so "0 rows" is how a refusal looks.
 */
export function requireChanged<T>(
  rows: readonly T[] | null | undefined,
  message: string = NO_CHANGE_ERROR,
): Result<number> {
  if (!rows || rows.length === 0) return fail(message);
  return ok(rows.length);
}
