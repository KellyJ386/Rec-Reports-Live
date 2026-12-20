'use client';

// Drag to move and drag the bottom edge to resize, in the day view, for people with
// facility_schedule edit. Wraps the server-drawn day grid and finds what is under the pointer by
// data attributes: blocks with data-drag-booking, their bottom edge data-drag-handle, and the
// column bodies data-drag-column. Pointer events only (no library), so mouse, pen and touch work
// the same way: a mouse or pen drags once it moves a few pixels; a finger presses and holds a
// block to pick it up (a plain swipe still scrolls the day), and drags the bottom edge at once.
// A tap is still a tap and opens the booking. On drop the server action sends update_booking with
// every database rule, and a refusal is shown in the database's words while the block snaps back.
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  useTransition,
  type ReactNode,
} from 'react';
import { useRouter } from 'next/navigation';
import { moveBookingAction } from '@/experiences/employee/actions/facility-move';
import {
  hitColumn,
  isChange,
  moveSpan,
  msToWindowPct,
  pastThreshold,
  pxToMs,
  resizeSpan,
  windowMs,
  type DayWindowMs,
  type Span,
} from './drag-math';

/** A booking that can be dragged: its own time lies inside the drawn window. */
export type DragItem = {
  id: string;
  spaceId: string;
  title: string;
  startAt: string;
  endAt: string;
  setupMinutes: number;
  cleanupMinutes: number;
};

type Props = {
  children: ReactNode;
  bounds: { start: string; end: string };
  startPct: number;
  endPct: number;
  timeZone: string;
  items: readonly DragItem[];
};

type Mode = 'move' | 'resize';

type Drag = {
  pointerId: number;
  pointerType: string;
  item: DragItem;
  mode: Mode;
  el: HTMLElement;
  x0: number;
  y0: number;
  active: boolean;
  holdTimer: ReturnType<typeof setTimeout> | null;
  orig: Span & { spaceId: string };
  next: Span & { spaceId: string };
};

type Ghost = {
  left: number;
  top: number;
  width: number;
  height: number;
  label: string;
  title: string;
  saving: boolean;
};

/** How long a finger holds a block before it is picked up (a gesture, not a delay on taps). */
const TOUCH_HOLD_MS = 350;
/** A finger that moves this far before the hold ends is scrolling. */
const TOUCH_SLOP_PX = 8;

