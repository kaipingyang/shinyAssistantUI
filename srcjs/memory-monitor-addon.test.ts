import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  createMemoryMonitorBridge,
  parseMemoryMonitorAddon,
  parseMemoryMonitorFrame,
  type MemoryMonitorFrame,
} from "./memory-monitor-addon";

type Handler = (data: unknown) => void;
let handlers: Record<string, Handler>;
let inputs: Array<{ id: string; value: unknown; opts?: unknown }>;
let serial = 0;

const addon = (ownerSeed = 10, lastRevision = 0) => ({ version: 2 as const, ownerSeed, lastRevision });
const sample = {
  state: "normal" as const,
  pssBytes: 80,
  rssBytes: 90,
  treeRssBytes: 260,
  treeProcessCount: 3,
  cgroupCurrentBytes: 2465 * 1024 ** 2,
  cgroupMaxBytes: 29296 * 1024 ** 2,
  cgroupLimited: true,
  softPssBytes: 100,
  hardPssBytes: 200,
  softRssBytes: 125,
  hardRssBytes: 225,
};
const frame = (ownerId: number, openId: number, revision: number): MemoryMonitorFrame => ({
  version: 2, ownerId, openId, revision, sample,
});
const session = {
  currentAvailable: true, limitKind: "limited",
  anonBytes: 1.75 * 1024 ** 3, fileBytes: 26.25 * 1024 ** 3,
  inactiveFileBytes: 26 * 1024 ** 3, shmemBytes: 0,
  dirtyFileBytes: 0, writebackFileBytes: 0,
  limitEvents: 12529, oomEvents: 0, oomKillEvents: 0,
  limitEventsDelta: null, oomEventsDelta: null, oomKillEventsDelta: null,
  intervalMs: null, psiSomeAvg10: 0.25, psiFullAvg10: 0,
};
const v4Frame = (ownerId = 100, openId = 1, revision = 1) => ({
  version: 4, ownerId, openId, revision,
  sample: { ...sample, sampledAt: 1789723063000, treeSampledAt: 0, cgroupSampledAt: 1789723063000, session },
});

beforeEach(() => {
  handlers = {};
  inputs = [];
  serial += 1;
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  (globalThis as any).Shiny = {
    addCustomMessageHandler: (type: string, handler: Handler) => { handlers[type] = handler; },
    setInputValue: (id: string, value: unknown, opts?: unknown) => inputs.push({ id, value, opts }),
  };
});

