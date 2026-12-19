// Puts saved values back into a form (resuming an incident draft). Browser only. Hidden fields
// (the location, the submission id, React's action fields) keep what the page rendered.
import type { Entry } from './queue-logic';

export function fillForm(form: HTMLFormElement, entries: readonly Entry[]): void {
  const byName = new Map<string, string[]>();
  for (const [name, value] of entries) byName.set(name, [...(byName.get(name) ?? []), value]);
  for (const el of Array.from(form.elements)) {
    if (!(
      el instanceof HTMLInputElement ||
      el instanceof HTMLSelectElement ||
      el instanceof HTMLTextAreaElement
    ))
      continue;
    if (!el.name || (el instanceof HTMLInputElement && el.type === 'hidden')) continue;
    const values = byName.get(el.name);
    if (el instanceof HTMLInputElement && (el.type === 'radio' || el.type === 'checkbox')) {
      el.checked = values ? values.includes(el.value) : false;
    } else if (el instanceof HTMLSelectElement && el.multiple) {
      for (const o of Array.from(el.options))
        o.selected = values ? values.includes(o.value) : false;
    } else if (values) {
      el.value = values[0] ?? '';
    }
  }
}
