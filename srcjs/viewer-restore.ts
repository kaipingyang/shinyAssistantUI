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

// ── 0.5.9.9010: unload beacon ──────────────────────────────────────────────────
// When the Viewer frame is torn down after the WebSocket already dropped, the
// `<id>_page_unload` input above cannot arrive, and the Job may never see the
// session end (2026-12-23: frame cleared 11 ms after the page went hidden). On
// pagehide the page also posts {token, reason} with navigator.sendBeacon to a URL
// of its own Shiny session; the Job then ends that session for the restore.

export type PageBeacon = { url: string; token: string };
export type BeaconReason = "page_hide" | "ide_unload";

/** The beacon endpoint from the viewerRestore addon, or null. */
export function parseViewerRestoreBeacon(config: Record<string, unknown> | undefined): PageBeacon | null {
  if (!parseViewerRestoreAddon(config)) return null;
  const addon = (config?.addons as Record<string, unknown>).viewerRestore as { beacon?: unknown };
  const beacon = addon?.beacon as Record<string, unknown> | undefined;
  if (!beacon || typeof beacon !== "object") return null;
  const { url, token } = beacon;
  // Relative, session-scoped Shiny URL only (never another origin).
  if (typeof url !== "string" || !/^session\/[0-9a-f]+\/dataobj\/[A-Za-z0-9_]+(\?[A-Za-z0-9_=&%.-]*)?$/.test(url)) return null;
  if (typeof token !== "string" || !/^[0-9a-f]{8,128}$/.test(token)) return null;
  return { url, token };
}

export type BeaconDeps = {
  self: Window;
  parent: Window;
  beacon: PageBeacon;
  send: (url: string, body: string) => void;
};

/**
 * Post the beacon once: on this page's pagehide ("page_hide") or the IDE parent's
 * ("ide_unload", which fires first). A pagehide into the back/forward cache
 * (`persisted`) is skipped: that page may come back. Returns a cleanup; never throws.
 */
export function watchPageBeacon({ self, parent, beacon, send }: BeaconDeps): () => void {
  let sent = false;
  const fire = (reason: BeaconReason) => (event: Event) => {
    if (sent || (event as PageTransitionEvent).persisted) return;
    sent = true;
    try { send(beacon.url, JSON.stringify({ token: beacon.token, reason })); } catch { /* page is going away */ }
  };
  const onSelf = fire("page_hide");
  const onParent = fire("ide_unload");
  let parentHooked = false;
  try { self.addEventListener("pagehide", onSelf); } catch { return () => {}; }
  if (parent && parent !== self) {
    try { parent.addEventListener("pagehide", onParent); parentHooked = true; } catch { /* cross-origin parent */ }
  }
  return () => {
    try { self.removeEventListener("pagehide", onSelf); } catch { /* page gone */ }
    if (parentHooked) try { parent.removeEventListener("pagehide", onParent); } catch { /* parent gone */ }
  };
}

