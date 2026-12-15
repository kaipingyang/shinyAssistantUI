// Plan 212 (0.5.7.9054, Background Job only): network evidence around a blank Viewer.
//
// A blank Viewer is usually the Workbench IDE re-initialising its panes after it
// lost its connection; the Job keeps running. To tell a network blip from other
// causes the page:
//   * sends a heartbeat (`<id>_page_ping`) every `heartbeatSecs`; the Job answers
//     (`<id>:page-pong`) and keeps the page's last report for its page_session row;
//   * notes offline/online, WebSocket close/open and page-left moments in
//     localStorage (synchronous, so it still works while the page is going away)
//     and reports them as diagnostics (`network_event`) once it is connected;
//   * reports what an earlier page of the same Job left behind (the page a cleared
//     Viewer destroyed), including its last heartbeat summary (`heartbeat_summary`).
// Rows reported late carry `delayMs`: the event happened at ts - delayMs.
// Only times, counts and close codes are kept. Every storage access is guarded.
import { useEffect, useMemo, useRef } from "react";
import { onShinyEvent } from "./shiny-events";
import { reportJobResponsive } from "./connection-recovery";

// eslint-disable-next-line @typescript-eslint/no-explicit-any
declare const Shiny: any;

export type NetworkWatchConfig = { key: string; heartbeatMs: number };
// 0.5.8.9039: not_responding / responding = a heartbeat went unanswered for
// PONG_TIMEOUT_MS while the WebSocket stayed open (the Job's R loop is busy), and
// the first pong after that (`down` = ms since the unanswered ping).
export type NetKind = "offline" | "online" | "ws_closed" | "ws_open" | "page_left" | "not_responding" | "responding";
export type NetEvent = { k: NetKind; t: number; code?: number; down?: number };
export type HeartbeatState = {
  pings: number;
  rtts: Array<[number, number]>;  // [time, round trip ms], last minute only
  lastOk: number;                 // 0 = never
  offlineCount: number;
  lastOffline: number;            // 0 = never
};
export type PageRecord = { alive: number; events: NetEvent[]; hb: HeartbeatState };
type Store = { v: 1; pages: Record<string, PageRecord> };
type StorageLike = Pick<Storage, "getItem" | "setItem" | "removeItem">;
export type RecordFn = (event: string, metrics: Record<string, number | string>) => void;

export const STORE_PREFIX = "aui-net:v1:";
export const MAX_EVENTS = 50;
export const MAX_PAGES = 4;
export const MAX_BYTES = 32_000;
const RTT_WINDOW_MS = 60_000;
const KINDS: NetKind[] = ["offline", "online", "ws_closed", "ws_open", "page_left", "not_responding", "responding"];
export const PONG_TIMEOUT_MS = 5_000;

const clampMs = (value: number) =>
  Number.isFinite(value) && value > 0 ? Math.min(Math.round(value), 2 ** 40) : 0;

export function parseNetworkWatchAddon(config: Record<string, unknown> | undefined): NetworkWatchConfig | null {
  const addons = config?.addons;
  if (!addons || typeof addons !== "object") return null;
  const raw = (addons as Record<string, unknown>).networkWatch as
    { version?: unknown; key?: unknown; heartbeatSecs?: unknown } | undefined;
  if (!raw || raw.version !== 1 || typeof raw.key !== "string" || !/^[0-9a-f]{8,64}$/.test(raw.key)) return null;
  const secs = typeof raw.heartbeatSecs === "number" && Number.isFinite(raw.heartbeatSecs) && raw.heartbeatSecs >= 0
    ? raw.heartbeatSecs : 15;
  return { key: raw.key, heartbeatMs: secs === 0 ? 0 : Math.max(5, secs) * 1000 };
}

const emptyHeartbeat = (): HeartbeatState => ({ pings: 0, rtts: [], lastOk: 0, offlineCount: 0, lastOffline: 0 });

function readStore(storage: StorageLike | undefined, key: string): Store {
  if (!storage) return { v: 1, pages: {} };
  try {
    const parsed = JSON.parse(storage.getItem(STORE_PREFIX + key) ?? "null") as Store | null;
    if (!parsed || parsed.v !== 1 || typeof parsed.pages !== "object" || parsed.pages === null) return { v: 1, pages: {} };
    return parsed;
  } catch {
    return { v: 1, pages: {} };
  }
}

