// The frame of the public views (schedule link, display board): no sign-in, no menu, no person's
// data. Only what public_facility_schedule returned is ever rendered inside it.
import { LogoMark } from '@/experiences/ui/shell';

export function PublicFrame({
  children,
  wide = false,
}: {
  children: React.ReactNode;
  wide?: boolean;
}) {
  return (
    <div className="min-h-dvh bg-canvas px-4 py-6">
      <div className={`content mx-auto w-full ${wide ? 'max-w-none' : 'max-w-3xl'}`}>
        {children}
      </div>
      <p className="mt-8 flex items-center justify-center gap-2 text-center text-xs text-muted">
        <LogoMark className="size-5" /> Rec Reports
      </p>
    </div>
  );
}

/** One plain sentence for a link that does not work (wrong, rotated or turned off: never which). */
export function PublicNotAvailable() {
  return (
    <PublicFrame>
      <main className="card p-6">
        <h1>This link does not work</h1>
        <p>It may have been turned off or replaced. Ask the facility for the current link.</p>
      </main>
    </PublicFrame>
  );
}

export function PublicSlowDown() {
  return (
    <PublicFrame>
      <main className="card p-6">
        <h1>Too many visits right now</h1>
        <p>Wait a minute and reload the page.</p>
      </main>
    </PublicFrame>
  );
}

export function PublicError() {
  return (
    <PublicFrame>
      <main className="card p-6">
        <h1>Something went wrong</h1>
        <p>Reload the page in a minute.</p>
      </main>
    </PublicFrame>
  );
}
