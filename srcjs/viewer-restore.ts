// Plan 201 (OPT-040, Background Job only): tell the Job when this page goes away
// because the IDE page itself is unloading (browser reload, Workbench refreshing its
// credentials, tab closed). RStudio does not always put the addin back into the
// Viewer afterwards; the Job then shows it again (R/addin-viewer-restore.R).
//
// The Viewer frame shares the IDE's origin, so the page can listen to the parent's
// `pagehide`, which fires before this frame unloads. When only this page is replaced
// (the user cleared the Viewer or showed something else) the parent stays and
// nothing is reported, so the Job never takes the Viewer back.
import { useEffect, useMemo, useRef } from "react";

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

// ── Plan 211 (0.5.7.9053): reopen the conversation the page showed ──────────────
// The page tells the Job which conversation it shows (and the unsent draft); when
// the Job brings its page back into the Viewer, the new page's config carries
// `addons.viewerRestore.restore` and the runtime opens that conversation.

export type PageView = { threadId: string; project?: string; draft?: string };

export function parseViewerRestoreTarget(config: Record<string, unknown> | undefined): PageView | null {
  if (!parseViewerRestoreAddon(config)) return null;
  const addon = (config?.addons as Record<string, unknown>).viewerRestore as { restore?: unknown };
  const restore = addon?.restore as Record<string, unknown> | undefined;
  if (!restore || typeof restore !== "object") return null;
  const threadId = restore.threadId;
  if (typeof threadId !== "string" || threadId.length === 0) return null;
  const out: PageView = { threadId };
  if (typeof restore.project === "string" && restore.project.length > 0) out.project = restore.project;
  if (typeof restore.draft === "string" && restore.draft.length > 0) out.draft = restore.draft;
  return out;
}

const MAX_DRAFT = 50_000;

/**
 * Reports the page's view: a change of conversation or project at once, a draft
 * change after `debounceMs` without typing. Identical views are not sent again.
 */
export function createPageViewReporter(report: (view: Required<PageView>) => void, debounceMs = 800) {
  let last: Required<PageView> | null = null;
  let pending: Required<PageView> | null = null;
  let timer: ReturnType<typeof setTimeout> | null = null;
  const same = (a: Required<PageView> | null, b: Required<PageView>) =>
    !!a && a.threadId === b.threadId && a.project === b.project && a.draft === b.draft;
  const send = (view: Required<PageView>) => {
    if (same(last, view)) return;
    last = view;
    try { report(view); } catch { /* best effort */ }
  };
  const clear = () => { if (timer !== null) { clearTimeout(timer); timer = null; } pending = null; };
  return {
    update(view: PageView) {
      const next: Required<PageView> = {
        threadId: view.threadId, project: view.project ?? "",
        draft: (view.draft ?? "").slice(0, MAX_DRAFT),
      };
      if (!last || last.threadId !== next.threadId || last.project !== next.project) {
        clear();
        send(next);
        return;
      }
      if (same(last, next)) { clear(); return; }
      pending = next;
      if (timer !== null) clearTimeout(timer);
      timer = setTimeout(() => {
        timer = null;
        const value = pending;
        pending = null;
        if (value) send(value);
      }, debounceMs);
    },
    dispose: clear,
  };
}

type ComposerLike = { getState: () => { text: string }; subscribe: (cb: () => void) => () => void };

export function usePageViewReport(
  inputId: string, config: Record<string, unknown> | undefined,
  composer: ComposerLike | undefined, threadId: string, project: string | undefined,
): void {
  const enabled = useMemo(() => parseViewerRestoreAddon(config), [config]);
  const reporterRef = useRef<ReturnType<typeof createPageViewReporter> | null>(null);
  const viewRef = useRef({ threadId, project });
  viewRef.current = { threadId, project };
  useEffect(() => {
    if (!enabled) return undefined;
    const reporter = createPageViewReporter((view) =>
      Shiny.setInputValue(`${inputId}_page_view`, view, { priority: "event" }));
    reporterRef.current = reporter;
    return () => { reporter.dispose(); reporterRef.current = null; };
  }, [enabled, inputId]);
  useEffect(() => {
    const reporter = reporterRef.current;
    if (!enabled || !reporter || !threadId) return;
    reporter.update({ threadId, project, draft: composer?.getState().text ?? "" });
  }, [enabled, threadId, project, composer]);
  useEffect(() => {
    if (!enabled || !composer) return undefined;
    return composer.subscribe(() => {
      const { threadId: id, project: dir } = viewRef.current;
      if (id) reporterRef.current?.update({ threadId: id, project: dir, draft: composer.getState().text });
    });
  }, [enabled, composer]);
}
