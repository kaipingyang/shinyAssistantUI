import { describe, expect, it, vi } from "vitest";
import {
  ASKED_KEY, MODE_KEY, PREF_KEY, RUNS_KEY_PREFIX, buildNotification, createDesktopNotifier, firstLine,
  isUserAway, lastAssistantText, notificationState, parseDesktopNotifyAddon,
  readMode, readPref, resolveNotificationApi, shouldNotify, writeMode, writePref,
  type NotifyKind, type NotifyMode,
} from "./desktop-notify";

const memoryStore = () => {
  const data = new Map<string, string>();
  return {
    data,
    getItem: (k: string) => data.get(k) ?? null,
    setItem: (k: string, v: string) => { data.set(k, v); },
    removeItem: (k: string) => { data.delete(k); },
  };
};

type Made = { title: string; options: NotificationOptions; closed: boolean; onclick: null | (() => void) };

function fakeApi(permission: NotificationPermission = "granted", answer: NotificationPermission = "granted") {
  const made: Made[] = [];
  const api = function (title: string, options: NotificationOptions) {
    const record: Made = { title, options, closed: false, onclick: null };
    made.push(record);
    return {
      close() { record.closed = true; },
      set onclick(fn: (() => void) | null) { record.onclick = fn; },
      get onclick() { return record.onclick; },
    };
  } as unknown as { permission: NotificationPermission; requestPermission: () => Promise<NotificationPermission> };
  api.permission = permission;
  api.requestPermission = vi.fn(async () => { api.permission = answer; return answer; });
  return { api, made };
}

type FakeWin = {
  Notification?: unknown;
  document: { visibilityState: string; hasFocus: () => boolean };
  top: FakeWin | { get document(): never };
  focus: () => void;
  addEventListener: (type: string, fn: () => void) => void;
  removeEventListener: (type: string, fn: () => void) => void;
  fire: (type: string) => void;
};

function fakeWindow(opts: { api?: unknown; hidden?: boolean; focused?: boolean; topFocused?: boolean;
  crossOriginTop?: boolean; topApi?: unknown } = {}): FakeWin {
  const listeners = new Map<string, Set<() => void>>();
  const win: FakeWin = {
    Notification: opts.api,
    document: { visibilityState: opts.hidden ? "hidden" : "visible", hasFocus: () => opts.focused ?? true },
    top: undefined as unknown as FakeWin,
    focus: vi.fn(),
    addEventListener: (type, fn) => { if (!listeners.has(type)) listeners.set(type, new Set()); listeners.get(type)!.add(fn); },
    removeEventListener: (type, fn) => { listeners.get(type)?.delete(fn); },
    fire: (type) => { for (const fn of listeners.get(type) ?? []) fn(); },
  };
  if (opts.crossOriginTop) {
    win.top = { get document(): never { throw new Error("SecurityError"); } } as never;
  } else if (opts.topFocused !== undefined || opts.topApi !== undefined) {
    win.top = {
      Notification: opts.topApi,
      document: { visibilityState: "visible", hasFocus: () => opts.topFocused ?? true },
      top: undefined as never, focus: vi.fn(),
      addEventListener: () => undefined, removeEventListener: () => undefined, fire: () => undefined,
    };
  } else {
    win.top = win;
  }
  return win;
}

const text = (t: string) => ({ role: "assistant", content: [{ type: "text", text: t }] });

