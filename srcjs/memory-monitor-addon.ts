declare const Shiny: {
  setInputValue: (id: string, value: unknown, opts?: { priority?: string }) => void;
  addCustomMessageHandler: (type: string, handler: (data: unknown) => void) => void;
};

export type MemoryGuardState = "normal" | "soft" | "hard" | "recovering" | "disabled" | "unknown";
export type MemoryMonitorSession = {
  currentAvailable: boolean;
  limitKind: "limited" | "unlimited" | "unknown";
  anonBytes: number | null;
  fileBytes: number | null;
  inactiveFileBytes: number | null;
  shmemBytes: number | null;
  dirtyFileBytes: number | null;
  writebackFileBytes: number | null;
  limitEvents: number | null;
  oomEvents: number | null;
  oomKillEvents: number | null;
  limitEventsDelta: number | null;
  oomEventsDelta: number | null;
  oomKillEventsDelta: number | null;
  intervalMs: number | null;
  psiSomeAvg10: number | null;
  psiFullAvg10: number | null;
};
/** OPT-007 (protocol v5): CPU and R event-loop pressure. All counters nullable. */
export type MemoryMonitorCpu = {
  usageUsec: number | null;
  nrThrottled: number | null;
  throttledUsec: number | null;
  usageDeltaUsec: number | null;
  nrThrottledDelta: number | null;
  throttledUsecDelta: number | null;
  intervalMs: number | null;
  psiSomeAvg10: number | null;
  psiFullAvg10: number | null;
  loopLagMs: number | null;
  loopLagMaxMs: number | null;
  admission: "normal" | "paused" | "unknown";
  /** v6: cgroup cpu.max quota. null when unlimited ("max") or unreadable. */
  quotaUsec?: number | null;
  /** v6: cgroup cpu.max period. null when unreadable; set with a null quota = unlimited. */
  periodUsec?: number | null;
};
export type MemoryMonitorSample = {
  state: MemoryGuardState;
  pssBytes: number;
  rssBytes: number;
  /** RSS of the addin R process plus its transitive children (CLI and friends). */
  treeRssBytes: number;
  /** How many processes treeRssBytes covers, including the R process itself. */
  treeProcessCount: number;
  cgroupCurrentBytes: number;
  cgroupMaxBytes: number;
  cgroupLimited: boolean;
  softPssBytes: number;
  hardPssBytes: number;
  softRssBytes: number;
  hardRssBytes: number;
  sampledAt?: number;
  treeSampledAt?: number;
  cgroupSampledAt?: number;
  session?: MemoryMonitorSession;
  cpu?: MemoryMonitorCpu;
};
type MemoryMonitorVersion = 2 | 3 | 4 | 5 | 6;
export type MemoryMonitorAddonConfig = { version: MemoryMonitorVersion; ownerSeed: number; lastRevision: number };
export type MemoryMonitorFrame = {
  version: MemoryMonitorVersion;
  ownerId: number;
  openId: number;
  revision: number;
  sample: MemoryMonitorSample;
};

