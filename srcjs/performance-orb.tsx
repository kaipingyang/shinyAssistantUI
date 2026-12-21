import { useEffect, useId, useLayoutEffect, useRef, useState } from "react";
import type { LongTaskObservation } from "./diagnostics";
import { appendBounded, type FramePoint, HISTORY_CAPACITY } from "./performance-model";
import { PerformanceDrawer, type PerformanceOrbMemory, PerformanceQuick } from "./performance-view";
export type { PerformanceOrbMemory } from "./performance-view";

export type PerformanceOrbSnapshot = {
  expanded: boolean;
  severity: "healthy" | "warning" | "unknown";
  frameCount: number;
  p95IntervalMs: number | null;
  maxIntervalMs: number | null;
  jankCount: number;
  longTaskCount: number;
  longTaskState: LongTaskObservation["state"] | "unknown";
  heapState: "unknown" | "supported" | "unsupported";
  pageJsHeapBytes: number | null;
  /** Frame p95 once per refresh (≈1 s) while open; newest last, at most 60. */
  frameHistory: readonly FramePoint[];
};
type EntryList = { getEntries(): ArrayLike<{ duration?: number; startTime?: number }> };
type Observer = { observe(options: unknown): void; disconnect(): void };
type ObserverConstructor = {
  new (callback: (entries: EntryList) => void): Observer;
  readonly supportedEntryTypes?: readonly string[];
};
type Environment = {
  document?: Document;
  performance?: { memory?: { usedJSHeapSize?: number } };
  PerformanceObserver?: ObserverConstructor;
  requestAnimationFrame?: (callback: FrameRequestCallback) => number;
  cancelAnimationFrame?: (id: number) => void;
  now?: () => number;
  diagnosticsEnabled?: boolean;
  observeLongTasks?: boolean;
  onFrameSummary?: (metrics: { count: number; p95IntervalUs: number; maxIntervalUs: number; jankCount: number }) => void;
  onLongTaskSummary?: (metrics: { count: number; durationUs: number; maxUs: number }) => void;
  onPageHeap?: (bytes: number) => void;
};
export type PerformanceOrbController = {
  snapshot(): PerformanceOrbSnapshot;
  subscribe(handler: (snapshot: PerformanceOrbSnapshot) => void): () => void;
  setExpanded(expanded: boolean): void;
  sampleSemanticTerminal(): void;
  acceptLongTasks(observation: LongTaskObservation): void;
  dispose(): void;
};
const MAX_SAFE = Number.MAX_SAFE_INTEGER;
const MAX_FRAME_SAMPLES = 600;
const p95 = (values: readonly number[]) => values.length
  ? [...values].sort((a, b) => a - b)[Math.ceil(values.length * 0.95) - 1]
  : null;