describe("desktop notification helpers", () => {
  it("is offered only when the addin declares it", () => {
    expect(parseDesktopNotifyAddon({ addons: { desktopNotify: { version: 1 } } })).toBe(true);
    expect(parseDesktopNotifyAddon({ addons: { desktopNotify: { version: 2 } } })).toBe(false);
    expect(parseDesktopNotifyAddon({})).toBe(false);
    expect(parseDesktopNotifyAddon(undefined)).toBe(false);
  });

  it("reads and writes the browser-local preference (on by default, explicit off kept)", () => {
    const store = memoryStore();
    expect(readPref(store)).toBe(true);
    writePref(store, false);
    expect(store.data.get(PREF_KEY)).toBe("0");
    expect(readPref(store)).toBe(false);
    writePref(store, true);
    expect(store.data.get(PREF_KEY)).toBe("1");
    expect(readPref(store)).toBe(true);
    expect(readPref(undefined)).toBe(true);
    const broken = { getItem: () => { throw new Error("denied"); }, setItem: () => { throw new Error("x"); }, removeItem: () => undefined };
    expect(readPref(broken)).toBe(true);
    expect(() => writePref(broken, true)).not.toThrow();
  });

  it("uses the page's own Notification, else the same-origin top window's", () => {
    const own = fakeApi().api;
    const top = fakeApi().api;
    expect(resolveNotificationApi(fakeWindow({ api: own, topApi: top }) as never)).toBe(own);
    expect(resolveNotificationApi(fakeWindow({ topApi: top }) as never)).toBe(top);
    expect(resolveNotificationApi(fakeWindow({ crossOriginTop: true }) as never)).toBeNull();
    expect(resolveNotificationApi(fakeWindow({}) as never)).toBeNull();
    expect(resolveNotificationApi(undefined)).toBeNull();
  });

  it("maps preference and permission to one state", () => {
    expect(notificationState(true, null)).toBe("unsupported");
    expect(notificationState(false, null)).toBe("unsupported");
    expect(notificationState(true, fakeApi("denied").api)).toBe("blocked");
    expect(notificationState(false, fakeApi("denied").api)).toBe("blocked");
    expect(notificationState(false, fakeApi("granted").api)).toBe("off");
    expect(notificationState(true, fakeApi("default").api)).toBe("needs_permission");
    expect(notificationState(true, fakeApi("granted").api)).toBe("on");
  });

  it("treats the user as away when the page is hidden or the IDE window lost focus", () => {
    expect(isUserAway(fakeWindow({}) as never)).toBe(false);
    expect(isUserAway(fakeWindow({ hidden: true }) as never)).toBe(true);
    // Focus in another IDE pane (editor, Console): the top window has focus, the addin page has none: away.
    expect(isUserAway(fakeWindow({ focused: false, topFocused: true }) as never)).toBe(true);
    // Focus inside the addin page: present.
    expect(isUserAway(fakeWindow({ focused: true, topFocused: true }) as never)).toBe(false);
    expect(isUserAway(fakeWindow({ topFocused: false }) as never)).toBe(true);
    // Standalone tab (no parent frame): the page's own focus decides.
    expect(isUserAway(fakeWindow({ focused: false }) as never)).toBe(true);
    // Cross-origin parent: fall back to the page's own focus.
    expect(isUserAway(fakeWindow({ crossOriginTop: true, focused: false }) as never)).toBe(true);
    expect(isUserAway(fakeWindow({ crossOriginTop: true, focused: true }) as never)).toBe(false);
  });

  it("keeps the first non-empty line, at most 120 characters", () => {
    expect(firstLine("\n\n  Hello world  \nsecond")).toBe("Hello world");
    expect(firstLine("**Bold** and `code`")).toBe("Bold and code");
    const long = "x".repeat(300);
    expect(firstLine(long)).toHaveLength(120);
    expect(firstLine(long).endsWith("…")).toBe(true);
    expect(firstLine("")).toBe("");
    expect(firstLine(undefined)).toBe("");
  });

  it("takes the last assistant text of a thread", () => {
    expect(lastAssistantText([
      { role: "user", content: [{ type: "text", text: "q" }] },
      text("first answer"),
      { role: "assistant", content: [{ type: "tool-call", toolName: "Bash" }] },
      { role: "assistant", content: [{ type: "reasoning", text: "hm" }, { type: "text", text: "final answer" }] },
    ])).toBe("final answer");
    expect(lastAssistantText([{ role: "assistant", content: "plain" }])).toBe("plain");
    expect(lastAssistantText([])).toBe("");
    expect(lastAssistantText(undefined)).toBe("");
  });

  it("builds title, body and a per-thread tag; never hardcodes the agent", () => {
    expect(buildNotification({ kind: "done", threadId: "t1", threadTitle: "Fix tests", agentLabel: "Kiro", text: "All green.\nmore" }))
      .toEqual({ title: "Fix tests", body: "All green.", tag: "aui:t1:done" });
    expect(buildNotification({ kind: "done", threadId: "t1", agentLabel: "Kiro", text: "" }))
      .toEqual({ title: "Kiro", body: "Kiro finished.", tag: "aui:t1:done" });
    expect(buildNotification({ kind: "approval", threadId: "t2", threadTitle: " ", agentLabel: "Claude", toolName: "Bash" }))
      .toEqual({ title: "Claude", body: "Waiting for your approval: Bash", tag: "aui:t2:approval" });
    expect(buildNotification({ kind: "error", threadId: "t3", threadTitle: "T", agentLabel: "Claude", text: "boom\nstack" }))
      .toEqual({ title: "T", body: "Error: boom", tag: "aui:t3:error" });
    expect(buildNotification({ kind: "done", threadId: "t", text: "x" }).title).toBe("Assistant");
  });
});

