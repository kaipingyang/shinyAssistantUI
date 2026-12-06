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
}
