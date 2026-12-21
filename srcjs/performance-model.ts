// Performance view model (0.5.8.9014): pure helpers for the quick popover and the
// inspector drawer tab. Only values the page already receives are used: the
// memory-monitor snapshot (v3–v6) and the Orb controller's frame / long-task
// counters. Nothing here schedules work or invents data; a value that cannot be
// derived from real inputs stays null and renders as "Unavailable".
import type { MemoryGuardState, MemoryMonitorCpu, MemoryMonitorSample } from "./memory-monitor-addon";

/**
 * Status mapping (no new limits; every input is an existing state):
 * - Plugin guard: normal → Normal; soft, recovering → Warning; hard → Critical;
 *   disabled, unknown, waiting → Unknown.
 * - Background work (CPU admission): normal → Normal; paused → Warning; unknown → Unknown.
 * - Browser UI (Orb severity): healthy → Normal; warning (jank or long tasks) → Warning;
 *   unknown → Unknown.
 * Overall = the most severe known part; Unknown only when no part is known.
 * Session cgroup numbers (PSI, OOM counters, raw total) are shown but do not set a
 * status: the guard does not act on them (Plan 147).
 */
export type PerfStatus = "normal" | "warning" | "critical" | "unknown";
const RANK: Record<PerfStatus, number> = { unknown: 0, normal: 1, warning: 2, critical: 3 };
export const STATUS_WORD: Record<PerfStatus, string> = {
  normal: "Normal", warning: "Warning", critical: "Critical", unknown: "Unknown",
};

export function memoryStatus(state: MemoryGuardState | "waiting" | undefined): PerfStatus {
  switch (state) {
    case "normal": return "normal";
    case "soft": case "recovering": return "warning";
    case "hard": return "critical";
    default: return "unknown";
  }
}
export function cpuStatus(admission: MemoryMonitorCpu["admission"] | undefined): PerfStatus {
  return admission === "normal" ? "normal" : admission === "paused" ? "warning" : "unknown";
}
export function uiStatus(severity: "healthy" | "warning" | "unknown"): PerfStatus {
  return severity === "healthy" ? "normal" : severity === "warning" ? "warning" : "unknown";
}
export function overallStatus(parts: readonly PerfStatus[]): PerfStatus {
  return parts.reduce<PerfStatus>((worst, part) => RANK[part] > RANK[worst] ? part : worst, "unknown");
}

/** Bounded append: keeps at most `capacity` newest items; never mutates `items`. */
export function appendBounded<T>(items: readonly T[], item: T, capacity: number): T[] {
  const size = Math.max(1, Math.floor(capacity));
  const next = items.length >= size ? items.slice(items.length - size + 1) : items.slice();
  next.push(item);
  return next;
}
export const HISTORY_CAPACITY = 60;

/** One received backend snapshot, reduced to the plotted numbers. */
export type BackendPoint = {
  /** Process sample time (ms); receive time when the sample has no time. */
  t: number;
  cgroupAt: number;
  workingSetBytes: number | null;
  cores: number | null;
  lagMs: number | null;
};
export function backendPoint(sample: MemoryMonitorSample, receivedAt: number): BackendPoint {
  return {
    t: sample.sampledAt && sample.sampledAt > 0 ? sample.sampledAt : receivedAt,
    cgroupAt: sample.cgroupSampledAt ?? 0,
    workingSetBytes: memoryDerived(sample).workingSetBytes,
    cores: cpuDerived(sample.cpu).cores,
    lagMs: sample.cpu?.loopLagMs ?? null,
  };
}
/** A repeated snapshot (same process and cgroup sample times) adds no point. */
export function appendBackendPoint(history: readonly BackendPoint[], point: BackendPoint,
  capacity = HISTORY_CAPACITY): readonly BackendPoint[] {
  const last = history[history.length - 1];
  if (last && last.t === point.t && last.cgroupAt === point.cgroupAt) return history;
  if (last && point.t < last.t) return history;
  return appendBounded(history, point, capacity);
}
export type FramePoint = { t: number; p95Ms: number };

export type CompositionPart = {
  key: "anon" | "file_active" | "file_inactive" | "other";
  label: string;
  bytes: number;
  /** Computed from other counters, not read directly. */
  derived: boolean;
  formula?: string;
};
export type MemoryDerived = {
  rawBytes: number | null;
  limitKind: "limited" | "unlimited" | "unknown";
  limitBytes: number | null;
  workingSetBytes: number | null;
  headroomBytes: number | null;
  rawPercentOfLimit: number | null;
  workingSetPercentOfLimit: number | null;
  /** Raw total split by kind; null unless anon, file and inactive file add up. */
  composition: CompositionPart[] | null;
  /** The metric the guard compares: PSS when the host reports it, else RSS. */
  guard: { source: "PSS" | "RSS"; bytes: number; softBytes: number; hardBytes: number } | null;
};

