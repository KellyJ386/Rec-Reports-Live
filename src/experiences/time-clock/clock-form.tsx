'use client';

// The clock in / clock out form: like FillForm (the result of a Server Action, and a refused
// submit keeps what was typed), with one big button a person can hit on a phone mid-shift.
//
// Location check (slice 5e): when the chosen place checks location (`geoModes[place]` is not
// "off"), the browser is asked for ONE position at the tap (high accuracy, 10 seconds), and its
// latitude, longitude and accuracy go with the form. Nothing is kept: the position is not stored
// on the phone, not logged, and not read again. If the phone cannot say where it is, the form is
// sent without it and the database decides (it refuses a clock-in only where the check is
// "require", and never a clock-out).
import { startTransition, useActionState, useState } from 'react';
import type { AdminFormState } from '@/experiences/admin/actions/helpers';

type Props = {
  action: (previous: AdminFormState, formData: FormData) => Promise<AdminFormState>;
  submitLabel: string;
  /** Green for Clock in, the brand colour for Clock out. */
  tone?: 'in' | 'out';
  /** Location id -> "off" | "record" | "require", read from the form's `location_id` field. */
  geoModes?: Record<string, string>;
  children?: React.ReactNode;
};

const POSITION_TIMEOUT_MS = 10000;

type Reading = { latitude: number; longitude: number; accuracy: number };

function readPosition(): Promise<Reading | null> {
  return new Promise((resolve) => {
    if (typeof navigator === 'undefined' || !('geolocation' in navigator)) {
      resolve(null);
      return;
    }
    navigator.geolocation.getCurrentPosition(
      (p) =>
        resolve({
          latitude: p.coords.latitude,
          longitude: p.coords.longitude,
          accuracy: p.coords.accuracy,
        }),
      () => resolve(null),
      { enableHighAccuracy: true, timeout: POSITION_TIMEOUT_MS, maximumAge: 0 },
    );
  });
}

export function ClockForm({ action, submitLabel, tone = 'in', geoModes, children }: Props) {
  const [state, formAction, pending] = useActionState<AdminFormState, FormData>(action, {});
  const [locating, setLocating] = useState(false);
  return (
    <form
      action={formAction}
      onSubmit={async (event) => {
        event.preventDefault();
        const form = event.currentTarget;
        const data = new FormData(form);
        const place = String(data.get('location_id') ?? '');
        const mode = geoModes?.[place] ?? 'off';
        if (mode !== 'off') {
          setLocating(true);
          const here = await readPosition();
          setLocating(false);
          if (here) {
            data.set('latitude', String(here.latitude));
            data.set('longitude', String(here.longitude));
            data.set('accuracy_m', String(here.accuracy));
          }
        }
        startTransition(() => formAction(data));
      }}
    >
      {children}
      {state.message ? (
        <p
          role={state.ok ? 'status' : 'alert'}
          className={`mb-3 rounded-xl px-4 py-3 text-sm font-semibold ${
            state.ok ? 'bg-ok-soft text-ok' : 'bg-danger-soft text-danger'
          }`}
        >
          {state.message}
        </p>
      ) : null}
      <button
        type="submit"
        disabled={pending || locating}
        className={`btn btn-lg w-full ${tone === 'in' ? 'btn-ok' : 'btn-primary'}`}
      >
        {locating ? 'Finding where you are...' : pending ? 'Saving...' : submitLabel}
      </button>
    </form>
  );
}
