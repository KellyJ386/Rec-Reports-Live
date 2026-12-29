// The starting points of quick setup: what each kind of building usually has. Pure data and pure
// helpers. The admin sees the whole list, unticks what does not fit and changes the names, so
// nothing here is applied unseen.
import type { StarterKey as ChecklistKey } from '@/domains/forms';
import type { StarterKey as ReadingKey } from '@/domains/readings';
import type { SetupPlan, SpaceKind } from './schemas';

export const SPACE_KIND_LABELS: Record<SpaceKind, string> = {
  pool: 'Pool',
  gym: 'Gym',
  court: 'Court',
  studio: 'Studio',
  rink: 'Rink',
  field: 'Field',
  room: 'Room',
  other: 'Other',
};

type Space = { kind: SpaceKind; name: string; count: boolean };
export type Preset = {
  label: string;
  about: string;
  spaces: readonly Space[];
  jobTitles: readonly string[];
  checklists: readonly ChecklistKey[];
  readings: readonly ReadingKey[];
};

const POOL_READINGS: readonly ReadingKey[] = [
  'pool_free_chlorine',
  'pool_combined_chlorine',
  'pool_ph',
  'pool_total_alkalinity',
  'pool_water_temperature',
];
const EVERY_BUILDING: readonly ChecklistKey[] = [
  'front_desk_open',
  'front_desk_close',
  'restroom_check',
  'aed_first_aid_check',
  'fire_safety_walk',
  'building_close',
];

export const PRESET_KEYS = [
  'recreation_center',
  'aquatic_center',
  'fitness_center',
  'ice_rink',
  'sports_fields',
  'community_center',
] as const;
export type PresetKey = (typeof PRESET_KEYS)[number];

export const PRESETS: Record<PresetKey, Preset> = {
  recreation_center: {
    label: 'Recreation center',
    about: 'Pool, gym, fitness floor and rooms under one roof.',
    spaces: [
      { kind: 'pool', name: 'Main pool', count: true },
      { kind: 'gym', name: 'Gym', count: true },
      { kind: 'other', name: 'Fitness floor', count: true },
      { kind: 'studio', name: 'Studio', count: true },
      { kind: 'room', name: 'Meeting room', count: false },
      { kind: 'room', name: 'Locker rooms', count: false },
      { kind: 'other', name: 'Front desk', count: false },
    ],
    jobTitles: [
      'Building supervisor',
      'Front desk attendant',
      'Lifeguard',
      'Fitness attendant',
      'Maintenance worker',
    ],
    checklists: [
      ...EVERY_BUILDING,
      'pool_opening',
      'pool_closing',
      'gym_opening',
      'gym_closing',
      'weight_room_check',
      'studio_check',
      'locker_room_check',
      'room_turnover',
    ],
    readings: POOL_READINGS,
  },
  aquatic_center: {
    label: 'Aquatic center',
    about: 'One or more pools, with a deck and locker rooms.',
    spaces: [
      { kind: 'pool', name: 'Lap pool', count: true },
      { kind: 'pool', name: 'Leisure pool', count: true },
      { kind: 'room', name: 'Locker rooms', count: false },
      { kind: 'other', name: 'Front desk', count: false },
    ],
    jobTitles: [
      'Aquatics supervisor',
      'Lifeguard',
      'Swim instructor',
      'Front desk attendant',
      'Maintenance worker',
    ],
    checklists: [...EVERY_BUILDING, 'pool_opening', 'pool_closing', 'locker_room_check'],
    readings: POOL_READINGS,
  },
  fitness_center: {
    label: 'Gym or fitness center',
    about: 'Weights, machines and classes.',
    spaces: [
      { kind: 'other', name: 'Fitness floor', count: true },
      { kind: 'gym', name: 'Weight room', count: true },
      { kind: 'studio', name: 'Studio', count: true },
      { kind: 'room', name: 'Locker rooms', count: false },
      { kind: 'other', name: 'Front desk', count: false },
    ],
    jobTitles: [
      'Fitness supervisor',
      'Fitness attendant',
      'Group fitness instructor',
      'Front desk attendant',
      'Maintenance worker',
    ],
    checklists: [
      ...EVERY_BUILDING,
      'fitness_floor_walk',
      'weight_room_check',
      'studio_check',
      'locker_room_check',
    ],
    readings: [],
  },
  ice_rink: {
    label: 'Ice rink',
    about: 'Ice, locker rooms and a lobby. Ice depth and refrigeration logs are not included yet.',
    spaces: [
      { kind: 'rink', name: 'Main rink', count: true },
      { kind: 'room', name: 'Locker rooms', count: false },
      { kind: 'room', name: 'Party room', count: false },
      { kind: 'other', name: 'Skate rental', count: false },
      { kind: 'other', name: 'Front desk', count: false },
    ],
    jobTitles: [
      'Rink supervisor',
      'Ice resurfacer operator',
      'Skate guard',
      'Front desk attendant',
      'Maintenance worker',
    ],
    checklists: [...EVERY_BUILDING, 'locker_room_check', 'room_turnover'],
    readings: [],
  },
  sports_fields: {
    label: 'Sports fields or park',
    about: 'Outdoor fields, courts and playgrounds.',
    spaces: [
      { kind: 'field', name: 'Field 1', count: false },
      { kind: 'field', name: 'Field 2', count: false },
      { kind: 'court', name: 'Outdoor court', count: false },
      { kind: 'other', name: 'Playground', count: false },
    ],
    jobTitles: ['Park supervisor', 'Field attendant', 'Official', 'Maintenance worker'],
    checklists: [
      'field_inspection',
      'playground_inspection',
      'court_changeover',
      'restroom_check',
      'aed_first_aid_check',
    ],
    readings: [],
  },
  community_center: {
    label: 'Community center',
    about: 'Rooms, a gym and a kitchen for programs and rentals.',
    spaces: [
      { kind: 'gym', name: 'Gym', count: true },
      { kind: 'room', name: 'Activity room 1', count: false },
      { kind: 'room', name: 'Activity room 2', count: false },
      { kind: 'room', name: 'Kitchen', count: false },
      { kind: 'other', name: 'Front desk', count: false },
    ],
    jobTitles: [
      'Building supervisor',
      'Front desk attendant',
      'Program leader',
      'Maintenance worker',
    ],
    checklists: [...EVERY_BUILDING, 'gym_opening', 'gym_closing', 'room_turnover'],
    readings: ['food_cooler', 'food_freezer', 'food_hot_holding'],
  },
};

