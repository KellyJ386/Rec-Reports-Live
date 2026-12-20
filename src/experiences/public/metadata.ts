import type { Metadata } from 'next';

/** Public views: never indexed, and the address (it holds the token) is never sent as a referrer. */
export function publicMetadata(title: string): Metadata {
  return {
    title,
    robots: { index: false, follow: false, nocache: true },
    referrer: 'no-referrer',
  };
}