export function createPerformanceOrbController(environment: Environment = {}): PerformanceOrbController {
  const doc = environment.document ?? (typeof document === "undefined" ? undefined : document);
  const perf = environment.performance ?? (typeof performance === "undefined" ? undefined : performance as unknown as Environment["performance"]);
  const raf = environment.requestAnimationFrame ?? (typeof requestAnimationFrame === "undefined" ? undefined : requestAnimationFrame);
  const cancelRaf = environment.cancelAnimationFrame ?? (typeof cancelAnimationFrame === "undefined" ? undefined : cancelAnimationFrame);
  const Observer = environment.PerformanceObserver ?? (typeof PerformanceObserver === "undefined" ? undefined : PerformanceObserver as unknown as ObserverConstructor);
  const listeners = new Set<(snapshot: PerformanceOrbSnapshot) => void>();
  const intervals: number[] = [];
  let intervalCursor = 0;
  const longtaskKeys = new Set<string>();
  const longtaskOrder: string[] = [];
  let expanded = false; let disposed = false; let frameId: number | undefined; let generation = 0;
  let refreshTimer: ReturnType<typeof setTimeout> | undefined;
  let previousFrame: number | undefined; let observer: Observer | undefined;
  let longTaskCount = 0; let longTaskDurationUs = 0; let longTaskMaxUs = 0;
  let longTaskState: PerformanceOrbSnapshot["longTaskState"] = "unknown";
  let heapState: PerformanceOrbSnapshot["heapState"] = "unknown"; let pageJsHeapBytes: number | null = null;
  let frameHistory: readonly FramePoint[] = [];
  const wallNow = environment.now ?? (() => Date.now());
  const visible = () => !doc || doc.visibilityState !== "hidden";
  const snapshot = (): PerformanceOrbSnapshot => {
    const percentile = p95(intervals);
    const maximum = intervals.length ? Math.max(...intervals) : null;
    const requiredSupported = percentile !== null && heapState === "supported" && longTaskState === "supported";
    const jankCount = intervals.filter((value) => value > 50).length;
    const warning = jankCount > 0 || longTaskCount > 0;
    return {
      expanded, severity: warning ? "warning" : requiredSupported ? "healthy" : "unknown",
      frameCount: intervals.length, p95IntervalMs: percentile, maxIntervalMs: maximum,
      jankCount, longTaskCount, longTaskState, heapState, pageJsHeapBytes, frameHistory,
    };
  };
  const notify = () => { const value = snapshot(); for (const listener of listeners) listener(value); };
  const cancelRefresh = () => {
    if (refreshTimer !== undefined) clearTimeout(refreshTimer);
    refreshTimer = undefined;
  };
  const markDirty = () => {
    if (!expanded || disposed || refreshTimer !== undefined) return;
    refreshTimer = setTimeout(() => {
      refreshTimer = undefined;
      if (!expanded || disposed) return;
      // The existing 1 s refresh doubles as the sparkline cadence; no extra timer.
      const percentile = p95(intervals);
      if (percentile !== null) {
        frameHistory = appendBounded(frameHistory, { t: wallNow(), p95Ms: percentile }, HISTORY_CAPACITY);
      }
      notify();
    }, 1000);
  };
  const sampleHeap = () => {
    const value = perf?.memory?.usedJSHeapSize;
    if (typeof value === "number" && Number.isSafeInteger(value) && value >= 0) {
      heapState = "supported"; pageJsHeapBytes = value; environment.onPageHeap?.(value);
    } else { heapState = "unsupported"; pageJsHeapBytes = null; }
  };
  const stopFrames = () => {
    generation += 1;
    if (frameId !== undefined) { try { cancelRaf?.(frameId); } catch { /* fail open */ } }
    frameId = undefined; previousFrame = undefined;
  };
  const startFrames = () => {
    if (!expanded || disposed || !visible() || !raf || frameId !== undefined) return;
    const ownGeneration = generation;
    const frame = (timestamp: number) => {
      frameId = undefined;
      if (disposed || !expanded || !visible() || ownGeneration !== generation) return;
      if (previousFrame !== undefined) {
        intervals[intervalCursor] = Math.max(0, timestamp - previousFrame);
        intervalCursor = (intervalCursor + 1) % MAX_FRAME_SAMPLES;
      }
      previousFrame = timestamp;
      markDirty();
      frameId = raf(frame);
    };
    frameId = raf(frame);
  };
  const stopObserver = () => {
    if (environment.diagnosticsEnabled || expanded) return;
    try { observer?.disconnect(); } catch { /* fail open */ }
    observer = undefined;
  };
  const acceptLongTasks = (observation: LongTaskObservation) => {
    if (disposed) return;
    longTaskState = observation.state;
    if (expanded && observation.state === "supported") {
      longTaskCount = Math.min(MAX_SAFE, longTaskCount + observation.count);
      longTaskDurationUs = Math.min(MAX_SAFE, longTaskDurationUs + observation.durationUs);
      longTaskMaxUs = Math.max(longTaskMaxUs, observation.maxUs);
    }
    markDirty();
  };
  const startObserver = () => {
    if (observer || environment.observeLongTasks === false ||
        (!environment.diagnosticsEnabled && !expanded)) return;
    if (!Observer || (Observer.supportedEntryTypes && !Observer.supportedEntryTypes.includes("longtask"))) {
      longTaskState = "unsupported";
      return;
    }
    try {
      observer = new Observer((entries) => {
        if (disposed) return;
        const delta: LongTaskObservation = { state: "supported", count: 0, durationUs: 0, maxUs: 0 };
        for (const entry of Array.from(entries.getEntries())) {
          if (typeof entry.duration !== "number" || !Number.isFinite(entry.duration) || entry.duration < 0) continue;
          const key = `${entry.startTime ?? "x"}:${entry.duration}`;
          if (longtaskKeys.has(key)) continue;
          longtaskKeys.add(key); longtaskOrder.push(key);
          if (longtaskOrder.length > 256) longtaskKeys.delete(longtaskOrder.shift()!);
          const durationUs = Math.min(MAX_SAFE, Math.round(entry.duration * 1000));
          delta.count = Math.min(MAX_SAFE, delta.count + 1);
          delta.durationUs = Math.min(MAX_SAFE, delta.durationUs + durationUs);
          delta.maxUs = Math.max(delta.maxUs, durationUs);
        }
        acceptLongTasks(delta);
      });
      observer.observe({ type: "longtask", buffered: false });
      longTaskState = "supported";
    } catch {
      try { observer?.disconnect(); } catch { /* fail open */ }
      observer = undefined;
      longTaskState = "unsupported";
    }
  };
  const onVisibility = () => { if (visible()) startFrames(); else stopFrames(); };
  if (typeof doc?.addEventListener === "function") doc.addEventListener("visibilitychange", onVisibility);
  startObserver();
  return {
    snapshot,
    subscribe(handler) { listeners.add(handler); return () => listeners.delete(handler); },
    setExpanded(next) {
      if (disposed || expanded === next) return;
      expanded = next;
      if (expanded) {
        intervals.length = 0; intervalCursor = 0; frameHistory = [];
        longTaskCount = 0; longTaskDurationUs = 0; longTaskMaxUs = 0;
        sampleHeap(); startObserver(); startFrames();
      } else {
        stopFrames();
        cancelRefresh();
        const current = snapshot();
        if (current.frameCount > 0) environment.onFrameSummary?.({
          count: current.frameCount, p95IntervalUs: Math.round((current.p95IntervalMs ?? 0) * 1000),
          maxIntervalUs: Math.round((current.maxIntervalMs ?? 0) * 1000), jankCount: current.jankCount,
        });
        if (longTaskCount > 0) environment.onLongTaskSummary?.({ count: longTaskCount, durationUs: longTaskDurationUs, maxUs: longTaskMaxUs });
        stopObserver();
      }
      notify();
    },
    sampleSemanticTerminal() { if (!disposed) { sampleHeap(); if (expanded) notify(); } },
    acceptLongTasks,
    dispose() {
      if (disposed) return;
      disposed = true; expanded = false; stopFrames(); cancelRefresh();
      try { observer?.disconnect(); } catch { /* fail open */ }
      observer = undefined;
      if (typeof doc?.removeEventListener === "function") doc.removeEventListener("visibilitychange", onVisibility);
      listeners.clear();
    },
  };
}

