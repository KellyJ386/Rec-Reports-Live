// Pure parsing of the maintenance form fields (kept out of the 'use server' files, which may
// export only async functions). The domain schemas then check every limit. Nothing here logs or
// repeats a summary, a note or a reason.
/** A blank text box means "none". */
export function blankToNull(text: string): string | null {
  const t = text.trim();
  return t === '' ? null : t;
}

/** A whole number from a text box; NaN (refused by the schema) for anything else. */
export function wholeNumber(text: string): number {
  const t = text.trim();
  return /^\d{1,5}$/.test(t) ? Number(t) : Number.NaN;
}

/** A date input (YYYY-MM-DD) or blank (null). Anything else stays as typed, so the schema names it. */
export function dateOrNull(text: string): string | null {
  const t = text.trim();
  return t === '' ? null : t;
}