export function presetFor(key: string | undefined): PresetKey | null {
  return (PRESET_KEYS as readonly string[]).includes(key ?? '') ? (key as PresetKey) : null;
}

/** One name per line: blank lines out, repeats (whatever the capitals) once. */
export function parseLines(text: string): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    const key = line.toLowerCase();
    if (line === '' || seen.has(key)) continue;
    seen.add(key);
    out.push(line);
  }
  return out;
}

/** Rows on the form: the suggested spaces, then a few empty ones to add to. */
export const EXTRA_SPACE_ROWS = 4;
export const MAX_SPACE_ROWS = 30;

export type FormReader = {
  get(name: string): string;
  all(name: string): string[];
};

/** The plan a posted quick setup form asks for (still to be checked by quickSetupSchema). */
export function planFromForm(form: FormReader): SetupPlan {
  const rows = Math.min(MAX_SPACE_ROWS, Math.max(0, Number(form.get('space_rows')) || 0));
  const spaces: Space[] = [];
  for (let i = 0; i < rows; i += 1) {
    const name = form.get(`space_name_${i}`).trim();
    if (form.get(`space_on_${i}`) !== 'yes' || name === '') continue;
    spaces.push({
      kind: form.get(`space_kind_${i}`) as SpaceKind,
      name,
      count: form.get(`space_count_${i}`) === 'yes',
    });
  }
  const titles = parseLines(form.get('job_titles'));
  const shown = form.all('module_shown');
  const kept = new Set(form.all('module_on'));
  return {
    spaces,
    job_titles: titles,
    positions: form.get('positions') === 'yes' ? titles : [],
    checklists: form.all('checklists') as ChecklistKey[],
    readings: form.all('readings') as ReadingKey[],
    modules_off: shown.filter((key) => !kept.has(key)),
  };
}

export function isEmptyPlan(plan: SetupPlan): boolean {
  return Object.values(plan).every((list) => list.length === 0);
}

const ITEM_WORDS: Record<string, readonly [string, string]> = {
  spaces: ['space', 'spaces'],
  headcount_points: ['counting point', 'counting points'],
  job_titles: ['job title', 'job titles'],
  positions: ['position', 'positions'],
  checklists: ['checklist draft', 'checklist drafts'],
  readings: ['reading', 'readings'],
  modules_off: ['module turned off', 'modules turned off'],
};

/** "Added 7 spaces, 5 job titles. 2 were already there." */
export function resultText(rows: readonly { item: string; added: number; kept: number }[]): string {
  const parts = rows
    .filter((r) => r.added > 0)
    .map((r) => {
      const words = ITEM_WORDS[r.item] ?? [r.item, r.item];
      return `${r.added} ${r.added === 1 ? words[0] : words[1]}`;
    });
  const kept = rows.reduce((n, r) => n + r.kept, 0);
  const already =
    kept === 0 ? '' : kept === 1 ? ' 1 was already there.' : ` ${kept} were already there.`;
  return parts.length === 0
    ? `Nothing new to add.${already}`
    : `Done: ${parts.join(', ')}.${already}`;
}

type ResultCount = { item: string; added: number; kept: number };

/** The counts for the address of the next page ("spaces.2.1-readings.0.5"): numbers only. */
export function resultParam(rows: readonly ResultCount[]): string {
  return rows.map((r) => `${r.item}.${r.added}.${r.kept}`).join('-');
}

/** The counts back from the address; null when it is anything else. */
export function parseResultParam(text: string | undefined): ResultCount[] | null {
  if (!text || text.length > 300) return null;
  const rows: ResultCount[] = [];
  for (const part of text.split('-')) {
    const m = /^([a-z_]+)\.(\d{1,3})\.(\d{1,3})$/.exec(part);
    if (!m || !Object.hasOwn(ITEM_WORDS, m[1] as string)) return null;
    rows.push({ item: m[1] as string, added: Number(m[2]), kept: Number(m[3]) });
  }
  return rows;
}
