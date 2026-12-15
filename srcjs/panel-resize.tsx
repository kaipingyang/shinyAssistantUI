// 0.5.8.9009: user-resizable side panels (thread sidebar, inspector drawer).
// A panel keeps its built-in default width until the user drags its edge; the dragged
// width is clamped to a range and reset by a double click. The sidebar remembers it in
// localStorage (usePanelWidth); since 0.5.8.9051 the drawer keeps a drag only for the
// current tab and opening (inspector.tsx) and clears its old keys (clearPanelWidth). Only the panel re-renders while dragging; the chat column flexes.
// Drag ranges keep the chat column at least CHAT_MIN_WIDTH wide; the CSS width formulas
// also cap each panel by the other panel's published width when the window shrinks.
import {
  useCallback, useLayoutEffect, useRef, useState,
  type FC, type KeyboardEvent, type PointerEvent, type RefObject,
} from "react";

export type PanelWidthRange = { min: number; max: number };

const STORAGE_PREFIX = "aui-panel-width:v1:";
export const KEY_STEP = 16;
export const CHAT_MIN_WIDTH = 360;

export const clampWidth = (width: number, range: PanelWidthRange): number =>
  Math.round(Math.min(Math.max(width, range.min), Math.max(range.min, range.max)));

export function readPanelWidth(key: string): number | null {
  try {
    const raw = window.localStorage.getItem(STORAGE_PREFIX + key);
    if (raw === null) return null;
    const value = Number(raw);
    return Number.isFinite(value) && value > 0 ? value : null;
  } catch {
    return null;
  }
}

function writePanelWidth(key: string, width: number | null): void {
  try {
    if (width === null) window.localStorage.removeItem(STORAGE_PREFIX + key);
    else window.localStorage.setItem(STORAGE_PREFIX + key, String(Math.round(width)));
  } catch {
    // Storage blocked or full: the width still applies for this page.
  }
}

/** Forget a remembered width (e.g. a key a panel no longer uses). */
export function clearPanelWidth(key: string): void {
  writePanelWidth(key, null);
}

export type SetPanelWidth = (width: number | null, persist?: boolean) => void;

/**
 * A remembered panel width; `null` means "use the panel's default". Drag frames pass
 * `persist = false` so localStorage is written once, when the drag ends.
 */
export function usePanelWidth(key: string): [number | null, SetPanelWidth] {
  // Keyed state: switching panels (e.g. a wide tab) reads the other width in the same render.
  const [state, setState] = useState(() => ({ key, width: readPanelWidth(key) }));
  let width = state.width;
  if (state.key !== key) {
    width = readPanelWidth(key);
    setState({ key, width });
  }
  const setWidth = useCallback<SetPanelWidth>((next, persist = true) => {
    setState({ key, width: next });
    if (persist) writePanelWidth(key, next);
  }, [key]);
  return [width, setWidth];
}

/** Width a sibling panel takes from the row (0 when absent or floating over the chat). */
export function rowShare(element: Element | null | undefined): number {
  if (!(element instanceof HTMLElement)) return 0;
  if (window.getComputedStyle(element).position === "absolute") return 0;
  return element.getBoundingClientRect().width;
}

/**
 * Publish a panel's width on the widget root as a CSS variable, so the other panel's
 * width formula can keep the chat column at least CHAT_MIN_WIDTH wide. Setting a style
 * property does not re-render React.
 */
export function usePublishedWidth(
  panel: RefObject<HTMLElement | null>, name: string, value: string | null,
): void {
  useLayoutEffect(() => {
    const root = panel.current?.parentElement;
    if (!root || value === null) return undefined;
    root.style.setProperty(name, value);
    return () => { root.style.removeProperty(name); };
  }, [panel, name, value]);
}

/**
 * Vertical drag handle on a panel edge. `edge="end"` sits on the panel's right edge (the
 * sidebar: dragging right widens it); `edge="start"` on its left edge (the drawer: dragging
 * left widens it). `current()` returns the panel's rendered width when the drag starts.
 */
export const PanelResizer: FC<{
  edge: "start" | "end";
  label: string;
  current: () => number;
  range: () => PanelWidthRange;
  onResize: SetPanelWidth;
  slot: string;
  /** The remembered width, for aria-valuenow (absent while the default applies). */
  value?: number | null;
}> = ({ edge, label, current, range, onResize, slot, value }) => {
  const drag = useRef<{ startX: number; startWidth: number; frame: number | null; next: number; moved: boolean } | null>(null);
  const [active, setActive] = useState(false);
  const direction = edge === "end" ? 1 : -1;

  const onPointerDown = (event: PointerEvent<HTMLDivElement>) => {
    if (event.button !== 0) return;
    event.preventDefault();
    event.currentTarget.setPointerCapture?.(event.pointerId);
    const startWidth = current();
    drag.current = { startX: event.clientX, startWidth, frame: null, next: startWidth, moved: false };
    setActive(true);
  };
  const onPointerMove = (event: PointerEvent<HTMLDivElement>) => {
    const state = drag.current;
    if (!state) return;
    state.next = clampWidth(state.startWidth + direction * (event.clientX - state.startX), range());
    state.moved = true;
    if (state.frame !== null) return;
    state.frame = window.requestAnimationFrame(() => {
      if (!drag.current) return;
      drag.current.frame = null;
      onResize(drag.current.next, false);
    });
  };
  const end = (event: PointerEvent<HTMLDivElement>) => {
    const state = drag.current;
    if (!state) return;
    if (state.frame !== null) window.cancelAnimationFrame(state.frame);
    drag.current = null;
    setActive(false);
    event.currentTarget.releasePointerCapture?.(event.pointerId);
    if (state.moved) onResize(state.next, true);
  };
  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
    event.preventDefault();
    const sign = event.key === "ArrowRight" ? 1 : -1;
    onResize(clampWidth(current() + sign * direction * KEY_STEP, range()));
  };
  const bounds = range();
  return (
    <div
      role="separator"
      aria-orientation="vertical"
      aria-label={label}
      aria-valuemin={bounds.min}
      aria-valuemax={bounds.max}
      aria-valuenow={value ?? undefined}
      tabIndex={0}
      title={`${label} (double-click to reset)`}
      data-slot={slot}
      data-active={active ? "true" : undefined}
      onPointerDown={onPointerDown}
      onPointerMove={onPointerMove}
      onPointerUp={end}
      onPointerCancel={end}
      onDoubleClick={() => onResize(null)}
      onKeyDown={onKeyDown}
      className={[
        "aui-panel-resizer absolute inset-y-0 z-30 w-[7px] cursor-col-resize touch-none select-none",
        edge === "end" ? "end-0" : "start-0",
      ].join(" ")}
    />
  );
};
