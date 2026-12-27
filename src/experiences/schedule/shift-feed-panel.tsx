'use client';

// Turn the person's shift calendar on, or make a new address, and show the address once with a
// Copy button. It exists only in this answer: the database keeps a SHA-256 of the token.
import { useActionState, useState } from 'react';
import type { ShiftFeedState } from '@/experiences/employee/actions/shift-feed';

type Props = {
  action: (previous: ShiftFeedState, formData: FormData) => Promise<ShiftFeedState>;
  turnedOn: boolean;
};

export function ShiftFeedPanel({ action, turnedOn }: Props) {
  const [state, formAction, pending] = useActionState<ShiftFeedState, FormData>(action, {});
  const [copiedUrl, setCopiedUrl] = useState<string | null>(null);
  // After "Turn off" the last answer is out of date: show neither its message nor its address.
  const current = state.ok === true && !turnedOn ? {} : state;
  const url = current.ok && current.url ? current.url : null;

  async function copy() {
    if (!url) return;
    try {
      await navigator.clipboard.writeText(url);
      setCopiedUrl(url);
    } catch {
      setCopiedUrl(null);
    }
  }

  return (
    <div>
      <form action={formAction}>
        {turnedOn ? (
          <>
            <input type="hidden" name="rotate" value="yes" />
            <p>
              <label>
                <input type="checkbox" name="confirm" value="yes" required /> Yes, make a new
                address. The old one stops working at once.
              </label>
            </p>
          </>
        ) : null}
        {current.message ? <p role={current.ok ? 'status' : 'alert'}>{current.message}</p> : null}
        <button type="submit" className="btn btn-primary" disabled={pending}>
          {turnedOn ? 'Make a new address' : 'Turn on'}
        </button>
      </form>
      {url ? (
        <div>
          <p>
            <label>
              Address{' '}
              <input readOnly value={url} size={60} onFocus={(e) => e.currentTarget.select()} />
            </label>{' '}
            <button type="button" className="btn btn-secondary" onClick={copy}>
              {copiedUrl === url ? 'Copied' : 'Copy'}
            </button>
          </p>
          <p>
            <strong>This address is shown only once.</strong> Lost it? Make a new address.
          </p>
        </div>
      ) : null}
    </div>
  );
}