function writeStore(storage: StorageLike | undefined, key: string, store: Store): void {
  if (!storage) return;
  try {
    const ids = Object.keys(store.pages);
    if (ids.length > MAX_PAGES) {
      ids.sort((a, b) => store.pages[a].alive - store.pages[b].alive)
        .slice(0, ids.length - MAX_PAGES).forEach((id) => { delete store.pages[id]; });
    }
    let text = JSON.stringify(store);
    // Too big: keep the newest half of every page's events until it fits.
    while (text.length > MAX_BYTES && Object.values(store.pages).some((p) => p.events.length > 1)) {
      Object.values(store.pages).forEach((p) => { p.events = p.events.slice(Math.floor(p.events.length / 2)); });
      text = JSON.stringify(store);
    }
    if (Object.keys(store.pages).length === 0) storage.removeItem(STORE_PREFIX + key);
    else storage.setItem(STORE_PREFIX + key, text);
  } catch { /* quota or blocked storage: diagnostics are best effort */ }
}

export function percentile50(values: number[]): number {
  if (!values.length) return 0;
  const sorted = [...values].sort((a, b) => a - b);
  return Math.round(sorted[Math.floor((sorted.length - 1) / 2)]);
}

/** The heartbeat summary at `now`: round trips of the last minute, offline events. */
export function summarize(hb: HeartbeatState, now: number) {
  const recent = hb.rtts.filter(([t]) => now - t <= RTT_WINDOW_MS).map(([, ms]) => ms);
  return {
    rttP50Ms: percentile50(recent),
    rttMaxMs: recent.length ? Math.round(Math.max(...recent)) : 0,
    offlineCount: hb.offlineCount,
    offlineAgoMs: hb.lastOffline > 0 ? clampMs(now - hb.lastOffline) : undefined,
  };
}

export function eventMetrics(event: NetEvent, now: number, replay: "live" | "previous_page") {
  return {
    kind: event.k,
    closeCode: Number.isSafeInteger(event.code) && (event.code as number) >= 0 ? (event.code as number) : 0,
    downMs: clampMs(event.down ?? 0),
    delayMs: clampMs(now - event.t),
    replay,
  };
}

export function heartbeatMetrics(record: PageRecord, now: number) {
  const s = summarize(record.hb, record.alive);
  return {
    pings: record.hb.pings,
    rttP50Ms: s.rttP50Ms,
    rttMaxMs: s.rttMaxMs,
    lastOkAgoMs: record.hb.lastOk > 0 ? clampMs(record.alive - record.hb.lastOk) : 0,
    offlineCount: record.hb.offlineCount,
    delayMs: clampMs(now - record.alive),
    replay: "previous_page" as const,
  };
}

export type NetworkLogDeps = { storage?: StorageLike; key: string; pageId: string; now?: () => number };

/** This page's record, persisted on every change. */
export function createNetworkLog({ storage, key, pageId, now = Date.now }: NetworkLogDeps) {
  const mine: PageRecord = { alive: now(), events: [], hb: emptyHeartbeat() };
  const save = () => {
    mine.alive = now();
    const store = readStore(storage, key);
    store.pages[pageId] = mine;
    writeStore(storage, key, store);
  };
  return {
    record: mine,
    note(k: NetKind, extra: { code?: number; down?: number } = {}) {
      if (!KINDS.includes(k)) return;
      mine.events.push({ k, t: now(), ...extra });
      if (mine.events.length > MAX_EVENTS) mine.events.splice(0, mine.events.length - MAX_EVENTS);
      if (k === "offline") { mine.hb.offlineCount += 1; mine.hb.lastOffline = now(); }
      save();
    },
    roundTrip(ms: number) {
      const t = now();
      mine.hb.pings += 1;
      mine.hb.lastOk = t;
      mine.hb.rtts = [...mine.hb.rtts.filter(([at]) => t - at <= RTT_WINDOW_MS), [t, Math.max(0, ms)]];
      save();
    },
    touch: save,
    /** Remove and return this page's unreported events. */
    takeOwn(): NetEvent[] {
      const events = mine.events;
      mine.events = [];
      save();
      return events;
    },
    /** Remove and return records other pages left: gone (page_left) or silent for `staleMs`. */
    takeOthers(staleMs: number): PageRecord[] {
      const store = readStore(storage, key);
      const t = now();
      const out: PageRecord[] = [];
      for (const [id, page] of Object.entries(store.pages)) {
        if (id === pageId || !page || typeof page.alive !== "number") continue;
        const gone = Array.isArray(page.events) && page.events.some((e) => e.k === "page_left");
        if (gone || t - page.alive >= staleMs) {
          out.push({ alive: page.alive, events: Array.isArray(page.events) ? page.events : [], hb: { ...emptyHeartbeat(), ...page.hb } });
          delete store.pages[id];
        }
      }
      if (out.length) { store.pages[pageId] = mine; writeStore(storage, key, store); }
      return out;
    },
  };
}