describe("memory monitor exact v2 latest snapshot", () => {
  it("negotiates v3 real sample times while continuing to accept v2", () => {
    const config = { ...addon(70), version: 3 as const };
    expect(parseMemoryMonitorAddon({ addons: { memoryMonitor: config } })).toEqual(config);
    const timed = {
      ...frame(70, 1, 7), version: 3,
      sample: { ...sample, sampledAt: 1789723063000, treeSampledAt: 1789723053000, cgroupSampledAt: 1789723053000 },
    };
    expect(parseMemoryMonitorFrame(timed)).toEqual(timed);
    expect(parseMemoryMonitorFrame(frame(70, 1, 7))).toEqual(frame(70, 1, 7));
    expect(parseMemoryMonitorFrame({ ...timed, sample: { ...timed.sample, sampledAt: -1 } })).toBeUndefined();
    expect(parseMemoryMonitorFrame({ ...timed, sample: { ...timed.sample, sampledAt: Number.MAX_SAFE_INTEGER } })).toBeUndefined();
    expect(parseMemoryMonitorFrame({ ...timed, sample: { ...timed.sample, extra: 1 } })).toBeUndefined();
    expect(parseMemoryMonitorFrame({ ...timed, sample })).toBeUndefined();
    const inputId = `memory-v3-${serial}`;
    const bridge = createMemoryMonitorBridge(inputId, config);
    bridge.setVisible(true);
    expect(inputs.at(-1)?.value).toMatchObject({ version: 3, ownerId: 70 });
    handlers[`${inputId}:memory-monitor-sample`](frame(70, 1, 7));
    expect(bridge.snapshot()).toBeNull();
    handlers[`${inputId}:memory-monitor-sample`](timed);
    expect(bridge.snapshot()).toEqual(timed);
    bridge.dispose();
  });

  describe("memory monitor v4 session breakdown", () => {
    it("requires the exact nested shape without confusing null with zero", () => {
      const valid = v4Frame();
      expect(parseMemoryMonitorFrame(valid)).toEqual(valid);
      const replace = (fields: Record<string, unknown>) => ({
        ...valid, sample: { ...valid.sample, session: { ...session, ...fields } },
      });
      for (const key of Object.keys(session)) {
        const incomplete = { ...session } as Record<string, unknown>;
        delete incomplete[key];
        expect(parseMemoryMonitorFrame({ ...valid, sample: { ...valid.sample, session: incomplete } }))
          .toBeUndefined();
      }
      for (const key of ["anonBytes", "fileBytes", "inactiveFileBytes", "shmemBytes",
        "dirtyFileBytes", "writebackFileBytes", "limitEvents", "oomEvents", "oomKillEvents",
        "limitEventsDelta", "oomEventsDelta", "oomKillEventsDelta"]) {
        for (const value of [null, 0, 123]) expect(parseMemoryMonitorFrame(replace({ [key]: value }))).toBeDefined();
        for (const value of [-1, 1.5, Number.MAX_SAFE_INTEGER + 1, "0", undefined]) {
          expect(parseMemoryMonitorFrame(replace({ [key]: value }))).toBeUndefined();
        }
      }
      for (const key of ["psiSomeAvg10", "psiFullAvg10"]) {
        for (const value of [null, 0, 0.25, 100]) expect(parseMemoryMonitorFrame(replace({ [key]: value }))).toBeDefined();
        for (const value of [-1, 101, NaN, Infinity, "0"]) expect(parseMemoryMonitorFrame(replace({ [key]: value }))).toBeUndefined();
      }
      for (const value of [0, -1, 1.5]) expect(parseMemoryMonitorFrame(replace({ intervalMs: value }))).toBeUndefined();
      expect(parseMemoryMonitorFrame(replace({ intervalMs: 10000 }))).toBeDefined();
      expect(parseMemoryMonitorFrame(replace({ currentAvailable: 0 }))).toBeUndefined();
      expect(parseMemoryMonitorFrame(replace({ limitKind: "missing" }))).toBeUndefined();
      expect(parseMemoryMonitorFrame(replace({ currentAvailable: false, limitKind: "unknown" }))).toBeDefined();
      expect(parseMemoryMonitorFrame(replace({ limitKind: "unlimited" }))).toBeDefined();
      expect(parseMemoryMonitorFrame(replace({ path: "/PRIVATE" }))).toBeUndefined();
      expect(parseMemoryMonitorFrame({ ...valid, sample: { ...valid.sample, session: [] } })).toBeUndefined();
      expect(parseMemoryMonitorFrame({ ...valid, version: 3 })).toBeUndefined();
      expect(parseMemoryMonitorFrame({ ...frame(100, 1, 1), sample: { ...sample, session } })).toBeUndefined();
    });

    it("negotiates v4 while preserving owner/version checks and one frozen frame per refresh", () => {
      const config = { ...addon(100), version: 4 as const };
      expect(parseMemoryMonitorAddon({ addons: { memoryMonitor: config } })).toEqual(config);
      const inputId = `memory-v4-${serial}`;
      const bridge = createMemoryMonitorBridge(inputId, config);
      bridge.setVisible(true);
      expect(inputs.at(-1)?.value).toMatchObject({ version: 4, ownerId: 100 });
      handlers[`${inputId}:memory-monitor-sample`](frame(100, 1, 1));
      handlers[`${inputId}:memory-monitor-sample`](v4Frame(99));
      expect(bridge.snapshot()).toBeNull();
      handlers[`${inputId}:memory-monitor-sample`](v4Frame());
      handlers[`${inputId}:memory-monitor-sample`](v4Frame(100, 1, 2));
      expect(bridge.snapshot()).toEqual(v4Frame());
      bridge.refresh();
      handlers[`${inputId}:memory-monitor-sample`](v4Frame(100, 1, 2));
      expect(bridge.snapshot()).toBeNull();
      handlers[`${inputId}:memory-monitor-sample`](v4Frame(100, 2, 2));
      expect(bridge.snapshot()).toEqual(v4Frame(100, 2, 2));
      bridge.dispose();
    });
  });

  it("accepts only exact v2 config/frame and all six independent wire states", () => {
    expect(parseMemoryMonitorAddon({ addons: { memoryMonitor: addon() } })).toEqual(addon());
    expect(parseMemoryMonitorAddon({ addons: { memoryMonitor: { ...addon(), state: "waiting" } } })).toBeUndefined();
    for (const state of ["normal", "soft", "hard", "recovering", "disabled", "unknown"] as const) {
      expect(parseMemoryMonitorFrame({ ...frame(10, 1, 1), sample: { ...sample, state } })?.sample.state).toBe(state);
    }
    expect(parseMemoryMonitorFrame({ ...frame(10, 1, 1), sample: { ...sample, state: "unsupported" } })).toBeUndefined();
    expect(parseMemoryMonitorFrame({ ...frame(10, 1, 1), path: "/secret" })).toBeUndefined();
    expect(parseMemoryMonitorFrame({ ...frame(10, 1, 1), sample: { ...sample, pssBytes: 1.5 } })).toBeUndefined();
    expect(parseMemoryMonitorFrame({ ...frame(10, 1, 1), revision: Number.MAX_SAFE_INTEGER + 1 })).toBeUndefined();
  });

  it("opens/closes with exact owner/open/revision envelopes and freezes first frame", () => {
    const inputId = `memory-v2-${serial}`;
    const bridge = createMemoryMonitorBridge(inputId, addon(10));
    const snapshots: MemoryMonitorFrame[] = [];
    bridge.onSample((value) => snapshots.push(value));

    expect(bridge.setVisible(true)).toBe(true);
    expect(inputs[0]).toEqual({
      id: `${inputId}_memory_monitor_visible`,
      value: { version: 2, ownerId: 10, openId: 1, visible: true, revision: 0, sample: null },
      opts: { priority: "event" },
    });
    handlers[`${inputId}:memory-monitor-sample`](frame(10, 1, 7));
    handlers[`${inputId}:memory-monitor-sample`](frame(10, 1, 8));
    expect(snapshots).toEqual([frame(10, 1, 7)]);
    expect(bridge.snapshot()).toEqual(frame(10, 1, 7));

    expect(bridge.setVisible(false)).toBe(true);
    expect(inputs[1].value).toEqual({
      version: 2, ownerId: 10, openId: 1, visible: false, revision: 7, sample: null,
    });
    expect(bridge.setVisible(true)).toBe(true);
    expect(inputs[2].value).toEqual({
      version: 2, ownerId: 10, openId: 2, visible: true, revision: 7, sample: null,
    });
    handlers[`${inputId}:memory-monitor-sample`](frame(9, 2, 9));
    handlers[`${inputId}:memory-monitor-sample`](frame(10, 1, 9));
    handlers[`${inputId}:memory-monitor-sample`](frame(10, 2, 6));
    expect(snapshots).toHaveLength(1);
    handlers[`${inputId}:memory-monitor-sample`](frame(10, 2, 9));
    expect(snapshots).toHaveLength(2);
    expect(bridge.snapshot()?.revision).toBe(9);
    bridge.dispose();
  });

  it("increments owner across remount and rejects stale owner/open/collapsed frames", () => {
    const inputId = `memory-remount-${serial}`;
    const first = createMemoryMonitorBridge(inputId, addon(30));
    first.setVisible(true);
    first.dispose();

    const second = createMemoryMonitorBridge(inputId, addon(30));
    const rows: MemoryMonitorFrame[] = [];
    second.onSample((value) => rows.push(value));
    second.setVisible(true);
    const open = inputs.at(-1)?.value as { ownerId: number; openId: number };
    expect(open.ownerId).toBe(31);
    handlers[`${inputId}:memory-monitor-sample`](frame(30, 1, 1));
    handlers[`${inputId}:memory-monitor-sample`](frame(31, 0, 1));
    handlers[`${inputId}:memory-monitor-sample`](frame(31, open.openId, 1));
    expect(rows).toHaveLength(1);
    second.setVisible(false);
    handlers[`${inputId}:memory-monitor-sample`](frame(31, open.openId, 2));
    expect(rows).toHaveLength(1);
    second.dispose();
  });

  it("does one zero-delay retry after send throw without looping", () => {
    vi.useFakeTimers();
    const inputId = `memory-retry-${serial}`;
    let calls = 0;
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    (globalThis as any).Shiny.setInputValue = () => {
      calls += 1;
      if (calls === 1) throw new Error("once");
    };
    const bridge = createMemoryMonitorBridge(inputId, addon(50));
    expect(bridge.setVisible(true)).toBe(false);
    expect(calls).toBe(1);
    vi.runOnlyPendingTimers();
    expect(calls).toBe(2);
    expect(vi.getTimerCount()).toBe(0);
    bridge.dispose();
    vi.useRealTimers();
  });
});


