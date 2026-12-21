'use client';

// The kiosk screen: name tiles with a search box, the PIN pad, Clock in or Clock out (with the
// break), then a confirmation and back to the names after 5 seconds. The PIN lives only in this
// component's state while someone is typing: it goes to a Server Action as an argument (never a
// URL), and every reset (done, cancel, a lock, 45 seconds idle) clears it. Nothing is written to
// storage. Each person's visit gets a fresh submission id, so a double tap makes one punch.
import { useCallback, useEffect, useRef, useState, useTransition } from 'react';
import { kioskCheckAction, kioskPunchAction } from './actions';
import type { KioskOpen } from './types';

type Person = { id: string; name: string };
type Step = 'names' | 'pin' | 'choose' | 'done';

const RESET_AFTER_MS = 5000;
const IDLE_MS = 45000;
const NOTICE_MS = 8000;
const PIN_MAX = 8;
const PIN_MIN = 4;

export function KioskPad({
  people,
  zone,
  lockedUntil,
}: {
  people: Person[];
  zone: string;
  lockedUntil: string | null;
}) {
  const [step, setStep] = useState<Step>('names');
  const [search, setSearch] = useState('');
  const [person, setPerson] = useState<Person | null>(null);
  const [pin, setPin] = useState('');
  const [open, setOpen] = useState<KioskOpen | null>(null);
  const [breakText, setBreakText] = useState('0');
  const [message, setMessage] = useState<{ tone: 'ok' | 'bad'; text: string } | null>(null);
  const [pending, startTransition] = useTransition();
  const submission = useRef<string>('');
  const [dead, setDead] = useState(false);

  const reset = useCallback((notice?: { tone: 'ok' | 'bad'; text: string } | null) => {
    setStep('names');
    setSearch('');
    setPerson(null);
    setPin('');
    setOpen(null);
    setBreakText('0');
    setMessage(notice ?? null);
    submission.current = '';
  }, []);

  // Back to the names after a confirmation (5 s) or a notice (8 s).
  useEffect(() => {
    if (step === 'done') {
      const t = setTimeout(() => reset(), RESET_AFTER_MS);
      return () => clearTimeout(t);
    }
    if (step === 'names' && message) {
      const t = setTimeout(() => setMessage(null), NOTICE_MS);
      return () => clearTimeout(t);
    }
  }, [step, message, reset]);

  // Nobody walks away with a PIN on the screen.
  useEffect(() => {
    if (step !== 'pin' && step !== 'choose') return;
    const t = setTimeout(() => reset(), IDLE_MS);
    return () => clearTimeout(t);
  }, [step, pin, breakText, reset]);

  function choose(p: Person) {
    setPerson(p);
    setPin('');
    setMessage(null);
    submission.current = crypto.randomUUID();
    setStep('pin');
  }

  function digit(d: string) {
    setMessage(null);
    setPin((v) => (v.length < PIN_MAX ? v + d : v));
  }

  function submitPin() {
    if (!person || pin.length < PIN_MIN || pending) return;
    startTransition(async () => {
      const answer = await kioskCheckAction({ personId: person.id, pin, zone });
      if (answer.status === 'ready') {
        setOpen(answer.open);
        setStep('choose');
      } else if (answer.status === 'wrong') {
        setPin('');
        setMessage({ tone: 'bad', text: answer.message });
      } else if (answer.status === 'not_set_up') {
        setDead(true);
        reset({ tone: 'bad', text: answer.message });
      } else if (answer.status === 'locked') {
        reset({ tone: 'bad', text: answer.message });
      } else {
        setPin('');
        setMessage({ tone: 'bad', text: answer.message });
      }
    });
  }

  function punch(kind: 'in' | 'out') {
    if (!person || pending) return;
    startTransition(async () => {
      const answer = await kioskPunchAction({
        kind,
        personId: person.id,
        pin,
        punchId: open?.punchId ?? '',
        breakText,
        submissionId: submission.current,
        zone,
      });
      if (answer.status === 'done') {
        setPin('');
        setMessage({ tone: 'ok', text: answer.message });
        setStep('done');
      } else if (answer.status === 'wrong' || answer.status === 'locked') {
        reset({ tone: 'bad', text: answer.message });
      } else if (answer.status === 'not_set_up') {
        setDead(true);
        reset({ tone: 'bad', text: answer.message });
      } else {
        setMessage({ tone: 'bad', text: answer.message });
      }
    });
  }

  // A real keyboard works on the PIN step too.
  useEffect(() => {
    if (step !== 'pin') return;
    function onKey(e: KeyboardEvent) {
      if (/^\d$/.test(e.key)) digit(e.key);
      else if (e.key === 'Backspace') setPin((v) => v.slice(0, -1));
      else if (e.key === 'Enter') submitPin();
    }
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  });

  const banner = message ? (
    <p
      role={message.tone === 'bad' ? 'alert' : 'status'}
      className={`mb-4 rounded-xl px-4 py-3 text-lg font-semibold ${
        message.tone === 'ok' ? 'bg-ok-soft text-ok' : 'bg-danger-soft text-danger'
      }`}
    >
      {message.text}
    </p>
  ) : null;

  if (lockedUntil && step === 'names') {
    return (
      <p
        role="alert"
        className="rounded-xl bg-danger-soft px-4 py-3 text-lg font-semibold text-danger"
      >
        This kiosk is locked after too many wrong PINs. Ask a manager to unlock it, or try again
        later.
      </p>
    );
  }

  if (step === 'done') {
    return (
      <div className="card p-8 text-center">
        {banner}
        <button type="button" className="btn btn-secondary btn-lg" onClick={() => reset()}>
          Done
        </button>
      </div>
    );
  }

  if (step === 'choose' && person) {
    const here = open?.here ?? false;
    return (
      <div className="card mx-auto max-w-md p-6 text-center">
        <h2 className="mb-1 text-2xl font-bold">{person.name}</h2>
        {banner}
        {open && !here ? (
          <p className="mb-4">You are clocked in at {open.where}. Clock out there.</p>
        ) : open ? (
          <>
            <p className="mb-4 text-muted">Clocked in since {open.since}</p>
            <label htmlFor="kiosk-break" className="label">
              Break (minutes)
            </label>
            <input
              id="kiosk-break"
              className="field mx-auto mb-4 w-28 text-center text-xl"
              inputMode="numeric"
              pattern="[0-9]*"
              maxLength={3}
              autoComplete="off"
              value={breakText}
              onChange={(e) => setBreakText(e.target.value.replace(/\D/g, ''))}
            />
            <button
              type="button"
              className="btn btn-primary btn-lg mb-3 w-full"
              disabled={pending}
              onClick={() => punch('out')}
            >
              {pending ? 'Saving...' : 'Clock out'}
            </button>
          </>
        ) : (
          <button
            type="button"
            className="btn btn-ok btn-lg mb-3 mt-4 w-full"
            disabled={pending}
            onClick={() => punch('in')}
          >
            {pending ? 'Saving...' : 'Clock in'}
          </button>
        )}
        <button type="button" className="btn btn-secondary w-full" onClick={() => reset()}>
          Cancel
        </button>
      </div>
    );
  }

  if (step === 'pin' && person) {
    return (
      <div className="card mx-auto max-w-sm p-6 text-center">
        <h2 className="mb-1 text-2xl font-bold">{person.name}</h2>
        <p className="mb-3 text-muted">Enter your PIN</p>
        {banner}
        <p
          aria-live="polite"
          aria-label={`${pin.length} digits entered`}
          className="mb-4 h-10 text-4xl tracking-[0.5em]"
        >
          {'•'.repeat(pin.length) || ' '}
        </p>
        <div className="grid grid-cols-3 gap-3">
          {['1', '2', '3', '4', '5', '6', '7', '8', '9'].map((d) => (
            <button
              key={d}
              type="button"
              className="btn btn-secondary btn-lg"
              onClick={() => digit(d)}
            >
              {d}
            </button>
          ))}
          <button type="button" className="btn btn-secondary btn-lg" onClick={() => setPin('')}>
            Clear
          </button>
          <button type="button" className="btn btn-secondary btn-lg" onClick={() => digit('0')}>
            0
          </button>
          <button
            type="button"
            className="btn btn-secondary btn-lg"
            aria-label="Delete the last digit"
            onClick={() => setPin((v) => v.slice(0, -1))}
          >
            ⌫
          </button>
        </div>
        <button
          type="button"
          className="btn btn-primary btn-lg mt-4 w-full"
          disabled={pending || pin.length < PIN_MIN}
          onClick={submitPin}
        >
          {pending ? 'Checking...' : 'Next'}
        </button>
        <button type="button" className="btn btn-secondary mt-3 w-full" onClick={() => reset()}>
          Cancel
        </button>
      </div>
    );
  }

  const shown = people.filter((p) => matches(p.name, search));
  return (
    <div>
      {banner}
      {dead ? null : (
        <>
          <label htmlFor="kiosk-search" className="label">
            Find your name
          </label>
          <input
            id="kiosk-search"
            type="search"
            className="field mb-4 max-w-md text-lg"
            autoComplete="off"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
          />
          {people.length === 0 ? (
            <p>Nobody has a PIN here yet. Set one on your phone under My time.</p>
          ) : shown.length === 0 ? (
            <p>No name matches. Check the spelling.</p>
          ) : (
            <ul className="grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-4">
              {shown.map((p) => (
                <li key={p.id}>
                  <button
                    type="button"
                    className="btn btn-secondary btn-lg min-h-20 w-full text-xl"
                    onClick={() => choose(p)}
                  >
                    {p.name}
                  </button>
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </div>
  );
}

/** Every typed word must start a word of the name. (Mirrors matchesSearch in the domain.) */
function matches(name: string, query: string): boolean {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  if (words.length === 0) return true;
  const parts = name.toLowerCase().split(/\s+/);
  return words.every((w) => parts.some((p) => p.startsWith(w)));
}
