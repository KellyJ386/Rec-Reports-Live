'use client';

// Witnesses and people involved: rows that can be added (up to 20) and removed. Plain inputs,
// named party_<field>_<n>; the server reads them with partiesFromForm and checks every one.
import { useContext, useState } from 'react';
import { RestoredPartiesContext } from './restore-context';

const MAX = 20;

export function PartiesEditor() {
  // A resumed draft remounts this editor with its rows (see OfflineFillForm).
  const restored = useContext(RestoredPartiesContext);
  const [rows, setRows] = useState<number[]>(() => (restored ?? []).slice(0, MAX));
  const [next, setNext] = useState(() => Math.max(0, ...(restored ?? [])) + 1);
  return (
    <fieldset>
      <legend>Witnesses and people involved (up to {MAX})</legend>
      {rows.map((n) => (
        <div key={n}>
          <p>
            <label>
              Name <input name={`party_name_${n}`} maxLength={200} autoComplete="off" />
            </label>
          </p>
          <p>
            <label>
              Who they are{' '}
              <select name={`party_role_${n}`} defaultValue="witness">
                <option value="witness">Saw it happen</option>
                <option value="involved">Was involved</option>
              </select>
            </label>
          </p>
          <p>
            <label>
              Phone (optional) <input name={`party_phone_${n}`} type="tel" maxLength={40} />
            </label>
          </p>
          <p>
            <label>
              Email (optional) <input name={`party_email_${n}`} type="email" maxLength={254} />
            </label>
          </p>
          <p>
            <label>
              <input type="checkbox" name={`party_minor_${n}`} value="yes" /> Under 18
            </label>
          </p>
          <p>
            <button type="button" onClick={() => setRows(rows.filter((r) => r !== n))}>
              Remove this person
            </button>
          </p>
        </div>
      ))}
      {rows.length < MAX ? (
        <p>
          <button
            type="button"
            onClick={() => {
              setRows([...rows, next]);
              setNext(next + 1);
            }}
          >
            Add a person
          </button>
        </p>
      ) : (
        <p>That is the most people a report can hold.</p>
      )}
    </fieldset>
  );
}
