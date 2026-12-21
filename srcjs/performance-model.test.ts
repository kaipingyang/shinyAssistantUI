import { describe, expect, it } from "vitest";
import type { MemoryMonitorSample } from "./memory-monitor-addon";
import {
  appendBackendPoint, appendBounded, backendPoint, cpuDerived, cpuStatus, formatAge, formatBytes,
  formatInterval, formatPercent, formatSessionBytes, formatShare, memoryDerived, memoryStatus, niceTicks,
  overallStatus, statusReason, uiStatus,
} from "./performance-model";

const GIB = 1024 ** 3;
const sample = (patch: Partial<MemoryMonitorSample> = {}): MemoryMonitorSample => ({
  state: "normal", pssBytes: 0, rssBytes: 341 * 1024 ** 2, treeRssBytes: 0, treeProcessCount: 0,
  cgroupCurrentBytes: 3.72 * GIB, cgroupMaxBytes: 28.61 * GIB, cgroupLimited: true,
  softPssBytes: GIB, hardPssBytes: 2 * GIB, softRssBytes: 1.25 * GIB, hardRssBytes: 2.25 * GIB,
  sampledAt: 10_000, cgroupSampledAt: 10_000,
  session: {
    currentAvailable: true, limitKind: "limited",
    anonBytes: 1.82 * GIB, fileBytes: 1.79 * GIB, inactiveFileBytes: 1.33 * GIB, shmemBytes: 0,
    dirtyFileBytes: 0, writebackFileBytes: 0, limitEvents: 0, oomEvents: 0, oomKillEvents: 0,
    limitEventsDelta: 0, oomEventsDelta: 0, oomKillEventsDelta: 0, intervalMs: 18470,
    psiSomeAvg10: 0, psiFullAvg10: 0,
  },
  ...patch,
});

describe("status mapping (existing states only)", () => {
  it("maps guard, admission and UI severity", () => {
    expect(memoryStatus("normal")).toBe("normal");
    expect(memoryStatus("soft")).toBe("warning");
    expect(memoryStatus("recovering")).toBe("warning");
    expect(memoryStatus("hard")).toBe("critical");
    for (const state of ["disabled", "unknown", "waiting", undefined] as const) expect(memoryStatus(state)).toBe("unknown");
    expect(cpuStatus("normal")).toBe("normal");
    expect(cpuStatus("paused")).toBe("warning");
    expect(cpuStatus("unknown")).toBe("unknown");
    expect(cpuStatus(undefined)).toBe("unknown");
    expect(uiStatus("healthy")).toBe("normal");
    expect(uiStatus("warning")).toBe("warning");
    expect(uiStatus("unknown")).toBe("unknown");
  });
  it("takes the worst known part; unknown only when nothing is known", () => {
    expect(overallStatus(["unknown", "unknown"])).toBe("unknown");
    expect(overallStatus(["normal", "unknown"])).toBe("normal");
    expect(overallStatus(["normal", "warning", "unknown"])).toBe("warning");
    expect(overallStatus(["warning", "critical", "normal"])).toBe("critical");
  });
  it("states the reason, or the chat activity when nothing is flagged", () => {
    const base = { guardText: "Normal", jankCount: 0, longTaskCount: 0, activity: "Idle" } as const;
    expect(statusReason({ ...base, memory: "normal", cpu: "normal", ui: "normal" })).toBe("Chat Idle");
    expect(statusReason({ ...base, memory: "critical", guardText: "Hard", cpu: "warning", ui: "warning", jankCount: 2, longTaskCount: 1 }))
      .toBe("Plugin guard Hard · Background work paused (CPU busy) · Jank 2 · long tasks 1");
  });
});

describe("bounded history", () => {
  it("keeps the newest items and never mutates the input", () => {
    let items: number[] = [];
    for (let i = 0; i < 75; i += 1) items = appendBounded(items, i, 60);
    expect(items).toHaveLength(60);
    expect(items[0]).toBe(15);
    expect(items[59]).toBe(74);
    const frozen = Object.freeze([1, 2]);
    expect(appendBounded(frozen, 3, 2)).toEqual([2, 3]);
    expect(frozen).toEqual([1, 2]);
  });
  it("adds one point per new snapshot; repeated or older snapshots add none", () => {
    const first = backendPoint(sample(), 99);
    expect(first).toMatchObject({ t: 10_000, cgroupAt: 10_000, cores: null, lagMs: null });
    expect(first.workingSetBytes).toBeCloseTo((3.72 - 1.33) * GIB);
    const one = appendBackendPoint([], first);
    expect(appendBackendPoint(one, backendPoint(sample(), 500))).toBe(one);
    expect(appendBackendPoint(one, backendPoint(sample({ sampledAt: 5000 }), 500))).toBe(one);
    const two = appendBackendPoint(one, backendPoint(sample({ sampledAt: 12_000 }), 500));
    expect(two).toHaveLength(2);
    // A sample without a time uses the receive time.
    expect(backendPoint(sample({ sampledAt: 0 }), 777).t).toBe(777);
    let long: readonly ReturnType<typeof backendPoint>[] = [];
    for (let i = 1; i <= 70; i += 1) long = appendBackendPoint(long, backendPoint(sample({ sampledAt: i * 1000 }), 0));
    expect(long).toHaveLength(60);
  });
});

