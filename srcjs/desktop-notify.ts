// 0.5.8.9056 (Plan 214): desktop (OS) notifications, addin only (addon `desktopNotify`).
//
// When a reply ends, fails, or waits for approval, show one browser notification,
// subject to the mode (Settings "When to notify"; same localStorage namespace as
// the switch, `MODE_KEY`, missing = "other"):
//   other  (default) the event's conversation is not the one shown on this page, or
//          the user is away (page hidden, or the IDE window has no focus);
//   always every event, even for the conversation being watched;
//   away   only when the user is away (the rule before the mode existed).
// Only the page that receives the run's events fires: run callbacks are per thread
// in the bridge, so a reply of another conversation still ends on the page that
// sent it, whichever conversation that page shows by then. The
// preference is per browser (localStorage), like the notification permission
// itself. It is on by default (0.5.8.9056, user decision): with the permission
// already granted it works without any action; with the permission never asked,
// the user's first Send asks once (a user gesture; `ASKED_KEY` remembers that we
// asked, so it is never asked again automatically); denied is never asked. An
// explicit Off in Settings is stored ("0") and wins over the default; while off
// every entry point returns before touching storage or the Notification API.
//
// The addin page runs in the RStudio Viewer iframe, same origin as the IDE page.
// A same-origin iframe shares the origin's permission and can construct
// notifications itself (checked in headless Chrome, also with
// `sandbox="allow-scripts allow-same-origin"`); the top window's Notification is
// only a fallback for a frame without its own.
//
// A run that ends while its page is gone (Viewer cleared, reload) cannot be seen
// by that page. Run start writes a small record (thread -> run id, page id), the
// page's `pagehide` marks its records orphaned, and the next page that receives
// the finished, authoritative history of that thread fires once and deletes it.

export const PREF_KEY = "aui-desktop-notify:v1";
/** Set once the permission was asked automatically (first Send); never asked again. */
export const ASKED_KEY = "aui-desktop-notify:v1:asked";
/** When to notify ("other" | "always" | "away"); missing or unknown = "other". */
export const MODE_KEY = "aui-desktop-notify:v1:mode";
export const RUNS_KEY_PREFIX = "aui-notify-runs:v1:";
const RECORD_MAX_AGE_MS = 24 * 3600_000;
const FIRED_LIMIT = 200;
const BODY_MAX = 120;

export type NotifyKind = "done" | "error" | "approval";
export type NotifyMode = "other" | "always" | "away";
export const NOTIFY_MODES: readonly NotifyMode[] = ["other", "always", "away"];
export type NotifyState = "unsupported" | "blocked" | "off" | "needs_permission" | "on";

type NotificationLike = { close(): void; onclick: ((event?: unknown) => void) | null };
export type NotificationApi = {
  permission: NotificationPermission;
  requestPermission(): Promise<NotificationPermission>;
  new (title: string, options?: NotificationOptions): NotificationLike;
};
type StorageLike = Pick<Storage, "getItem" | "setItem" | "removeItem">;
type WindowLike = {
  Notification?: unknown;
  document: { visibilityState: string; hasFocus(): boolean };
  top: WindowLike | null;
  focus(): void;
  addEventListener(type: string, listener: () => void): void;
  removeEventListener(type: string, listener: () => void): void;
};
type MessageLike = { role?: string; content?: unknown; metadata?: { custom?: Record<string, unknown> } };

const safe = <T,>(fn: () => T, fallback: T): T => {
  try { return fn(); } catch { return fallback; }
};

export function parseDesktopNotifyAddon(config: Record<string, unknown> | undefined): boolean {
  const addons = config?.addons;
  if (!addons || typeof addons !== "object") return false;
  const candidate = (addons as Record<string, unknown>).desktopNotify as { version?: unknown } | undefined;
  return !!candidate && candidate.version === 1;
}

/** On unless the user turned it off ("0"); no stored value = the default, on. */
export function readPref(storage: StorageLike | undefined): boolean {
  return safe(() => storage?.getItem(PREF_KEY) !== "0", true);
}

export function writePref(storage: StorageLike | undefined, on: boolean): void {
  safe(() => storage?.setItem(PREF_KEY, on ? "1" : "0"), undefined);
}