const MAX_SAFE = Number.MAX_SAFE_INTEGER;
const CONFIG_KEYS = ["version", "ownerSeed", "lastRevision"];
const FRAME_KEYS = ["version", "ownerId", "openId", "revision", "sample"];
const SAMPLE_KEYS = [
  "state", "pssBytes", "rssBytes", "treeRssBytes", "treeProcessCount",
  "cgroupCurrentBytes", "cgroupMaxBytes",
  "cgroupLimited", "softPssBytes", "hardPssBytes", "softRssBytes", "hardRssBytes",
];
const TIME_KEYS = ["sampledAt", "treeSampledAt", "cgroupSampledAt"];
const SESSION_INTEGER_KEYS = [
  "anonBytes", "fileBytes", "inactiveFileBytes", "shmemBytes", "dirtyFileBytes", "writebackFileBytes",
  "limitEvents", "oomEvents", "oomKillEvents", "limitEventsDelta", "oomEventsDelta", "oomKillEventsDelta",
];
const SESSION_PERCENT_KEYS = ["psiSomeAvg10", "psiFullAvg10"];
const SESSION_KEYS = ["currentAvailable", "limitKind", ...SESSION_INTEGER_KEYS, "intervalMs", ...SESSION_PERCENT_KEYS];
const CPU_INTEGER_KEYS = [
  "usageUsec", "nrThrottled", "throttledUsec", "usageDeltaUsec", "nrThrottledDelta",
  "throttledUsecDelta", "loopLagMs", "loopLagMaxMs",
];
const CPU_KEYS = [...CPU_INTEGER_KEYS, "intervalMs", "psiSomeAvg10", "psiFullAvg10", "admission"];
const CPU_LIMIT_KEYS = ["quotaUsec", "periodUsec"];
const CPU_ADMISSION = new Set(["normal", "paused", "unknown"]);
const STATES = new Set<MemoryGuardState>(["normal", "soft", "hard", "recovering", "disabled", "unknown"]);
const isRecord = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);
const exactKeys = (value: Record<string, unknown>, expected: readonly string[]) => {
  const actual = Object.keys(value).sort();
  const target = [...expected].sort();
  return actual.length === target.length && actual.every((key, index) => key === target[index]);
};
const positiveSafe = (value: unknown): value is number =>
  typeof value === "number" && Number.isSafeInteger(value) && value > 0;
const nonNegativeSafe = (value: unknown): value is number =>
  typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
const isVersion = (value: unknown): value is MemoryMonitorVersion =>
  value === 2 || value === 3 || value === 4 || value === 5 || value === 6;
const isPercent = (value: unknown) => value === null ||
  (typeof value === "number" && Number.isFinite(value) && value >= 0 && value <= 100);

function isSession(value: unknown): value is MemoryMonitorSession {
  if (!isRecord(value) || !exactKeys(value, SESSION_KEYS) ||
      typeof value.currentAvailable !== "boolean" ||
      (value.limitKind !== "limited" && value.limitKind !== "unlimited" && value.limitKind !== "unknown") ||
      (value.intervalMs !== null && !positiveSafe(value.intervalMs))) return false;
  for (const key of SESSION_INTEGER_KEYS) {
    if (value[key] !== null && !nonNegativeSafe(value[key])) return false;
  }
  for (const key of SESSION_PERCENT_KEYS) {
    const percent = value[key];
    if (percent !== null && (typeof percent !== "number" || !Number.isFinite(percent) || percent < 0 || percent > 100)) return false;
  }
  return true;
}

function isCpu(value: unknown, version: MemoryMonitorVersion): value is MemoryMonitorCpu {
  const keys = version >= 6 ? [...CPU_KEYS, ...CPU_LIMIT_KEYS] : CPU_KEYS;
  if (!isRecord(value) || !exactKeys(value, keys) ||
      typeof value.admission !== "string" || !CPU_ADMISSION.has(value.admission) ||
      (value.intervalMs !== null && !positiveSafe(value.intervalMs)) ||
      !isPercent(value.psiSomeAvg10) || !isPercent(value.psiFullAvg10)) return false;
  if (version >= 6 && !CPU_LIMIT_KEYS.every((key) => value[key] === null || positiveSafe(value[key]))) return false;
  if (version >= 6 && value.quotaUsec !== null && value.periodUsec === null) return false;
  return CPU_INTEGER_KEYS.every((key) => value[key] === null || nonNegativeSafe(value[key]));
}

export function parseMemoryMonitorAddon(config: Record<string, unknown> | undefined): MemoryMonitorAddonConfig | undefined {
  if (!isRecord(config?.addons)) return undefined;
  const value = config.addons.memoryMonitor;
  if (!isRecord(value) || !exactKeys(value, CONFIG_KEYS) || !isVersion(value.version) ||
      !positiveSafe(value.ownerSeed) || !nonNegativeSafe(value.lastRevision)) return undefined;
  return { version: value.version, ownerSeed: value.ownerSeed, lastRevision: value.lastRevision };
}

