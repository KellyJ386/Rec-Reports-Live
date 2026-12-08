// Where a clock form goes back to: one of the screens that show the clock, never a typed path.
const BACK = ['/app', '/app/time', '/app/schedule'] as const;

export function backPath(value: string): (typeof BACK)[number] {
  return (BACK as readonly string[]).includes(value) ? (value as (typeof BACK)[number]) : '/app';
}
