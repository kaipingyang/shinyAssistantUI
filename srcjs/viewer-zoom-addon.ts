// OPT-024 (addin only): "Fullscreen / Exit fullscreen" for the RStudio Viewer pane.
// R declares config.addons.viewerZoom {version: 1} only when the page is shown in the
// Viewer pane with rstudioapi available. A click sends `<id>_viewer_zoom`
// {action: "zoom" | "restore", requestId}; R runs RStudio's layoutZoomViewer /
// layoutEndZoom and answers `<id>:viewer-zoom-result` {requestId, action, ok, error?}.
//
// 0.5.8.9037: the state comes from the IDE's actual layout whenever the page can read it.
// In Workbench the page and the IDE share an origin (the Viewer frame is the page's
// window.frameElement), so the page compares the IDE pane that holds the frame
// (`.windowframe`) with the IDE's main work area (`.gwt-SplitLayoutPanel-Workbench`).
// ResizeObservers on the frame, the pane and the work area re-check only when a size
// changes, so RStudio's own controls (Sidebar's Maximize/Restore, Ctrl+Shift+9/0,
// View > Panes, layoutZoomSidebar) keep the button right. Measured in a real RStudio
// 2026.10.1 (work area 1484 x 876 in a 1500 x 950 window):
//   pane normal 675 x 570, zoomed 1481 x 876; pane's own vertical Maximize 675 x 842;
//   column splitter dragged far left 1458 x 570;
//   Sidebar normal 400 x 876, zoomed (Maximize Sidebar = layoutZoomSidebar = layoutZoomViewer) 1469 x 876.
// Zoomed = pane width >= 95 % and height >= 98 % of the work area. The pane's CSS
// classes are not used: after "Maximize Sidebar" + layoutEndZoom the Sidebar keeps
// `windowframe-maximized` at its normal size.
// When the parent cannot be read (cross-origin, e.g. a standalone RStudio without the
// proxy), the state is ours as before: flipped on a successful reply, and reset when the
// page shrinks back to its pre-zoom size after a confirmed zoom.
import { useCallback, useEffect, useMemo, useRef, useState } from "react";

declare const Shiny: {
  setInputValue: (id: string, value: unknown, opts?: { priority?: string }) => void;
  addCustomMessageHandler: (type: string, handler: (data: unknown) => void) => void;
};

export type ViewerZoomAction = "zoom" | "restore";

export type ViewerZoomView = {
  zoomed: boolean;
  pending: boolean;
  /** "layout": read from the IDE's layout; "local": our own record (parent not readable). */
  source: ViewerZoomSource;
  error?: string;
  toggle: () => void;
};

export type ViewerZoomSource = "layout" | "local";

export const VIEWER_ZOOM_TIMEOUT_MS = 8000;
export const ZOOMED_MIN_WIDTH = 0.95;
export const ZOOMED_MIN_HEIGHT = 0.98;
const PANE_SELECTOR = ".windowframe";
const WORKBENCH_SELECTOR = ".gwt-SplitLayoutPanel-Workbench";
const CONFIRM_GROWTH = 1.25;
const RESTORED_SLACK = 1.1;

export function parseViewerZoomAddon(config: Record<string, unknown> | undefined): boolean {
  const addons = config?.addons;
  if (!addons || typeof addons !== "object") return false;
  const candidate = (addons as Record<string, unknown>).viewerZoom as { version?: unknown } | undefined;
  return !!candidate && candidate.version === 1;
}

export function viewerZoomText(zoomed: boolean): { label: string; tooltip: string } {
  return zoomed
    ? { label: "Exit fullscreen", tooltip: "Exit fullscreen: show all RStudio panes (Ctrl+Shift+0)" }
    : { label: "Fullscreen", tooltip: "Fullscreen: zoom the RStudio Viewer pane (Ctrl+Shift+9)" };
}

type Size = { width: number; height: number };

