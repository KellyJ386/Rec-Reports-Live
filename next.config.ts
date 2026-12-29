import type { NextConfig } from 'next';

const isDev = process.env.NODE_ENV !== 'production';

function supabaseOrigin(): string {
  try {
    return process.env.NEXT_PUBLIC_SUPABASE_URL
      ? new URL(process.env.NEXT_PUBLIC_SUPABASE_URL).origin
      : '';
  } catch {
    return '';
  }
}

// Static CSP. Next's inline bootstrap scripts need 'unsafe-inline' unless a
// per-request nonce is used (which forces every page to render dynamically);
// that is a deliberate trade-off recorded in the task report. 'unsafe-eval' is
// dev-only (React refresh).
const csp = [
  "default-src 'self'",
  `script-src 'self' 'unsafe-inline'${isDev ? " 'unsafe-eval'" : ''}`,
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data: blob:",
  "font-src 'self'",
  `connect-src 'self' ${supabaseOrigin()}${isDev ? ' ws:' : ''}`.trim(),
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'self'",
  "frame-ancestors 'none'",
  ...(isDev ? [] : ['upgrade-insecure-requests']),
].join('; ');

const nextConfig: NextConfig = {
  poweredByHeader: false,
  experimental: {
    // Slice 4d: a photo is sent through a Server Action. The phone shrinks it to well under 2 MB
    // and the server refuses more than 2 MB (src/lib/photos/jpeg.ts); 3 MB leaves room for the
    // form's other fields. Vercel's own request limit is 4.5 MB.
    serverActions: { bodySizeLimit: '3mb' },
  },
  async headers() {
    return [
      ...['/app/admin/accidents', '/app/accidents', '/app/incidents'].map((base) => ({
        // Injury details (Restricted): never stored by a browser or a shared cache.
        source: `${base}/:path*`,
        headers: [{ key: 'Cache-Control', value: 'no-store, max-age=0' }],
      })),
      {
        // Slice 5e: the shared kiosk shows names and takes PINs. Never stored by a browser, a
        // shared cache or the service worker (it keeps only the /app pages named below).
        source: '/kiosk/:path*',
        headers: [{ key: 'Cache-Control', value: 'no-store, max-age=0' }],
      },
      ...['/app', '/app/checklists', '/app/checklists/:runId', '/app/schedule/mine'].map(
        (source) => ({
          // Slice 5d: the only pages the service worker may keep for offline use (public/sw.js
          // also checks the path). Never add an accident, incident or admin page here.
          // Phase 14: /app/schedule/mine is the person's own shifts, with no coworker on it.
          source,
          headers: [{ key: 'X-Offline-Cache', value: 'page' }],
        }),
      ),
      {
        source: '/:path*',
        headers: [
          { key: 'Content-Security-Policy', value: csp },
          { key: 'X-Content-Type-Options', value: 'nosniff' },
          { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
          { key: 'X-Frame-Options', value: 'DENY' },
          { key: 'Permissions-Policy', value: 'camera=(), microphone=(), geolocation=(self)' },
          { key: 'Strict-Transport-Security', value: 'max-age=63072000; includeSubDomains' },
        ],
      },
    ];
  },
};

export default nextConfig;
