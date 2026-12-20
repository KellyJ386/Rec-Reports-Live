// Shared types and limits for outside schedule imports (lane 10). Pure: no network, no database.
//
// The pipeline is: read (ics / csv / daysmart) -> map (place and kind rules) -> apply (one
// database function, `apply_import_run`). The readers and mapping are pure; the database and
// the network reach this code only through the ports at the bottom of this file, which
// `sync-core.ts` calls. The matching SQL functions are documented in
// docs/plans/schedule-imports.md ("Design"); `sync.ts` (later) wires the ports to them.

/** Booking kinds the database knows (bookings.kind). */
export const BOOKING_KINDS = [
  'practice',
  'game',
  'rental',
  'program',
  'event',
  'maintenance',
  'other',
] as const;
export type BookingKind = (typeof BOOKING_KINDS)[number];

export const PROVIDERS = ['ical_feed', 'file', 'daysmart'] as const;
export type Provider = (typeof PROVIDERS)[number];

export const MATCH_TYPES = ['exact', 'prefix', 'contains'] as const;
export type MatchType = (typeof MATCH_TYPES)[number];

export const SOURCE_STATUSES = ['active', 'paused', 'archived'] as const;
export type SourceStatus = (typeof SOURCE_STATUSES)[number];

export type SyncTrigger = 'cron' | 'manual' | 'file';

/** Hard limits. The database applies the same numbers; keep them in one place. */
export const IMPORT_LIMITS = {
  /** Wall-clock budget for one fetch, redirects included. */
  timeoutMs: 10_000,
  maxBytes: 5 * 1024 * 1024,
  maxRedirects: 3,
  /** Events returned from one read. Past this the read is `complete: false`. */
  maxEvents: 5_000,
  /** CSV data rows read from one file. Past this the read is `complete: false`. */
  maxCsvRows: 5_000,
  /** RRULE iterations per recurring event (counted from DTSTART, so ancient feeds are bounded). */
  maxIterationsPerEvent: 50_000,
  maxTotalIterations: 500_000,
  maxUidChars: 500,
  maxTitleChars: 200,
  maxPlaceChars: 200,
  /** VEVENT components read per feed; the rest are ignored and the read is incomplete. */
  maxVevents: 20_000,
  /** EXDATE + RDATE values read per event; past this the event is "too complex". */
  maxDateExceptionsPerEvent: 2_000,
  /** Unreadable ids reported per read; one more makes the read incomplete. */
  maxUnreadableUids: 500,
  /** An event longer than this is skipped (`too_long`). */
  maxEventMs: 24 * 60 * 60 * 1000,
  /** Wall-clock budget for one parse. */
  maxParseMs: 20_000,
  maxWarnings: 20,
  maxWarningChars: 200,
  maxErrorChars: 300,
  maxUnmatchedPlaces: 50,
  skippedSample: 200,
  previewEvents: 20,
} as const;

/** Title used when the other system gives none. */
export const DEFAULT_TITLE = 'Imported booking';

/**
 * A fixed `occurrenceStart` for sources whose events keep one id when moved (DaySmart, CSV rows
 * with an id): a moved event then updates its booking instead of cancelling one and adding
 * another. Removal is by booking start, so the anchor is never used as a time.
 */
export const STABLE_OCCURRENCE_ANCHOR = '2000-01-01T00:00:00.000Z';

/** One concrete occurrence from the other system, ready to map into a booking. */
export type NormalizedEvent = {
  /** The other system's id (iCal UID, DaySmart id, CSV id or hash). 1-500 characters. */
  uid: string;
  /**
   * ISO UTC instant of the occurrence as the source first stated it (the RECURRENCE-ID of an
   * overridden occurrence, else the start). With `uid` it is the booking's import key.
   */
  occurrenceStart: string;
  /** ISO UTC. */
  start: string;
  /** ISO UTC; after `start`, at most 24 hours later. */
  end: string;
  /** 1-200 characters; "Imported booking" when the source had none. */
  title: string;
  /** The other system's place name (iCal LOCATION, DaySmart resource, CSV location). 0-200. */
  place: string;
  allDay: boolean;
};

export type SkipReason =
  | 'cancelled'
  | 'missing_uid'
  | 'missing_start'
  | 'invalid_time'
  | 'non_positive_duration'
  | 'too_long'
  | 'too_complex'
  | 'duplicate'
  | 'bad_row';

export type SkippedEvent = {
  uid: string | null;
  reason: SkipReason;
  /** CSV line number (1 = the header row), for a bad row. */
  line?: number;
  title?: string;
};

export type ReadResult = {
  events: NormalizedEvent[];
  /** First 200 skipped items, for the admin screen. */
  skipped: SkippedEvent[];
  skippedCounts: Partial<Record<SkipReason, number>>;
  /** Plain notes, never a URL or a key (an unknown TZID fell back to the location's zone...). */
  warnings: string[];
  /**
   * False when the read was cut short (event cap, iteration cap, time budget, too many unreadable
   * ids, too many rows). A sync that sees `complete: false` must not remove bookings it did not see.
   */
  complete: boolean;
  /** Items found in the source before expansion and filtering (VEVENTs, CSV rows, DaySmart events). */
  itemCount: number;
  /**
   * Ids PRESENT in the source but unreadable (a bad start, a value the parser throws on). They
   * were not emitted but were not removed from the source either: the sync must not cancel their
   * bookings. At most 500; one more makes the read incomplete.
   */
  unreadableUids: string[];
};

export type ReadWindow = {
  /** The location's IANA zone: used for floating times, all-day events and local CSV times. */
  timeZone: string;
  windowStart: Date;
  windowEnd: Date;
};

