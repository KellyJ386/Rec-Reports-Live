// ISO weekday numbers as the rate cards store them: Monday is 1, Sunday is 7.
export const PRIME_DAYS = [
  { value: 1, label: 'Mon' },
  { value: 2, label: 'Tue' },
  { value: 3, label: 'Wed' },
  { value: 4, label: 'Thu' },
  { value: 5, label: 'Fri' },
  { value: 6, label: 'Sat' },
  { value: 7, label: 'Sun' },
] as const;

export function primeDayLabel(day: number): string {
  return PRIME_DAYS.find((d) => d.value === day)?.label ?? '?';
}