function parseSample(value: unknown, version: MemoryMonitorVersion): MemoryMonitorSample | undefined {
  const keys = version >= 5 ? [...SAMPLE_KEYS, ...TIME_KEYS, "session", "cpu"]
    : version === 4 ? [...SAMPLE_KEYS, ...TIME_KEYS, "session"]
    : version === 3 ? [...SAMPLE_KEYS, ...TIME_KEYS] : SAMPLE_KEYS;
  if (!isRecord(value) || !exactKeys(value, keys) ||
      typeof value.state !== "string" || !STATES.has(value.state as MemoryGuardState) ||
      typeof value.cgroupLimited !== "boolean") return undefined;
  for (const key of SAMPLE_KEYS.slice(1)) {
    if (key !== "cgroupLimited" && !nonNegativeSafe(value[key])) return undefined;
  }
  if (version >= 3) {
    for (const key of TIME_KEYS) {
      if (!nonNegativeSafe(value[key]) || value[key] > 8.64e15) return undefined;
    }
    if (version >= 4 && !isSession(value.session)) return undefined;
    if (version >= 5 && !isCpu(value.cpu, version)) return undefined;
  }
  return value as MemoryMonitorSample;
}

export function parseMemoryMonitorFrame(value: unknown): MemoryMonitorFrame | undefined {
  if (!isRecord(value) || !exactKeys(value, FRAME_KEYS) || !isVersion(value.version) ||
      !positiveSafe(value.ownerId) || !positiveSafe(value.openId) || !nonNegativeSafe(value.revision)) return undefined;
  const sample = parseSample(value.sample, value.version);
  return sample ? { version: value.version, ownerId: value.ownerId, openId: value.openId, revision: value.revision, sample } : undefined;
}

type Owner = { receive(data: unknown): void };
type Dispatcher = { active: Owner | null };
const dispatchers = new Map<string, Dispatcher>();
const ownerCounters = new Map<string, number>();
function dispatcherFor(inputId: string): Dispatcher {
  const existing = dispatchers.get(inputId);
  if (existing) return existing;
  const dispatcher: Dispatcher = { active: null };
  dispatchers.set(inputId, dispatcher);
  try {
    Shiny.addCustomMessageHandler(`${inputId}:memory-monitor-sample`, (data) => dispatcher.active?.receive(data));
  } catch { /* fail open */ }
  return dispatcher;
}

export type MemoryMonitorBridge = {
  onSample(handler: (frame: MemoryMonitorFrame) => void): void;
  onPendingChange(handler: (pending: boolean) => void): void;
  setVisible(visible: boolean): boolean;
  refresh(): boolean;
  snapshot(): MemoryMonitorFrame | null;
  dispose(): void;
};