export function DragLayer({ children, bounds, startPct, endPct, timeZone, items }: Props) {
  const router = useRouter();
  const wrap = useRef<HTMLDivElement>(null);
  const drag = useRef<Drag | null>(null);
  const suppressClick = useRef(false);
  const afterSave = useRef<(() => void) | null>(null);
  const [ghost, setGhost] = useState<Ghost | null>(null);
  const [message, setMessage] = useState<{ kind: 'error' | 'done'; text: string } | null>(null);
  const [pending, startTransition] = useTransition();

  const win = useMemo<DayWindowMs | null>(
    () => windowMs(bounds, { startPct, endPct }),
    [bounds, startPct, endPct],
  );
  const byId = useMemo(() => new Map(items.map((i) => [i.id, i])), [items]);
  const clock = useMemo(() => {
    try {
      return new Intl.DateTimeFormat('en-US', { timeZone, hour: 'numeric', minute: '2-digit' });
    } catch {
      return null;
    }
  }, [timeZone]);

  // When a save (and the refresh after it) is done, put the dragged block back to normal.
  useEffect(() => {
    if (!pending && afterSave.current) {
      afterSave.current();
      afterSave.current = null;
    }
  }, [pending]);

  const columns = useCallback(() => {
    const root = wrap.current;
    if (!root) return [];
    return Array.from(root.querySelectorAll<HTMLElement>('[data-drag-column]')).map((el) => {
      const r = el.getBoundingClientRect();
      return {
        spaceId: el.dataset.dragColumn ?? '',
        left: r.left,
        right: r.right,
        top: r.top,
        width: r.width,
        height: r.height,
      };
    });
  }, []);

  const ghostFor = useCallback(
    (d: Drag, saving: boolean): Ghost | null => {
      const root = wrap.current;
      if (!root || !win) return null;
      const col = columns().find((c) => c.spaceId === d.next.spaceId);
      if (!col) return null;
      const base = root.getBoundingClientRect();
      const holdStart = d.next.startMs - d.item.setupMinutes * 60_000;
      const holdEnd = d.next.endMs + d.item.cleanupMinutes * 60_000;
      const topPct = Math.max(0, msToWindowPct(holdStart, win));
      const bottomPct = Math.min(100, msToWindowPct(holdEnd, win));
      const label = clock
        ? `${clock.format(new Date(d.next.startMs))} to ${clock.format(new Date(d.next.endMs))}`
        : '';
      return {
        left: col.left - base.left + 4,
        width: Math.max(0, col.width - 8),
        top: col.top - base.top + (topPct / 100) * col.height,
        height: Math.max(12, ((bottomPct - topPct) / 100) * col.height),
        label,
        title: d.item.title,
        saving,
      };
    },
    [columns, win, clock],
  );

  const release = useCallback((d: Drag) => {
    if (d.holdTimer) clearTimeout(d.holdTimer);
    d.el.style.opacity = '';
    try {
      if (d.el.hasPointerCapture(d.pointerId)) d.el.releasePointerCapture(d.pointerId);
    } catch {
      // The element may be gone after a refresh.
    }
  }, []);

  const activate = useCallback(
    (d: Drag) => {
      d.active = true;
      d.holdTimer = null;
      d.el.style.opacity = '0.35';
      try {
        d.el.setPointerCapture(d.pointerId);
      } catch {
        // Capture is a nicety; the window listeners still follow the pointer.
      }
      setMessage(null);
      setGhost(ghostFor(d, false));
    },
    [ghostFor],
  );

  const commit = useCallback(
    (d: Drag) => {
      const next = d.next;
      setGhost(ghostFor(d, true));
      afterSave.current = () => {
        d.el.style.opacity = '';
        setGhost(null);
      };
      startTransition(async () => {
        const result = await moveBookingAction({
          booking_id: d.item.id,
          space_id: next.spaceId,
          start_at: new Date(next.startMs).toISOString(),
          end_at: new Date(next.endMs).toISOString(),
        }).catch(() => ({
          ok: false as const,
          message: 'Could not save. Check your connection and try again.',
        }));
        if (result.ok) {
          setMessage({ kind: 'done', text: d.mode === 'move' ? 'Moved.' : 'Saved.' });
          startTransition(() => router.refresh());
        } else {
          // Snap back: the block was never moved on the page, only dimmed.
          setMessage({ kind: 'error', text: result.message });
        }
      });
    },
    [ghostFor, router],
  );

  // Window listeners for the pointer that started a press.
  useEffect(() => {
    const onMove = (e: PointerEvent) => {
      const d = drag.current;
      if (!d || e.pointerId !== d.pointerId || !win) return;
      const dx = e.clientX - d.x0;
      const dy = e.clientY - d.y0;
      if (!d.active) {
        if (d.holdTimer) {
          // A finger still waiting to pick the block up: moving means scrolling.
          if (pastThreshold(dx, dy, TOUCH_SLOP_PX)) {
            release(d);
            drag.current = null;
          }
          return;
        }
        if (!pastThreshold(dx, dy)) return;
        activate(d);
      }
      e.preventDefault();
      const cols = columns();
      const height = cols[0]?.height ?? 0;
      const delta = pxToMs(dy, height, win);
      if (d.mode === 'move') {
        const span = moveSpan(d.orig, delta, win);
        const at = hitColumn(e.clientX, cols);
        const spaceId = at === null ? d.orig.spaceId : (cols[at]?.spaceId ?? d.orig.spaceId);
        d.next = { ...span, spaceId };
      } else {
        d.next = { ...resizeSpan(d.orig, delta, win), spaceId: d.orig.spaceId };
      }
      setGhost(ghostFor(d, false));
    };
    const onEnd = (e: PointerEvent) => {
      const d = drag.current;
      if (!d || e.pointerId !== d.pointerId) return;
      drag.current = null;
      if (!d.active) {
        release(d);
        return;
      }
      // The click that follows a drag must not open the booking.
      suppressClick.current = true;
      setTimeout(() => {
        suppressClick.current = false;
      }, 400);
      if (e.type === 'pointerup' && isChange(d.orig, d.next)) {
        if (d.holdTimer) clearTimeout(d.holdTimer);
        try {
          if (d.el.hasPointerCapture(d.pointerId)) d.el.releasePointerCapture(d.pointerId);
        } catch {
          // Already released.
        }
        commit(d);
      } else {
        release(d);
        setGhost(null);
      }
    };
    // A finger that picked a block up must not scroll the page (needs a non-passive listener).
    const onTouchMove = (e: TouchEvent) => {
      if (drag.current?.active) e.preventDefault();
    };
    window.addEventListener('pointermove', onMove, { passive: false });
    window.addEventListener('pointerup', onEnd);
    window.addEventListener('pointercancel', onEnd);
    const root = wrap.current;
    root?.addEventListener('touchmove', onTouchMove, { passive: false });
    return () => {
      window.removeEventListener('pointermove', onMove);
      window.removeEventListener('pointerup', onEnd);
      window.removeEventListener('pointercancel', onEnd);
      root?.removeEventListener('touchmove', onTouchMove);
    };
  }, [activate, columns, commit, ghostFor, release, win]);

  const onPointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (pending || drag.current || !win) return;
    if (e.pointerType === 'mouse' && e.button !== 0) return;
    const target = e.target as HTMLElement;
    const el = target.closest<HTMLElement>('[data-drag-booking]');
    const item = el ? byId.get(el.dataset.dragBooking ?? '') : undefined;
    if (!el || !item) return;
    const mode: Mode = target.closest('[data-drag-handle]') ? 'resize' : 'move';
    const startMs = Date.parse(item.startAt);
    const endMs = Date.parse(item.endAt);
    const orig = { startMs, endMs, spaceId: item.spaceId };
    const d: Drag = {
      pointerId: e.pointerId,
      pointerType: e.pointerType,
      item,
      mode,
      el,
      x0: e.clientX,
      y0: e.clientY,
      active: false,
      holdTimer: null,
      orig,
      next: { ...orig },
    };
    if (mode === 'resize') {
      // The edge is small and has touch-action: none, so it drags at once (and selects no text).
      e.preventDefault();
    } else if (e.pointerType === 'touch') {
      d.holdTimer = setTimeout(() => {
        if (drag.current === d) activate(d);
      }, TOUCH_HOLD_MS);
    }
    drag.current = d;
  };

  const onClickCapture = (e: React.MouseEvent) => {
    if (suppressClick.current) {
      e.preventDefault();
      e.stopPropagation();
      suppressClick.current = false;
    }
  };

  // A mouse drag on a link would start the browser's own link drag (and cancel the pointer).
  const onDragStart = (e: React.DragEvent) => {
    if ((e.target as HTMLElement).closest?.('[data-drag-booking]')) e.preventDefault();
  };

  const onContextMenu = (e: React.MouseEvent) => {
    // A press and hold on a phone opens no link menu while a block is being picked up.
    if (drag.current) e.preventDefault();
  };

  return (
    <div className="relative">
      <div aria-live="polite" className="empty:hidden">
        {message?.kind === 'error' ? (
          <p
            role="alert"
            className="mb-2 rounded-xl border border-danger bg-surface px-3 py-2 text-sm font-semibold text-danger"
          >
            {message.text}
          </p>
        ) : null}
        {message?.kind === 'done' ? (
          <p className="mb-2 rounded-xl bg-surface-2 px-3 py-2 text-sm text-ink">{message.text}</p>
        ) : null}
      </div>
      <div
        ref={wrap}
        className="relative"
        onPointerDown={onPointerDown}
        onClickCapture={onClickCapture}
        onContextMenu={onContextMenu}
        onDragStart={onDragStart}
      >
        {children}
        {ghost ? (
          <div
            aria-hidden="true"
            className="pointer-events-none absolute z-30 overflow-hidden rounded-lg border-2 border-dashed border-ink bg-surface/90 px-2 py-1 text-xs leading-tight shadow-lg"
            style={{ left: ghost.left, top: ghost.top, width: ghost.width, height: ghost.height }}
          >
            <strong className="block truncate">{ghost.title}</strong>
            <span className="block truncate">{ghost.label}</span>
            {ghost.saving ? <em className="block truncate text-muted">Saving...</em> : null}
          </div>
        ) : null}
      </div>
    </div>
  );
}