export type NetworkWatchDeps = {
  log: ReturnType<typeof createNetworkLog>;
  sendPing: (ping: Record<string, number>) => void;
  record: () => RecordFn | undefined;   // the diagnostics monitor, when there is one
  heartbeatMs: number;
  now?: () => number;
  /** Called with false when the Job stops answering the heartbeat, true when it is back. */
  onResponsive?: (ok: boolean) => void;
  /** One-shot timer (default window.setTimeout); one per ping, never a new interval. */
  setTimer?: (fn: () => void, ms: number) => void;
  /** 0.5.8.9045: true while the page is hidden (default document.hidden). */
  isHidden?: () => boolean;
};

const documentHidden = () => {
  try { return typeof document !== "undefined" && document.visibilityState === "hidden"; } catch { return false; }
};

/** The watcher's logic, without timers or DOM (tests drive it directly). */
export function createNetworkWatch({
  log, sendPing, record, heartbeatMs, now = Date.now, onResponsive = () => {},
  setTimer = (fn, ms) => { setTimeout(fn, ms); }, isHidden = documentHidden,
}: NetworkWatchDeps) {
  let connected = false;
  let silentSince = 0;   // > 0 while the Job does not answer
  let seq = 0;
  const pending = new Map<number, number>();
  let closedAt = 0;
  // 0.5.8.9045: the browser throttles a hidden page's timers (to one wake-up a
  // minute in Chrome), so a pong timer that ran late says nothing about the Job.
  // No pong timer is started while hidden, and one that fires after the page was
  // hidden since its ping is ignored.
  let hiddenAt = isHidden() ? now() : 0;
  const staleMs = Math.max(30_000, 2 * heartbeatMs);

  const flush = () => {
    const sink = record();
    if (!connected || !sink) return;
    const t = now();
    for (const page of log.takeOthers(staleMs)) {
      for (const event of page.events) sink("network_event", eventMetrics(event, t, "previous_page"));
      sink("heartbeat_summary", heartbeatMetrics(page, t));
    }
    for (const event of log.takeOwn()) sink("network_event", eventMetrics(event, t, "live"));
  };

  return {
    flush,
    connected: () => connected,
    onConnected() {
      connected = true;
      if (closedAt > 0) { log.note("ws_open", { down: now() - closedAt }); closedAt = 0; }
      flush();
    },
    onClosed(code?: number) {
      if (!connected) return;  // one note per disconnect
      connected = false;
      closedAt = now();
      log.note("ws_closed", { code });
    },
    onOffline() { log.note("offline"); },
    onOnline() {
      const last = log.record.hb.lastOffline;
      log.note("online", { down: last > 0 ? now() - last : 0 });
      flush();
    },
    onPageHide() { log.note("page_left"); },
    /** Visibility changed: when the page shows again, ping at once to re-check. */
    onVisibility(hidden: boolean) {
      if (hidden) { hiddenAt = now(); return; }
      this.tick();
    },
    tick() {
      if (!connected || heartbeatMs <= 0) { log.touch(); return; }
      seq += 1;
      pending.set(seq, now());
      if (pending.size > 20) pending.delete(pending.keys().next().value as number);
      const s = summarize(log.record.hb, now());
      const ping: Record<string, number> = {
        seq, rttP50Ms: s.rttP50Ms, rttMaxMs: s.rttMaxMs, offlineCount: s.offlineCount,
      };
      if (s.offlineAgoMs !== undefined) ping.offlineAgoMs = s.offlineAgoMs;
      try { sendPing(ping); } catch { /* best effort */ }
      const mine = seq;
      const sentAt = now();
      if (isHidden()) { hiddenAt = sentAt; log.touch(); flush(); return; }
      setTimer(() => {
        if (!connected || silentSince > 0 || !pending.has(mine)) return;
        if (isHidden()) { hiddenAt = now(); return; }
        if (hiddenAt > sentAt) return;
        silentSince = sentAt;
        log.note("not_responding");
        try { onResponsive(false); } catch { /* best effort */ }
        flush();
      }, PONG_TIMEOUT_MS);
      log.touch();
      flush();
    },
    onPong(value: unknown) {
      const n = typeof value === "object" && value !== null ? Number((value as { seq?: unknown }).seq) : NaN;
      const sent = pending.get(n);
      if (sent === undefined) return;
      pending.delete(n);
      log.roundTrip(now() - sent);
      if (silentSince > 0) {
        // Older pings answered late are not round trips worth keeping as pending.
        pending.clear();
        log.note("responding", { down: now() - silentSince });
        silentSince = 0;
        try { onResponsive(true); } catch { /* best effort */ }
        flush();
      }
    },
  };
}

