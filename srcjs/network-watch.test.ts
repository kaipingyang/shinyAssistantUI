// Plan 212 (0.5.7.9054): network evidence around a blank Viewer.
import { describe, expect, it } from "vitest";
import {
  createNetworkLog, createNetworkWatch, heartbeatMetrics, parseNetworkWatchAddon, percentile50,
  STORE_PREFIX, MAX_EVENTS, type RecordFn,
} from "./network-watch";

class MemoryStorage {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, v); }
  removeItem(k: string) { this.data.delete(k); }
}

const KEY = "0123456789abcdef";

function harness(opts: { storage?: MemoryStorage; pageId?: string; heartbeatMs?: number; start?: number } = {}) {
  const storage = opts.storage ?? new MemoryStorage();
  const clock = { t: opts.start ?? 1_000_000 };
  const now = () => clock.t;
  const rows: Array<{ event: string; metrics: Record<string, number | string> }> = [];
  const pings: Array<Record<string, number>> = [];
  let sink: RecordFn | undefined = (event, metrics) => rows.push({ event, metrics });
  const log = createNetworkLog({ storage, key: KEY, pageId: opts.pageId ?? "page-a", now });
  const watch = createNetworkWatch({
    log, now, heartbeatMs: opts.heartbeatMs ?? 15_000,
    record: () => sink, sendPing: (p) => pings.push(p),
  });
  return { storage, clock, rows, pings, log, watch, setSink: (s: RecordFn | undefined) => { sink = s; } };
}

describe("parseNetworkWatchAddon", () => {
  it("accepts the addon with a hex key and converts the heartbeat to ms (min 5 s)", () => {
    expect(parseNetworkWatchAddon({ addons: { networkWatch: { version: 1, key: KEY, heartbeatSecs: 15 } } }))
      .toEqual({ key: KEY, heartbeatMs: 15_000 });
    expect(parseNetworkWatchAddon({ addons: { networkWatch: { version: 1, key: KEY, heartbeatSecs: 1 } } })?.heartbeatMs).toBe(5_000);
    expect(parseNetworkWatchAddon({ addons: { networkWatch: { version: 1, key: KEY, heartbeatSecs: 0 } } })?.heartbeatMs).toBe(0);
    expect(parseNetworkWatchAddon({ addons: { networkWatch: { version: 1, key: "not hex!" } } })).toBeNull();
    expect(parseNetworkWatchAddon({ addons: {} })).toBeNull();
    expect(parseNetworkWatchAddon(undefined)).toBeNull();
  });
});

describe("heartbeat", () => {
  it("sends pings only while connected and measures the round trip from the pong", () => {
    const h = harness();
    h.watch.tick();
    expect(h.pings).toHaveLength(0);
    h.watch.onConnected();
    h.watch.tick();
    expect(h.pings).toEqual([{ seq: 1, rttP50Ms: 0, rttMaxMs: 0, offlineCount: 0 }]);
    h.clock.t += 40;
    h.watch.onPong({ seq: 1 });
    h.watch.onPong({ seq: 1 });  // duplicate pong: ignored
    h.clock.t += 15_000;
    h.watch.tick();
    expect(h.pings[1]).toEqual({ seq: 2, rttP50Ms: 40, rttMaxMs: 40, offlineCount: 0 });
    expect(h.log.record.hb.pings).toBe(1);
  });

  it("reports the last minute only and the median", () => {
    expect(percentile50([30, 10, 20])).toBe(20);
    expect(percentile50([])).toBe(0);
    const h = harness();
    h.watch.onConnected();
    for (const ms of [100, 20, 30]) { h.watch.tick(); h.clock.t += ms; h.watch.onPong({ seq: h.pings.length }); h.clock.t += 15_000; }
    h.clock.t += 20_000;  // the 100 ms sample is now older than a minute
    h.watch.tick();
    const last = h.pings[h.pings.length - 1];
    expect(last.rttMaxMs).toBe(30);
  });
});

