'use client';

// The form a person fills in. Like ActionForm it only shows the result of a Server Action, but it
// does not let React clear the form after a refusal: pass or fail choices that were just made
// stay as they were, so a refused submit costs nothing mid-shift.
import { startTransition, useActionState } from 'react';
import type { AdminFormState } from '@/experiences/admin/actions/helpers';

type Props = {
  action: (previous: AdminFormState, formData: FormData) => Promise<AdminFormState>;
  submitLabel: string;
  children?: React.ReactNode;
};

export function FillForm({ action, submitLabel, children }: Props) {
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
      <button type="submit" disabled={pending}>
        {pending ? 'Saving...' : submitLabel}
      </button>
    </form>
  );
}