/** The judgement rule: the pane holding the Viewer covers the IDE work area. */
export function isZoomedLayout(pane: Size, workbench: Size): boolean {
  if (!(workbench.width > 0 && workbench.height > 0)) return false;
  return pane.width >= workbench.width * ZOOMED_MIN_WIDTH &&
    pane.height >= workbench.height * ZOOMED_MIN_HEIGHT;
}

/** The IDE elements around this page, or null when the parent cannot be read. */
export type ViewerLayoutTarget = { frame: Element; pane: Element; workbench: Element; view: Window | null };

export function findViewerLayout(win: Window): ViewerLayoutTarget | null {
  try {
    const frame = win.frameElement;
    if (!frame) return null;
    const doc = frame.ownerDocument;
    const workbench = doc?.querySelector(WORKBENCH_SELECTOR);
    if (!workbench || !workbench.contains(frame)) return null;
    const pane = frame.closest(PANE_SELECTOR) ?? frame;
    return { frame, pane, workbench, view: doc.defaultView };
  } catch {
    return null; // cross-origin parent
  }
}

/** true / false from the layout; null while the pane is hidden (zero size). */
export function readViewerLayout(target: ViewerLayoutTarget): boolean | null {
  try {
    const pane = target.pane.getBoundingClientRect();
    const workbench = target.workbench.getBoundingClientRect();
    if (!(pane.width > 0 && pane.height > 0 && workbench.width > 0 && workbench.height > 0)) return null;
    return isZoomedLayout(pane, workbench);
  } catch {
    return null;
  }
}

/**
 * Report the layout now and whenever the frame, its pane or the work area changes size.
 * Returns a cleanup, or null when the layout cannot be watched (fall back to local state).
 */
export function watchViewerLayout(win: Window, report: (zoomed: boolean) => void): (() => void) | null {
  const target = findViewerLayout(win);
  if (!target) return null;
  // The observed elements live in the IDE document; use that window's ResizeObserver.
  const RO: typeof ResizeObserver | undefined =
    (target.view as (Window & { ResizeObserver?: typeof ResizeObserver }) | null)?.ResizeObserver ??
    (win as Window & { ResizeObserver?: typeof ResizeObserver }).ResizeObserver;
  if (typeof RO !== "function") return null;
  let last: boolean | null = null;
  const check = () => {
    const zoomed = readViewerLayout(target);
    if (zoomed === null || zoomed === last) return;
    last = zoomed;
    report(zoomed);
  };
  let observer: ResizeObserver;
  try {
    observer = new RO(check);
    for (const el of new Set([target.frame, target.pane, target.workbench])) observer.observe(el);
  } catch {
    return null;
  }
  check();
  // The observer lives in the IDE window and outlives this page: disconnect it when the
  // page goes away (Viewer cleared or re-created), not only on React unmount.
  const stop = () => {
    try { observer.disconnect(); } catch { /* IDE page gone */ }
    try { win.removeEventListener?.("pagehide", stop); } catch { /* ignore */ }
  };
  try { win.addEventListener?.("pagehide", stop); } catch { /* ignore */ }
  return stop;
}

type Reply = { requestId?: unknown; action?: unknown; ok?: unknown; error?: unknown };

const area = () => (window.innerWidth || 0) * (window.innerHeight || 0);

