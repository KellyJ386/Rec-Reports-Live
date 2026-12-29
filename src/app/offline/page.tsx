// The page the service worker shows when there is no connection and no kept copy of the page
// asked for. Static: it holds nobody's data, so the worker keeps it from install onward.
import { AuthFrame } from '@/experiences/ui/auth-frame';
export const metadata = { title: 'Offline | Rec Reports' };
export const dynamic = 'force-static';

export default function OfflinePage() {
  return (
    <AuthFrame>
      <main>
        <h1>You are offline</h1>
        <p>This page needs a connection. Pages you opened before still work:</p>
        {/* Plain links on purpose: a full page load lets the service worker answer from its copy. */}
        <ul>
          <li>
            <a href="/app">Home</a>
          </li>
          <li>
            {/* eslint-disable-next-line @next/next/no-html-link-for-pages */}
            <a href="/app/checklists">Checklists</a>
          </li>
          <li>
            {/* eslint-disable-next-line @next/next/no-html-link-for-pages */}
            <a href="/app/schedule/mine">My shifts</a>
          </li>
        </ul>
        <p>
          A form you already had open is kept when you press Save, and goes when you are back
          online.
        </p>
        <p>An accident report needs a connection.</p>
      </main>
    </AuthFrame>
  );
}
