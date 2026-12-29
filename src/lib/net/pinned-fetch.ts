import 'server-only';

import { lookup as dnsLookup } from 'node:dns/promises';
import { request } from 'node:https';
import { isIP } from 'node:net';

import {
  FetchError,
  pinnedFetchCore,
  type PinnedFetchDeps,
  type PinnedFetchOptions,
  type PinnedFetchResult,
} from './pinned-fetch-core';

// Real network wiring for pinned-fetch-core. Server-only: it opens sockets.
// HTTPS only, by design: the transport speaks TLS and verifies the certificate
// against the real host name, so there is no plaintext path to pin.

/**
 * True when this process is configured to route node:https through a proxy.
 * Node 24 can do that when NODE_USE_ENV_PROXY is set. Behind a proxy our
 * pinned lookup would pin the PROXY hop and the proxy would resolve the target
 * itself, bypassing the address check. Guarded fetches must connect directly,
 * so the transport below refuses to run rather than fail open.
 */
export function pinnedFetchBlockedByProxy(): boolean {
  return Boolean(process.env.NODE_USE_ENV_PROXY);
}

function assertDirect(): void {
  if (pinnedFetchBlockedByProxy()) {
    // The core turns any non-FetchError into a generic "network" failure.
    throw new Error(
      'Guarded fetch is disabled: the server is configured to route requests through a proxy.',
    );
  }
}

/** The real DNS + pinned-https wiring: the `deps` for pinnedFetchCore (and the feed / image wrappers). */
export const nodePinnedDeps: PinnedFetchDeps = {
  async lookup(hostname) {
    assertDirect();
    const rows = await dnsLookup(hostname, { all: true, verbatim: true });
    return rows.map((r) => ({ address: r.address, family: r.family === 6 ? 6 : 4 }));
  },

  // Connects to `req.address` — the address pinned-fetch-core already checked —
  // by overriding the socket's DNS lookup. The hostname is still used for TLS
  // (SNI and certificate verification) and the Host header, so the certificate
  // must be valid for the real name. No redirects and no decompression happen
  // here: the core owns both decisions. The port comes from the URL the
  // caller's policy approved (443 when absent).
  transport({ url, address, headers, signal, method, body }) {
    return new Promise((resolve, reject) => {
      try {
        assertDirect();
      } catch (e) {
        reject(e);
        return;
      }
      const hostname = url.hostname.replace(/^\[|\]$/g, '');
      const req = request(
        {
          protocol: 'https:',
          hostname,
          port: url.port ? Number(url.port) : 443,
          path: `${url.pathname}${url.search}`,
          method: method ?? 'GET',
          headers: {
            ...headers,
            Host: url.host,
            ...(method === 'POST' ? { 'Content-Length': String(body?.byteLength ?? 0) } : {}),
          },
          servername: isIP(hostname) ? undefined : hostname,
          agent: false,
          signal,
          lookup: (_host, options, cb) => {
            const all =
              typeof options === 'object' && options !== null && 'all' in options && options.all;
            if (all) {
              (cb as unknown as (e: null, a: { address: string; family: number }[]) => void)(null, [
                { address: address.address, family: address.family },
              ]);
            } else {
              cb(null, address.address, address.family);
            }
          },
        },
        (res) => {
          const flat: Record<string, string | undefined> = {};
          for (const [k, v] of Object.entries(res.headers)) {
            flat[k.toLowerCase()] = Array.isArray(v) ? v[0] : v;
          }
          resolve({
            status: res.statusCode ?? 0,
            headers: flat,
            body: res as AsyncIterable<Uint8Array>,
            close: () => res.destroy(),
          });
        },
      );
      req.on('error', reject);
      if (method === 'POST' && body) req.end(Buffer.from(body));
      else req.end();
    });
  },
};

/** The guarded fetch over the real network. Refuses to run behind a proxy (fails closed). */
export function pinnedFetch(rawUrl: string, opts?: PinnedFetchOptions): Promise<PinnedFetchResult> {
  if (pinnedFetchBlockedByProxy()) {
    return Promise.reject(
      new FetchError('network', 'Fetching is turned off: the server is set up to use a proxy.'),
    );
  }
  return pinnedFetchCore(rawUrl, nodePinnedDeps, opts);
}