/** Undefined unless the addin declared the viewerZoom addon. */
export function useViewerZoom(
  inputId: string,
  config: Record<string, unknown> | undefined,
): ViewerZoomView | undefined {
  const enabled = useMemo(() => parseViewerZoomAddon(config), [config]);
  const [state, setState] = useState<{ zoomed: boolean; pending: boolean; error?: string }>(
    { zoomed: false, pending: false },
  );
  const [source, setSource] = useState<ViewerZoomSource>("local");
  const sourceRef = useRef<ViewerZoomSource>("local");
  const stateRef = useRef(state);
  stateRef.current = state;
  const request = useRef<{ id: string; action: ViewerZoomAction; timer: ReturnType<typeof setTimeout> } | null>(null);
  const lateRequest = useRef<{ id: string; action: ViewerZoomAction } | null>(null);
  const zoomBaseline = useRef<{ area: number; confirmed: boolean } | null>(null);
  const onReply = useRef<(reply: Reply) => void>(() => {});
  onReply.current = (reply) => {
    // A reply that arrives after the timeout (R was busy) still tells us what RStudio did.
    const late = lateRequest.current;
    if (!request.current && late && reply.requestId === late.id) {
      lateRequest.current = null;
      if (reply.ok === true) {
        if (late.action === "restore") zoomBaseline.current = null;
        setState((prev) => ({ zoomed: sourceRef.current === "layout" ? prev.zoomed : late.action === "zoom", pending: false }));
      }
      return;
    }
    const current = request.current;
    if (!current || reply.requestId !== current.id) return;
    clearTimeout(current.timer);
    request.current = null;
    if (reply.ok === true) {
      if (current.action === "restore") zoomBaseline.current = null;
      // With a readable layout the ResizeObserver reports what RStudio did.
      setState((prev) => ({ zoomed: sourceRef.current === "layout" ? prev.zoomed : current.action === "zoom", pending: false }));
    } else {
      zoomBaseline.current = null;
      setState((prev) => ({
        zoomed: prev.zoomed,
        pending: false,
        error: typeof reply.error === "string" && reply.error ? reply.error : "RStudio did not accept the command.",
      }));
    }
  };
  const registered = useRef(false);
  if (enabled && !registered.current) {
    registered.current = true;
    Shiny.addCustomMessageHandler(`${inputId}:viewer-zoom-result`, (data) => {
      if (data && typeof data === "object") onReply.current(data as Reply);
    });
  }
  useEffect(() => () => {
    if (request.current) clearTimeout(request.current.timer);
  }, []);
  useEffect(() => {
    if (!enabled) return;
    const stop = watchViewerLayout(window, (zoomed) => {
      setState((prev) => (prev.zoomed === zoomed ? prev : { ...prev, zoomed }));
    });
    if (!stop) return;
    sourceRef.current = "layout";
    setSource("layout");
    return () => {
      stop();
      sourceRef.current = "local";
      setSource("local");
    };
  }, [enabled]);
  useEffect(() => {
    if (!enabled) return;
    const onResize = () => {
      if (sourceRef.current === "layout") return;
      const baseline = zoomBaseline.current;
      if (!baseline || !stateRef.current.zoomed) return;
      const now = area();
      if (now > baseline.area * CONFIRM_GROWTH) baseline.confirmed = true;
      else if (baseline.confirmed && now <= baseline.area * RESTORED_SLACK) {
        zoomBaseline.current = null;
        setState((prev) => (prev.zoomed ? { zoomed: false, pending: prev.pending } : prev));
      }
    };
    window.addEventListener("resize", onResize);
    return () => window.removeEventListener("resize", onResize);
  }, [enabled]);
  const toggle = useCallback(() => {
    if (request.current) return;
    const action: ViewerZoomAction = stateRef.current.zoomed ? "restore" : "zoom";
    const id = `vz-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
    if (action === "zoom" && sourceRef.current === "local") zoomBaseline.current = { area: area(), confirmed: false };
    const timer = setTimeout(() => {
      if (request.current?.id !== id) return;
      request.current = null;
      lateRequest.current = { id, action };
      setState((prev) => ({ zoomed: prev.zoomed, pending: false, error: "No reply from R." }));
    }, VIEWER_ZOOM_TIMEOUT_MS);
    lateRequest.current = null;
    request.current = { id, action, timer };
    setState((prev) => ({ zoomed: prev.zoomed, pending: true }));
    Shiny.setInputValue(`${inputId}_viewer_zoom`, { action, requestId: id }, { priority: "event" });
  }, [inputId]);
  if (!enabled) return undefined;
  return { ...state, source, toggle };
}
