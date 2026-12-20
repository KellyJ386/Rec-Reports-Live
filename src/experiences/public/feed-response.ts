// The HTTP answer of the calendar feed. Pure (Response only): unit tested.
const COMMON: Record<string, string> = {
  'X-Robots-Tag': 'noindex, nofollow',
  'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff',
};

export type FeedOutcome =
  | { status: 'ok'; body: string }
  | { status: 'not_found' }
  | { status: 'slow_down' }
  | { status: 'error' };

export function feedResponse(outcome: FeedOutcome): Response {
  switch (outcome.status) {
    case 'ok':
      return new Response(outcome.body, {
        status: 200,
        headers: {
          ...COMMON,
          'Content-Type': 'text/calendar; charset=utf-8',
          'Content-Disposition': 'inline; filename="schedule.ics"',
          // Short and private: no shared cache keeps a feed whose link was turned off.
          'Cache-Control': 'private, max-age=300',
        },
      });
    case 'not_found':
      return new Response(
        'This calendar feed does not work. It may have been turned off or replaced.\n',
        {
          status: 404,
          headers: {
            ...COMMON,
            'Content-Type': 'text/plain; charset=utf-8',
            'Cache-Control': 'no-store',
          },
        },
      );
    case 'slow_down':
      return new Response('Too many requests for this feed. Try again in a minute.\n', {
        status: 429,
        headers: {
          ...COMMON,
          'Content-Type': 'text/plain; charset=utf-8',
          'Cache-Control': 'no-store',
          'Retry-After': '60',
        },
      });
    case 'error':
      return new Response('The calendar feed is not available right now. Try again later.\n', {
        status: 503,
        headers: {
          ...COMMON,
          'Content-Type': 'text/plain; charset=utf-8',
          'Cache-Control': 'no-store',
          'Retry-After': '300',
        },
      });
  }
}
