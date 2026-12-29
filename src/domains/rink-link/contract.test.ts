import { describe, expect, it } from 'vitest';
import {
  bearerToken,
  isStale,
  openTileUrl,
  pairingCodeSchema,
  pollAnswerSchema,
  pollRequest,
  rinkAlertTitle,
  returnUrl,
  swapAnswerSchema,
  swapRequestSchema,
} from './contract';

const TOKEN = 'a'.repeat(43);
const LINK = '11111111-1111-4111-8111-111111111111';

describe('RinkReports contract v1', () => {
  it('reads a pairing code however it is typed', () => {
    expect(pairingCodeSchema.parse('abcd-1234 efgh')).toBe('ABCD1234EFGH');
    expect(pairingCodeSchema.safeParse('short').success).toBe(false);
    expect(pairingCodeSchema.safeParse('ABCD1234<script>').success).toBe(false);
  });

  it('accepts a poll answer of the fixed shape only', () => {
    const good = {
      version: 1,
      link_state: 'confirmed',
      counts: [{ module: 'refrigeration', needs_attention: 2, missed_logs: 0 }],
      counts_as_of: '2026-12-29T13:00:00Z',
      alerts: [
        {
          id: 'a1',
          kind: 'alarm',
          module: 'refrigeration',
          at: '2026-12-29T12:59:00.123Z',
          tile: 'refrigeration',
        },
      ],
    };
    expect(pollAnswerSchema.safeParse(good).success).toBe(true);
    // Typed text, an unknown module, an address as a tile, or an extra key are refused.
    expect(pollAnswerSchema.safeParse({ ...good, note: 'hi' }).success).toBe(false);
    expect(
      pollAnswerSchema.safeParse({
        ...good,
        alerts: [{ ...good.alerts[0], tile: 'https://evil.example' }],
      }).success,
    ).toBe(false);
    expect(
      pollAnswerSchema.safeParse({
        ...good,
        alerts: [{ ...good.alerts[0], text: 'Compressor 2 tripped' }],
      }).success,
    ).toBe(false);
    expect(
      pollAnswerSchema.safeParse({
        ...good,
        counts: [{ module: 'pool', needs_attention: 1, missed_logs: 0 }],
      }).success,
    ).toBe(false);
    // Counts come with their time, once per module; alert times have at most 6 decimals.
    expect(pollAnswerSchema.safeParse({ ...good, counts_as_of: undefined }).success).toBe(false);
    expect(
      pollAnswerSchema.safeParse({ ...good, counts: [good.counts[0], good.counts[0]] }).success,
    ).toBe(false);
    expect(
      pollAnswerSchema.safeParse({
        ...good,
        alerts: [{ ...good.alerts[0], at: '2026-12-29T12:59:00.1234567Z' }],
      }).success,
    ).toBe(false);
    expect(pollAnswerSchema.safeParse({ ...good, version: 2 }).success).toBe(false);
  });

  it('builds the poll body from a due row and refuses a bad one', () => {
    const row = {
      linkId: LINK,
      rinkRef: 'rink_42',
      state: 'active',
      wantCounts: true,
      endSessions: [{ person_ref: LINK, before: '2026-12-29T13:00:00Z' }],
    };
    expect(pollRequest(row)).toEqual({
      version: 1,
      rec_link_id: LINK,
      rink_ref: 'rink_42',
      state: 'active',
      want_counts: true,
      end_sessions: row.endSessions,
    });
    expect(pollRequest({ ...row, state: 'other' })).toBeNull();
    expect(pollRequest({ ...row, rinkRef: 'a/b' })).toBeNull();
    expect(pollRequest({ ...row, endSessions: [{ person_ref: 'x', before: 'y' }] })).toBeNull();
  });

  it('checks the swap request and answer strictly', () => {
    expect(
      swapRequestSchema.safeParse({
        version: 1,
        rec_link_id: LINK,
        pass: TOKEN,
        nonce: 'n'.repeat(22),
      }).success,
    ).toBe(true);
    expect(
      swapRequestSchema.safeParse({ version: 1, rec_link_id: LINK, pass: TOKEN, nonce: 'short' })
        .success,
    ).toBe(false);
    expect(
      swapAnswerSchema.safeParse({
        version: 1,
        person_ref: LINK,
        name: 'Morgan',
        level: 'super_admin',
        aal2: true,
        tile: 'ice_depth',
      }).success,
    ).toBe(false);
  });

  it('reads the bearer secret only in its exact form', () => {
    expect(bearerToken(`Bearer ${TOKEN}`)).toBe(TOKEN);
    expect(bearerToken(`bearer ${TOKEN}`)).toBeNull();
    expect(bearerToken(`Bearer ${TOKEN}x`)).toBeNull();
    expect(bearerToken(null)).toBeNull();
  });

  it('builds the tile and return addresses on the fixed paths of the one base address', () => {
    const base = 'https://rink.example.com';
    expect(openTileUrl(base, LINK, 'ice_depth')).toBe(
      `https://rink.example.com/rec-link/v1/open?link=${LINK}&tile=ice_depth`,
    );
    expect(returnUrl(base, LINK, TOKEN)).toBe(
      `https://rink.example.com/rec-link/v1/return?link=${LINK}&pass=${TOKEN}`,
    );
  });

  it('names alerts in plain words and marks old counts', () => {
    expect(rinkAlertTitle('alarm', 'refrigeration')).toBe('Refrigeration: alarm');
    expect(rinkAlertTitle('nope', 'nope')).toBe('Rink: alert');
    const now = Date.parse('2026-12-29T13:00:00Z');
    expect(isStale(null, now)).toBe(true);
    expect(isStale('2026-12-29T12:30:00Z', now)).toBe(false);
    expect(isStale('2026-12-29T11:30:00Z', now)).toBe(true);
  });
});