it("refreshes one frozen opening with a higher openId and rejects stale frames", () => {
  const inputId = `memory-refresh-${serial}`;
  const bridge = createMemoryMonitorBridge(inputId, addon(50));
  const rows: MemoryMonitorFrame[] = [];
  bridge.onSample((value) => rows.push(value));

  expect(bridge.refresh()).toBe(false);
  expect(bridge.setVisible(true)).toBe(true);
  handlers[`${inputId}:memory-monitor-sample`](frame(50, 1, 7));
  expect(bridge.snapshot()?.revision).toBe(7);

  expect(bridge.refresh()).toBe(true);
  expect(inputs.at(-1)?.value).toEqual({
    version: 2, ownerId: 50, openId: 2, visible: true, revision: 7, sample: null,
  });
  expect(bridge.snapshot()).toBeNull();
  handlers[`${inputId}:memory-monitor-sample`](frame(50, 1, 8));
  expect(rows).toHaveLength(1);
  handlers[`${inputId}:memory-monitor-sample`](frame(50, 2, 8));
  expect(rows).toHaveLength(2);
  expect(bridge.snapshot()?.openId).toBe(2);

  bridge.dispose();
  expect(bridge.refresh()).toBe(false);
});

it("coalesces in-flight visibility and refresh changes without losing the revision acknowledgement", () => {
  const inputId = `memory-overlap-${serial}`;
  const bridge = createMemoryMonitorBridge(inputId, addon(80));
  const rows: MemoryMonitorFrame[] = [];
  bridge.onSample((value) => rows.push(value));
  bridge.setVisible(true);
  expect(bridge.refresh()).toBe(false);
  bridge.setVisible(false);
  bridge.setVisible(true);
  expect(inputs).toHaveLength(1);
  handlers[`${inputId}:memory-monitor-sample`](frame(80, 1, 7));
  expect(rows).toHaveLength(1);
  expect(bridge.refresh()).toBe(true);
  bridge.setVisible(false);
  expect(inputs).toHaveLength(2);
  handlers[`${inputId}:memory-monitor-sample`](frame(80, 2, 8));
  expect(rows).toHaveLength(1);
  expect(inputs.at(-1)?.value).toEqual({
    version: 2, ownerId: 80, openId: 2, visible: false, revision: 8, sample: null,
  });
  bridge.setVisible(true);
  expect(inputs.at(-1)?.value).toEqual({
    version: 2, ownerId: 80, openId: 3, visible: true, revision: 8, sample: null,
  });
  handlers[`${inputId}:memory-monitor-sample`](frame(80, 3, 9));
  expect(rows).toHaveLength(2);
  bridge.dispose();
});

