// CSV file -> normalised events. RFC 4180: quoted fields, "" for a quote inside quotes, CRLF, LF
// or CR line ends, a leading BOM, line breaks inside quotes.
//
// Columns (header names are case-insensitive; the first of a repeated name wins):
//   id        optional. The other system's id. Without it the key is a hash of title, start, place.
//   title     also "name" or "event". Optional; empty becomes "Imported booking".
//   start     required.
//   end       required.
//   location  also "place", "facility" or "resource". Optional.
// start and end: ISO 8601 with an offset ("2027-03-05T18:00:00-05:00", "...Z"), or local to the
// location's time zone: "YYYY-MM-DD HH:mm" (also with a T or seconds) or "MM/DD/YYYY h:mm AM".
import { createHash } from 'node:crypto';

import {
  DEFAULT_TITLE,
  IMPORT_LIMITS,
  ImportReadError,
  STABLE_OCCURRENCE_ANCHOR,
  type NormalizedEvent,
  type ReadResult,
  type ReadWindow,
  type SkipReason,
  type SkippedEvent,
} from '../types';
import { cleanText } from './text';
import { isValidTimeZone, wallToUtcMs } from './zones';

export type CsvOptions = ReadWindow & {
  /** Defaults to IMPORT_LIMITS.maxCsvRows. */
  maxRows?: number;
};

export type CsvRecord = { fields: string[]; line: number };

