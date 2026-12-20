import type { MetadataRoute } from 'next';

// The web app manifest. On iPhone and iPad, web push works only in a web app added to the Home
// Screen, and Safari opens a Home Screen icon as a web app (its own window, no address bar) only
// when the site has a manifest with display "standalone". Without this file the icon opened as a
// Safari tab, where "Turn on notifications on this device" cannot work.
export default function manifest(): MetadataRoute.Manifest {
  return {
    name: 'Rec Reports',
    short_name: 'Rec Reports',
    description: 'Operations platform for recreation facilities.',
    id: '/app',
    start_url: '/app',
    scope: '/',
    display: 'standalone',
    background_color: '#ffffff',
    theme_color: '#0b6b8a',
    icons: [
      { src: '/icons/icon-192.png', sizes: '192x192', type: 'image/png' },
      { src: '/icons/icon-512.png', sizes: '512x512', type: 'image/png' },
    ],
  };
}