function setup(opts: { pref?: boolean; permission?: NotificationPermission; hidden?: boolean; store?: ReturnType<typeof memoryStore>; pageId?: string } = {}) {
  const store = opts.store ?? memoryStore();
  if (opts.pref !== undefined) writePref(store, opts.pref);
  const { api, made } = fakeApi(opts.permission ?? "granted");
  const win = fakeWindow({ api, hidden: opts.hidden ?? true });
  const activate = vi.fn();
  const notifier = createDesktopNotifier({
    inputId: "chat_input", win: win as never, storage: store, pageId: opts.pageId ?? "page-a",
    getThreadTitle: (id) => (id === "t1" ? "My thread" : undefined),
    getAgentLabel: () => "Kiro",
    onActivate: activate,
  });
  return { store, api, made, win, activate, notifier };
}

describe("createDesktopNotifier", () => {
  it("does nothing (no storage writes, no notifications) while the preference is off", () => {
    const { notifier, made, store } = setup({ pref: false });
    expect(notifier.enabled()).toBe(false);
    notifier.runStarted("t1", "r1");
    notifier.markDone("t1", "r1");
    notifier.flush(() => [text("hi")]);
    notifier.runError("t1", "r1", "bad");
    notifier.approval("t1", "c1", "Bash");
    expect(made).toHaveLength(0);
    expect([...store.data.keys()].filter((k) => k.startsWith(RUNS_KEY_PREFIX))).toHaveLength(0);
  });

  it("fires once when a run ends while the user is away, with the reply's first line", () => {
    const { notifier, made, store } = setup();
    notifier.runStarted("t1", "r1");
    expect(store.data.get(`${RUNS_KEY_PREFIX}chat_input`)).toContain("r1");
    notifier.markDone("t1", "r1");
    notifier.flush((id) => (id === "t1" ? [text("Done: 3 files changed\nDetails")] : []));
    notifier.flush(() => [text("again")]);
    notifier.markDone("t1", "r1");
    notifier.flush(() => [text("again")]);
    expect(made).toHaveLength(1);
    expect(made[0].title).toBe("My thread");
    expect(made[0].options).toMatchObject({ body: "Done: 3 files changed", tag: "aui:t1:done", renotify: true });
    expect(store.data.get(`${RUNS_KEY_PREFIX}chat_input`) ?? "{}").not.toContain("r1");
  });

  it("does not fire while the page is visible and focused", () => {
    const { notifier, made } = setup({ hidden: false });
    notifier.runStarted("t1", "r1");
    notifier.markDone("t1", "r1");
    notifier.flush(() => [text("hi")]);
    notifier.runError("t1", "r2", "bad");
    notifier.approval("t1", "c1", "Bash");
    expect(made).toHaveLength(0);
  });

  it("does not fire for a cancelled run, and drops its record", () => {
    const { notifier, made, store } = setup();
    notifier.runStarted("t1", "r1");
    notifier.runCancelled("t1", "r1");
    notifier.flush(() => [text("hi")]);
    expect(made).toHaveLength(0);
    expect(store.data.get(`${RUNS_KEY_PREFIX}chat_input`) ?? "{}").not.toContain("r1");
  });

  it("fires for an error and for an approval card, each once", () => {
    const { notifier, made } = setup();
    notifier.runError("t1", "r1", "rate limited\ntrace");
    notifier.runError("t1", "r1", "rate limited");
    notifier.approval("t2", "call-1", "Write");
    notifier.approval("t2", "call-1", "Write");
    expect(made.map((m) => [m.title, m.options.body, m.options.tag])).toEqual([
      ["My thread", "Error: rate limited", "aui:t1:error"],
      ["Kiro", "Waiting for your approval: Write", "aui:t2:approval"],
    ]);
  });

  it("needs the permission: default or denied never constructs a notification", () => {
    for (const permission of ["default", "denied"] as NotificationPermission[]) {
      const { notifier, made } = setup({ permission });
      expect(notifier.enabled()).toBe(false);
      notifier.approval("t1", "c1", "Bash");
      expect(made).toHaveLength(0);
    }
  });

  it("clicking focuses the window, switches to the thread and closes the notification", () => {
    const { notifier, made, activate, win } = setup();
    notifier.approval("t1", "c1", "Bash");
    made[0].onclick?.();
    expect(win.focus).toHaveBeenCalled();
    expect(activate).toHaveBeenCalledWith("t1");
    expect(made[0].closed).toBe(true);
  });

  it("turning it on asks for permission from the click and reports the state", async () => {
    const store = memoryStore();
    const { api } = fakeApi("default", "granted");
    const win = fakeWindow({ api });
    const notifier = createDesktopNotifier({
      inputId: "x", win: win as never, storage: store, getThreadTitle: () => undefined,
      getAgentLabel: () => "Claude", onActivate: () => undefined,
    });
    const seen: string[] = [];
    notifier.subscribe(() => seen.push(notifier.state()));
    // On by default; the permission was never asked.
    expect(notifier.state()).toBe("needs_permission");
    await notifier.setPreference(false);
    expect(notifier.state()).toBe("off");
    expect(api.requestPermission).not.toHaveBeenCalled();
    await notifier.setPreference(true);
    expect(api.requestPermission).toHaveBeenCalledTimes(1);
    expect(notifier.state()).toBe("on");
    expect(readPref(store)).toBe(true);
    await notifier.setPreference(false);
    expect(notifier.state()).toBe("off");
    expect(seen).toContain("on");
  });

  it("on by default: a granted permission fires with no Settings action", () => {
    const { notifier, made, store } = setup({ permission: "granted" });
    expect(store.data.has(PREF_KEY)).toBe(false);
    expect(notifier.enabled()).toBe(true);
    expect(notifier.state()).toBe("on");
    notifier.runStarted("t1", "r1");
    notifier.markDone("t1", "r1");
    notifier.flush(() => [text("Done")]);
    expect(made).toHaveLength(1);
  });

  it("the first Send asks for a never-asked permission exactly once", async () => {
    const { notifier, api, store } = setup({ permission: "default" });
    expect(notifier.state()).toBe("needs_permission");
    notifier.userSent();
    expect(api.requestPermission).toHaveBeenCalledTimes(1);
    expect(store.data.get(ASKED_KEY)).toBe("1");
    await Promise.resolve(); await Promise.resolve();
    expect(notifier.state()).toBe("on");
    notifier.userSent();
    expect(api.requestPermission).toHaveBeenCalledTimes(1);
  });

  it("a dismissed prompt is not asked again on later Sends or later pages", () => {
    const store = memoryStore();
    const a = setup({ store, permission: "default" });
    a.api.requestPermission = vi.fn(async () => "default" as NotificationPermission);
    a.notifier.userSent();
    a.notifier.userSent();
    expect(a.api.requestPermission).toHaveBeenCalledTimes(1);
    const b = setup({ store, permission: "default" });
    b.notifier.userSent();
    expect(b.api.requestPermission).not.toHaveBeenCalled();
  });

  it("Send never asks when denied, unsupported, or turned off", () => {
    const denied = setup({ permission: "denied" });
    denied.notifier.userSent();
    expect(denied.api.requestPermission).not.toHaveBeenCalled();
    expect(denied.notifier.state()).toBe("blocked");
    const off = setup({ permission: "default", pref: false });
    off.notifier.userSent();
    expect(off.api.requestPermission).not.toHaveBeenCalled();
    expect(off.store.data.has(ASKED_KEY)).toBe(false);
    const unsupported = createDesktopNotifier({
      inputId: "x", win: fakeWindow({}) as never, storage: memoryStore(), getThreadTitle: () => undefined,
      getAgentLabel: () => "Claude", onActivate: () => undefined,
    });
    expect(() => unsupported.userSent()).not.toThrow();
    expect(unsupported.state()).toBe("unsupported");
  });

  it("a refused permission shows as blocked", async () => {
    const { api } = fakeApi("default", "denied");
    const notifier = createDesktopNotifier({
      inputId: "x", win: fakeWindow({ api }) as never, storage: memoryStore(), getThreadTitle: () => undefined,
      getAgentLabel: () => "Claude", onActivate: () => undefined,
    });
    await notifier.setPreference(true);
    expect(notifier.state()).toBe("blocked");
    expect(notifier.enabled()).toBe(false);
  });

  it("catches up once on the next page when the run ended while its page was gone", () => {
    const store = memoryStore();
    const a = setup({ store, pageId: "page-a" });
    a.notifier.runStarted("t1", "r1");
    a.win.fire("pagehide");
    a.notifier.dispose();

    const b = setup({ store, pageId: "page-b" });
    // Still running in the background: keep the record, no notification.
    b.notifier.history("t1", [{ ...text("partial"), metadata: { custom: { stillRunning: true } } }]);
    expect(b.made).toHaveLength(0);
    b.notifier.history("t1", [text("Finished while you were away")]);
    b.notifier.history("t1", [text("Finished while you were away")]);
    expect(b.made).toHaveLength(1);
    expect(b.made[0].options).toMatchObject({ body: "Finished while you were away", tag: "aui:t1:done" });

    // A third page sees nothing left.
    const c = setup({ store, pageId: "page-c" });
    c.notifier.history("t1", [text("Finished while you were away")]);
    expect(c.made).toHaveLength(0);
  });

  it("does not catch up a run whose page is still open, nor on a visible page", () => {
    const store = memoryStore();
    const a = setup({ store, pageId: "page-a" });
    a.notifier.runStarted("t1", "r1");
    const b = setup({ store, pageId: "page-b" });
    b.notifier.history("t1", [text("x")]);
    expect(b.made).toHaveLength(0);

    a.win.fire("pagehide");
    const visible = setup({ store, pageId: "page-v", hidden: false });
    visible.notifier.history("t1", [text("x")]);
    expect(visible.made).toHaveLength(0);
    // The visible page consumed it: nobody fires it later.
    const d = setup({ store, pageId: "page-d" });
    d.notifier.history("t1", [text("x")]);
    expect(d.made).toHaveLength(0);
  });

  it("ignores catch-up records older than a day", () => {
    const store = memoryStore();
    store.setItem(`${RUNS_KEY_PREFIX}chat_input`, JSON.stringify({
      t1: { runId: "r1", page: "old", at: Date.now() - 25 * 3600_000, orphaned: true },
    }));
    const b = setup({ store, pageId: "page-b" });
    b.notifier.history("t1", [text("x")]);
    expect(b.made).toHaveLength(0);
  });

  it("survives a Notification constructor that throws", () => {
    const store = memoryStore();
    writePref(store, true);
    const api = Object.assign(function () { throw new TypeError("Illegal constructor"); }, {
      permission: "granted", requestPermission: async () => "granted",
    });
    const notifier = createDesktopNotifier({
      inputId: "x", win: fakeWindow({ api, hidden: true }) as never, storage: store,
      getThreadTitle: () => undefined, getAgentLabel: () => "Claude", onActivate: () => undefined,
    });
    expect(() => notifier.approval("t1", "c1", "Bash")).not.toThrow();
  });
});