/** navigator.sendBeacon, else a keepalive fetch. */
export function sendPageBeacon(url: string, body: string): void {
  const nav = typeof navigator === "undefined" ? undefined : navigator;
  if (nav && typeof nav.sendBeacon === "function" && nav.sendBeacon(url, body)) return;
  if (typeof fetch === "function") {
    void fetch(url, { method: "POST", body, keepalive: true, credentials: "same-origin",
                      headers: { "Content-Type": "text/plain" } }).catch(() => undefined);
  }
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
  const beacon = useMemo(() => parseViewerRestoreBeacon(config), [config]);
  const beaconUrl = beacon?.url;
  const beaconToken = beacon?.token;
  useEffect(() => {
    if (!beaconUrl || !beaconToken || typeof window === "undefined") return undefined;
    let parent: Window;
    try { parent = window.parent; } catch { parent = window; }
    return watchPageBeacon({ self: window, parent, beacon: { url: beaconUrl, token: beaconToken }, send: sendPageBeacon });
  }, [beaconUrl, beaconToken]);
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

// ── 0.5.8.9045: Reconnect / automatic reload returns to the same conversation ────
// A reload the page does itself (connection recovery) is not a Viewer restore, so
// the Job has no target for it. Just before reloading, the page saves its view in
// sessionStorage (same tab, same origin); the next page reads it once at mount.
// When the Job also has a target (the page came back through the Viewer restore),
// the newer one wins: the Job's `at` is put on this page's clock with the Job's
// `now` from the same addon.

export type RestoreTarget = PageView & { at?: number };   // at: ms on this page's clock
type StorageLike = Pick<Storage, "getItem" | "setItem" | "removeItem">;
export const RELOAD_VIEW_PREFIX = "aui-reload-view:v1:";
export const RELOAD_VIEW_MAX_AGE_MS = 2 * 60_000;

const sessionStore = (): StorageLike | undefined => {
  try { return typeof window === "undefined" ? undefined : window.sessionStorage; } catch { return undefined; }
};

function cleanView(raw: unknown): PageView | null {
  if (!raw || typeof raw !== "object") return null;
  const value = raw as Record<string, unknown>;
  if (typeof value.threadId !== "string" || value.threadId.length === 0 || value.threadId.length > 200) return null;
  const out: PageView = { threadId: value.threadId };
  if (typeof value.project === "string" && value.project.length > 0 && value.project.length <= 4096) out.project = value.project;
  if (typeof value.draft === "string" && value.draft.length > 0) out.draft = value.draft.slice(0, MAX_DRAFT);
  return out;
}

/** Save the view the next page should reopen (before a reload of this page). */
export function saveReloadView(scope: string, view: PageView | null, storage: StorageLike | undefined = sessionStore(),
                               now: number = Date.now()): void {
  const clean = cleanView(view);
  if (!storage || !clean) return;
  try { storage.setItem(RELOAD_VIEW_PREFIX + scope, JSON.stringify({ ...clean, at: now })); } catch { /* best effort */ }
}

/** Read and remove the saved view; null when there is none or it is older than `maxAgeMs`. */
export function takeReloadView(scope: string, storage: StorageLike | undefined = sessionStore(),
                               now: number = Date.now(), maxAgeMs = RELOAD_VIEW_MAX_AGE_MS): RestoreTarget | null {
  if (!storage) return null;
  try {
    const raw = storage.getItem(RELOAD_VIEW_PREFIX + scope);
    if (raw === null) return null;
    storage.removeItem(RELOAD_VIEW_PREFIX + scope);
    const parsed = JSON.parse(raw) as Record<string, unknown>;
    const at = typeof parsed?.at === "number" && Number.isFinite(parsed.at) ? parsed.at : NaN;
    const view = cleanView(parsed);
    if (!view || !(at > 0) || at > now + 5_000 || now - at > maxAgeMs) return null;
    return { ...view, at };
  } catch { return null; }
}

/** The Job's target with its `at` on this page's clock (undefined when not sent). */
export function serverRestoreTarget(config: Record<string, unknown> | undefined, now: number = Date.now()): RestoreTarget | null {
  const target = parseViewerRestoreTarget(config);
  if (!target) return null;
  const addon = (config?.addons as Record<string, unknown>).viewerRestore as { restore?: { at?: unknown }; now?: unknown };
  const at = addon?.restore?.at;
  const jobNow = addon?.now;
  if (typeof at === "number" && Number.isFinite(at) && typeof jobNow === "number" && Number.isFinite(jobNow)) {
    return { ...target, at: now - (jobNow - at) * 1000 };
  }
  return target;
}

/** The newer of the two; the page's own save wins when the Job's has no time. */
export function pickRestoreTarget(server: RestoreTarget | null, local: RestoreTarget | null): PageView | null {
  const strip = (t: RestoreTarget): PageView => {
    const { at: _at, ...view } = t;
    return view;
  };
  if (!server) return local ? strip(local) : null;
  if (!local) return strip(server);
  if (typeof server.at !== "number") return strip(local);
  return strip((local.at ?? 0) >= server.at ? local : server);
}

/** Scope of the saved view: one per addin (the network-watch key), else the input id. */
export function reloadViewScope(config: Record<string, unknown> | undefined, inputId: string): string {
  const addons = config?.addons as Record<string, unknown> | undefined;
  const key = (addons?.networkWatch as { key?: unknown } | undefined)?.key;
  return typeof key === "string" && /^[0-9a-f]{8,64}$/.test(key) ? `${key}:${inputId}` : inputId;
}

const initialTargets = new WeakMap<object, PageView | null>();

/**
 * The conversation this page opens first (once per config object, so the runtime
 * and the boot screen see the same answer and the saved view is read once).
 */
export function initialRestoreTarget(config: Record<string, unknown> | undefined, inputId: string,
                                     storage: StorageLike | undefined = sessionStore(), now: number = Date.now()): PageView | null {
  if (!parseViewerRestoreAddon(config)) return null;
  const cached = initialTargets.get(config as object);
  if (cached !== undefined) return cached;
  const target = pickRestoreTarget(serverRestoreTarget(config, now), takeReloadView(reloadViewScope(config, inputId), storage, now));
  initialTargets.set(config as object, target);
  return target;
}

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
