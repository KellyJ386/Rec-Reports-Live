'use client';

// "Turn on notifications on this device": registers /sw.js, asks permission, subscribes to web
// push and saves the subscription through a Server Action. This is the one place a client
// component is needed, because only the browser can do those steps. Nothing is stored in the
// browser; the endpoint and keys go straight to the server.
import { useEffect, useState } from 'react';
import type { DeviceResult } from './actions/notifications';
import { failureMessage, pushSupport, withTimeout } from './push-support';

type Props = {
  /** NEXT_PUBLIC_VAPID_PUBLIC_KEY, read on the server and passed in. */
  vapidPublicKey: string;
  /**
   * How many devices the server has for this person. When it is 0 a subscription found in this
   * browser belongs to someone else (or to nobody), so the button is offered instead of "on".
   */
  knownDevices: number;
  save: (input: {
    endpoint: string;
    p256dh: string;
    auth: string;
    userAgent?: string;
  }) => Promise<DeviceResult>;
  remove: (input: { endpoint: string }) => Promise<DeviceResult>;
};

type Status = 'checking' | 'unsupported' | 'ios-home-screen' | 'blocked' | 'off' | 'on';

// How long each step may take before the person is told what went wrong. The permission question
// waits for the person, so it gets longer.
const PERMISSION_MS = 60_000;
const STEP_MS = 20_000;

function keyToBytes(base64Url: string): Uint8Array<ArrayBuffer> {
  const padded = base64Url
    .replace(/-/g, '+')
    .replace(/_/g, '/')
    .padEnd(Math.ceil(base64Url.length / 4) * 4, '=');
  const raw = atob(padded);
  const bytes = new Uint8Array(new ArrayBuffer(raw.length));
  for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
  return bytes;
}

function deviceSupport() {
  const nav = navigator as Navigator & { standalone?: boolean };
  return pushSupport({
    userAgent: nav.userAgent,
    platform: nav.platform,
    maxTouchPoints: nav.maxTouchPoints ?? 0,
    standalone:
      window.matchMedia?.('(display-mode: standalone)').matches || nav.standalone === true,
    hasServiceWorker: 'serviceWorker' in nav,
    hasPushManager: 'PushManager' in window,
    hasNotification: 'Notification' in window,
  });
}

export function PushToggle({ vapidPublicKey, knownDevices, save, remove }: Props) {
  const [status, setStatus] = useState<Status>('checking');
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    let cancelled = false;
    async function check() {
      const support = deviceSupport();
      if (support !== 'ok') {
        if (!cancelled)
          setStatus(support === 'ios-home-screen' ? 'ios-home-screen' : 'unsupported');
        return;
      }
      if (Notification.permission === 'denied') {
        if (!cancelled) setStatus('blocked');
        return;
      }
      try {
        const registration = await navigator.serviceWorker.getRegistration('/sw.js');
        const existing = registration ? await registration.pushManager.getSubscription() : null;
        if (!cancelled) setStatus(existing && knownDevices > 0 ? 'on' : 'off');
      } catch {
        if (!cancelled) setStatus('off');
      }
    }
    void check();
    return () => {
      cancelled = true;
    };
    // knownDevices is read once per page load on purpose.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  async function turnOn() {
    setBusy(true);
    setMessage('');
    let step = 'permission';
    try {
      // Asked first, straight from the tap: Safari shows the question only during a tap.
      const permission = await withTimeout(Notification.requestPermission(), PERMISSION_MS, step);
      if (permission === 'denied') {
        setStatus('blocked');
        return;
      }
      if (permission !== 'granted') {
        setMessage('You closed the question without choosing. Tap the button to try again.');
        return;
      }
      step = 'service worker';
      const registration = await withTimeout(
        navigator.serviceWorker.register('/sw.js'),
        STEP_MS,
        step,
      );
      await withTimeout(navigator.serviceWorker.ready, STEP_MS, step);
      // A browser keeps one push endpoint per site, shared by whoever signs in on it. If an
      // endpoint is left over (the previous person did not sign out cleanly, or turned it on
      // here), drop it so this person gets a new endpoint. The old endpoint then stops working
      // at the push service, so the previous person's saved row can no longer reach this device.
      step = 'subscribe';
      const leftover = await withTimeout(registration.pushManager.getSubscription(), STEP_MS, step);
      if (leftover) await leftover.unsubscribe().catch(() => false);
      const subscription = await withTimeout(
        registration.pushManager.subscribe({
          userVisibleOnly: true,
          applicationServerKey: keyToBytes(vapidPublicKey),
        }),
        STEP_MS,
        step,
      );
      step = 'save';
      const json = subscription.toJSON();
      const result = await save({
        endpoint: json.endpoint ?? '',
        p256dh: json.keys?.p256dh ?? '',
        auth: json.keys?.auth ?? '',
        userAgent: navigator.userAgent,
      });
      if (!result.ok) {
        await subscription.unsubscribe().catch(() => false);
        setMessage(result.message);
        return;
      }
      setStatus('on');
      setMessage(result.message);
    } catch (error) {
      setMessage(failureMessage(step, error));
    } finally {
      setBusy(false);
    }
  }

  async function turnOff() {
    setBusy(true);
    setMessage('');
    try {
      const registration = await navigator.serviceWorker.getRegistration('/sw.js');
      const subscription = registration ? await registration.pushManager.getSubscription() : null;
      if (subscription) {
        const result = await remove({ endpoint: subscription.endpoint });
        if (!result.ok) {
          setMessage(result.message);
          return;
        }
        await subscription.unsubscribe().catch(() => false);
      }
      setStatus('off');
      setMessage('Notifications are off for this device.');
    } catch {
      setMessage('Notifications could not be turned off. Try again.');
    } finally {
      setBusy(false);
    }
  }

  return (
    <div>
      {status === 'checking' ? <p>Checking this device...</p> : null}
      {status === 'unsupported' ? (
        <p>
          This browser cannot show notifications. Try another browser, or add the app to your home
          screen.
        </p>
      ) : null}
      {status === 'ios-home-screen' ? (
        <div>
          <p>On iPhone and iPad, notifications work only from the Home Screen app:</p>
          <ol>
            <li>In Safari, tap Share, then Add to Home Screen, then Add.</li>
            <li>Open Rec Reports from the new icon and sign in.</li>
            <li>Come back to this page and turn notifications on.</li>
          </ol>
        </div>
      ) : null}
      {status === 'blocked' ? (
        <p>
          Notifications are blocked for this site. On iPhone: Settings, Notifications, Rec Reports,
          Allow Notifications. Elsewhere: allow them in the browser settings. Then reload this page.
        </p>
      ) : null}
      {status === 'off' ? (
        <button type="button" onClick={turnOn} disabled={busy}>
          {busy ? 'Setting up this device...' : 'Turn on notifications on this device'}
        </button>
      ) : null}
      {status === 'on' ? (
        <>
          <p>Notifications are on for this device.</p>
          <button type="button" onClick={turnOff} disabled={busy}>
            Turn off notifications on this device
          </button>
        </>
      ) : null}
      {message ? <p role="status">{message}</p> : null}
    </div>
  );
}