// OPT-025: keep the orb off the composer. Default corner (12 px); when the composer footer or the
// visible scroll-to-bottom button reaches the corner, the orb moves above it with an 8 px gap.
type RectLike = { top: number; left: number; right: number; bottom: number };
const ORB_EDGE_GAP = 12;
const ORB_CLEARANCE = 8;
const intersects = (a: RectLike, b: RectLike, gap: number) =>
  a.left < b.right + gap && a.right > b.left - gap && a.top < b.bottom + gap && a.bottom > b.top - gap;

export function orbBottomOffset(
  host: RectLike,
  orb: { width: number; height: number },
  obstacles: readonly RectLike[],
): number {
  const maxBottom = Math.max(ORB_EDGE_GAP, host.bottom - host.top - orb.height - ORB_CLEARANCE);
  const solid = obstacles.filter((r) => r.right - r.left > 0 && r.bottom - r.top > 0);
  const right = host.right - ORB_EDGE_GAP;
  let bottom = ORB_EDGE_GAP;
  for (let pass = 0; pass <= solid.length; pass++) {
    const rect = { left: right - orb.width, right, bottom: host.bottom - bottom, top: host.bottom - bottom - orb.height };
    const hit = solid.find((r) => intersects(rect, r, ORB_CLEARANCE - 0.5));
    if (!hit) break;
    bottom = Math.max(bottom, host.bottom - hit.top + ORB_CLEARANCE);
    if (bottom >= maxBottom) return maxBottom;
  }
  return Math.min(bottom, maxBottom);
}