export function createMemoryMonitorBridge(inputId: string, config: MemoryMonitorAddonConfig): MemoryMonitorBridge {
  const dispatcher = dispatcherFor(inputId);
  const previousOwner = ownerCounters.get(inputId) ?? 0;
  const ownerId = previousOwner < config.ownerSeed
    ? config.ownerSeed
    : previousOwner < MAX_SAFE ? previousOwner + 1 : MAX_SAFE;
  ownerCounters.set(inputId, ownerId);
  let openId = 0;
  let revision = config.lastRevision;
  let visible = false;
  let awaitingFrame = false;
  let frozen: MemoryMonitorFrame | null = null;
  let subscriber: ((frame: MemoryMonitorFrame) => void) | null = null;
  let pendingSubscriber: ((pending: boolean) => void) | null = null;
  let pendingValue = false;
  let disposed = false;
  let retryUsed = false;
  let sendFailed = false;
  let retryTimer: ReturnType<typeof setTimeout> | undefined;
  let pendingEnvelope: Record<string, unknown> | null = null;
  const isPending = () => visible && awaitingFrame && !sendFailed;
  const notifyPending = () => {
    const next = isPending();
    if (next === pendingValue) return;
    pendingValue = next;
    pendingSubscriber?.(next);
  };

  const send = (envelope: Record<string, unknown>, allowRetry: boolean): boolean => {
    try {
      Shiny.setInputValue(`${inputId}_memory_monitor_visible`, envelope, { priority: "event" });
      pendingEnvelope = null;
      sendFailed = false;
      notifyPending();
      return true;
    } catch {
      sendFailed = true;
      notifyPending();
      if (allowRetry && !retryUsed && retryTimer === undefined) {
        retryUsed = true;
        pendingEnvelope = envelope;
        retryTimer = setTimeout(() => {
          retryTimer = undefined;
          const retry = pendingEnvelope;
          if (!retry || disposed || dispatcher.active !== owner) return;
          send(retry, false);
        }, 0);
      } else if (visible && !disposed) {
        console.warn("[shinyAssistantUI] Memory snapshot request could not be sent; refresh to retry.");
      }
      return false;
    }
  };
  const envelope = (nextVisible: boolean) => ({
    version: config.version, ownerId, openId, visible: nextVisible, revision, sample: null,
  });
  const owner: Owner = {
    receive(data) {
      if (disposed || dispatcher.active !== owner || !awaitingFrame) return;
      const frame = parseMemoryMonitorFrame(data);
      if (!frame || frame.version !== config.version ||
          frame.ownerId !== ownerId || frame.openId !== openId || frame.revision < revision) return;
      awaitingFrame = false;
      sendFailed = false;
      pendingEnvelope = null;
      if (retryTimer !== undefined) clearTimeout(retryTimer);
      retryTimer = undefined;
      revision = frame.revision;
      notifyPending();
      if (!visible) {
        send(envelope(false), false);
        return;
      }
      frozen = frame;
      subscriber?.(frame);
    },
  };
  dispatcher.active = owner;

  return {
    onSample(handler) {
      if (disposed || dispatcher.active !== owner) return;
      subscriber = handler;
      if (frozen) handler(frozen);
    },
    onPendingChange(handler) {
      if (disposed || dispatcher.active !== owner) return;
      pendingSubscriber = handler;
      pendingValue = isPending();
      handler(pendingValue);
    },
    setVisible(nextVisible) {
      if (disposed || dispatcher.active !== owner || ownerId >= MAX_SAFE && previousOwner >= MAX_SAFE) return false;
      if (nextVisible) {
        if (visible || awaitingFrame) {
          visible = true;
          if (awaitingFrame && sendFailed && retryTimer === undefined) {
            retryUsed = false;
            return send(envelope(true), true);
          }
          notifyPending();
          return true;
        }
        if (openId >= MAX_SAFE) return false;
        openId += 1;
        visible = true;
        awaitingFrame = true;
        frozen = null;
        retryUsed = false;
        return send(envelope(true), true);
      }
      if (!visible) return true;
      visible = false;
      notifyPending();
      // Wait for the reply's revision before sending another open/close envelope.
      if (awaitingFrame) return true;
      pendingEnvelope = null;
      if (retryTimer !== undefined) { clearTimeout(retryTimer); retryTimer = undefined; }
      return send(envelope(false), false);
    },
    refresh() {
      if (disposed || dispatcher.active !== owner || !visible) return false;
      if (awaitingFrame) {
        if (!sendFailed || retryTimer !== undefined) return false;
        retryUsed = false;
        return send(envelope(true), true);
      }
      if (openId >= MAX_SAFE) return false;
      pendingEnvelope = null;
      if (retryTimer !== undefined) clearTimeout(retryTimer);
      retryTimer = undefined;
      openId += 1;
      awaitingFrame = true;
      frozen = null;
      retryUsed = false;
      return send(envelope(true), true);
    },
    snapshot: () => frozen,
    dispose() {
      if (disposed) return;
      pendingSubscriber = null;
      if (visible) {
        visible = false;
        send(envelope(false), false);
      }
      disposed = true;
      awaitingFrame = false;
      subscriber = null;
      frozen = null;
      pendingEnvelope = null;
      if (retryTimer !== undefined) clearTimeout(retryTimer);
      retryTimer = undefined;
      if (dispatcher.active === owner) dispatcher.active = null;
    },
  };
}