describe("derived memory values", () => {
  it("computes working set, headroom and a labelled composition from real counters", () => {
    const m = memoryDerived(sample());
    expect(m.rawBytes).toBe(3.72 * GIB);
    expect(m.limitBytes).toBe(28.61 * GIB);
    expect(m.workingSetBytes).toBeCloseTo(2.39 * GIB);
    expect(m.headroomBytes).toBeCloseTo(24.89 * GIB);
    expect(m.rawPercentOfLimit).toBeCloseTo(13, 0);
    const parts = m.composition!;
    expect(parts.map((p) => [p.key, p.derived])).toEqual([
      ["anon", false], ["file_active", true], ["file_inactive", false], ["other", true],
    ]);
    expect(parts[1]!.bytes).toBeCloseTo(0.46 * GIB);
    expect(parts[3]!.bytes).toBeCloseTo(0.11 * GIB);
    expect(parts[3]!.formula).toBe("raw total − anon − file pages");
    expect(parts.reduce((sum, p) => sum + p.bytes, 0)).toBeCloseTo(3.72 * GIB);
    expect(m.guard).toEqual({ source: "RSS", bytes: 341 * 1024 ** 2, softBytes: 1.25 * GIB, hardBytes: 2.25 * GIB });
    expect(memoryDerived(sample({ pssBytes: 300 * 1024 ** 2 })).guard?.source).toBe("PSS");
  });
  it("never invents: inconsistent or missing counters give null", () => {
    const over = sample();
    over.session = { ...over.session!, anonBytes: 3 * GIB };
    expect(memoryDerived(over).composition).toBeNull();
    const missing = sample();
    missing.session = { ...missing.session!, inactiveFileBytes: null };
    expect(memoryDerived(missing).workingSetBytes).toBeNull();
    expect(memoryDerived(missing).composition).toBeNull();
    const unlimited = sample({ cgroupLimited: false, cgroupMaxBytes: 0 });
    unlimited.session = { ...unlimited.session!, limitKind: "unlimited" };
    const u = memoryDerived(unlimited);
    expect([u.limitKind, u.limitBytes, u.headroomBytes, u.workingSetPercentOfLimit]).toEqual(["unlimited", null, null, null]);
    const none = memoryDerived(null);
    expect([none.rawBytes, none.workingSetBytes, none.guard, none.composition]).toEqual([null, null, null, null]);
    expect(memoryDerived(sample({ rssBytes: 0 })).guard).toBeNull();
  });
});

describe("derived cpu values", () => {
  const cpu = {
    usageUsec: 1, nrThrottled: 0, throttledUsec: 0, usageDeltaUsec: 13_483_100, nrThrottledDelta: 2,
    throttledUsecDelta: 236_000, intervalMs: 18470, psiSomeAvg10: 0.12, psiFullAvg10: 0.12,
    loopLagMs: 0, loopLagMaxMs: 300, admission: "normal" as const,
  };
  it("cores from real deltas; scale only from cpu.max", () => {
    expect(cpuDerived(cpu).cores).toBeCloseTo(0.73, 2);
    expect(cpuDerived(cpu)).toMatchObject({ coreLimit: null, limitKind: "unknown" });
    expect(cpuDerived({ ...cpu, quotaUsec: 400000, periodUsec: 100000 })).toMatchObject({ coreLimit: 4, limitKind: "limited" });
    expect(cpuDerived({ ...cpu, quotaUsec: null, periodUsec: 100000 })).toMatchObject({ coreLimit: null, limitKind: "unlimited" });
    expect(cpuDerived({ ...cpu, intervalMs: null }).cores).toBeNull();
    expect(cpuDerived(undefined)).toEqual({ cores: null, intervalMs: null, coreLimit: null, limitKind: "unknown" });
  });
});

describe("formatting", () => {
  it("formats bytes, shares, intervals, ages and ticks", () => {
    expect(formatBytes(341 * 1024 ** 2)).toBe("341 MiB");
    expect(formatBytes(2.39 * GIB)).toBe("2.39 GiB");
    expect(formatBytes(0)).toBe("Unavailable");
    expect(formatBytes(null)).toBe("Unavailable");
    expect(formatSessionBytes(0)).toBe("0 B");
    expect(formatPercent(null)).toBe("Unavailable");
    expect(formatPercent(0.25)).toBe("0.25%");
    expect(formatShare(48.9)).toBe("49%");
    expect(formatShare(3.04)).toBe("3.0%");
    expect(formatShare(null)).toBe("–");
    expect(formatInterval(18470)).toBe("18.47 s");
    expect(formatInterval(10000)).toBe("10 s");
    expect(formatAge(0, 10_500)).toBe("10s ago");
    expect(formatAge(0, 125_000)).toBe("2m ago");
    expect(formatAge(5000, 0)).toBe("clock ahead");
    expect(niceTicks(0.345)).toEqual([0, 0.2, 0.4]);
    expect(niceTicks(22)).toEqual([0, 10, 20, 30]);
    expect(niceTicks(0)).toEqual([0, 1]);
  });
});