/** RFC 4180 into records. Throws ImportReadError('malformed') for a quote that never closes. */
export function parseCsvRecords(input: string): CsvRecord[] {
  const text = input.charCodeAt(0) === 0xfeff ? input.slice(1) : input;
  const records: CsvRecord[] = [];
  let fields: string[] = [];
  let field = '';
  let inQuotes = false;
  let quotedField = false;
  let line = 1;
  let recordLine = 1;
  let pending = false; // any character seen in the current record

  const endField = () => {
    fields.push(field);
    field = '';
    quotedField = false;
  };
  const endRecord = () => {
    endField();
    records.push({ fields, line: recordLine });
    fields = [];
    pending = false;
  };

  for (let i = 0; i < text.length; i++) {
    const c = text[i]!;
    if (inQuotes) {
      if (c === '"') {
        if (text[i + 1] === '"') {
          field += '"';
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        if (c === '\n') line++;
        field += c;
      }
      continue;
    }
    if (!pending) {
      pending = true;
      recordLine = line;
    }
    if (c === '"' && field === '' && !quotedField) {
      inQuotes = true;
      quotedField = true;
    } else if (c === ',') {
      endField();
    } else if (c === '\r' || c === '\n') {
      if (c === '\r' && text[i + 1] === '\n') i++;
      line++;
      endRecord();
    } else {
      field += c;
    }
  }
  if (inQuotes) {
    throw new ImportReadError('malformed', 'A quote in the file is never closed.');
  }
  if (pending) endRecord();
  return records;
}

const TITLE_NAMES = ['title', 'name', 'event'];
const PLACE_NAMES = ['location', 'place', 'facility', 'resource'];

type Columns = { id: number; title: number; start: number; end: number; place: number };

function findColumn(header: string[], names: string[]): number {
  for (const n of names) {
    const i = header.indexOf(n);
    if (i >= 0) return i;
  }
  return -1;
}

function validDate(y: number, mo: number, d: number): boolean {
  const p = new Date(Date.UTC(y, mo - 1, d));
  return p.getUTCFullYear() === y && p.getUTCMonth() === mo - 1 && p.getUTCDate() === d;
}

const ISO_OFFSET_RE =
  /^(\d{4})-(\d{2})-(\d{2})[T ](\d{1,2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?\s*(Z|[+-]\d{2}(?::?\d{2})?)$/i;
const ISO_LOCAL_RE = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{1,2}):(\d{2})(?::(\d{2}))?$/;
const US_RE = /^(\d{1,2})\/(\d{1,2})\/(\d{4})[ T]+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([AaPp][Mm])?$/;

/** A start or end cell as UTC epoch ms, or null when it is not a time we understand. */
export function parseCsvTime(raw: string, timeZone: string): number | null {
  const v = raw.trim();
  if (!v) return null;

  let m = ISO_OFFSET_RE.exec(v);
  if (m) {
    const [y, mo, d, h, mi, s] = [m[1], m[2], m[3], m[4], m[5], m[6] ?? '0'].map(Number) as [
      number,
      number,
      number,
      number,
      number,
      number,
    ];
    if (!validDate(y, mo, d) || h > 23 || mi > 59 || s > 59) return null;
    const zone = m[7]!.toUpperCase();
    let offsetMin = 0;
    if (zone !== 'Z') {
      const digits = zone.slice(1).replace(':', '');
      const oh = Number(digits.slice(0, 2));
      const om = Number(digits.slice(2) || '0');
      if (oh > 14 || om > 59) return null;
      offsetMin = (zone[0] === '-' ? -1 : 1) * (oh * 60 + om);
    }
    return Date.UTC(y, mo - 1, d, h, mi, s) - offsetMin * 60_000;
  }

  m = ISO_LOCAL_RE.exec(v);
  if (m) {
    const [y, mo, d, h, mi, s] = [m[1], m[2], m[3], m[4], m[5], m[6] ?? '0'].map(Number) as [
      number,
      number,
      number,
      number,
      number,
      number,
    ];
    if (h > 23 || mi > 59 || s > 59) return null;
    return wallToUtcMs(y, mo, d, h, mi, s, timeZone);
  }

  m = US_RE.exec(v);
  if (m) {
    const [mo, d, y, h0, mi, s] = [m[1], m[2], m[3], m[4], m[5], m[6] ?? '0'].map(Number) as [
      number,
      number,
      number,
      number,
      number,
      number,
    ];
    let h = h0;
    const ampm = m[7]?.toUpperCase();
    if (ampm) {
      if (h < 1 || h > 12) return null;
      h = (h % 12) + (ampm === 'PM' ? 12 : 0);
    } else if (h > 23) {
      return null;
    }
    if (mi > 59 || s > 59) return null;
    return wallToUtcMs(y, mo, d, h, mi, s, timeZone);
  }
  return null;
}

/** The key of a row with no id: sha256 hex of title|start|place (as typed, trimmed), first 32. */
export function csvRowUid(title: string, start: string, place: string): string {
  const digest = createHash('sha256').update(`${title}|${start}|${place}`).digest('hex');
  return `csv-${digest.slice(0, 32)}`;
}

export function parseCsv(text: string, opts: CsvOptions): ReadResult {
  if (!isValidTimeZone(opts.timeZone)) {
    throw new ImportReadError('invalid_timezone', "The location's time zone is not valid.");
  }
  const records = parseCsvRecords(text);
  const headerRecord = records[0];
  if (!headerRecord) throw new ImportReadError('bad_file', 'The file is empty.');
  const header = headerRecord.fields.map((h) => cleanText(h, 60).toLowerCase());
  const cols: Columns = {
    id: header.indexOf('id'),
    title: findColumn(header, TITLE_NAMES),
    start: header.indexOf('start'),
    end: header.indexOf('end'),
    place: findColumn(header, PLACE_NAMES),
  };
  if (cols.start < 0 || cols.end < 0) {
    throw new ImportReadError(
      'bad_file',
      'The first row must name the columns, including "start" and "end".',
    );
  }

  const maxRows = opts.maxRows ?? IMPORT_LIMITS.maxCsvRows;
  const win = { start: opts.windowStart.getTime(), end: opts.windowEnd.getTime() };
  const events: NormalizedEvent[] = [];
  const skipped: SkippedEvent[] = [];
  const skippedCounts: Partial<Record<SkipReason, number>> = {};
  const unreadable = new Set<string>();
  const seen = new Set<string>();
  const warnings: string[] = [];
  let complete = true;
  let rows = 0;
  let unreportable = 0;

  const skip = (reason: SkipReason, uid: string | null, line: number, title?: string) => {
    skippedCounts[reason] = (skippedCounts[reason] ?? 0) + 1;
    if (skipped.length < IMPORT_LIMITS.skippedSample) {
      skipped.push({ uid, reason, line, ...(title ? { title } : {}) });
    }
  };
  /** A row we could not read. With an id it is reported; without one the read is incomplete. */
  const unreadableRow = (id: string) => {
    if (!id) {
      unreportable++;
    } else if (unreadable.size < IMPORT_LIMITS.maxUnreadableUids) {
      unreadable.add(id);
    } else {
      unreportable++;
    }
  };

  for (const rec of records.slice(1)) {
    const f = rec.fields;
    if (f.every((c) => c.trim() === '')) continue; // blank line
    if (rows >= maxRows) {
      complete = false;
      warnings.push(`The file has more than ${maxRows} rows; only the first ${maxRows} were read.`);
      break;
    }
    rows++;
    const cell = (i: number) => (i >= 0 ? (f[i] ?? '').trim() : '');
    const idCell = cleanText(cell(cols.id), IMPORT_LIMITS.maxUidChars);
    const titleCell = cell(cols.title);
    const startCell = cell(cols.start);
    const placeCell = cell(cols.place);
    const title = cleanText(titleCell, IMPORT_LIMITS.maxTitleChars) || DEFAULT_TITLE;
    const place = cleanText(placeCell, IMPORT_LIMITS.maxPlaceChars);

    if (f.length > header.length) {
      skip('bad_row', idCell || null, rec.line, title);
      unreadableRow(idCell);
      continue;
    }
    if (!startCell) {
      skip('missing_start', idCell || null, rec.line, title);
      unreadableRow(idCell);
      continue;
    }
    const startMs = parseCsvTime(startCell, opts.timeZone);
    if (startMs === null) {
      skip('invalid_time', idCell || null, rec.line, title);
      unreadableRow(idCell);
      continue;
    }
    const uid = idCell || csvRowUid(titleCell, startCell, placeCell);
    const endMs = parseCsvTime(cell(cols.end), opts.timeZone);
    if (endMs === null) {
      skip('invalid_time', uid, rec.line, title);
      unreadableRow(idCell);
      continue;
    }
    if (endMs <= startMs) {
      skip('non_positive_duration', uid, rec.line, title);
      continue;
    }
    if (endMs - startMs > IMPORT_LIMITS.maxEventMs) {
      skip('too_long', uid, rec.line, title);
      continue;
    }
    if (startMs < win.start || startMs >= win.end) continue;

    const occurrenceStart = idCell ? STABLE_OCCURRENCE_ANCHOR : new Date(startMs).toISOString();
    const key = `${uid}\u0000${occurrenceStart}`;
    if (seen.has(key)) {
      skip('duplicate', uid, rec.line, title);
      continue;
    }
    if (events.length >= IMPORT_LIMITS.maxEvents) {
      complete = false;
      continue;
    }
    seen.add(key);
    events.push({
      uid,
      occurrenceStart,
      start: new Date(startMs).toISOString(),
      end: new Date(endMs).toISOString(),
      title,
      place,
      allDay: false,
    });
  }

  if (unreportable > 0) {
    complete = false;
    warnings.unshift(
      `${unreportable} row${unreportable === 1 ? '' : 's'} could not be read and had no id, so nothing was removed from the schedule this time.`,
    );
  }
  events.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : a.uid < b.uid ? -1 : 1));
  return {
    events,
    skipped,
    skippedCounts,
    warnings: warnings.slice(0, IMPORT_LIMITS.maxWarnings),
    complete,
    itemCount: rows,
    unreadableUids: [...unreadable],
  };
}
