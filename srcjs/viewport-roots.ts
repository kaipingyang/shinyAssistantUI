// IntersectionObserver roots for viewport-lazy rendering (Plans 178-180).
//
// With the implicit root (document viewport), `rootMargin` only expands the top-level
// viewport while every scrollable ancestor (the thread viewport, inner tool regions)
// still clips the target, so the margin never pre-loads anything inside the chat.
// Observing against the right scroll container makes the margin effective.

const THREAD_VIEWPORT = "[data-slot=aui_thread-viewport]";

/** The chat's scrolling viewport (cards, html frames), or null outside a thread. */
export function threadScrollRoot(element: Element | null): Element | null {
  return element?.closest(THREAD_VIEWPORT) ?? null;
}

/**
 * The nearest ancestor that actually scrolls vertically (e.g. a Write/Edit inner
 * region), else the thread viewport. `overflow-x: auto` alone computes overflow-y
 * to auto as well, so a non-overflowing box must not be taken as the root.
 */
export function nearestScrollRoot(element: Element | null): Element | null {
  let current = element?.parentElement ?? null;
  while (current) {
    if (current.matches(THREAD_VIEWPORT)) return current;
    const overflowY = typeof getComputedStyle === "function" ? getComputedStyle(current).overflowY : "";
    if ((overflowY === "auto" || overflowY === "scroll") &&
        current.scrollHeight > current.clientHeight + 1) return current;
    current = current.parentElement;
  }
  return null;
}

export const NEAR_VIEWPORT_MARGIN = "600px 0px";
