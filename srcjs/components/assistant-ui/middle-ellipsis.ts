// Middle-ellipsis path fitting shared by the end-of-turn card rows and the Files
// tab path line, moved out of file-preview-ui.tsx unchanged (0.5.9.9018).
import { createContext, useCallback, useContext, useLayoutEffect, useMemo, useRef, useState } from "react";
import { middleEllipsis } from "@/file-preview";

// Shared canvas for measuring the path (one per page; measured only on resize).
let measureContext: CanvasRenderingContext2D | null | undefined;
function measurer(font: string): (text: string) => number {
  if (measureContext === undefined) {
    try { measureContext = document.createElement("canvas").getContext("2d"); } catch { measureContext = null; }
  }
  const context = measureContext;
  if (!context) return (text) => text.length * 7;
  return (text) => { context.font = font; return context.measureText(text).width; };
}

/** Calls `onWidth` with an element's content-box width (px, floored) when it changes. */
type WidthWatch = (element: Element, onWidth: (width: number) => void) => () => void;
// 0.5.8.9038: one ResizeObserver per end-of-turn card for all its rows (not one per row).
export const WidthWatchContext = createContext<WidthWatch | null>(null);

/** A WidthWatch backed by one ResizeObserver, created on first use, disconnected on unmount. */
export function useWidthWatch(): WidthWatch {
  const state = useRef<{ observer: ResizeObserver; callbacks: Map<Element, (width: number) => void> } | null>(null);
  useLayoutEffect(() => () => {
    state.current?.observer.disconnect();
    state.current = null;
  }, []);
  return useCallback((element, onWidth) => {
    if (typeof ResizeObserver === "undefined") return () => {};
    if (!state.current) {
      const callbacks = new Map<Element, (width: number) => void>();
      const observer = new ResizeObserver((entries) => {
        for (const entry of entries) callbacks.get(entry.target)?.(Math.floor(entry.contentRect.width));
      });
      state.current = { observer, callbacks };
    }
    const current = state.current;
    current.callbacks.set(element, onWidth);
    current.observer.observe(element);
    return () => {
      if (current.callbacks.get(element) === onWidth) current.callbacks.delete(element);
      current.observer.unobserve(element);
    };
  }, []);
}

/** Content-box width, as ResizeObserver's contentRect reports it (floored the same way). */
function contentWidth(element: HTMLElement): number {
  const style = getComputedStyle(element);
  const px = (value: string) => Number.parseFloat(value) || 0;
  return Math.floor(element.getBoundingClientRect().width - px(style.paddingLeft) - px(style.paddingRight)
    - px(style.borderLeftWidth) - px(style.borderRightWidth));
}

/**
 * `path` shortened in the middle to the width of the box (`boxRef`), measured with
 * the font of `textRef`. It is measured once before the first paint, then only when
 * the width changes (a ResizeObserver, shared by the rows of an end-of-turn card),
 * never on each render. The box must get its width from its container (flex-1 / grid
 * cell), not from the text, or each shortening would shrink it again.
 * 0.5.8.9038: a row shown by "Show N more" painted the end-truncated path for one
 * frame (the observer's first callback renders after the paint), then the shortened one.
 */
export function useMiddleEllipsis<B extends HTMLElement, T extends HTMLElement>(path: string, enabled = true) {
  const boxRef = useRef<B>(null);
  const textRef = useRef<T>(null);
  const [fit, setFit] = useState<{ width: number; font: string } | null>(null);
  const shared = useContext(WidthWatchContext);
  const own = useWidthWatch();
  const watch = shared ?? own;
  useLayoutEffect(() => {
    const box = boxRef.current;
    if (!box) return undefined;
    const measure = (width: number) => {
      const font = getComputedStyle(textRef.current ?? box).font;
      setFit((previous) => (previous && previous.width === width && previous.font === font ? previous : { width, font }));
    };
    // Before paint: a state update in a layout effect renders again synchronously.
    const width = contentWidth(box);
    if (width > 0) measure(width);
    return watch(box, measure);
  }, [watch]);
  const shown = useMemo(() => (enabled && fit && fit.width > 0
    ? middleEllipsis(path, fit.width, measurer(fit.font)) : path), [path, fit, enabled]);
  return { boxRef, textRef, shown };
}
