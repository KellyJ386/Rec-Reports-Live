'use client';

// Opens the browser's print dialog. The page's print CSS (globals.css) hides the app frame.
export function PrintButton() {
  return (
    <button type="button" className="btn btn-primary no-print" onClick={() => window.print()}>
      Print
    </button>
  );
}