const FOOTER_SELECTOR = "[data-slot=aui_thread-viewport-footer]";
const SCROLL_SELECTOR = ".aui-thread-scroll-to-bottom";

// Re-measures only when layout around the composer changes (ResizeObserver on the panel, the
// footer, its column and the message group; the scroll button's `disabled` flip), never per frame.
function useComposerClearance(orbRef: { current: HTMLDivElement | null }): number {
  const [bottom, setBottom] = useState(ORB_EDGE_GAP);
  useLayoutEffect(() => {
    const orb = orbRef.current;
    const host = orb?.offsetParent ?? orb?.parentElement;
    if (!orb || !(host instanceof Element)) return;
    let watched: Element | null | undefined;
    const resize = typeof ResizeObserver === "undefined" ? undefined : new ResizeObserver(() => measure());
    const mutation = typeof MutationObserver === "undefined" ? undefined : new MutationObserver(() => measure());
    const watch = (footer: Element | null) => {
      if (footer === watched) return;
      watched = footer;
      resize?.disconnect();
      mutation?.disconnect();
      resize?.observe(host);
      if (!footer) return;
      resize?.observe(footer);
      const column = footer.parentElement;
      if (column) resize?.observe(column);
      const group = column?.querySelector("[data-slot=aui_message-group]");
      if (group) resize?.observe(group);
      const scroll = footer.querySelector(SCROLL_SELECTOR);
      if (scroll) mutation?.observe(scroll, { attributes: true, attributeFilter: ["disabled"] });
    };
    function measure() {
      const footer = host!.querySelector(FOOTER_SELECTOR);
      watch(footer);
      const size = orb!.firstElementChild?.getBoundingClientRect();
      const scroll = footer?.querySelector<HTMLButtonElement>(SCROLL_SELECTOR);
      const obstacles: RectLike[] = [];
      if (footer) obstacles.push(footer.getBoundingClientRect());
      if (scroll && !scroll.disabled) obstacles.push(scroll.getBoundingClientRect());
      const next = orbBottomOffset(host!.getBoundingClientRect(),
        { width: size?.width || 36, height: size?.height || 36 }, obstacles);
      setBottom((previous) => previous === next ? previous : next);
    }
    measure();
    window.addEventListener("resize", measure);
    return () => {
      resize?.disconnect();
      mutation?.disconnect();
      window.removeEventListener("resize", measure);
    };
  }, [orbRef]);
  return bottom;
}


