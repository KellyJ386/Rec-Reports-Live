'use client';

// The clock in / clock out form: like FillForm (the result of a Server Action, and a refused
// submit keeps what was typed), with one big button a person can hit on a phone mid-shift.
import { startTransition, useActionState } from 'react';
import type { AdminFormState } from '@/experiences/admin/actions/helpers';

type Props = {
  action: (previous: AdminFormState, formData: FormData) => Promise<AdminFormState>;
  submitLabel: string;
  children?: React.ReactNode;
};

const BIG = { fontSize: '1.5rem', padding: '0.75rem 2rem', minWidth: '12rem' } as const;

export function ClockForm({ action, submitLabel, children }: Props) {
  const [state, formAction, pending] = useActionState<AdminFormState, FormData>(action, {});
  return (
    <form
      action={formAction}
      onSubmit={(event) => {
        event.preventDefault();
        const data = new FormData(event.currentTarget);
        startTransition(() => formAction(data));
      }}
    >
      {children}
      {state.message ? <p role={state.ok ? 'status' : 'alert'}>{state.message}</p> : null}
      <button type="submit" disabled={pending} style={BIG}>
        {pending ? 'Saving...' : submitLabel}
      </button>
    </form>
  );
}