export function memoryDerived(sample: MemoryMonitorSample | null | undefined): MemoryDerived {
  const session = sample?.session;
  const rawBytes = sample && (session ? session.currentAvailable : sample.cgroupCurrentBytes > 0)
    ? sample.cgroupCurrentBytes : null;
  const limitKind = session?.limitKind ?? (sample?.cgroupLimited ? "limited" : "unknown");
  const limitBytes = limitKind === "limited" && sample && sample.cgroupMaxBytes > 0 ? sample.cgroupMaxBytes : null;
  const inactive = session?.inactiveFileBytes ?? null;
  const workingSetBytes = rawBytes != null && inactive != null && inactive <= rawBytes ? rawBytes - inactive : null;
  const headroomBytes = rawBytes != null && limitBytes != null ? Math.max(0, limitBytes - rawBytes) : null;
  const percent = (value: number | null) => value != null && limitBytes != null ? value / limitBytes * 100 : null;
  let composition: CompositionPart[] | null = null;
  const anon = session?.anonBytes ?? null;
  const file = session?.fileBytes ?? null;
  if (rawBytes != null && anon != null && file != null && inactive != null &&
      inactive <= file && anon + file <= rawBytes) {
    composition = [
      { key: "anon", label: "Anon", bytes: anon, derived: false },
      { key: "file_active", label: "File active", bytes: file - inactive, derived: true,
        formula: "file pages − inactive file" },
      { key: "file_inactive", label: "File inactive", bytes: inactive, derived: false },
      { key: "other", label: "Kernel & other", bytes: rawBytes - anon - file, derived: true,
        formula: "raw total − anon − file pages" },
    ];
  }
  let guard: MemoryDerived["guard"] = null;
  if (sample && sample.pssBytes > 0) {
    guard = { source: "PSS", bytes: sample.pssBytes, softBytes: sample.softPssBytes, hardBytes: sample.hardPssBytes };
  } else if (sample && sample.rssBytes > 0) {
    guard = { source: "RSS", bytes: sample.rssBytes, softBytes: sample.softRssBytes, hardBytes: sample.hardRssBytes };
  }
  return {
    rawBytes, limitKind, limitBytes, workingSetBytes, headroomBytes,
    rawPercentOfLimit: percent(rawBytes), workingSetPercentOfLimit: percent(workingSetBytes),
    composition, guard,
  };
}

export type CpuDerived = {
  cores: number | null;
  intervalMs: number | null;
  /** cpu.max quota / period (protocol v6). */
  coreLimit: number | null;
  limitKind: "limited" | "unlimited" | "unknown";
};
export function cpuDerived(cpu: MemoryMonitorCpu | null | undefined): CpuDerived {
  const intervalMs = cpu?.intervalMs ?? null;
  const cores = cpu?.usageDeltaUsec != null && intervalMs != null && intervalMs > 0
    ? cpu.usageDeltaUsec / (intervalMs * 1000) : null;
  const period = cpu?.periodUsec ?? null;
  const quota = cpu?.quotaUsec ?? null;
  const coreLimit = quota != null && period != null && period > 0 ? quota / period : null;
  const limitKind = coreLimit != null ? "limited" : period != null ? "unlimited" : "unknown";
  return { cores, intervalMs, coreLimit, limitKind };
}

// ---- formatting -------------------------------------------------------------
export const formatBytes = (value: number | null | undefined): string => {
  if (typeof value !== "number" || !Number.isFinite(value) || value <= 0) return "Unavailable";
  const mib = value / 1024 ** 2;
  return mib >= 1024 ? `${(mib / 1024).toFixed(2)} GiB` : `${mib.toFixed(mib >= 100 ? 0 : 1)} MiB`;
};
/** Session (cgroup) values: a real zero is "0 B", not Unavailable. */
export const formatSessionBytes = (value: number | null | undefined) => value === 0 ? "0 B" : formatBytes(value);
export const formatPercent = (value: number | null | undefined) =>
  value == null || !Number.isFinite(value) ? "Unavailable" : `${value.toFixed(2)}%`;
export const formatShare = (value: number | null | undefined) =>
  value == null || !Number.isFinite(value) ? "–" : value >= 10 || value === 0 ? `${Math.round(value)}%` : `${value.toFixed(1)}%`;
export const formatSeconds = (ms: number) => `${(ms / 1000).toFixed(2)} s`;
export const formatInterval = (ms: number) => `${Number((ms / 1000).toFixed(2))} s`;
export const formatCores = (cores: number) => `${cores.toFixed(2)}`;
export const formatMs = (ms: number) => `${ms.toFixed(1)} ms`;
export const formatGiBTick = (bytes: number) => `${Number((bytes / 1024 ** 3).toFixed(2))} GiB`;
export function formatAge(timestamp: number, now = Date.now()): string {
  const seconds = Math.floor((now - timestamp) / 1000);
  if (seconds < -1) return "clock ahead";
  if (seconds < 60) return `${Math.max(0, seconds)}s ago`;
  if (seconds < 3600) return `${Math.floor(seconds / 60)}m ago`;
  return `${Math.floor(seconds / 3600)}h ago`;
}

/** "Nice" axis ticks from 0 to at least `max` (3–5 ticks). */
export function niceTicks(max: number): number[] {
  if (!Number.isFinite(max) || max <= 0) return [0, 1];
  const raw = max / 3;
  const power = 10 ** Math.floor(Math.log10(raw));
  const step = [1, 2, 2.5, 5, 10].map((m) => m * power).find((s) => s >= raw) ?? raw;
  const ticks: number[] = [];
  for (let value = 0; value < max + step * 0.999 && ticks.length < 6; value += step) {
    ticks.push(Number(value.toFixed(10)));
  }
  return ticks;
}

/** The one-line reason shown beside the status (popover footer, drawer toolbar). */
export function statusReason(input: {
  memory: PerfStatus; guardText: string; cpu: PerfStatus; ui: PerfStatus;
  jankCount: number; longTaskCount: number; activity: string;
}): string {
  const reasons: string[] = [];
  if (input.memory === "critical" || input.memory === "warning") reasons.push(`Plugin guard ${input.guardText}`);
  if (input.cpu === "warning") reasons.push("Background work paused (CPU busy)");
  if (input.ui === "warning") reasons.push(`Jank ${input.jankCount} · long tasks ${input.longTaskCount}`);
  return reasons.length ? reasons.join(" · ") : `Chat ${input.activity}`;
}