describe("events", () => {
  it("keeps events while offline and reports them once connected again, with their delay", () => {
    const h = harness();
    h.watch.onConnected();
    h.clock.t += 1_000;
    h.watch.onOffline();
    h.clock.t += 500;
    h.watch.onClosed(1006);
    h.watch.onClosed(1006);  // one note per disconnect
    expect(h.rows).toHaveLength(0);  // not connected: nothing sent yet
    h.clock.t += 4_000;
    h.watch.onOnline();
    expect(h.rows).toHaveLength(0);  // still no WebSocket
    h.clock.t += 2_000;
    h.watch.onConnected();
    const kinds = h.rows.map((r) => r.metrics.kind);
    expect(kinds).toEqual(["offline", "ws_closed", "online", "ws_open"]);
    const byKind = Object.fromEntries(h.rows.map((r) => [r.metrics.kind, r.metrics]));
    expect(byKind.offline.delayMs).toBe(6_500);
    expect(byKind.ws_closed.closeCode).toBe(1006);
    expect(byKind.online.downMs).toBe(4_500);
    expect(byKind.ws_open.downMs).toBe(6_000);
    expect(h.rows.every((r) => r.event === "network_event" && r.metrics.replay === "live")).toBe(true);
    // Reported once.
    h.watch.flush();
    expect(h.rows).toHaveLength(4);
    // The ping carries the offline count and how long ago it was.
    h.watch.tick();
    expect(h.pings[0]).toMatchObject({ offlineCount: 1, offlineAgoMs: 6_500 });
  });

  it("waits for the diagnostics monitor when there is none yet", () => {
    const h = harness();
    h.setSink(undefined);
    h.watch.onConnected();
    h.watch.onOffline();
    h.watch.flush();
    expect(h.rows).toHaveLength(0);
    h.setSink((event, metrics) => h.rows.push({ event, metrics }));
    h.watch.flush();
    expect(h.rows.map((r) => r.metrics.kind)).toEqual(["offline"]);
  });

  it("caps the events kept per page", () => {
    const h = harness();
    for (let i = 0; i < MAX_EVENTS + 10; i++) h.watch.onOffline();
    expect(h.log.record.events).toHaveLength(MAX_EVENTS);
  });
});

describe("a page destroyed by a cleared Viewer", () => {
  it("is reported by the next page of the same Job, with its last heartbeat summary", () => {
    const storage = new MemoryStorage();
    const old = harness({ storage, pageId: "old" });
    old.watch.onConnected();
    old.watch.tick(); old.clock.t += 50; old.watch.onPong({ seq: 1 });
    old.clock.t += 10_000;
    old.watch.onClosed(1001);
    old.clock.t += 2_000;
    old.watch.onPageHide();  // written synchronously while the frame goes away
    const leftAt = old.clock.t;
    expect(storage.getItem(STORE_PREFIX + KEY)).toContain("page_left");

    const next = harness({ storage, pageId: "new", start: leftAt + 8_000 });
    next.watch.onConnected();
    const replayed = next.rows.filter((r) => r.metrics.replay === "previous_page");
    expect(replayed.map((r) => r.event)).toEqual(["network_event", "network_event", "heartbeat_summary"]);
    expect(replayed.map((r) => r.metrics.kind).slice(0, 2)).toEqual(["ws_closed", "page_left"]);
    expect(replayed[1].metrics.delayMs).toBe(8_000);
    expect(replayed[2].metrics).toMatchObject({ pings: 1, rttP50Ms: 50, rttMaxMs: 50, lastOkAgoMs: 12_000, delayMs: 8_000 });
    // Taken once: a later flush reports nothing more from the old page.
    next.rows.length = 0;
    next.watch.flush();
    expect(next.rows).toHaveLength(0);
    expect(storage.getItem(STORE_PREFIX + KEY)).not.toContain('"old"');
  });

  it("leaves another live page alone until it falls silent", () => {
    const storage = new MemoryStorage();
    const other = harness({ storage, pageId: "other" });
    other.watch.onOffline();
    const me = harness({ storage, pageId: "me", start: other.clock.t + 5_000 });
    me.watch.onConnected();
    expect(me.rows).toHaveLength(0);
    me.clock.t += 31_000;
    me.watch.flush();
    expect(me.rows.filter((r) => r.event === "network_event").map((r) => r.metrics.kind)).toEqual(["offline"]);
    expect(me.rows.filter((r) => r.event === "heartbeat_summary")).toHaveLength(1);
  });

  it("survives broken or blocked storage", () => {
    const broken = { getItem: () => { throw new Error("blocked"); }, setItem: () => { throw new Error("quota"); }, removeItem: () => {} };
    const log = createNetworkLog({ storage: broken as unknown as Storage, key: KEY, pageId: "x" });
    expect(() => { log.note("offline"); log.takeOthers(0); log.takeOwn(); }).not.toThrow();
    const storage = new MemoryStorage();
    storage.setItem(STORE_PREFIX + KEY, "{not json");
    const h = harness({ storage });
    h.watch.onConnected();
    expect(() => h.watch.onOffline()).not.toThrow();
  });

  it("summarises a page that never got a pong", () => {
    const m = heartbeatMetrics({ alive: 2_000, events: [], hb: { pings: 0, rtts: [], lastOk: 0, offlineCount: 0, lastOffline: 0 } }, 5_000);
    expect(m).toEqual({ pings: 0, rttP50Ms: 0, rttMaxMs: 0, lastOkAgoMs: 0, offlineCount: 0, delayMs: 3_000, replay: "previous_page" });
  });
});