it("allows retry after both transport attempts fail without advancing the unacknowledged opening", () => {
  vi.useFakeTimers();
  let attempts = 0;
  const sent: unknown[] = [];
  vi.stubGlobal("Shiny", {
    addCustomMessageHandler: (type: string, handler: Handler) => { handlers[type] = handler; },
    setInputValue: (_id: string, value: unknown) => {
      attempts += 1;
      if (attempts <= 2) throw new Error("transport unavailable");
      sent.push(value);
    },
  });
  const inputId = `memory-failed-retry-${serial}`;
  const bridge = createMemoryMonitorBridge(inputId, addon(90));
  try {
    expect(bridge.setVisible(true)).toBe(false);
    vi.runOnlyPendingTimers();
    expect(attempts).toBe(2);
    expect(bridge.refresh()).toBe(true);
    expect(sent).toEqual([{ version: 2, ownerId: 90, openId: 1, visible: true, revision: 0, sample: null }]);
    handlers[`${inputId}:memory-monitor-sample`](frame(90, 1, 7));
    expect(bridge.snapshot()?.revision).toBe(7);
  } finally {
    bridge.dispose();
    vi.useRealTimers();
    vi.unstubAllGlobals();
  }
});

it("retries the same opening when reopened after exhausted transport retries", () => {
  vi.useFakeTimers();
  let available = false;
  const sent: unknown[] = [];
  vi.stubGlobal("Shiny", {
    addCustomMessageHandler: (type: string, handler: Handler) => { handlers[type] = handler; },
    setInputValue: (_id: string, value: unknown) => {
      if (!available) throw new Error("transport unavailable");
      sent.push(value);
    },
  });
  const bridge = createMemoryMonitorBridge(`memory-reopen-failed-${serial}`, addon(95));
  try {
    bridge.setVisible(true);
    vi.runOnlyPendingTimers();
    bridge.setVisible(false);
    available = true;
    expect(bridge.setVisible(true)).toBe(true);
    expect(sent).toEqual([{ version: 2, ownerId: 95, openId: 1, visible: true, revision: 0, sample: null }]);
  } finally {
    bridge.dispose();
    vi.useRealTimers();
    vi.unstubAllGlobals();
  }
});

