// OPT-024 (addin only): "Fullscreen / Exit fullscreen" for the RStudio Viewer pane.
// R declares config.addons.viewerZoom {version: 1} only when the page is shown in the
// Viewer pane with rstudioapi available. A click sends `<id>_viewer_zoom`
// {action: "zoom" | "restore", requestId}; R runs RStudio's layoutZoomViewer /
// layoutEndZoom and answers `<id>:viewer-zoom-result` {requestId, action, ok, error?}.
// RStudio does not report its pane layout, so the state is ours: flipped on a
// successful reply, and reset when the page shrinks back to its pre-zoom size after a
// confirmed zoom (the user pressed Ctrl+Shift+0 or clicked another pane).
import { useCallback, useEffect, useMemo, useRef, useState } from "react";

declare const Shiny: {
  setInputValue: (id: string, value: unknown, opts?: { priority?: string }) => void;
  addCustomMessageHandler: (type: string, handler: (data: unknown) => void) => void;
};

export type ViewerZoomAction = "zoom" | "restore";

export type ViewerZoomView = {
  zoomed: boolean;
  pending: boolean;
  error?: string;
  toggle: () => void;
};

export const VIEWER_ZOOM_TIMEOUT_MS = 8000;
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
        setState({ zoomed: late.action === "zoom", pending: false });
      }
      return;
    }
    const current = request.current;
    if (!current || reply.requestId !== current.id) return;
    clearTimeout(current.timer);
    request.current = null;
    if (reply.ok === true) {
      if (current.action === "restore") zoomBaseline.current = null;
      setState({ zoomed: current.action === "zoom", pending: false });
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
    const onResize = () => {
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
    if (action === "zoom") zoomBaseline.current = { area: area(), confirmed: false };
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
  return { ...state, toggle };
}
