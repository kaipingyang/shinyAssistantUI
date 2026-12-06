// Plan 201 (OPT-040, Background Job only): tell the Job when this page goes away
// because the IDE page itself is unloading (browser reload, Workbench refreshing its
// credentials, tab closed). RStudio does not always put the addin back into the
// Viewer afterwards; the Job then shows it again (R/addin-viewer-restore.R).
//
// The Viewer frame shares the IDE's origin, so the page can listen to the parent's
// `pagehide`, which fires before this frame unloads. When only this page is replaced
// (the user cleared the Viewer or showed something else) the parent stays and
// nothing is reported, so the Job never takes the Viewer back.
import { useEffect, useMemo } from "react";

// eslint-disable-next-line @typescript-eslint/no-explicit-any
declare const Shiny: any;

export type UnloadReason = "ide_unload";

export function parseViewerRestoreAddon(config: Record<string, unknown> | undefined): boolean {
  const addons = config?.addons;
  if (!addons || typeof addons !== "object") return false;
  const candidate = (addons as Record<string, unknown>).viewerRestore as { version?: unknown } | undefined;
  return !!candidate && candidate.version === 1;
}

export type WatchDeps = {
  self: Window;
  parent: Window;
  report: (reason: UnloadReason) => void;
};

/** Listen to the parent page's unload; returns a cleanup. Never throws. */
export function watchIdeUnload({ self, parent, report }: WatchDeps): () => void {
  if (!parent || parent === self) return () => {};
  let sent = false;
  const onHide = () => {
    if (sent) return;
    sent = true;
    try { report("ide_unload"); } catch { /* the page is going away anyway */ }
  };
  try {
    parent.addEventListener("pagehide", onHide);
  } catch {
    return () => {};  // cross-origin parent: cannot tell, report nothing
  }
  return () => {
    try { parent.removeEventListener("pagehide", onHide); } catch { /* parent gone */ }
  };
}

export type PageState = { visibility: "visible" | "hidden" | "unknown"; lastActivityAgoMs: number };

export type PageStateDeps = {
  doc: Document;
  target: Window;
  report: (state: PageState) => void;
  now?: () => number;
  throttleMs?: number;
};

/**
 * Plan 204: tell the Job how the page looked before it went away: its visibility
 * and how long ago the user last did something. Reported at start, on every
 * visibility change and, at most once per `throttleMs`, after user activity.
 * Returns a cleanup. Never throws.
 */
export function watchPageState({ doc, target, report, now = () => Date.now(), throttleMs = 60_000 }: PageStateDeps): () => void {
  let lastActivity = now();
  let lastReport = -Infinity;
  const visibility = (): PageState["visibility"] => {
    const value = doc.visibilityState;
    return value === "visible" || value === "hidden" ? value : "unknown";
  };
  const send = () => {
    lastReport = now();
    try { report({ visibility: visibility(), lastActivityAgoMs: Math.max(0, Math.round(lastReport - lastActivity)) }); }
    catch { /* best effort */ }
  };
  const onActivity = () => {
    lastActivity = now();
    if (now() - lastReport >= throttleMs) send();
  };
  const onVisibility = () => send();
  const events = ["pointerdown", "keydown", "wheel"] as const;
  try {
    events.forEach((name) => target.addEventListener(name, onActivity, { passive: true }));
    doc.addEventListener("visibilitychange", onVisibility);
  } catch {
    return () => {};
  }
  send();
  return () => {
    try {
      events.forEach((name) => target.removeEventListener(name, onActivity));
      doc.removeEventListener("visibilitychange", onVisibility);
    } catch { /* page gone */ }
  };
}

export function useViewerRestore(inputId: string, config: Record<string, unknown> | undefined): void {
  const enabled = useMemo(() => parseViewerRestoreAddon(config), [config]);
  useEffect(() => {
    if (!enabled || typeof window === "undefined") return undefined;
    let parent: Window;
    try { parent = window.parent; } catch { return undefined; }
    return watchIdeUnload({
      self: window,
      parent,
      // priority "event" sends at once instead of on the next task, which would
      // never run once the page is unloading.
      report: (reason) => Shiny.setInputValue(`${inputId}_page_unload`, { reason }, { priority: "event" }),
    });
  }, [enabled, inputId]);
  useEffect(() => {
    if (!enabled || typeof window === "undefined" || typeof document === "undefined") return undefined;
    return watchPageState({
      doc: document,
      target: window,
      report: (state) => Shiny.setInputValue(`${inputId}_page_state`, state, { priority: "event" }),
    });
  }, [enabled, inputId]);
}