it("requires the process tree fields and still rejects unknown ones", () => {
  const inputId = `memory-tree-${serial}`;
  const bridge = createMemoryMonitorBridge(inputId, addon(50));
  const frames: MemoryMonitorFrame[] = [];
  bridge.onSample((frame) => frames.push(frame));
  bridge.setVisible(true);
  const envelope = inputs.at(-1)?.value as { ownerId: number; openId: number };

  const dispatch = (s: Record<string, unknown>) => handlers[`${inputId}:memory-monitor-sample`]?.({
    version: 2, ownerId: envelope.ownerId, openId: envelope.openId, revision: 1, sample: s,
  });

  const { treeRssBytes: _omitted, ...withoutTree } = sample;
  dispatch(withoutTree);
  expect(frames).toHaveLength(0);

  dispatch({ ...sample, unexpectedField: 1 });
  expect(frames).toHaveLength(0);

  dispatch({ ...sample, treeRssBytes: -1 });
  expect(frames).toHaveLength(0);

  dispatch(sample);
  expect(frames).toHaveLength(1);
  expect(frames[0]?.sample.treeRssBytes).toBe(260);
  expect(frames[0]?.sample.treeProcessCount).toBe(3);
  bridge.dispose();
});

describe("memory monitor v5 cpu block (OPT-007)", () => {
  const cpu = {
    usageUsec: 1_000_000, nrThrottled: 3, throttledUsec: 5000,
    usageDeltaUsec: 14_000_000, nrThrottledDelta: 2, throttledUsecDelta: 4000, intervalMs: 10000,
    psiSomeAvg10: 62.5, psiFullAvg10: 0, loopLagMs: 2004, loopLagMaxMs: 2500, admission: "paused",
  };
  const v5Frame = (ownerId = 100, openId = 1, revision = 1) => ({
    ...v4Frame(ownerId, openId, revision), version: 5,
    sample: { ...v4Frame(ownerId, openId, revision).sample, cpu },
  });
  it("requires the exact allowlisted cpu shape; nulls are not zero", () => {
    const valid = v5Frame();
    expect(parseMemoryMonitorFrame(valid)).toEqual(valid);
    const replace = (fields: Record<string, unknown>) => ({
      ...valid, sample: { ...valid.sample, cpu: { ...cpu, ...fields } },
    });
    for (const key of Object.keys(cpu)) {
      const incomplete = { ...cpu } as Record<string, unknown>;
      delete incomplete[key];
      expect(parseMemoryMonitorFrame({ ...valid, sample: { ...valid.sample, cpu: incomplete } })).toBeUndefined();
    }
    for (const key of ["usageUsec", "nrThrottled", "throttledUsec", "usageDeltaUsec",
      "nrThrottledDelta", "throttledUsecDelta", "loopLagMs", "loopLagMaxMs"]) {
      for (const value of [null, 0, 12]) expect(parseMemoryMonitorFrame(replace({ [key]: value }))).toBeDefined();
      for (const value of [-1, 1.5, "0", undefined]) expect(parseMemoryMonitorFrame(replace({ [key]: value }))).toBeUndefined();
    }
    for (const value of [0, -1]) expect(parseMemoryMonitorFrame(replace({ intervalMs: value }))).toBeUndefined();
    for (const value of [101, -1, NaN]) expect(parseMemoryMonitorFrame(replace({ psiSomeAvg10: value }))).toBeUndefined();
    for (const value of ["normal", "paused", "unknown"]) expect(parseMemoryMonitorFrame(replace({ admission: value }))).toBeDefined();
    for (const value of [null, "high", 1]) expect(parseMemoryMonitorFrame(replace({ admission: value }))).toBeUndefined();
    expect(parseMemoryMonitorFrame(replace({ pid: 1 }))).toBeUndefined();
    // v4 frames must not carry cpu; v5 frames must.
    expect(parseMemoryMonitorFrame({ ...valid, version: 4 })).toBeUndefined();
    expect(parseMemoryMonitorFrame(v4Frame())).toBeDefined();
    const { cpu: _cpu, ...noCpu } = valid.sample;
    expect(parseMemoryMonitorFrame({ ...valid, sample: noCpu })).toBeUndefined();
  });
  it("negotiates v5 through the bridge", () => {
    const config = { ...addon(300), version: 5 as const };
    expect(parseMemoryMonitorAddon({ addons: { memoryMonitor: config } })).toEqual(config);
    const inputId = `memory-v5-${serial}`;
    const bridge = createMemoryMonitorBridge(inputId, config);
    bridge.setVisible(true);
    expect(inputs[inputs.length - 1]?.value).toMatchObject({ version: 5, ownerId: 300 });
    handlers[`${inputId}:memory-monitor-sample`](v4Frame(300));
    expect(bridge.snapshot()).toBeNull();
    handlers[`${inputId}:memory-monitor-sample`](v5Frame(300));
    expect(bridge.snapshot()).toEqual(v5Frame(300));
    bridge.dispose();
  });
});