const pongHandlers = new Map<string, (data: unknown) => void>();

function socketOf(): { readyState?: number; addEventListener?: (n: string, f: (e: { code?: number }) => void) => void } | undefined {
  try { return Shiny?.shinyapp?.$socket ?? undefined; } catch { return undefined; }
}

const randomId = () => {
  try { return Array.from(crypto.getRandomValues(new Uint8Array(6)), (b) => b.toString(16).padStart(2, "0")).join(""); }
  catch { return Math.random().toString(16).slice(2, 14); }
};

/** Starts the watcher when the addin declared the addon. `recordRef.current()`
 *  returns the current diagnostics sink, or undefined while there is none (events
 *  then wait in storage). */
export function useNetworkWatch(
  inputId: string,
  config: Record<string, unknown> | undefined,
  recordRef: { current: () => RecordFn | undefined },
): void {
  const parsed = useMemo(() => parseNetworkWatchAddon(config), [config]);
  const key = parsed?.key;
  const heartbeatMs = parsed?.heartbeatMs ?? 0;
  const recordLatest = useRef(recordRef);
  recordLatest.current = recordRef;
  useEffect(() => {
    if (!key || typeof window === "undefined") return undefined;
    let storage: StorageLike | undefined;
    try { storage = window.localStorage; } catch { storage = undefined; }
    const log = createNetworkLog({ storage, key, pageId: randomId() });
    const watch = createNetworkWatch({
      log,
      heartbeatMs,
      record: () => recordLatest.current.current(),
      sendPing: (ping) => Shiny.setInputValue(`${inputId}_page_ping`, ping, { priority: "event" }),
      onResponsive: reportJobResponsive,
    });
    const hadHandler = pongHandlers.has(inputId);
    pongHandlers.set(inputId, (data) => watch.onPong(data));
    if (!hadHandler) {
      try { Shiny.addCustomMessageHandler(`${inputId}:page-pong`, (data: unknown) => pongHandlers.get(inputId)?.(data)); }
      catch { /* no Shiny (tests) */ }
    }
    const watched = new WeakSet<object>();
    let socketWatched = false;
    const attachSocket = () => {
      const socket = socketOf();
      socketWatched = false;
      if (!socket || typeof socket.addEventListener !== "function") return;
      socketWatched = true;
      if (watched.has(socket)) return;
      watched.add(socket);
      socket.addEventListener("close", (event) => watch.onClosed(typeof event?.code === "number" ? event.code : 0));
    };
    const onConnected = () => { attachSocket(); watch.onConnected(); };
    // Fallback when the transport is not a WebSocket we can listen to.
    const onDisconnected = () => { if (!socketWatched) watch.onClosed(0); };
    const offConnected = onShinyEvent("shiny:connected", onConnected);
    const offDisconnected = onShinyEvent("shiny:disconnected", onDisconnected);
    const onOffline = () => watch.onOffline();
    const onOnline = () => watch.onOnline();
    const onHide = () => watch.onPageHide();
    const onVisibility = () => watch.onVisibility(documentHidden());
    window.addEventListener("offline", onOffline);
    window.addEventListener("online", onOnline);
    window.addEventListener("pagehide", onHide);
    document.addEventListener("visibilitychange", onVisibility);
    if (socketOf()?.readyState === 1) onConnected();
    else log.touch();
    // One timer at the heartbeat pace (it also keeps this page's record fresh).
    const timer = window.setInterval(() => watch.tick(), heartbeatMs > 0 ? heartbeatMs : 30_000);
    return () => {
      offConnected();
      offDisconnected();
      window.removeEventListener("offline", onOffline);
      window.removeEventListener("online", onOnline);
      window.removeEventListener("pagehide", onHide);
      document.removeEventListener("visibilitychange", onVisibility);
      window.clearInterval(timer);
      if (pongHandlers.get(inputId)) pongHandlers.set(inputId, () => {});
    };
  }, [inputId, key, heartbeatMs]);
}
