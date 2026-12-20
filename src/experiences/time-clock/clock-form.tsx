'use client';

// The clock in / clock out form: like FillForm (the result of a Server Action, and a refused
// submit keeps what was typed), with one big button a person can hit on a phone mid-shift.
import { startTransition, useActionState } from 'react';
import type { AdminFormState } from '@/experiences/admin/actions/helpers';

type Props = {
  action: (previous: AdminFormState, formData: FormData) => Promise<AdminFormState>;
  submitLabel: string;
  /** Green for Clock in, the brand colour for Clock out. */
  tone?: 'in' | 'out';
  children?: React.ReactNode;
};

export function ClockForm({ action, submitLabel, tone = 'in', children }: Props) {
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
        disabled={pending}
        className={`btn btn-lg w-full ${tone === 'in' ? 'btn-ok' : 'btn-primary'}`}
      >
        {pending ? 'Saving...' : submitLabel}
      </button>
    </form>
  );
}
