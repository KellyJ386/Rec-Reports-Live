import { readFileSync, readdirSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import {
  BOOKING_CLASH_ERROR,
  DENIED_ERROR,
  GENERIC_ERROR,
  GRANT_EXCEEDS_ERROR,
  NO_CHANGE_ERROR,
  NO_ROLES_YET_ERROR,
  TOO_FAST_ERROR,
  mapDbError,
  requireChanged,
} from './db-errors';

describe('mapDbError: schedule import removal waiver', () => {
  it('shows both waiver refusals as written', () => {
    const msg = 'The last sync would have removed 12 bookings. Confirm 12 or fewer.';
    expect(mapDbError({ code: '22023', details: 'removal_waiver_too_big', message: msg })).toBe(
      msg,
    );
    const none = 'The last sync was not held back for removals, so there is nothing to confirm.';
    expect(mapDbError({ code: '55000', details: 'no_refused_removal', message: none })).toBe(none);
  });
});

describe('schedule imports: billing refuses an imported booking (20261224000300)', () => {
  it('shows the not_billable refusal as plain words', () => {
    expect(
      mapDbError({
        code: '22023',
        message: 'This booking is billed by another system',
        details: 'not_billable',
      }),
    ).toBe('This booking is billed by another system.');
  });
});

describe('mapDbError', () => {
  it('maps 42501 and RLS messages to a permission message', () => {
    expect(mapDbError({ code: '42501', message: 'x' })).toBe(DENIED_ERROR);
    expect(
      mapDbError({
        code: '42501',
        message: 'new row violates row-level security policy for table "spaces"',
      }),
    ).toBe(DENIED_ERROR);
    expect(mapDbError({ message: 'violates row-level security policy' })).toBe(DENIED_ERROR);
  });

  it('uses the caller context for unique and foreign key violations', () => {
    expect(mapDbError({ code: '23505' }, { unique: 'That name is taken.' })).toBe(
      'That name is taken.',
    );
    expect(mapDbError({ code: '23505' })).toBe('That already exists.');
    expect(mapDbError({ code: '23503' }, { foreignKey: 'In use.' })).toBe('In use.');
    expect(mapDbError({ code: '23503' })).toMatch(/still in use/);
  });

  it('maps known trigger messages even though they arrive as check violations', () => {
    expect(
      mapDbError({ code: '23514', message: 'a sub-space cannot have its own sub-spaces' }),
    ).toBe('A sub-space cannot have sub-spaces of its own.');
    expect(
      mapDbError({
        code: '23514',
        message: 'only the admin role can be organization scoped; manager needs a location',
      }),
    ).toMatch(/Only the admin role/);
    expect(mapDbError({ code: '23514', message: 'role is archived' })).toMatch(/archived/);
    expect(mapDbError({ code: '23514', message: 'locations.timezone cannot be changed' })).toMatch(
      /cannot be changed/,
    );
    expect(mapDbError({ code: '23514', message: 'something else' })).toBe(
      'One of the values is not allowed.',
    );
  });

  it('maps the people RPC refusals', () => {
    expect(
      mapDbError({ code: '42501', message: 'not allowed to give that role in that scope' }),
    ).toMatch(/not allowed to give that role/);
    expect(mapDbError({ code: '42501', message: 'not signed in' })).toMatch(/Sign in again/);
  });

  it('maps the task, notice, message and job refusals', () => {
    expect(
      mapDbError({ code: '42501', message: 'only a manager can assign tasks to others' }),
    ).toMatch(/Only a manager can give a task/);
    expect(mapDbError({ code: '22023', message: 'this task is already closed' })).toBe(
      'This task is already closed.',
    );
    expect(mapDbError({ code: '22023', message: 'only an open task can be started' })).toMatch(
      /can be started/,
    );
    expect(
      mapDbError({ code: '22023', message: 'that person cannot be given tasks at this location' }),
    ).toMatch(/cannot be given tasks/);
    expect(mapDbError({ code: '22023', message: 'choose who the notice is for first' })).toBe(
      'Choose who the notice is for first.',
    );
    expect(
      mapDbError({ code: '22023', message: 'the notice would expire before it is shown' }),
    ).toMatch(/later expiry/);
    expect(
      mapDbError({ code: '42501', message: 'you cannot message one or more of these people' }),
    ).toMatch(/cannot message/);
    expect(mapDbError({ code: '22023', message: 'only failed events can be retried' })).toMatch(
      /failed job/,
    );
    expect(mapDbError({ code: '23514', message: 'that task template is archived' })).toMatch(
      /archived/,
    );
    // A plain refusal still reads as "not allowed".
    expect(mapDbError({ code: '42501', message: 'not allowed' })).toBe(DENIED_ERROR);
  });

  it('never leaks raw SQL text', () => {
    const text = mapDbError({
      code: 'XX000',
      message: 'relation "public.people" does not exist at character 15',
    });
    expect(text).toBe(GENERIC_ERROR);
    expect(text).not.toMatch(/relation|public\./);
    expect(mapDbError(null)).toBe(GENERIC_ERROR);
  });

  it('maps format errors and session expiry', () => {
    expect(mapDbError({ code: '22P02' })).toMatch(/format/);
    expect(mapDbError({ code: 'PGRST301' })).toMatch(/Sign in again/);
    expect(mapDbError({ code: 'PGRST116' }, { notFound: 'Gone.' })).toBe('Gone.');
  });
});

describe('requireChanged', () => {
  it('fails when zero rows changed', () => {
    expect(requireChanged([])).toEqual({ ok: false, message: NO_CHANGE_ERROR });
    expect(requireChanged(null)).toEqual({ ok: false, message: NO_CHANGE_ERROR });
  });
  it('succeeds with the row count', () => {
    expect(requireChanged([{ id: 1 }])).toEqual({ ok: true, data: 1 });
  });
});

describe('mapDbError: security review refusals', () => {
  it('explains the last-role and location archive refusals from the migration', () => {
    expect(
      mapDbError({
        code: '42501',
        message:
          "only an organization admin can remove a person's last role; archive the person instead",
      }),
    ).toMatch(/last role/);
    expect(
      mapDbError({
        code: '42501',
        message: 'only an organization admin can archive or restore a location',
      }),
    ).toBe('Only an organization admin can archive or restore a location.');
  });
  it('explains replace_role_assignment refusals', () => {
    expect(mapDbError({ code: '22023', message: 'nothing to change' })).toMatch(
      /Nothing to change/,
    );
    expect(mapDbError({ code: '23514', message: 'this role must be given at a location' })).toMatch(
      /at a location/,
    );
    expect(mapDbError({ code: '23514', message: 'this role is archived' })).toMatch(/archived/);
  });
  it('keeps the grant refusal sentence exactly as agreed', () => {
    expect(GRANT_EXCEEDS_ERROR).toBe(
      "That role includes access you don't have yourself, so you can't give it.",
    );
    expect(NO_ROLES_YET_ERROR).toMatch(/no roles yet/);
  });
  it('falls back to the plain permission message for other 42501 refusals', () => {
    expect(mapDbError({ code: '42501', message: 'permission denied for table people' })).toBe(
      DENIED_ERROR,
    );
  });
});

describe('mapDbError: review fixes (migration 000600)', () => {
  it('maps the rate limit however it arrives, to one sentence', () => {
    const text = "You're doing that too fast. Wait a minute and try again.";
    expect(TOO_FAST_ERROR).toBe(text);
    expect(mapDbError({ code: 'PT429', message: 'slow down' })).toBe(text);
    expect(mapDbError({ code: '429', message: 'x' })).toBe(text);
    expect(mapDbError({ status: 429, message: 'anything' })).toBe(text);
    expect(mapDbError({ message: 'Slow down' })).toBe(text);
  });

  it('maps the new 22023 messages to short plain text', () => {
    expect(mapDbError({ code: '22023', message: 'invalid due time' })).toBe(
      'That due time is not valid. Pick a real date and time.',
    );
    expect(mapDbError({ code: '22023', message: 'invalid publish time' })).toBe(
      'That publish time is not valid. Pick a real date and time.',
    );
    expect(
      mapDbError({ code: '22023', message: 'the notice would expire before it is shown' }),
    ).toBe('The notice would expire before it is shown. Pick a later expiry.');
    expect(mapDbError({ code: '22023', message: 'this push service is not supported' })).toBe(
      "This device's push service is not supported.",
    );
    expect(
      mapDbError({
        code: '22023',
        message: 'this job has been retried too many times; ask support',
      }),
    ).toBe('That job was already retried 3 times. Ask support for help.');
  });

  it('maps the rule caps and the chain limit (54000, 23514)', () => {
    expect(mapDbError({ code: '54000', message: 'event chain is too deep' })).toMatch(
      /too many tasks/,
    );
    expect(mapDbError({ code: '54000', message: 'something else' })).toMatch(/over the limit/);
    expect(
      mapDbError({ code: '23514', message: 'at most 20 rules can be on for one kind of event' }),
    ).toBe('There are already 20 rules turned on for that event. Turn one off first.');
    expect(
      mapDbError({
        code: '23514',
        message: 'a rule for overdue tasks needs a template that is due at least 1 minute later',
      }),
    ).toMatch(/at least 1 minute/);
    expect(
      mapDbError({
        code: '23514',
        message: 'new row for relation "tasks" violates check constraint "finite_due_at"',
      }),
    ).toBe('That date or time is not valid. Pick a real one.');
  });
});

describe('mapDbError: staff scheduling', () => {
  it('maps the assignment rules from the message and from DETAIL', () => {
    expect(
      mapDbError({
        code: '23514',
        message: 'that person has approved time off then',
        details: 'time_off',
      }),
    ).toBe('That person has approved time off then.');
    expect(mapDbError({ code: '23514', message: 'x', details: 'overlap' })).toBe(
      'That person already has a shift at that time.',
    );
    expect(mapDbError({ code: '23514', message: 'x', details: 'qualification' })).toMatch(
      /qualification/,
    );
    expect(mapDbError({ code: '23514', message: 'x', details: 'not_member' })).toMatch(
      /cannot work at this location/,
    );
    expect(mapDbError({ code: '23514', message: 'x', details: 'stale' })).toMatch(/Reload/);
    expect(mapDbError({ code: '23514', message: 'x', details: 'has_shifts' })).toMatch(/shifts/);
  });

  it('maps the exchange and time off refusals', () => {
    expect(mapDbError({ code: '23514', message: 'this shift is no longer open' })).toBe(
      'Someone else already took this shift.',
    );
    expect(
      mapDbError({
        code: '23514',
        message: 'that person has shifts on those days; reassign them first',
      }),
    ).toMatch(/Give those shifts/);
    expect(mapDbError({ code: '23514', message: 'you cannot swap with that person' })).toBe(
      'You cannot swap with that person.',
    );
  });

  it('maps the 42501 variants without sounding like a plain "not allowed"', () => {
    expect(mapDbError({ code: '42501', message: 'only a schedule admin can override' })).toBe(
      'Only a schedule admin can assign anyway.',
    );
    expect(mapDbError({ code: '42501', message: 'you cannot decide your own swap' })).toBe(
      'You cannot decide your own request.',
    );
    expect(mapDbError({ code: '42501', message: 'you cannot decide your own request' })).toBe(
      'You cannot decide your own request.',
    );
    expect(
      mapDbError({ code: '42501', message: 'you cannot change your own qualifications' }),
    ).toBe('You cannot change your own qualifications.');
    expect(mapDbError({ code: '42501', message: 'not allowed' })).toBe(DENIED_ERROR);
  });

  it('maps the 22023 messages, and keeps the older "cannot be changed" text apart', () => {
    for (const message of [
      'invalid week',
      "a week must start on the organization's first day of the week",
      'a shift needs a start and an end',
      'a shift ends after it starts and lasts at most 24 hours',
      'the shift must start during the schedule week',
      'unknown position at this location',
      'notes are too long',
      'a name needs 1 to 100 characters',
      'a position with that name already exists',
      'at most 20 qualifications',
      'a template covers 1 day or 7 days',
      'a template holds at most 200 shifts',
      'a template can only be added to a draft schedule',
      'this schedule is already published',
      'this shift is already cancelled',
      'this swap is no longer open',
      'you already asked for this shift',
      'accept or decline',
      'approve or deny',
      'invalid dates',
      'at most 100 availability windows',
      'those days are too far in the past or future',
      'this request can no longer be cancelled',
    ]) {
      const text = mapDbError({ code: '22023', message });
      expect(text, message).not.toBe('A value is not in the right format.');
      expect(text, message).not.toBe(GENERIC_ERROR);
    }
    expect(mapDbError({ code: '22023', message: 'a cancelled shift cannot be changed' })).toBe(
      'A cancelled shift cannot be changed.',
    );
    expect(mapDbError({ code: '22023', message: 'the note is too long' })).toMatch(/500/);
    expect(mapDbError({ code: '22023', message: 'the reason is too long' })).toMatch(/500/);
  });

  it('maps the rate limit', () => {
    expect(mapDbError({ code: 'PT429', message: 'slow down' })).toBe(TOO_FAST_ERROR);
  });
});

describe('mapDbError: staff scheduling review fixes', () => {
  it('maps the self-override refusal (42501) and keeps the generic denial apart', () => {
    const text = mapDbError({
      code: '42501',
      message: 'you cannot override the rules for yourself',
    });
    expect(text).toMatch(/cannot override the rules for yourself/);
    expect(text).not.toBe(DENIED_ERROR);
  });
  it('maps "you cannot take this shift" from the message and from DETAIL', () => {
    expect(
      mapDbError({ code: '23514', message: 'you cannot take this shift', details: 'unavailable' }),
    ).toBe('You cannot take this shift.');
    expect(mapDbError({ code: '23514', message: 'x', details: 'unavailable' })).toBe(
      'You cannot take this shift.',
    );
  });
  it('maps the 2000-shift cap from the message and from DETAIL', () => {
    const a = mapDbError({
      code: '23514',
      message: 'a schedule holds at most 2000 shifts',
      details: 'too_many_shifts',
    });
    expect(a).toMatch(/2000/);
    expect(mapDbError({ code: '23514', message: 'x', details: 'too_many_shifts' })).toBe(a);
  });
});

describe('Phase 4a messages (modules, forms, checklists)', () => {
  const texts = [
    'unknown module',
    'choose on or off',
    'this module cannot be turned off',
    'a form with that name already exists',
    'the kind of a form cannot change',
    'the location of a form cannot change',
    'this form is archived',
    'invalid form fields',
    'a form needs at least one field',
    'there is no draft to publish',
    'that form is not a checklist',
    'publish the checklist first',
    'this checklist is not published yet',
    'a checklist needs a due time',
    'the window is 15 minutes to 24 hours',
    'unknown checklist at this location',
    'the location of an assignment cannot change',
    'this assignment is archived',
    'choose a scheduled checklist or a checklist form',
    'this checklist is not open yet',
    'this checklist is closed',
    'this checklist was missed',
    'this checklist is already done',
    'some answers are not valid',
    'that submission id was already used',
  ];

  it('gives every refusal text its own plain sentence, never the generic one', () => {
    const seen = new Set<string>();
    for (const message of texts) {
      const out = mapDbError({ code: '22023', message });
      expect(out, message).not.toBe(GENERIC_ERROR);
      expect(out, message).not.toBe('A value is not in the right format.');
      seen.add(out);
    }
    expect(seen.size).toBe(texts.length);
  });

  it('puts the trigger texts ahead of the general "cannot be changed" sentence', () => {
    expect(mapDbError({ code: '23514', message: 'a published form cannot be changed' })).toMatch(
      /published form/,
    );
    expect(
      mapDbError({ code: '23514', message: 'a submitted or missed checklist cannot be changed' }),
    ).toMatch(/submitted or missed/);
  });

  it('still maps the write limit and a refusal to see the row', () => {
    expect(mapDbError({ code: 'PT429', message: 'slow down' })).toBe(TOO_FAST_ERROR);
    expect(mapDbError({ code: '42501', message: 'not allowed' })).toBe(DENIED_ERROR);
  });
});

describe('Phase 4a review fix messages (20261208000200)', () => {
  it('says only an organization admin turns a module off, ahead of the plain refusal', () => {
    expect(
      mapDbError({ code: '42501', message: 'only an organization admin can turn a module off' }),
    ).toBe('Only an organization admin can turn a module off.');
  });

  it('names the 300-assignment cap by message and by detail', () => {
    const a = 'This location already has 300 checklists set up. Archive one first.';
    expect(
      mapDbError({ code: '23514', message: 'a location holds at most 300 checklist assignments' }),
    ).toBe(a);
    expect(mapDbError({ code: '23514', message: 'x', details: 'too_many_assignments' })).toBe(a);
  });

  it('asks for a reload when a checklist on the spot comes without a submission id', () => {
    expect(
      mapDbError({
        code: '22023',
        message: 'a checklist filled in on the spot needs a submission id',
      }),
    ).toBe('Reload the page and try again.');
  });

  it('mentions the 60-minute late window when a checklist is closed', () => {
    expect(mapDbError({ code: '22023', message: 'this checklist is closed' })).toMatch(
      /60 minutes/,
    );
  });
});

describe('Phase 4b messages (incidents and accidents)', () => {
  const texts = [
    'a report needs a submission id',
    'this location is archived',
    'a report needs the time it happened',
    'the time it happened is in the future',
    'the time it happened is more than a year ago',
    'a summary needs 1 to 4000 characters',
    'choose a type',
    'choose a severity',
    'an accident has no incident type',
    'unknown incident type',
    'unknown severity',
    'unknown activity',
    'some people are not valid',
    'send a form and its answers together',
    'unknown incident form at this location',
    'not an incident form of this location',
    'an accident needs the injury details',
    'some injury details are not valid',
    'an incident has no injury details',
    'invalid status',
    'that change is not allowed',
    'a note needs 1 to 2000 characters',
    'this report is archived',
    'invalid limit',
    'invalid time',
    'a label needs 1 to 100 characters',
    'invalid order',
    'the kind of a choice cannot change',
    'this choice is archived',
    'a choice with that label already exists',
    'list every active choice once',
    'keep at least one choice',
    'at most 100 choices of each kind',
    'a choice of the wrong kind',
  ];

  it('gives every refusal its own plain sentence, never the generic one', () => {
    for (const message of texts) {
      const out = mapDbError({ code: '22023', message });
      expect(out, message).not.toBe(GENERIC_ERROR);
      expect(out, message).not.toBe('A value is not in the right format.');
    }
  });

  it('maps the trigger texts and the 100-choice cap by detail', () => {
    expect(mapDbError({ code: '23514', message: 'an accident needs its injury details' })).toMatch(
      /injury details/,
    );
    expect(mapDbError({ code: '23514', message: 'x', details: 'too_many_lookups' })).toMatch(/100/);
  });

  it('never repeats a value the database put in the DETAIL', () => {
    const out = mapDbError({
      code: '22023',
      message: 'some injury details are not valid',
      details: 'injured_name=SECRET',
    });
    expect(out).not.toContain('SECRET');
  });

  it('maps the review texts of transition_incident on their own (20261209000200)', () => {
    expect(mapDbError({ code: '22023', message: 'the report already has that status' })).toBe(
      'It already has that status. Reload the page.',
    );
    expect(mapDbError({ code: '22023', message: 'a note can have at most 2,000 characters' })).toBe(
      'A note can have at most 2,000 characters.',
    );
    expect(
      mapDbError({
        code: '22023',
        message: 'an accident status change has no note: add a note instead',
      }),
    ).toMatch(/Add a note below/);
    // the older texts keep their own sentences
    expect(mapDbError({ code: '22023', message: 'nothing to change' })).toMatch(/their role/);
    expect(mapDbError({ code: '22023', message: 'the note is too long' })).toMatch(/500/);
  });

  it('maps every Phase 4c refusal to a plain sentence (20261210000100)', () => {
    const texts = [
      'a correction points at an earlier entry of this location',
      'an entry needs a submission id',
      'a count needs a submission id',
      'choose a category',
      'unknown category',
      'this category is archived',
      'a category with that label already exists',
      'at most 50 categories',
      'keep at least one category',
      'an entry needs 1 to 2000 characters',
      'unknown entry at this location',
      'that entry is not a handoff',
      'times are 1 to 24 different times of day',
      'the space of a counting point cannot change',
      'this counting point is archived',
      'a counting point with that label already exists',
      'a location holds at most 100 counting points',
      'unknown counting point at this location',
      'that counting point belongs to another space',
      'a count is a whole number from 0 to 100000',
      'the count time is in the future',
      'the count time is more than 7 days ago',
      'a note can have at most 500 characters',
      'choose starter checklists from the list',
      'daily_log_entries is append-only (update blocked)',
      'form_templates.starter_key cannot be changed',
    ];
    for (const message of texts) {
      const out = mapDbError({ code: '22023', message });
      expect(out, message).not.toBe(GENERIC_ERROR);
      expect(out, message).not.toBe('A value is not in the right format.');
      expect(out, message).not.toBe('One of the values is not allowed.');
    }
    expect(
      mapDbError({ code: '42501', message: 'daily_log_entries is append-only (update blocked)' }),
    ).toMatch(/Add a new one/);
    expect(mapDbError({ code: '23514', message: 'x', details: 'too_many_categories' })).toMatch(
      /50/,
    );
    expect(mapDbError({ code: '23514', message: 'x', details: 'too_many_points' })).toMatch(/100/);
    expect(mapDbError({ code: '22023', message: 'this location is archived' })).toMatch(
      /nothing can be added/,
    );
    expect(mapDbError({ code: '22023', message: 'unknown space at this location' })).toMatch(
      /space/,
    );
  });

  it('still maps the write limit and a refusal to see the row', () => {
    expect(mapDbError({ code: 'PT429', message: 'x' })).toBe(TOO_FAST_ERROR);
    expect(mapDbError({ code: '42501', message: 'not allowed' })).toBe(DENIED_ERROR);
  });
});

describe('Phase 5a messages (facility schedule)', () => {
  it('shows a booking clash as the database wrote it', () => {
    const message = 'Court A is already booked Fri Dec 11, 6:00 PM to 7:00 PM';
    expect(mapDbError({ code: '23P01', message })).toBe(message);
    const buffered =
      'Gym is already booked Fri Dec 11, 6:00 PM to 7:00 PM (held 5:30 PM to 7:30 PM with setup and cleanup)';
    expect(mapDbError({ code: '23P01', message: buffered })).toBe(buffered);
    const restored = 'Court B has bookings at the same time as bookings of the whole space';
    expect(mapDbError({ code: '23P01', message: restored })).toBe(restored);
  });

  it('never shows a raw exclusion constraint message', () => {
    const out = mapDbError({
      code: '23P01',
      message:
        'conflicting key value violates exclusion constraint "booking_space_holds_no_overlap"',
    });
    expect(out).toBe(BOOKING_CLASH_ERROR);
    expect(out).not.toMatch(/constraint|holds/);
    expect(mapDbError({ code: '23P01', message: '' })).toBe(BOOKING_CLASH_ERROR);
    expect(mapDbError({ code: '23P01', message: null })).toBe(BOOKING_CLASH_ERROR);
  });

  it('shows the closed, outside-hours and space-move refusals as written', () => {
    for (const [message, details] of [
      ['Court A is closed at that time', 'closed'],
      ['that time is outside the opening hours of Court A', 'outside_hours'],
      ['a space with future bookings cannot move to or from a parent space', 'space_has_bookings'],
      // Phase 5a review fixes (20261211000200)
      ['Court A is closed during the setup or cleanup time', 'closed'],
      [
        'Court A has future bookings. Cancel or move its future bookings first.',
        'space_has_bookings',
      ],
    ] as const) {
      expect(mapDbError({ code: '23514', message, details })).toBe(message);
    }
  });

  it('maps the booking caps by detail', () => {
    expect(
      mapDbError({
        code: '23514',
        message: 'at most 5 tasks per kind of booking',
        details: 'too_many_booking_tasks',
      }),
    ).toMatch(/5 tasks/);
    expect(
      mapDbError({
        code: '23514',
        message: 'a location holds at most 100 coverage rules',
        details: 'too_many_coverage_rules',
      }),
    ).toMatch(/100 coverage rules/);
  });

  it('gives every other refusal of the migration its own plain sentence', () => {
    const texts = [
      'a booking needs a submission id',
      'a series needs a submission id',
      'a title needs 1 to 200 characters',
      'choose a kind of booking',
      'invalid time',
      'a booking ends after it starts',
      'a booking lasts at most 24 hours',
      'a booking must end in the future',
      'a booking starts at most 2 years ahead',
      'setup and cleanup are 0 to 240 minutes',
      'a contact name has at most 200 characters',
      'a contact note has at most 500 characters',
      'do not enter card or account numbers',
      'this booking is cancelled',
      'this booking is already cancelled',
      'a booking that has ended cannot change',
      'a booking that has ended cannot be cancelled',
      'choose days of the week',
      'choose a start time',
      'a booking lasts 1 to 1440 minutes',
      'invalid date',
      'a series starts today or later',
      'a series ends on or after its first day',
      'a series spans at most 52 weeks',
      'no dates match those days',
      'a series holds at most 400 bookings',
      'choose a date',
      'choose before the start or after the end',
      'the offset is 0 to 1440 minutes',
      'the kind and the task template cannot change',
      'this booking task is archived',
      'unknown task template',
      'that task is already made for this kind of booking',
      'the minimum is 1 to 20 people',
      'choose a space or a kind of space, not both',
      'unknown position',
      'unknown kind of space',
      'this coverage rule is archived',
      'a rule like that already exists',
      'look at most 31 days at a time',
      'invalid window',
      'that submission id was already used',
      'this location is archived',
      'unknown space at this location',
      'the space of this booking is archived: cancel the booking, or restore the space first',
    ];
    for (const message of texts) {
      const out = mapDbError({ code: '22023', message });
      expect(out, message).not.toBe(GENERIC_ERROR);
      expect(out, message).not.toBe('A value is not in the right format.');
    }
    expect(
      mapDbError({
        code: '42501',
        message: 'only a facility schedule admin can book outside opening hours',
      }),
    ).toMatch(/facility schedule admin/);
  });
});

describe('mapDbError: equipment and maintenance (Phase 5b)', () => {
  it('turns every refusal text of the migration into a plain sentence', () => {
    const texts = [
      'a name needs 1 to 200 characters',
      'a tag has at most 50 characters',
      'make, model and serial have at most 100 characters each',
      'invalid install date',
      'an asset with that tag already exists',
      'a location holds at most 5000 assets',
      'this asset is archived or retired',
      'this asset is archived',
      'unknown asset at this location',
      'choose in service, out of service or retired',
      'say why it is out of service (1 to 500 characters)',
      'a reason is only for out of service',
      'describe the problem in 1 to 2000 characters',
      'choose low, normal or urgent',
      'say why (1 to 500 characters)',
      'this request was already handled',
      'a description has at most 2000 characters',
      'choose a priority',
      'that person cannot take work orders at this location',
      'choose open, in progress, on hold or done',
      'this work order is already cancelled',
      'this work order is cancelled',
      'this work order is done',
      'add a note, a status or the parts used',
      'a note has at most 2000 characters',
      'parts used has at most 500 characters',
      'the asset of a plan cannot change',
      'this plan is archived',
      'repeat every 1 to 365',
      'choose days, weeks or months',
      'the next due date is at most a year back and 5 years ahead',
      'a location holds at most 500 maintenance plans',
      'a category with that label already exists',
      'at most 50 categories',
      'keep at least one category',
      'unknown category',
      'this category is archived',
      'a report needs a submission id',
    ];
    for (const message of texts) {
      const out = mapDbError({ code: '22023', message });
      expect(out, message).not.toBe(GENERIC_ERROR);
      expect(out, message).not.toBe('A value is not in the right format.');
    }
  });

  it('keeps the two asset archived texts and the two cancelled texts apart', () => {
    expect(mapDbError({ message: 'this asset is archived or retired' })).toMatch(/retired/);
    expect(mapDbError({ message: 'this asset is archived' })).toMatch(/Restore/);
    expect(mapDbError({ message: 'this work order is already cancelled' })).toMatch(/already/);
    expect(mapDbError({ message: 'this work order is cancelled' })).toMatch(/cannot be changed/);
  });

  it('maps the time clock refusals (Phase 5c) to their own sentences', () => {
    const cases: [string, string, RegExp][] = [
      ['42501', 'you cannot fix your own punches', /your own punches/],
      ['22023', 'a punch needs a submission id', /Reload/],
      ['22023', 'that submission id was already used', /Reload/],
      ['22023', 'you are already clocked in', /already clocked in/],
      ['42501', 'you can only fix the punches of people below you', /below your level/],
      ['22023', 'that person already has a punch at that time', /already has a punch at that time/],
      ['22023', 'you are not clocked in', /not clocked in/],
      ['22023', 'that overlaps another punch', /overlaps another punch/],
      ['22023', 'that is not your shift here', /not yours/],
      ['22023', 'this punch is over 24 hours long; ask a manager to fix it', /Ask a manager/],
      ['22023', 'enter the clock-in time', /clock-in time/],
      ['22023', 'enter the clock-out time', /clock-out time/],
      ['22023', 'a punch cannot be in the future', /future/],
      ['22023', 'a punch is at most a year back', /year back/],
      ['22023', 'clock-out must be after clock-in', /after clock-in/],
      ['22023', 'a punch is at most 24 hours long', /24 hours/],
      ['22023', 'a break is 0 to 480 minutes', /0 to 480/],
      ['22023', 'a break is entered at clock-out', /Leave it at 0/],
      ['22023', 'the break must be shorter than the time worked', /shorter/],
      ['22023', 'the punch already has those times', /already has those times/],
      ['22023', 'that person cannot use the time clock here', /time clock/],
      ['22023', 'choose at most 31 days', /31 days/],
    ];
    for (const [code, message, text] of cases) {
      expect(mapDbError({ code, message }), message).toMatch(text);
    }
  });

  it('maps every readings refusal (Phase 11) to its own sentence', () => {
    const cases: [string, string, string][] = [
      [
        '42501',
        'only the person who took it or a readings admin can correct a reading',
        'Only the person who took it or a manager can correct a reading.',
      ],
      ['22023', 'a reading needs a submission id', 'Reload the page and try again.'],
      ['22023', 'this reading is not in use yet', 'This reading is not in use yet. Ask a manager.'],
      ['22023', 'this reading is archived', 'This reading is archived. Restore it first.'],
      [
        '22023',
        'a reading with that name already exists',
        'A reading with that name already exists here.',
      ],
      [
        '22023',
        'a location has at most 100 readings',
        'This location already has 100 readings. Archive one first.',
      ],
      [
        '22023',
        'the space of a reading cannot change',
        'The space of a reading cannot change. Add a new one.',
      ],
      [
        '22023',
        'say what was done (1 to 500 characters)',
        'Out of range: say what was done (up to 500 characters).',
      ],
      ['22023', 'the reading time is in the future', 'The reading time cannot be in the future.'],
      [
        '22023',
        'the reading time is more than 4 hours ago',
        'The reading time is more than 4 hours ago.',
      ],
      [
        '22023',
        'that is not an earlier reading of this kind',
        'That is not an earlier reading of this kind.',
      ],
      ['22023', 'enter a number', 'Enter a number.'],
      ['22023', 'a unit has at most 20 characters', 'A unit has at most 20 characters.'],
      [
        '22023',
        'a safe value is between -999999 and 999999',
        'A safe value is between -999999 and 999999.',
      ],
      [
        '22023',
        'the lowest safe value is above the highest',
        'The lowest safe value is above the highest.',
      ],
      ['22023', 'decimals are 0 to 3', 'Decimals are 0 to 3.'],
      ['22023', 'the grace time is 5 to 240 minutes', 'The grace time is 5 to 240 minutes.'],
      ['22023', 'choose when readings are due', 'Choose when readings are due.'],
      [
        '22023',
        'a reading with no schedule has no times or days',
        'With no schedule, leave the times and days empty.',
      ],
      ['22023', 'choose 1 to 7 different days', 'Choose 1 to 7 different days.'],
      ['22023', 'fixed times have no repeat', 'Fixed times have no repeat. Leave "Every" empty.'],
      ['22023', 'a repeat has no fixed times', 'A repeat has no fixed times. Leave "Times" empty.'],
      ['22023', 'repeat every 15 to 720 minutes', 'Repeat every 15 minutes to 12 hours.'],
      [
        '22023',
        'the first time must be before the last',
        'The first time must be before the last.',
      ],
      ['22023', 'choose in use or draft', 'Choose in use or draft.'],
      ['22023', 'choose archive or restore', 'Choose archive or restore.'],
      ['22023', 'choose starter readings from the list', 'Choose starter readings from the list.'],
    ];
    for (const [code, message, text] of cases) {
      expect(mapDbError({ code, message }), message).toBe(text);
    }
  });

  it('names the location of your own open punch when you are already clocked in (Phase 5c review)', () => {
    expect(mapDbError({ code: '22023', message: 'you are already clocked in at A1 Arena' })).toBe(
      'You are already clocked in at A1 Arena. Clock out there first.',
    );
    expect(mapDbError({ code: '22023', message: 'you are already clocked in' })).toBe(
      'You are already clocked in. Reload the page.',
    );
  });

  it('reads a punch that raced past the checks as a punch clash, not a booking clash', () => {
    expect(
      mapDbError({
        code: '23P01',
        message: 'conflicting key value violates exclusion constraint "time_punches_no_overlap"',
      }),
    ).toBe('That overlaps another punch of this person.');
    expect(
      mapDbError({
        code: '23505',
        message: 'duplicate key value violates unique constraint "time_punches_one_open_key"',
      }),
    ).toMatch(/already clocked in/);
  });

  it('maps the DETAIL codes of the limits and the assignee check', () => {
    expect(mapDbError({ code: '23514', message: 'x', details: 'too_many_assets' })).toMatch(
      /5,000/,
    );
    expect(mapDbError({ code: '23514', message: 'x', details: 'too_many_plans' })).toMatch(/500/);
    expect(mapDbError({ code: '22023', message: 'x', details: 'invalid_assignee' })).toBe(
      'That person cannot take work orders at this location.',
    );
  });

  it('explains a form refused for its work order settings, and still hides the field number text otherwise', () => {
    expect(
      mapDbError({
        code: '22023',
        message: 'invalid form fields',
        details: 'field 2: only a checklist can open work orders',
      }),
    ).toMatch(/Only a checklist/);
    expect(
      mapDbError({
        code: '22023',
        message: 'invalid form fields',
        details: 'field 2: unknown asset',
      }),
    ).toMatch(/asset/);
    expect(
      mapDbError({
        code: '22023',
        message: 'invalid form fields',
        details: 'field 1: a form for every location cannot name an asset',
      }),
    ).toBe('A form for every location cannot name an asset. Save it again without one.');
    expect(
      mapDbError({ code: '22023', message: 'invalid form fields', details: 'field 2: x' }),
    ).toBe('The form fields are not valid.');
  });
});

describe('retention and legal hold refusals (20261222000100)', () => {
  it('names the kind and the floor of a keep period that is too short', () => {
    expect(mapDbError({ code: '23514', message: 'keep work orders for at least 30 days' })).toBe(
      'Keep work orders for at least 30 days.',
    );
    expect(mapDbError({ code: '23514', message: 'keep incidents for at least 2555 days' })).toBe(
      'Keep incidents for at least 2,555 days.',
    );
  });

  it('maps every refusal text of the retention functions', () => {
    const cases: [string, string, RegExp][] = [
      ['23514', 'this record type has a fixed keep period', /fixed keep period/],
      ['23514', 'this record type is set for the whole organization', /whole organization/],
      ['22023', 'unknown record type', /kind of record/],
      ['22023', 'unknown location', /location/],
      ['P0002', 'record not found', /No record with that id/],
      ['22023', 'a reason of 3 to 1000 characters is required', /3 to 1000/],
      ['22023', 'choose a first and a last day', /first and a last day/],
      ['22023', 'a record hold needs a record type and a record, and no dates', /paste its id/],
      ['22023', 'an organization can have at most 500 active legal holds', /500 active/],
      ['22023', 'this hold was released already', /released already/],
      ['22023', 'this destruction is no longer pending', /no longer waiting/],
      ['22023', 'a second admin must approve', /second admin/],
      ['22023', 'the second approval opens 24 hours after the first', /opens 24 hours/],
      [
        '42501',
        'only an admin who had audit log admin before this deletion was proposed can give the second approval',
        /already had this access/,
      ],
      ['55006', 'this record is under a legal hold', /legal hold/],
      ['55006', 'this report is under a legal hold', /photos cannot be removed/],
      ['55006', 'this work order is under a legal hold', /photos cannot be removed/],
    ];
    for (const [code, message, expected] of cases) {
      expect(mapDbError({ code, message })).toMatch(expected);
    }
    expect(mapDbError({ code: 'PT429', message: 'slow down' })).toBe(TOO_FAST_ERROR);
    expect(mapDbError({ code: '42501', message: 'not allowed' })).toBe(DENIED_ERROR);
  });
});

describe('mapDbError: certification expiry and documents (slices 7b, 7c)', () => {
  it('maps the document and file refusals to plain words', () => {
    const cases: [string, string, string][] = [
      ['22023', 'invalid days', 'Choose 0 to 366 days.'],
      ['22023', 'invalid day', 'Pick a day of the week.'],
      ['22023', 'enter a title (1 to 200 characters)', 'Enter a title (1 to 200 characters).'],
      ['22023', 'choose who can see it', 'Choose who can see it.'],
      ['22023', 'this document is archived', 'This document is archived. Restore it first.'],
      ['22023', 'a file is at most 4 MB', 'A file is at most 4 MB.'],
      [
        '22023',
        'this document has 200 versions already',
        'This document has 200 versions already.',
      ],
      ['22023', 'the file did not arrive', 'The file did not arrive. Try again.'],
      [
        '22023',
        'this upload took too long; add the file again',
        'That took too long. Add the file again.',
      ],
      [
        '22023',
        'this file has changed since it was added',
        'This file has changed since it was added.',
      ],
      [
        '22023',
        'that submission id was already used',
        'That was already sent. Reload the page to see the result.',
      ],
      ['42501', 'not allowed', 'You are not allowed to do that.'],
    ];
    for (const [code, message, text] of cases) {
      expect(mapDbError({ code, message })).toBe(text);
    }
  });
});

describe('Slices 7d and 7e messages (reports, exports, report emails)', () => {
  const cases: [string, string][] = [
    ['a report covers at most 400 days', 'A report covers at most 400 days. Pick a shorter range.'],
    [
      'an export covers at most 366 days',
      'An export covers at most 366 days. Pick a shorter range.',
    ],
    ['the end date is before the start date', 'The end date is before the start date.'],
    ['pick a start and an end date', 'Pick a start and an end date.'],
    ['unknown report', 'That report is not available.'],
    ['unknown file type', 'Pick CSV, Excel or PDF.'],
    ['pick week, month, quarter or year', 'Pick week, month, quarter or year.'],
    [
      'this person cannot see reports at this location',
      'This person cannot see reports at this location.',
    ],
  ];
  it.each(cases)('maps "%s"', (message, text) => {
    expect(mapDbError({ code: '22023', message })).toBe(text);
  });

  it('keeps a write limit as the slow-down text', () => {
    expect(mapDbError({ code: 'PT429', message: 'slow down' })).toBe(TOO_FAST_ERROR);
  });
});

describe('mapDbError: outside schedule imports', () => {
  it('shows a write on an imported booking as the database wrote it, whatever the code text', () => {
    expect(
      mapDbError({
        code: '42501',
        message: 'This booking comes from an outside schedule. Change it there.',
        details: 'imported_booking',
      }),
    ).toBe('This booking comes from an outside schedule. Change it there.');
    expect(mapDbError({ code: '42501', message: 'x', details: 'imported_booking' })).toBe(
      'This booking comes from an outside schedule. Change it there.',
    );
  });

  it('shows a native booking on an imported space with the space and the source named', () => {
    expect(
      mapDbError({
        code: '42501',
        message: 'Main Rink gets its schedule from Town calendar. Book it there.',
        details: 'imported_space',
      }),
    ).toBe('Main Rink gets its schedule from Town calendar. Book it there.');
    // A blank or very long message never becomes the answer.
    expect(mapDbError({ code: '42501', message: '', details: 'imported_space' })).toBe(
      'This booking comes from an outside schedule. Change it there.',
    );
    expect(mapDbError({ code: '42501', message: 'x'.repeat(301), details: 'imported_space' })).toBe(
      'This booking comes from an outside schedule. Change it there.',
    );
  });

  it('an ordinary 42501 is still a plain refusal', () => {
    expect(mapDbError({ code: '42501', message: 'not allowed' })).toBe(DENIED_ERROR);
    expect(mapDbError({ code: '42501', message: 'x', details: 'something_else' })).toBe(
      DENIED_ERROR,
    );
  });

  it('shows the native-bookings-on-space refusal as written and the limits as sentences', () => {
    expect(
      mapDbError({
        code: '23514',
        message: 'Main Rink has 3 bookings made here. Cancel or move them first.',
        details: 'native_bookings_on_space',
      }),
    ).toBe('Main Rink has 3 bookings made here. Cancel or move them first.');
    expect(mapDbError({ code: '23514', message: 'x', details: 'too_many_import_sources' })).toBe(
      'This location already has 10 schedule sources. Archive one first.',
    );
    expect(mapDbError({ code: '23514', message: 'x', details: 'too_many_import_rules' })).toMatch(
      /200 rules/,
    );
  });

  it('answers the per-person write limit with the too-fast sentence', () => {
    expect(mapDbError({ code: 'PT429', message: 'too many' })).toBe(TOO_FAST_ERROR);
  });

  it('turns every plain 22023 text of the import functions into a sentence', () => {
    const texts: [string, RegExp][] = [
      ['ACTIVE Net is not available yet', /ACTIVE Net is not available/],
      ['choose where the schedule comes from', /feed link, a file or DaySmart/],
      ['look back 0 to 31 days', /0 to 31/],
      ['look ahead 1 to 400 days', /1 to 400/],
      ['a DaySmart company is only for DaySmart sources', /only for DaySmart/],
      ['a DaySmart company has at most 100 characters', /100 characters/],
      ['this source is archived', /archived/],
      ['the kind of source cannot change', /cannot change/],
      ['a source with that name already exists here', /already exists/],
      ['a file source has no link or key', /file source/],
      ['a calendar feed takes a link only', /link only/],
      ['DaySmart takes a key and a secret, not a link', /key and a secret/],
      ['enter the DaySmart key and secret', /DaySmart key and secret/],
      ['add the calendar link', /feed link/],
      ['the link is at most 2,000 characters', /too long/],
      ['the link cannot contain spaces', /spaces/],
      ['the link must start with https://', /https:\/\//],
      ['the link has no address', /no address/],
      ['the link cannot hold a user name or password', /user name/],
      ['choose is, starts with or contains', /starts with/],
      ['a pattern needs 1 to 200 characters', /1 to 200/],
      ['the priority is 0 to 1000', /0 to 1000/],
      ['choose how many bookings may be removed (1 to 5,000)', /5,000/],
      ['this source reads a link, not a file', /link, not a file/],
      ['upload a file for this source', /Upload a file/],
      ['choose active, paused or archived', /paused/],
      ['unknown space at this location', /not at this location/],
      ['a rule like that already exists', /already exists/],
    ];
    for (const [message, expected] of texts) {
      const mapped = mapDbError({ code: '22023', message });
      expect(mapped, message).toMatch(expected);
      expect(mapped, message).not.toBe('A value is not in the right format.');
    }
  });

  it('never repeats a link a person typed', () => {
    const link = 'https://calendar.example.com/private/abcdef/basic.ics';
    expect(mapDbError({ code: '22023', message: `bad ${link}` })).not.toContain('example.com');
  });
});

describe('mapDbError: billing refusals (20261223000100)', () => {
  const refuse = (message: string, details?: string, code = '22023') =>
    mapDbError({ code, message, details: details ?? null });
  it('shows the plain sentences as written', () => {
    expect(refuse('that is more than the balance of $50.00', 'overpayment')).toBe(
      'That is more than the balance of $50.00.',
    );
    expect(refuse('this booking is on invoice INV-2027-0004', 'on_invoice')).toBe(
      'This booking is on invoice INV-2027-0004.',
    );
    expect(refuse('a reversal needs a reason of 1 to 500 characters')).toBe(
      'A reversal needs a reason of 1 to 500 characters.',
    );
    expect(
      refuse(
        'another active rate card already covers that space and kind on those dates',
        'rate_card_tie',
      ),
    ).toMatch(/^Another active rate card/);
  });
  it('keeps the limits and the retry cap plain', () => {
    expect(refuse('at most 500 lines on an invoice', 'too_many_lines', '23514')).toBe(
      'That is over the limit. Remove something and try again.',
    );
    expect(refuse('too fast', undefined, 'PT429')).toMatch(/too fast/);
  });
  it('does not show a raw constraint message', () => {
    expect(refuse('violates check constraint "x"')).toBe('A value is not in the right format.');
  });
});

describe('billing review fixes (20261223000100)', () => {
  it('L6: a billing write without a staff profile says so', () => {
    expect(
      mapDbError({
        code: '42501',
        message: 'Billing changes need a staff profile in this organization',
        details: 'no_person',
      }),
    ).toBe('Billing changes need a staff profile in this organization.');
    expect(mapDbError({ code: '42501', message: 'not allowed' })).toBe(DENIED_ERROR);
  });
});

describe('slice 5e: timesheets, kiosk and the location check', () => {
  it('maps the approve and reopen refusals, and the 42501 ones beat the plain "not allowed"', () => {
    expect(mapDbError({ code: '42501', message: 'you cannot approve your own hours' })).toMatch(
      /own hours/,
    );
    expect(
      mapDbError({ code: '42501', message: 'you can only approve the hours of people below you' }),
    ).toMatch(/below your level/);
    expect(
      mapDbError({ code: '22023', message: 'this timesheet is approved; reopen it first' }),
    ).toMatch(/Reopen it first/);
    expect(mapDbError({ code: '22023', message: 'this pay period has not ended' })).toMatch(
      /not ended/,
    );
    expect(mapDbError({ code: '22023', message: 'clock out the open punch first' })).toMatch(
      /still clocked in/,
    );
    expect(mapDbError({ code: '22023', message: 'that is not the start of a pay period' })).toMatch(
      /start of a pay period/,
    );
  });

  it('maps the location check and the kiosk-only refusals', () => {
    expect(mapDbError({ code: '22023', message: 'clock in at the kiosk here' })).toMatch(/kiosk/);
    expect(mapDbError({ code: '22023', message: 'turn on location to clock in here' })).toMatch(
      /Turn on location/,
    );
    expect(mapDbError({ code: '22023', message: 'you need to be at Main Rink to clock in' })).toBe(
      'You need to be at Main Rink to clock in.',
    );
    expect(
      mapDbError({ code: '22023', message: 'you are clocked in at North Arena; clock out there' }),
    ).toBe('You are clocked in at North Arena. Clock out there.');
    expect(mapDbError({ code: '42501', message: 'this kiosk is not set up' })).toMatch(
      /not set up/,
    );
  });

  it('maps the settings and PIN refusals to plain words', () => {
    for (const message of [
      'choose a pay period',
      'choose the first day of a pay period',
      'choose a week start',
      'overtime is 1 to 168 hours a week, or none',
      "set the location's map point first",
      'the circle is 25 to 5000 metres',
      'a PIN is 4 to 8 digits',
      'choose a harder PIN',
    ]) {
      const text = mapDbError({ code: '22023', message });
      expect(text).not.toBe('A value is not in the right format.');
      expect(text).not.toBe(GENERIC_ERROR);
    }
  });
});

describe('mapDbError: booking requests and the waitlist (20261225000200)', () => {
  it('maps every refusal to plain words', () => {
    expect(mapDbError({ code: '22023', message: 'this request is no longer waiting' })).toBe(
      'This request is no longer waiting.',
    );
    expect(mapDbError({ code: '22023', message: 'a reason needs 1 to 500 characters' })).toBe(
      'Give a reason of 1 to 500 characters.',
    );
    expect(
      mapDbError({ code: '22023', message: 'that space is free then: book it or ask for it' }),
    ).toBe('That space is free then. Ask for it instead.');
    expect(
      mapDbError({ code: '22023', message: 'you are already on the waitlist for that time' }),
    ).toBe('You are already waiting for that time.');
    expect(mapDbError({ code: '22023', message: 'a window must end in the future' })).toBe(
      'That time has passed.',
    );
  });

  it('reads the caps from DETAIL', () => {
    expect(
      mapDbError({
        code: '23514',
        message: 'you have 20 requests waiting already',
        details: 'too_many_requests',
      }),
    ).toMatch(/20 requests waiting/);
    expect(mapDbError({ code: '23514', message: 'x', details: 'too_many_waitlists' })).toMatch(
      /20 waitlists/,
    );
    expect(mapDbError({ code: '23514', message: 'x', details: 'waitlist_full' })).toBe(
      'The waitlist for that time is full.',
    );
  });

  it('shows an imported space or booking as the database wrote it, and keeps every other 42501 plain "not allowed"', () => {
    expect(
      mapDbError({
        code: '42501',
        message: 'This space gets its schedule from another system. Ask the office.',
        details: 'imported_space',
      }),
    ).toBe('This space gets its schedule from another system. Ask the office.');
    expect(mapDbError({ code: '42501', message: 'anything', details: 'imported_booking' })).toMatch(
      /outside schedule/,
    );
    expect(mapDbError({ code: '42501', message: 'not allowed' })).toBe(
      'You are not allowed to do that.',
    );
  });

  it('shows a clash on approval as the database wrote it (space and time, no title)', () => {
    expect(
      mapDbError({
        code: '23P01',
        message: 'Gym is already booked Mon Dec 14, 6:00 PM to 7:00 PM',
      }),
    ).toBe('Gym is already booked Mon Dec 14, 6:00 PM to 7:00 PM');
  });
});

describe('mapDbError: Phase 15 (lost and found, checkout, reminders, quick setup)', () => {
  it('has a plain sentence for every refusal those migrations can raise', () => {
    const dir = 'supabase/migrations';
    const files = readdirSync(dir).filter((f) =>
      /^202612270004|^202612270005|^202612270006/.test(f),
    );
    expect(files).toHaveLength(3);
    const messages = files.flatMap((f) =>
      [...readFileSync(`${dir}/${f}`, 'utf8').matchAll(/raise exception '((?:[^']|'')*)'/g)].map(
        (m) => (m[1] as string).replaceAll("''", "'"),
      ),
    );
    expect(messages.length).toBeGreaterThan(40);
    // Only the job calls the functions that raise the first one; the last is a 42501.
    const skip = new Set(['invalid limit', '% has at most % characters', 'not allowed']);
    const vague = messages.filter(
      (message) =>
        !skip.has(message) &&
        mapDbError({ code: '22023', message }) === 'A value is not in the right format.',
    );
    expect(vague).toEqual([]);
    expect(mapDbError({ code: '22023', message: 'the place has at most 200 characters' })).toBe(
      'Use at most 200 characters.',
    );
  });
});