export function readMode(storage: StorageLike | undefined): NotifyMode {
  const value = safe(() => storage?.getItem(MODE_KEY), null);
  return (NOTIFY_MODES as readonly string[]).includes(value ?? "") ? value as NotifyMode : "other";
}

export function writeMode(storage: StorageLike | undefined, mode: NotifyMode): void {
  safe(() => storage?.setItem(MODE_KEY, mode), undefined);
}

/** `shown`: the event's conversation is the one this page shows. */
export function shouldNotify(mode: NotifyMode, input: { shown: boolean; away: boolean }): boolean {
  if (mode === "always") return true;
  if (mode === "away") return input.away;
  return input.away || !input.shown;
}

const isApi = (value: unknown): value is NotificationApi =>
  typeof value === "function" && typeof (value as { requestPermission?: unknown }).requestPermission === "function";

/** The page's own Notification, else the same-origin top window's; null = unsupported. */
export function resolveNotificationApi(win: WindowLike | undefined): NotificationApi | null {
  if (!win) return null;
  const own = safe(() => win.Notification, undefined);
  if (isApi(own)) return own;
  const top = safe(() => (win.top && win.top !== win ? win.top.Notification : undefined), undefined);
  return isApi(top) ? top : null;
}

export function notificationState(pref: boolean, api: NotificationApi | null): NotifyState {
  if (!api) return "unsupported";
  const permission = safe(() => api.permission, "default" as NotificationPermission);
  if (permission === "denied") return "blocked";
  if (!pref) return "off";
  return permission === "granted" ? "on" : "needs_permission";
}

/**
 * Away = hidden page, the IDE (same-origin top) window has no focus, or focus is
 * elsewhere in the IDE (editor, Console) so the addin page itself has none.
 * Present only while focus is inside the addin page.
 */
export function isUserAway(win: WindowLike): boolean {
  if (safe(() => win.document.visibilityState === "hidden", false)) return true;
  const topDoc = safe(() => (win.top && win.top !== win ? win.top.document : null), null);
  if (topDoc && !safe(() => topDoc.hasFocus(), true)) return true;
  return !safe(() => win.document.hasFocus(), true);
}