describe("Job responsiveness from the heartbeat (0.5.8.9039)", () => {
  function timed() {
    const timers: Array<{ at: number; fn: () => void }> = [];
    const storage = new MemoryStorage();
    const clock = { t: 1_000_000 };
    const now = () => clock.t;
    const rows: Array<{ event: string; metrics: Record<string, number | string> }> = [];
    const pings: Array<Record<string, number>> = [];
    const states: boolean[] = [];
    const page = { hidden: false };
    const log = createNetworkLog({ storage, key: KEY, pageId: "page-a", now });
    const watch = createNetworkWatch({
      log, now, heartbeatMs: 5_000, record: () => (event, metrics) => rows.push({ event, metrics }),
      sendPing: (p) => pings.push(p),
      onResponsive: (ok) => states.push(ok),
      setTimer: (fn, ms) => { timers.push({ at: clock.t + ms, fn }); },
      isHidden: () => page.hidden,
    });
    const advance = (ms: number) => {
      clock.t += ms;
      for (const timer of timers.splice(0).filter((x) => {
        if (x.at <= clock.t) return true; timers.push(x); return false;
      })) timer.fn();
    };
    return { watch, rows, pings, states, advance, log, page, timers };
  }

  it("marks the Job not responding when a ping has no pong within 5 s, once", () => {
    const h = timed();
    h.watch.onConnected();
    h.watch.tick();
    h.advance(4_999);
    expect(h.states).toEqual([]);
    h.advance(1);
    expect(h.states).toEqual([false]);
    h.watch.tick();
    h.advance(5_000);
    expect(h.states).toEqual([false]);
    const kinds = h.rows.filter((r) => r.event === "network_event").map((r) => r.metrics.kind);
    expect(kinds).toContain("not_responding");
  });

  it("reports the Job back with how long it was silent when a pong arrives", () => {
    const h = timed();
    h.watch.onConnected();
    h.watch.tick();
    h.advance(5_000);
    h.advance(7_000);
    h.watch.onPong({ seq: h.pings[0].seq });
    expect(h.states).toEqual([false, true]);
    h.watch.flush();
    const back = h.rows.find((r) => r.event === "network_event" && r.metrics.kind === "responding");
    expect(back?.metrics.downMs).toBe(12_000);
  });

  it("a pong in time keeps it quiet", () => {
    const h = timed();
    h.watch.onConnected();
    h.watch.tick();
    h.advance(300);
    h.watch.onPong({ seq: h.pings[0].seq });
    h.advance(10_000);
    expect(h.states).toEqual([]);
  });

  // 0.5.8.9045: a hidden page's timers are throttled (down to one wake-up a minute),
  // so a late pong timer is no sign of a stuck Job.
  it("a hidden page still pings but never reports the Job not responding", () => {
    const h = timed();
    h.watch.onConnected();
    h.page.hidden = true;
    h.watch.onVisibility(true);
    for (let i = 0; i < 5; i += 1) { h.watch.tick(); h.advance(60_000); }
    expect(h.pings.length).toBe(5);
    expect(h.timers.length).toBe(0);
    expect(h.states).toEqual([]);
  });

  it("a pong timer that fires after the page was hidden is ignored", () => {
    const h = timed();
    h.watch.onConnected();
    h.watch.tick();                       // visible: the timer starts
    h.advance(1_000);
    h.page.hidden = true;
    h.watch.onVisibility(true);
    h.advance(55_000);                    // the throttled timer runs late
    h.page.hidden = false;
    expect(h.states).toEqual([]);
    const kinds = h.rows.filter((r) => r.event === "network_event").map((r) => r.metrics.kind);
    expect(kinds).not.toContain("not_responding");
  });

  it("showing the page again pings at once, and a Job that does not answer then is reported", () => {
    const h = timed();
    h.watch.onConnected();
    h.page.hidden = true;
    h.watch.onVisibility(true);
    h.watch.tick();
    h.advance(60_000);
    h.page.hidden = false;
    const before = h.pings.length;
    h.watch.onVisibility(false);
    expect(h.pings.length).toBe(before + 1);
    h.advance(5_000);
    expect(h.states).toEqual([false]);
  });

  it("showing the page again with a Job that answers stays quiet", () => {
    const h = timed();
    h.watch.onConnected();
    h.page.hidden = true;
    h.watch.onVisibility(true);
    h.page.hidden = false;
    h.watch.onVisibility(false);
    h.advance(200);
    h.watch.onPong({ seq: h.pings[h.pings.length - 1].seq });
    h.advance(10_000);
    expect(h.states).toEqual([]);
  });
});
