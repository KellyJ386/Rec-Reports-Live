'use client';

// The map point of a location (latitude and longitude) for the location check, with "Use this
// device's location": stand at the facility, tap it, and the two boxes fill in. The reading is
// only written into the form fields; nothing is stored on the device. Inputs are uncontrolled so
// the ActionForm can put typed values back after a refusal.
import { useRef, useState } from 'react';

export function MapPointFields({
  latitude,
  longitude,
}: {
  latitude: number | null;
  longitude: number | null;
}) {
  const lat = useRef<HTMLInputElement>(null);
  const lng = useRef<HTMLInputElement>(null);
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);

  function useHere() {
    if (!('geolocation' in navigator)) {
      setNote('This device cannot share its location. Type the numbers instead.');
      return;
    }
    setBusy(true);
    setNote('Finding where you are...');
    navigator.geolocation.getCurrentPosition(
      (p) => {
        if (lat.current) lat.current.value = p.coords.latitude.toFixed(6);
        if (lng.current) lng.current.value = p.coords.longitude.toFixed(6);
        setNote(`Got it (within about ${Math.round(p.coords.accuracy)} metres). Save to keep it.`);
        setBusy(false);
      },
      () => {
        setNote(
          'Could not get the location. Allow location for this website, or type the numbers.',
        );
        setBusy(false);
      },
      { enableHighAccuracy: true, timeout: 10000, maximumAge: 0 },
    );
  }

  return (
    <>
      <p>
        <label>
          Latitude
          <input
            ref={lat}
            name="latitude"
            inputMode="decimal"
            autoComplete="off"
            defaultValue={latitude ?? ''}
          />
        </label>
      </p>
      <p>
        <label>
          Longitude
          <input
            ref={lng}
            name="longitude"
            inputMode="decimal"
            autoComplete="off"
            defaultValue={longitude ?? ''}
          />
        </label>
      </p>
      <p>
        <button type="button" className="btn btn-secondary" disabled={busy} onClick={useHere}>
          Use this device&apos;s location
        </button>{' '}
        <span role="status" className="text-sm text-muted">
          {note}
        </span>
      </p>
    </>
  );
}