export function firstLine(text: string | undefined | null, max = BODY_MAX): string {
  if (typeof text !== "string") return "";
  const line = text.split(/\r?\n/).map((part) => part.trim()).find((part) => part.length > 0) ?? "";
  const plain = line.replace(/\*\*|__|`/g, "").replace(/^#+\s*/, "").trim();
  return plain.length > max ? `${plain.slice(0, max - 1)}…` : plain;
}

export function lastAssistantText(messages: readonly MessageLike[] | undefined): string {
  if (!messages) return "";
  for (let i = messages.length - 1; i >= 0; i--) {
    const message = messages[i];
    if (message?.role !== "assistant") continue;
    if (typeof message.content === "string" && message.content.trim()) return message.content;
    if (!Array.isArray(message.content)) continue;
    const parts = message.content as Array<{ type?: string; text?: unknown }>;
    for (let j = parts.length - 1; j >= 0; j--) {
      const part = parts[j];
      if (part?.type === "text" && typeof part.text === "string" && part.text.trim()) return part.text;
    }
  }
  return "";
}

export function buildNotification(input: {
  kind: NotifyKind; threadId: string; threadTitle?: string; agentLabel?: string;
  text?: string; toolName?: string;
}): { title: string; body: string; tag: string } {
  const agent = input.agentLabel?.trim() || "Assistant";
  const title = input.threadTitle?.trim() || agent;
  const line = firstLine(input.text);
  const body = input.kind === "approval"
    ? firstLine(`Waiting for your approval: ${input.toolName || "a tool"}`)
    : input.kind === "error"
      ? firstLine(`Error: ${line || "the reply failed"}`)
      : line || `${agent} finished.`;
  return { title, body, tag: `aui:${input.threadId}:${input.kind}` };
}

type RunRecord = { runId: string; page: string; at: number; orphaned?: boolean };

export type DesktopNotifier = {
  /** Preference on and permission granted. */
  enabled(): boolean;
  state(): NotifyState;
  /** The stored preference (the checkbox), whatever the permission. */
  preference(): boolean;
  /** Called from the Settings click: asks for the permission when turning on. */
  setPreference(on: boolean): Promise<void>;
  /** When to notify (stored per browser). */
  mode(): NotifyMode;
  setMode(mode: NotifyMode): void;
  /** Called synchronously from the user's Send (a gesture): asks once when never asked. */
  userSent(): void;
  subscribe(listener: () => void): () => void;
  runStarted(threadId: string, runId: string): void;
  /** The run ended; the body is read in `flush()` once its last text is committed. */
  markDone(threadId: string, runId: string): void;
  runCancelled(threadId: string, runId: string): void;
  runError(threadId: string, runId: string, message: string): void;
  flush(getMessages: (threadId: string) => readonly MessageLike[] | undefined): void;
  approval(threadId: string, toolCallId: string, toolName: string): void;
  /** Authoritative history of a thread arrived (catch-up for runs whose page left). */
  history(threadId: string, messages: readonly MessageLike[] | undefined): void;
  dispose(): void;
};

export function createDesktopNotifier(options: {
  inputId: string;
  win: WindowLike | undefined;
  storage: StorageLike | undefined;
  pageId?: string;
  now?: () => number;
  getThreadTitle(threadId: string): string | undefined;
  getAgentLabel(): string | undefined;
  onActivate(threadId: string): void;
  /** The conversation this page shows; without it "other" behaves like "away". */
  getShownThread?(): string | undefined;
}): DesktopNotifier {
  const { win, storage } = options;
  const now = options.now ?? Date.now;
  const pageId = options.pageId ?? `page-${now()}-${Math.random().toString(36).slice(2, 8)}`;
  const runsKey = `${RUNS_KEY_PREFIX}${options.inputId}`;
  const listeners = new Set<() => void>();
  const fired = new Set<string>();
  const pendingDone = new Map<string, string>();
  let pref = readPref(storage);
  let mode = readMode(storage);
  let disposed = false;

  const api = () => resolveNotificationApi(win);
  const enabled = () => !disposed && pref && safe(() => api()?.permission === "granted", false);
  const notify = () => { for (const listener of [...listeners]) safe(listener, undefined); };

  const readRuns = (): Record<string, RunRecord> => safe(() => {
    const raw = storage?.getItem(runsKey);
    const parsed = raw ? JSON.parse(raw) as Record<string, RunRecord> : {};
    const fresh: Record<string, RunRecord> = {};
    for (const [threadId, record] of Object.entries(parsed ?? {})) {
      if (record && typeof record.runId === "string" && typeof record.at === "number" &&
          now() - record.at <= RECORD_MAX_AGE_MS) fresh[threadId] = record;
    }
    return fresh;
  }, {});
  const writeRuns = (runs: Record<string, RunRecord>) => safe(() => {
    if (Object.keys(runs).length) storage?.setItem(runsKey, JSON.stringify(runs));
    else storage?.removeItem(runsKey);
  }, undefined);
  const dropRecord = (threadId: string, runId?: string) => {
    const runs = readRuns();
    const record = runs[threadId];
    if (!record || (runId && record.runId !== runId && record.page === pageId)) return;
    delete runs[threadId];
    writeRuns(runs);
  };

  const remember = (key: string) => {
    fired.add(key);
    if (fired.size > FIRED_LIMIT) fired.delete(fired.values().next().value as string);
  };
  const show = (key: string, kind: NotifyKind, threadId: string, extra: { text?: string; toolName?: string }) => {
    if (fired.has(key)) return;
    remember(key);
    if (!win) return;
    const shownThread = options.getShownThread ? safe(() => options.getShownThread!(), undefined) : threadId;
    if (!shouldNotify(mode, { shown: shownThread === threadId, away: isUserAway(win) })) return;
    const Api = api();
    if (!Api) return;
    const content = buildNotification({
      kind, threadId, ...extra,
      threadTitle: safe(() => options.getThreadTitle(threadId), undefined),
      agentLabel: safe(() => options.getAgentLabel(), undefined),
    });
    safe(() => {
      // renotify: a newer notification with the same per-thread tag still shows a
      // banner (and sound) instead of silently replacing the one in the OS center.
      const notification = new Api(content.title, { body: content.body, tag: content.tag, renotify: true } as NotificationOptions);
      notification.onclick = () => {
        safe(() => win.focus(), undefined);
        safe(() => { if (win.top && win.top !== win) win.top.focus(); }, undefined);
        safe(() => options.onActivate(threadId), undefined);
        safe(() => notification.close(), undefined);
      };
    }, undefined);
  };

  const onPageHide = () => {
    if (!pref) return;
    const runs = readRuns();
    let changed = false;
    for (const record of Object.values(runs)) {
      if (record.page === pageId && !record.orphaned) { record.orphaned = true; changed = true; }
    }
    if (changed) writeRuns(runs);
  };
  safe(() => win?.addEventListener("pagehide", onPageHide), undefined);

  const request = (Api: NotificationApi) => {
    safe(() => storage?.setItem(ASKED_KEY, "1"), undefined);
    // Called synchronously from the click so the browser sees a user gesture.
    return safe(() => Promise.resolve(Api.requestPermission()), Promise.resolve("default" as NotificationPermission))
      .catch(() => "default" as NotificationPermission)
      .then(() => { notify(); });
  };

  return {
    enabled,
    state: () => notificationState(pref, api()),
    preference: () => pref,
    mode: () => mode,
    setMode(next) {
      if (!(NOTIFY_MODES as readonly string[]).includes(next)) return;
      mode = next;
      writeMode(storage, next);
      notify();
    },
    async setPreference(on) {
      pref = on;
      writePref(storage, on);
      notify();
      const Api = api();
      if (on && Api && safe(() => Api.permission, "denied" as NotificationPermission) === "default") await request(Api);
    },
    userSent() {
      if (disposed || !pref) return;
      const Api = api();
      if (!Api || safe(() => Api.permission, "denied" as NotificationPermission) !== "default") return;
      if (safe(() => storage?.getItem(ASKED_KEY) === "1", true)) return;
      void request(Api);
    },
    subscribe(listener) { listeners.add(listener); return () => listeners.delete(listener); },
    runStarted(threadId, runId) {
      if (!enabled()) return;
      const runs = readRuns();
      runs[threadId] = { runId, page: pageId, at: now() };
      writeRuns(runs);
    },
    markDone(threadId, runId) {
      if (!enabled()) return;
      dropRecord(threadId, runId);
      if (!fired.has(`run:${runId}`)) pendingDone.set(threadId, runId);
    },
    runCancelled(threadId, runId) {
      pendingDone.delete(threadId);
      if (!pref) return;
      dropRecord(threadId, runId);
    },
    runError(threadId, runId, message) {
      if (!enabled()) return;
      dropRecord(threadId, runId);
      pendingDone.delete(threadId);
      show(`run:${runId}`, "error", threadId, { text: message });
    },
    flush(getMessages) {
      if (pendingDone.size === 0) return;
      const entries = [...pendingDone];
      pendingDone.clear();
      if (!enabled()) return;
      for (const [threadId, runId] of entries) {
        show(`run:${runId}`, "done", threadId, { text: lastAssistantText(safe(() => getMessages(threadId), undefined)) });
      }
    },
    approval(threadId, toolCallId, toolName) {
      if (!enabled()) return;
      show(`approval:${toolCallId}`, "approval", threadId, { toolName });
    },
    history(threadId, messages) {
      if (!enabled()) return;
      const runs = readRuns();
      const record = runs[threadId];
      if (!record || !record.orphaned || record.page === pageId) return;
      const last = messages?.[messages.length - 1];
      if (last?.metadata?.custom?.stillRunning === true) return;
      delete runs[threadId];
      writeRuns(runs);
      show(`run:${record.runId}`, "done", threadId, { text: lastAssistantText(messages) });
    },
    dispose() {
      disposed = true;
      listeners.clear();
      pendingDone.clear();
      safe(() => win?.removeEventListener("pagehide", onPageHide), undefined);
    },
  };
}
