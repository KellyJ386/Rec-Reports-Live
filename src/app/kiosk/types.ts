// What the kiosk's Server Actions send back to the PIN pad. Plain data only (no PIN, no token).
export type KioskOpen = {
  punchId: string;
  /** "Wed, Jun 10, 9:05 AM", in the location's zone. */
  since: string;
  /** The open punch is at this kiosk's location (so it can be closed here). */
  here: boolean;
  where: string;
};

export type KioskCheckState =
  | { status: 'ready'; name: string; open: KioskOpen | null }
  /** A wrong PIN: try again on the same pad. */
  | { status: 'wrong'; message: string }
  /** A lock or a turned-off PIN: show it, then back to the names. */
  | { status: 'locked'; message: string }
  | { status: 'error'; message: string }
  | { status: 'not_set_up'; message: string };

export type KioskPunchState =
  | { status: 'done'; message: string }
  | { status: 'wrong'; message: string }
  | { status: 'locked'; message: string }
  | { status: 'error'; message: string }
  | { status: 'not_set_up'; message: string };
