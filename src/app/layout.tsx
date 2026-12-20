import type { Metadata } from 'next';
import './globals.css';

export const metadata: Metadata = {
  title: 'Rec Reports',
  description: 'Operations platform for recreation facilities.',
  // With src/app/manifest.ts, a Home Screen icon on iPhone opens as a web app (needed for push).
  appleWebApp: { capable: true, title: 'Rec Reports', statusBarStyle: 'default' },
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