describe("memory monitor v6 cpu.max core limit", () => {
  const cpu = {
    usageUsec: 1_000_000, nrThrottled: 3, throttledUsec: 5000,
    usageDeltaUsec: 14_000_000, nrThrottledDelta: 2, throttledUsecDelta: 4000, intervalMs: 10000,
    psiSomeAvg10: 62.5, psiFullAvg10: 0, loopLagMs: 2004, loopLagMaxMs: 2500, admission: "paused",
  };
  const v6Frame = (limit: Record<string, unknown> = { quotaUsec: 400000, periodUsec: 100000 }) => ({
    ...v4Frame(), version: 6,
    sample: { ...v4Frame().sample, cpu: { ...cpu, ...limit } },
  });
  it("accepts a quota, an unlimited quota and unknown; rejects v5 shape and bad values", () => {
    expect(parseMemoryMonitorFrame(v6Frame())).toEqual(v6Frame());
    expect(parseMemoryMonitorFrame(v6Frame({ quotaUsec: null, periodUsec: 100000 }))).toBeDefined();
    expect(parseMemoryMonitorFrame(v6Frame({ quotaUsec: null, periodUsec: null }))).toBeDefined();
    expect(parseMemoryMonitorFrame(v6Frame({ quotaUsec: 400000, periodUsec: null }))).toBeUndefined();
    for (const value of [0, -1, 1.5, "4"]) {
      expect(parseMemoryMonitorFrame(v6Frame({ quotaUsec: value, periodUsec: 100000 }))).toBeUndefined();
    }
    // v6 frames need both keys; v5 frames must not carry them.
    expect(parseMemoryMonitorFrame({ ...v6Frame(), sample: { ...v6Frame().sample, cpu } })).toBeUndefined();
    expect(parseMemoryMonitorFrame({ ...v6Frame(), version: 5 })).toBeUndefined();
  });
});