export function PerformanceOrb({
  controller,
  memoryMonitor,
  activity = "Idle",
  detailsInDrawer = false,
  onOpenPanel,
}: {
  controller: PerformanceOrbController;
  memoryMonitor?: PerformanceOrbMemory;
  activity?: string;
  /** Plan 196: the drawer shows the details; the Orb keeps only its button. */
  detailsInDrawer?: boolean;
  onOpenPanel?: () => void;
}) {
  const [state, setState] = useState(controller.snapshot);
  const orbRef = useRef<HTMLDivElement>(null);
  const orbBottom = useComposerClearance(orbRef);
  const panelRef = useRef<HTMLDivElement>(null);
  const [panelLimits, setPanelLimits] = useState<{ maxHeight: number; maxWidth: number }>();
  const contentId = useId();
  useLayoutEffect(() => {
    const orb = orbRef.current;
    const panel = panelRef.current;
    if (!state.expanded || !orb || !panel) return;
    const host = orb.offsetParent;
    const measure = () => {
      const rect = panel.getBoundingClientRect();
      const bounds = host instanceof Element ? host.getBoundingClientRect() : null;
      const next = {
        maxHeight: Math.max(0, rect.bottom - Math.max(8, (bounds?.top ?? 0) + 8)),
        maxWidth: Math.max(0, rect.right - Math.max(8, (bounds?.left ?? 0) + 8)),
      };
      setPanelLimits((previous) => previous?.maxHeight === next.maxHeight &&
        previous.maxWidth === next.maxWidth ? previous : next);
    };
    measure();
    const observer = typeof ResizeObserver === "undefined" ? undefined : new ResizeObserver(measure);
    if (host instanceof Element) observer?.observe(host);
    window.addEventListener("resize", measure);
    return () => {
      observer?.disconnect();
      window.removeEventListener("resize", measure);
    };
  }, [state.expanded, orbBottom]);
  useEffect(() => {
    const unsubscribe = controller.subscribe(setState);
    setState(controller.snapshot());
    return () => {
      unsubscribe();
      memoryMonitor?.setVisible(false);
      controller.setExpanded(false);
    };
  }, [controller, memoryMonitor?.setVisible]);
  return (
    <div ref={orbRef} className="aui-performance-orb absolute end-3 z-30" style={{ bottom: orbBottom }} data-slot="aui_performance_orb" data-severity={state.severity}>
      <button type="button" aria-label="Performance diagnostics" aria-expanded={state.expanded}
        aria-controls={contentId} onClick={() => {
          const next = !state.expanded;
          memoryMonitor?.setVisible(next);
          controller.setExpanded(next);
        }}
        className="border-border bg-background text-foreground size-9 rounded-full border text-xs shadow">
        <span aria-hidden="true">◉</span>
      </button>
      {state.expanded && !detailsInDrawer && (
        <div ref={panelRef} id={contentId} role="status" aria-live="polite" style={panelLimits}
          data-slot="aui_performance_panel"
          className="bg-popover text-popover-foreground absolute end-0 bottom-11 flex w-[360px] flex-col overflow-hidden rounded-lg border text-xs shadow-lg">
          <PerformanceQuick state={state} memoryMonitor={memoryMonitor} activity={activity} onOpenPanel={onOpenPanel} />
        </div>
      )}
    </div>
  );
}

/**
 * Plan 196: the Performance tab of the inspector drawer. Sampling runs while the
 * tab is shown (controller "expanded" + memory monitor visible), exactly as it
 * does while the Orb popover is open.
 */
export function PerformanceTab({ controller, memoryMonitor, activity = "Idle" }: {
  controller: PerformanceOrbController;
  memoryMonitor?: PerformanceOrbMemory;
  activity?: string;
}) {
  const [state, setState] = useState(controller.snapshot);
  useEffect(() => {
    const unsubscribe = controller.subscribe(setState);
    controller.setExpanded(true);
    memoryMonitor?.setVisible(true);
    setState(controller.snapshot());
    return () => {
      unsubscribe();
      controller.setExpanded(false);
      memoryMonitor?.setVisible(false);
    };
  }, [controller, memoryMonitor?.setVisible]);
  return (
    <div className="text-xs" data-slot="aui_performance_tab">
      <PerformanceDrawer state={state} memoryMonitor={memoryMonitor} activity={activity} />
    </div>
  );
}
