'use client';

// Turn a public link on, or make a new one, and show its address once with a Copy button. The
// address exists only in this answer: the database keeps a SHA-256 of the token, never the token,
// so it cannot be shown again. A feed can also be copied for one space.
import { useActionState, useState } from 'react';
import type { PublicLinkState } from './actions/public-links';

type Props = {
  action: (previous: PublicLinkState, formData: FormData) => Promise<PublicLinkState>;
  locationId: string;
  kind: 'schedule' | 'feed' | 'board';
  turnedOn: boolean;
  /** Feeds only: the spaces a feed can be narrowed to. */
  spaces?: ReadonlyArray<{ id: string; name: string }>;
};

export function PublicLinkPanel({ action, locationId, kind, turnedOn, spaces = [] }: Props) {
  const [state, formAction, pending] = useActionState<PublicLinkState, FormData>(action, {});
  const [spaceId, setSpaceId] = useState('');
  const [copied, setCopied] = useState(false);
  const url = state.ok && state.url ? state.url : null;
  const shown = url && kind === 'feed' && spaceId ? `${url}?space=${spaceId}` : url;

  async function copy() {
    if (!shown) return;
    try {
      await navigator.clipboard.writeText(shown);
      setCopied(true);
    } catch {
      setCopied(false);
    }
  }

  return (
    <div>
      <form action={formAction}>
        <input type="hidden" name="location_id" value={locationId} />
        <input type="hidden" name="kind" value={kind} />
        {turnedOn ? (
          <>
            <input type="hidden" name="rotate" value="yes" />
            <p>
              <label>
                <input type="checkbox" name="confirm" value="yes" required /> Yes, make a new link.
                The old address stops working at once.
              </label>
            </p>
          </>
        ) : null}
        {state.message ? <p role={state.ok ? 'status' : 'alert'}>{state.message}</p> : null}
        <button type="submit" className="btn btn-primary" disabled={pending}>
          {turnedOn ? 'Make a new link' : 'Turn on'}
        </button>
      </form>
      {shown ? (
        <div>
          <p>
            <label>
              Address{' '}
              <input readOnly value={shown} size={60} onFocus={(e) => e.currentTarget.select()} />
            </label>{' '}
            <button type="button" className="btn btn-secondary" onClick={copy}>
              {copied ? 'Copied' : 'Copy'}
            </button>
          </p>
          {kind === 'feed' && spaces.length > 0 ? (
            <p>
              <label>
                Only one space{' '}
                <select
                  value={spaceId}
                  onChange={(e) => {
                    setSpaceId(e.target.value);
                    setCopied(false);
                  }}
                >
                  <option value="">Every space</option>
                  {spaces.map((s) => (
                    <option key={s.id} value={s.id}>
                      {s.name}
                    </option>
                  ))}
                </select>
              </label>
            </p>
          ) : null}
          <p>
            <strong>This address is shown only once.</strong> Rec Reports keeps only a scrambled
            copy of it, so it cannot show it again. Lost it? Make a new link.
          </p>
        </div>
      ) : null}
    </div>
  );
}
