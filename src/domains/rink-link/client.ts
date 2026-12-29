import 'server-only';
// The real network for the RinkReports client: the guarded fetch (pinned DNS, public addresses only,
// https only), to the address in RINKREPORTS_URL and nowhere else.
import { randomBytes } from 'node:crypto';
import { getRinkReportsUrl } from '@/lib/env';
import { pinnedFetch } from '@/lib/net/pinned-fetch';
import { createRinkClient, type RinkClient } from './client-core';

export function rinkClient(): RinkClient {
  return createRinkClient({ baseUrl: getRinkReportsUrl(), fetch: pinnedFetch });
}

/** A new link secret: 32 random bytes as 43 characters of base64url. */
export function newRinkSecret(): string {
  return randomBytes(32).toString('base64url');
}
