// Pure checks for the "Turn on notifications on this device" button (push-toggle.tsx), kept apart
// so they can be tested without a browser.

export type PushSupport = 'ok' | 'ios-home-screen' | 'unsupported';

export type PushEnvironment = {
  userAgent: string;
  platform: string;
  maxTouchPoints: number;
  /** display-mode: standalone, or Safari's navigator.standalone. */
  standalone: boolean;
  hasServiceWorker: boolean;
  hasPushManager: boolean;
  hasNotification: boolean;
};

/** iPhone, iPod or iPad (iPadOS reports itself as a Mac with a touch screen). */
export function isAppleMobile(
  env: Pick<PushEnvironment, 'userAgent' | 'platform' | 'maxTouchPoints'>,
): boolean {
  if (/iPad|iPhone|iPod/.test(env.userAgent)) return true;
  return env.platform === 'MacIntel' && env.maxTouchPoints > 1;
}

/**
 * On iPhone and iPad, web push works only in a web app opened from the Home Screen. In a Safari
 * tab the APIs are missing (or the permission question never appears), so the person is told how
 * to add the app instead of being shown a button that cannot work.
 */
export function pushSupport(env: PushEnvironment): PushSupport {
  if (isAppleMobile(env) && !env.standalone) return 'ios-home-screen';
  if (!env.hasServiceWorker || !env.hasPushManager || !env.hasNotification) return 'unsupported';
  return 'ok';
}

export class StepTimeout extends Error {
  constructor(readonly step: string) {
    super(`Timed out: ${step}`);
    this.name = 'StepTimeout';
  }
}

/** Rejects with StepTimeout when `promise` has not settled after `ms`. */
export function withTimeout<T>(promise: Promise<T>, ms: number, step: string): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => reject(new StepTimeout(step)), ms);
    promise.then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      (error: unknown) => {
        clearTimeout(timer);
        reject(error);
      },
    );
  });
}

/** A short, plain reason for a failed step, with the browser's error name for support. */
export function failureMessage(step: string, error: unknown): string {
  const name =
    error instanceof StepTimeout
      ? 'no answer from the phone'
      : error instanceof Error && error.name
        ? error.name
        : 'unknown error';
  return `This device could not be set up for notifications (${step}: ${name}). Close the app fully, open it again and try once more.`;
}
