// The frame of the screens before sign-in (sign in, the code step, password reset, offline):
// the Rec Reports mark and one centred card. Plain content inside gets the usual look.
import { LogoMark } from './shell';

export function AuthFrame({ children }: { children: React.ReactNode }) {
  return (
    <div className="flex min-h-dvh flex-col items-center justify-center bg-canvas px-4 py-10">
      <div className="mb-6 flex items-center gap-3">
        <LogoMark className="size-11" />
        <span className="text-xl font-bold tracking-tight">Rec Reports</span>
      </div>
      <div className="content card w-full max-w-md p-6 sm:p-8 [&_button:not([class])]:w-full [&_input:not([class])]:max-w-none">
        {children}
      </div>
      <p className="mt-6 text-center text-xs text-muted">Operations for recreation facilities</p>
    </div>
  );
}
