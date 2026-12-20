// A small coloured label: a status, a priority, a kind. Words always say what it means; the
// colour only helps a glance.
export type ChipTone = 'neutral' | 'brand' | 'ok' | 'warn' | 'danger';

const TONES: Record<ChipTone, string> = {
  neutral: 'bg-surface-2 text-ink',
  brand: 'bg-brand-soft text-brand',
  ok: 'bg-ok-soft text-ok',
  warn: 'bg-warn-soft text-warn',
  danger: 'bg-danger-soft text-danger',
};

export function Chip({
  tone = 'neutral',
  children,
}: {
  tone?: ChipTone;
  children: React.ReactNode;
}) {
  return (
    <span
      className={`inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold ${TONES[tone]}`}
    >
      {children}
    </span>
  );
}

/** "Critical" or "Important" for a notice or notification; nothing for a normal one. */
export function UrgencyChip({ urgency }: { urgency: string }) {
  if (urgency === 'critical') return <Chip tone="danger">Critical</Chip>;
  if (urgency === 'high') return <Chip tone="warn">Important</Chip>;
  return null;
}

/** A dot for something not read yet, with the word for screen readers. */
export function UnreadDot() {
  return (
    <span className="inline-flex items-center">
      <span aria-hidden="true" className="size-2.5 rounded-full bg-brand" />
      <span className="sr-only">New: </span>
    </span>
  );
}

/** A round tile with a person's first initial. */
export function Initial({ name }: { name: string }) {
  const letter = name.trim().charAt(0).toUpperCase() || '?';
  return (
    <span
      aria-hidden="true"
      className="grid size-10 shrink-0 place-items-center rounded-full bg-brand-soft font-bold text-brand"
    >
      {letter}
    </span>
  );
}
