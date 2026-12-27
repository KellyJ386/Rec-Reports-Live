'use client';

// A form that runs a Server Action and shows its plain-language result. The only client
// logic: useActionState for the message, and putting typed values back after a refusal
// (React clears a form after every action, which would lose what the person typed).
import { useActionState, useEffect, useRef } from 'react';
import type { AdminFormState } from './actions/helpers';

type Props = {
  action: (previous: AdminFormState, formData: FormData) => Promise<AdminFormState>;
  submitLabel: string;
  children?: React.ReactNode;
};

export function ActionForm({ action, submitLabel, children }: Props) {
  const [state, formAction, pending] = useActionState<AdminFormState, FormData>(action, {});
  const formRef = useRef<HTMLFormElement>(null);
  const boxes = useRef(new Map<HTMLInputElement, boolean>());

  const rememberBoxes = (form: HTMLFormElement) => {
    boxes.current = new Map(
      [...form.elements]
        .filter(
          (el): el is HTMLInputElement =>
            el instanceof HTMLInputElement &&
            (el.type === 'checkbox' || el.type === 'radio') &&
            el.name !== 'confirm',
        )
        .map((box) => [box, box.checked]),
    );
  };

  useEffect(() => {
    const form = formRef.current;
    if (!form || state.ok || !state.values) return;
    for (const [name, value] of Object.entries(state.values)) {
      const field = form.elements.namedItem(name);
      if (
        (field instanceof HTMLInputElement &&
          field.type !== 'checkbox' &&
          field.type !== 'radio' &&
          field.type !== 'hidden') ||
        field instanceof HTMLTextAreaElement ||
        field instanceof HTMLSelectElement
      ) {
        field.value = value;
      }
    }
    // Boxes and radio buttons too, or a refused form comes back ticked the way it started. They are
    // remembered here in the browser: the server never sends form data back for them. The "are you
    // sure" box stays empty on purpose.
    for (const [box, wasTicked] of boxes.current) {
      if (form.contains(box)) {
        const said = state.ticked?.[box.name];
        box.checked = said ? said.includes(box.value) : wasTicked;
      }
    }
  }, [state]);

  return (
    <form action={formAction} ref={formRef} onSubmit={(e) => rememberBoxes(e.currentTarget)}>
      {children}
      {state.message ? <p role={state.ok ? 'status' : 'alert'}>{state.message}</p> : null}
      <button type="submit" disabled={pending}>
        {submitLabel}
      </button>
    </form>
  );
}
