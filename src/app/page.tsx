import { AuthFrame } from '@/experiences/ui/auth-frame';
import Link from 'next/link';

export default function HomePage() {
  return (
    <AuthFrame>
      <main>
        <h1>Rec Reports</h1>
        <p>
          An operations platform for recreation facilities: communications, tasks, checklists,
          incidents, and the facility and staff schedules.
        </p>
        <p>
          <Link href="/sign-in" className="btn btn-primary btn-lg mt-2 w-full">
            Sign in
          </Link>
        </p>
      </main>
    </AuthFrame>
  );
}
