'use client';

// The form a person fills in. Like ActionForm it only shows the result of a Server Action, but it
// does not let React clear the form after a refusal: pass or fail choices that were just made
// stay as they were, so a refused submit costs nothing mid-shift.
//
// With `offlineMessage` (the accident form), a submit without a connection is not tried: the
// message is shown and what was typed stays in the form. Nothing is kept on the phone.
import { startTransition, useActionState, useState } from 'react';
import type { AdminFormState } from '@/experiences/admin/actions/helpers';

type Props = {
  action: (previous: AdminFormState, formData: FormData) => Promise<AdminFormState>;
  submitLabel: string;
  offlineMessage?: string;
  children?: React.ReactNode;
};

export function FillForm({ action, submitLabel, offlineMessage, children }: Props) {
  const [state, formAction, pending] = useActionState<AdminFormState, FormData>(action, {});
  const [offline, setOffline] = useState(false);
  return (
    <form
      action={formAction}
      onSubmit={(event) => {
        event.preventDefault();
        if (offlineMessage && !navigator.onLine) {
          setOffline(true);
          return;
        }
        setOffline(false);
        const data = new FormData(event.currentTarget);
        startTransition(() => formAction(data));
      }}
    >
      {children}
      {offline && offlineMessage ? <p role="alert">{offlineMessage}</p> : null}
      {state.message ? <p role={state.ok ? 'status' : 'alert'}>{state.message}</p> : null}
      <button type="submit" disabled={pending}>
        {pending ? 'Saving...' : submitLabel}
      </button>
    </form>
  );
}