export type ImportErrorCode =
  // fetching (from FetchError)
  | 'invalid_url'
  | 'blocked_address'
  | 'dns_failed'
  | 'too_many_redirects'
  | 'redirect_invalid'
  | 'http_status'
  | 'unsupported_encoding'
  | 'too_large'
  | 'timeout'
  | 'network'
  // reading
  | 'not_calendar'
  | 'malformed'
  | 'invalid_timezone'
  | 'bad_file'
  | 'auth_failed'
  // sync set-up
  | 'no_secret'
  | 'no_file'
  | 'unexpected';

/** An error whose own `code` picks the wording (logic.ts); its `message` is never shown as is. */
export class ImportReadError extends Error {
  readonly code: ImportErrorCode;
  constructor(code: ImportErrorCode, message: string) {
    super(message);
    this.name = 'ImportReadError';
    this.code = code;
  }
}

// ---- Rules and mapping ----------------------------------------------------------------------

export type PlaceRule = {
  id: string;
  matchType: MatchType;
  pattern: string;
  spaceId: string;
  /** 0-1000. Higher wins. */
  priority: number;
};

export type KindRule = {
  id: string;
  matchType: MatchType;
  pattern: string;
  kind: BookingKind;
  priority: number;
};

/** One event as `apply_import_run(p_events jsonb)` reads it. Snake_case on purpose. */
export type MappedEvent = {
  uid: string;
  occurrence_start: string;
  start_at: string;
  end_at: string;
  title: string;
  place: string;
  space_id: string;
  kind: BookingKind;
};

export type UnmatchedPlace = { name: string; count: number };

export type MapResult = {
  mapped: MappedEvent[];
  /** Place names no rule matched (and no default space), most frequent first, at most 50. */
  unmatchedPlaces: UnmatchedPlace[];
  /** Events left out because their place matched nothing. */
  skipped: number;
};

/** The injected http of the DaySmart reader (readers/daysmart-core.ts). */
export type DaySmartHttpRequest = {
  method: 'GET' | 'POST';
  url: string;
  headers: Record<string, string>;
  body?: string;
  signal: AbortSignal;
};
export type DaySmartHttpResponse = {
  status: number;
  headers: { get(name: string): string | null };
  text(): Promise<string>;
};
export type DaySmartHttp = (req: DaySmartHttpRequest) => Promise<DaySmartHttpResponse>;

// ---- Ports (the shapes the SQL functions and the network must fit) ---------------------------

/** What `start_import_run` returns as `config` (camelCase here; the wiring converts from jsonb). */
export type RunConfig = {
  provider: Provider;
  /** The location's IANA time zone. */
  timeZone: string;
  windowPastDays: number;
  windowFutureDays: number;
  defaultSpaceId: string | null;
  defaultKind: BookingKind;
  /** DaySmart only. */
  daysmartCompany: string | null;
  placeRules: PlaceRule[];
  kindRules: KindRule[];
};

export type StartResult =
  | { status: 'started'; runId: string; config: RunConfig }
  | { status: 'locked' | 'inactive' | 'not_found' | 'no_secret'; retryAfterSeconds?: number }
  | { status: 'rate_limited'; retryAfterSeconds?: number };

/** `import_run_secret(p_run_id)`: a feed URL, or a DaySmart key pair. Never logged or returned. */
/** `stopped`: the run was already failed by the database (source paused or archived, module off). */
export type RunSecret =
  | { feedUrl: string }
  | { apiKey: string; apiSecret: string }
  | { stopped: true };

/** The arguments of `apply_import_run` (snake_case there; the wiring converts). */
export type ApplyArgs = {
  /** `p_events`. At most 5,000. */
  events: MappedEvent[];
  /** `p_window_start`, `p_window_end`. */
  windowStart: Date;
  windowEnd: Date;
  /** `p_complete`: only a complete read may cancel bookings. */
  complete: boolean;
  /** `p_unreadable_uids`. */
  unreadableUids: string[];
  /** `p_skipped`. */
  skipped: number;
  /** `p_unmatched_places`: at most 50. */
  unmatchedPlaces: UnmatchedPlace[];
  /** `p_warnings`: at most 20, each at most 200 characters. */
  warnings: string[];
};

export type ApplyCounts = {
  eventsSeen: number;
  inserted: number;
  updated: number;
  removed: number;
  skipped: number;
  clashes: number;
};

/** The database refused and wrote nothing (the run is already marked `refused` there). */
export type ApplyRefusal = {
  refused: 'empty_feed' | 'mass_removal';
  /** For `mass_removal`: bookings the sync would cancel, and the source's upcoming bookings. */
  wouldRemove?: number;
  upcoming?: number;
};

export type ApplyResult = ApplyCounts | ApplyRefusal;

export function isRefusal(r: ApplyResult): r is ApplyRefusal {
  return 'refused' in r;
}

/** The network and database, injected. */
export type SyncPorts = {
  /** `start_import_run(p_source_id, p_trigger)`: takes the source lock. */
  start(sourceId: string, trigger: SyncTrigger): Promise<StartResult>;
  /** `import_run_secret(p_run_id)`. */
  secret(runId: string): Promise<RunSecret>;
  /** `apply_import_run(...)`. Throws only on an unexpected database failure. */
  apply(runId: string, args: ApplyArgs): Promise<ApplyResult>;
  /** `fail_import_run(p_run_id, p_error)`. */
  fail(runId: string, message: string): Promise<void>;
  /** The guarded fetch (src/lib/net): the feed text. Throws FetchError. */
  fetchFeed(url: string): Promise<string>;
  /** The injected http for DaySmart (fixed host). */
  daysmartHttp: DaySmartHttp;
  now(): Date;
  /** Server-log hook for failures whose detail must not reach the database. */
  logError?(e: unknown): void;
};