describe("notify mode (when to notify)", () => {
  it("stores the mode next to the switch; no stored value or a bad one = other", () => {
    const store = memoryStore();
    expect(MODE_KEY.startsWith(`${PREF_KEY}:`)).toBe(true);
    expect(readMode(store)).toBe("other");
    for (const mode of ["always", "away", "other"] as NotifyMode[]) {
      writeMode(store, mode);
      expect(store.data.get(MODE_KEY)).toBe(mode);
      expect(readMode(store)).toBe(mode);
    }
    store.setItem(MODE_KEY, "sometimes");
    expect(readMode(store)).toBe("other");
    expect(readMode(undefined)).toBe("other");
    const broken = { getItem: () => { throw new Error("denied"); }, setItem: () => { throw new Error("x"); }, removeItem: () => undefined };
    expect(readMode(broken)).toBe("other");
    expect(() => writeMode(broken, "always")).not.toThrow();
    // The on/off switch keeps its own value and default.
    expect(readPref(store)).toBe(true);
  });

  it("decides per mode: always fires, away only when away, other also for a conversation not shown", () => {
    for (const shown of [true, false]) for (const away of [true, false]) {
      expect(shouldNotify("always", { shown, away })).toBe(true);
      expect(shouldNotify("away", { shown, away })).toBe(away);
      expect(shouldNotify("other", { shown, away })).toBe(away || !shown);
    }
  });

  type Row = { mode: NotifyMode; shown: boolean; hidden: boolean; topFocused: boolean; kind: NotifyKind };
  const rows: Row[] = [];
  for (const mode of ["other", "always", "away"] as NotifyMode[])
    for (const shown of [true, false]) for (const hidden of [true, false])
      for (const topFocused of [true, false]) for (const kind of ["done", "error", "approval"] as NotifyKind[])
        rows.push({ mode, shown, hidden, topFocused, kind });

  it.each(rows)("mode=$mode shown=$shown hidden=$hidden topFocused=$topFocused kind=$kind", (row) => {
    const store = memoryStore();
    if (row.mode !== "other") writeMode(store, row.mode);
    const { api, made } = fakeApi("granted");
    const win = fakeWindow({ api, hidden: row.hidden, topFocused: row.topFocused });
    const notifier = createDesktopNotifier({
      inputId: "chat_input", win: win as never, storage: store, pageId: "page-a",
      getThreadTitle: () => "B", getAgentLabel: () => "Claude", onActivate: () => undefined,
      getShownThread: () => (row.shown ? "tB" : "tA"),
    });
    if (row.kind === "done") {
      notifier.runStarted("tB", "r1");
      notifier.markDone("tB", "r1");
      notifier.flush(() => [text("finished")]);
    } else if (row.kind === "error") {
      notifier.runError("tB", "r1", "bad");
    } else {
      notifier.approval("tB", "c1", "Bash");
    }
    const away = row.hidden || !row.topFocused;
    const expected = row.mode === "always" || away || (row.mode === "other" && !row.shown);
    expect(made).toHaveLength(expected ? 1 : 0);
    if (expected) expect(made[0].options.tag).toBe(`aui:tB:${row.kind}`);
  });

  it("without a shown-thread reader, other falls back to the away rule", () => {
    const { api, made } = fakeApi("granted");
    const notifier = createDesktopNotifier({
      inputId: "x", win: fakeWindow({ api, hidden: false, topFocused: true }) as never, storage: memoryStore(),
      getThreadTitle: () => undefined, getAgentLabel: () => "Claude", onActivate: () => undefined,
    });
    notifier.approval("t1", "c1", "Bash");
    expect(made).toHaveLength(0);
  });

  it("setMode stores the choice, tells listeners and applies at once", () => {
    const store = memoryStore();
    const { api, made } = fakeApi("granted");
    const notifier = createDesktopNotifier({
      inputId: "x", win: fakeWindow({ api, hidden: false, topFocused: true }) as never, storage: store,
      getThreadTitle: () => undefined, getAgentLabel: () => "Claude", onActivate: () => undefined,
      getShownThread: () => "t1",
    });
    const listener = vi.fn();
    notifier.subscribe(listener);
    expect(notifier.mode()).toBe("other");
    notifier.approval("t1", "c1", "Bash");
    expect(made).toHaveLength(0);
    notifier.setMode("always");
    expect(listener).toHaveBeenCalled();
    expect(store.data.get(MODE_KEY)).toBe("always");
    expect(notifier.mode()).toBe("always");
    notifier.approval("t1", "c2", "Bash");
    expect(made).toHaveLength(1);
  });

  it("while off, the shown-thread reader is never called", () => {
    const store = memoryStore();
    writePref(store, false);
    writeMode(store, "always");
    const shown = vi.fn(() => "t1");
    const { api, made } = fakeApi("granted");
    const notifier = createDesktopNotifier({
      inputId: "x", win: fakeWindow({ api, hidden: false }) as never, storage: store,
      getThreadTitle: () => undefined, getAgentLabel: () => "Claude", onActivate: () => undefined,
      getShownThread: shown,
    });
    notifier.runStarted("t2", "r1");
    notifier.markDone("t2", "r1");
    notifier.flush(() => [text("x")]);
    notifier.runError("t2", "r2", "bad");
    notifier.approval("t2", "c1", "Bash");
    expect(shown).not.toHaveBeenCalled();
    expect(made).toHaveLength(0);
  });

  it("the shown conversation's catch-up on a visible page fires only in always", () => {
    for (const mode of ["other", "always", "away"] as NotifyMode[]) {
      const store = memoryStore();
      writeMode(store, mode);
      const a = setup({ store, pageId: "page-a" });
      a.notifier.runStarted("t1", "r1");
      a.win.fire("pagehide");
      const { api, made } = fakeApi("granted");
      const b = createDesktopNotifier({
        inputId: "chat_input", win: fakeWindow({ api, hidden: false, topFocused: true }) as never, storage: store,
        pageId: "page-b", getThreadTitle: () => undefined, getAgentLabel: () => "Claude",
        onActivate: () => undefined, getShownThread: () => "t1",
      });
      b.history("t1", [text("done")]);
      expect(made).toHaveLength(mode === "always" ? 1 : 0);
    }
  });
});
