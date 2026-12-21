// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { createPerformanceOrbController, PerformanceOrb, PerformanceTab } from "./performance-orb";
import type { MemoryMonitorSample } from "./memory-monitor-addon";

const cacheHeavySample = (): MemoryMonitorSample => ({
  state: "normal", pssBytes: 300 * 1024 ** 2, rssBytes: 335 * 1024 ** 2,
  treeRssBytes: 600 * 1024 ** 2, treeProcessCount: 2,
  cgroupCurrentBytes: 28 * 1024 ** 3, cgroupMaxBytes: 30 * 1024 ** 3, cgroupLimited: true,
  softPssBytes: 1024 ** 3, hardPssBytes: 2 * 1024 ** 3,
  softRssBytes: 1.25 * 1024 ** 3, hardRssBytes: 2.25 * 1024 ** 3,
  session: {
    currentAvailable: true, limitKind: "limited",
    anonBytes: 1.75 * 1024 ** 3, fileBytes: 26.25 * 1024 ** 3,
    inactiveFileBytes: 26 * 1024 ** 3, shmemBytes: 0,
    dirtyFileBytes: 0, writebackFileBytes: 0,
    limitEvents: 12529, oomEvents: 0, oomKillEvents: 0,
    limitEventsDelta: 3, oomEventsDelta: 0, oomKillEventsDelta: 0,
    intervalMs: 10000, psiSomeAvg10: 0.25, psiFullAvg10: 0,
  },
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
});

describe("PerformanceOrb UI", () => {
  it("does not remeasure panel layout on frame-statistic updates", () => {
    vi.useFakeTimers();
    const measure = vi.spyOn(HTMLElement.prototype, "getBoundingClientRect");
    let nextFrame: FrameRequestCallback | undefined;
    const controller = createPerformanceOrbController({
      document, requestAnimationFrame: (callback) => { nextFrame = callback; return 1; },
      cancelAnimationFrame: vi.fn(),
    });
    try {
      render(<PerformanceOrb controller={controller} />);
      fireEvent.click(screen.getByRole("button", { name: "Performance diagnostics" }));
      const openingMeasurements = measure.mock.calls.length;
      expect(openingMeasurements).toBeGreaterThan(0);
      act(() => {
        for (let index = 0; index < 70; index += 1) nextFrame?.(index * 16);
        vi.advanceTimersByTime(1000);
      });
      expect(controller.snapshot().frameCount).toBe(69);
      expect(measure).toHaveBeenCalledTimes(openingMeasurements);
    } finally {
      controller.dispose();
      measure.mockRestore();
    }
  });

  it("distinguishes accepted refresh time from actual cached sample times", () => {
    vi.useFakeTimers();
    const now = new Date("2026-09-18T09:20:00Z").getTime();
    vi.setSystemTime(now);
    const controller = createPerformanceOrbController({
      document, requestAnimationFrame: () => 1, cancelAnimationFrame: vi.fn(),
    });
    const memoryMonitor = {
      state: "normal" as const, setVisible: vi.fn(), refresh: vi.fn(),
      receivedAt: now - 1000,
      sample: {
        state: "normal" as const, pssBytes: 80, rssBytes: 90,
        treeRssBytes: 260, treeProcessCount: 3,
        cgroupCurrentBytes: 1000, cgroupMaxBytes: 2000, cgroupLimited: true,
        softPssBytes: 100, hardPssBytes: 200, softRssBytes: 125, hardRssBytes: 225,
        sampledAt: now - 120000, treeSampledAt: now - 150000, cgroupSampledAt: now - 150000,
      },
    };
    const rendered = render(<PerformanceOrb controller={controller} memoryMonitor={memoryMonitor} />);
    fireEvent.click(screen.getByRole("button", { name: "Performance diagnostics" }));
    const sampleTime = () => rendered.container.querySelector('[data-slot="aui_memory_sample_time"]');
    const refreshTime = () => rendered.container.querySelector('[data-slot="aui_memory_refresh_time"]');
    expect(sampleTime()?.getAttribute("data-timestamp")).toBe(String(now - 120000));
    expect(sampleTime()?.textContent).toContain("2m ago");
    expect(refreshTime()?.getAttribute("data-timestamp")).toBe(String(now - 1000));
    fireEvent.click(screen.getByRole("button", { name: "Refresh backend memory" }));
    expect(refreshTime()?.getAttribute("data-timestamp")).toBe(String(now - 1000));
    rendered.rerender(<PerformanceOrb controller={controller} memoryMonitor={{ ...memoryMonitor, receivedAt: now }} />);
    expect(refreshTime()?.getAttribute("data-timestamp")).toBe(String(now));
    expect(sampleTime()?.getAttribute("data-timestamp")).toBe(String(now - 120000));
    expect(rendered.container.querySelector('[data-slot="aui_memory_tree_time"]')?.getAttribute("data-timestamp"))
      .toBe(String(now - 150000));
    expect(rendered.container.querySelector('[data-slot="aui_memory_cgroup_time"]')?.getAttribute("data-timestamp"))
      .toBe(String(now - 150000));
    controller.dispose();
  });

  const q = (root: ParentNode, slot: string) => root.querySelector(`[data-slot="${slot}"]`);
  const text = (root: ParentNode, slot: string) => q(root, slot)?.textContent ?? null;

  it("drawer tab shows activity plus process, cgroup, and browser memory", () => {
    const setVisible = vi.fn();
    const refresh = vi.fn();
    const controller = createPerformanceOrbController({
      document,
      performance: { memory: { usedJSHeapSize: 113765972 } },
      requestAnimationFrame: () => 7,
      cancelAnimationFrame: vi.fn(),
    });
    const { container } = render(<PerformanceTab controller={controller} activity="Streaming" memoryMonitor={{
      state: "normal",
      sample: {
        state: "normal", pssBytes: 0, rssBytes: 269 * 1024 ** 2,
        treeRssBytes: 849 * 1024 ** 2, treeProcessCount: 3,
        cgroupCurrentBytes: 2465 * 1024 ** 2,
        cgroupMaxBytes: 29296 * 1024 ** 2,
        cgroupLimited: true,
        softPssBytes: 1024 ** 3, hardPssBytes: 2 * 1024 ** 3,
        softRssBytes: 1.25 * 1024 ** 3, hardRssBytes: 2.25 * 1024 ** 3,
      },
      setVisible,
      refresh,
    }} />);
    expect(setVisible).toHaveBeenCalledWith(true);
    fireEvent.click(screen.getByRole("button", { name: "Refresh backend memory" }));
    expect(refresh).toHaveBeenCalledTimes(1);
    expect(text(container, "aui_performance_activity")).toBe("Chat Streaming");
    expect(text(container, "aui_process_guard")).toBe("Normal");
    expect(q(container, "aui_process_guard")?.getAttribute("data-status")).toBe("normal");
    expect(text(container, "aui_guard_pss")).toBe("Unavailable");
    expect(text(container, "aui_guard_rss")).toBe("269 MiB");
    // PSS missing: the guard bar follows RSS with the RSS soft/hard markers.
    expect(q(container, "aui_guard_bar")?.getAttribute("data-value")).toBe(String(269 * 1024 ** 2));
    expect(container.querySelector('[data-slot="aui_guard_bar"] svg')?.getAttribute("aria-label"))
      .toBe("Plugin RSS 269 MiB; soft limit 1.25 GiB; hard limit 2.25 GiB");
    expect(screen.getByRole("button", { name: "About PSS" })).toBeTruthy();
    expect(text(container, "aui_process_tree")).toBe("849 MiB · 3 procs");
    expect(text(container, "aui_session_raw_usage")).toBe("raw total 2.41 GiB / 28.61 GiB (8%)");
    expect(text(container, "aui_page_heap")).toBe("Page JS heap 108 MiB");
    expect(text(container, "aui_session_headroom")).toBe("26.20 GiB");
    expect(text(container, "aui_session_working_set")).toBe("Working set estimate Unavailable");
    expect(text(container, "aui_performance_drawer")).toContain("No prompts, paths, IDs, or error text.");
    controller.dispose();
  });

  it("maps the guard state to Normal / Warning / Critical with icon shape and Plan 147 wording", () => {
    const controller = createPerformanceOrbController({ document, performance: {} });
    const hard = {
      state: "hard" as const,
      pssBytes: 2.58 * 1024 ** 3, rssBytes: 2.60 * 1024 ** 3,
      treeRssBytes: 3.10 * 1024 ** 3, treeProcessCount: 2,
      cgroupCurrentBytes: 3.46 * 1024 ** 3, cgroupMaxBytes: 15.26 * 1024 ** 3, cgroupLimited: true,
      softPssBytes: 1024 ** 3, hardPssBytes: 2 * 1024 ** 3,
      softRssBytes: 1.25 * 1024 ** 3, hardRssBytes: 2.25 * 1024 ** 3,
    };
    const setVisible = vi.fn();
    const rendered = render(<PerformanceOrb controller={controller} onOpenPanel={vi.fn()}
      memoryMonitor={{ state: "hard", sample: hard, setVisible }} />);
    fireEvent.click(screen.getByRole("button", { name: "Performance diagnostics" }));
    const c = rendered.container;
    expect(q(c, "aui_performance_status")?.getAttribute("data-status")).toBe("critical");
    expect(text(c, "aui_performance_status")).toBe("Critical");
    expect(c.querySelector('[data-slot="aui_performance_status"] svg')?.getAttribute("data-shape")).toBe("octagon");
    expect(q(c, "aui_perf_mini_memory")?.getAttribute("data-flag")).toBe("critical");
    expect(text(c, "aui_performance_reason")).toBe("Plugin guard Process high · chat available");
    rendered.rerender(<PerformanceOrb controller={controller} onOpenPanel={vi.fn()}
      memoryMonitor={{ state: "soft", sample: { ...hard, state: "soft" }, setVisible }} />);
    expect(text(c, "aui_performance_status")).toBe("Warning");
    expect(c.querySelector('[data-slot="aui_performance_status"] svg')?.getAttribute("data-shape")).toBe("triangle");
    expect(text(c, "aui_performance_reason")).toBe("Plugin guard Soft");
    controller.dispose();
  });

  it("separates cache-heavy raw usage from working set; derived parts are labelled", () => {
    const controller = createPerformanceOrbController({ document, performance: {} });
    const setVisible = vi.fn();
    const rendered = render(<PerformanceTab controller={controller} memoryMonitor={{
      state: "normal", sample: cacheHeavySample(), setVisible,
    }} />);
    const c = rendered.container;
    expect(text(c, "aui_process_guard")).toBe("Normal");
    expect(text(c, "aui_session_working_set")).toBe("Working set estimate 2.00 GiB");
    expect(text(c, "aui_session_raw_usage")).toBe("raw total 28.00 GiB / 30.00 GiB (93%)");
    expect(text(c, "aui_session_anon")).toBe("1.75 GiB");
    expect(text(c, "aui_session_file")).toBe("26.25 GiB");
    expect(text(c, "aui_session_inactive_file")).toBe("26.00 GiB");
    expect(text(c, "aui_session_shmem")).toBe("0 B");
    expect(text(c, "aui_session_dirty")).toBe("0 B · 0 B");
    expect(text(c, "aui_session_limit_events")).toBe("Limit hits +3");
    expect(q(c, "aui_session_limit_events")?.getAttribute("data-total")).toBe("12529");
    expect(text(c, "aui_session_oom_kills")).toBe("OOM kills +0");
    expect(text(c, "aui_session_stalls")).toBe("PSI some 0.25% full 0.00%");
    expect(q(c, "aui_session_working_set")?.getAttribute("data-bytes")).toBe(String(2 * 1024 ** 3));
    const legend = Array.from(c.querySelectorAll(".aui-perf-legend span")).map((e) => e.textContent);
    expect(legend).toEqual(["Anon 1.75 GiB", "File active (derived) 256 MiB", "File inactive 26.00 GiB",
      "Kernel & other (derived) 0 B"]);
    expect(text(c, "aui_session_table")).toContain("raw total − anon − file pages");
    // ⓘ notes are focusable buttons with a description.
    const info = screen.getByRole("button", { name: "About raw headroom" });
    expect(info.getAttribute("title")).toMatch(/not an allocation budget/i);
    expect(document.getElementById(info.getAttribute("aria-describedby")!)?.textContent).toMatch(/raw total includes cache/i);
    expect(screen.getByRole("button", { name: "About shmem" }).getAttribute("title")).toMatch(/not all file pages are reclaimable/i);

    const anon = cacheHeavySample();
    anon.session = { ...anon.session!, anonBytes: 27 * 1024 ** 3, fileBytes: 1024 ** 3,
      inactiveFileBytes: 0.25 * 1024 ** 3, psiSomeAvg10: 15 };
    rendered.rerender(<PerformanceTab controller={controller} memoryMonitor={{
      state: "normal", sample: anon, setVisible,
    }} />);
    expect(text(c, "aui_session_working_set")).toBe("Working set estimate 27.75 GiB");
    expect(text(c, "aui_session_stalls")).toBe("PSI some 15.00% full 0.00%");
    controller.dispose();
  });

  it("keeps missing, inconsistent and first-sample data unknown instead of inventing zero or unlimited", () => {
    const controller = createPerformanceOrbController({ document, performance: {} });
    const sample = cacheHeavySample();
    sample.session = { ...sample.session!, inactiveFileBytes: 29 * 1024 ** 3,
      limitKind: "unknown", limitEventsDelta: null, intervalMs: null, psiSomeAvg10: null };
    sample.cgroupLimited = false;
    const setVisible = vi.fn();
    const rendered = render(<PerformanceTab controller={controller} memoryMonitor={{
      state: "normal", sample, setVisible,
    }} />);
    const c = rendered.container;
    expect(text(c, "aui_session_working_set")).toBe("Working set estimate Unavailable");
    expect(text(c, "aui_session_raw_usage")).toBe("raw total 28.00 GiB / Unavailable");
    expect(text(c, "aui_session_headroom")).toBe("Unavailable");
    expect(text(c, "aui_session_limit_events")).toBe("Limit hits Unavailable");
    expect(text(c, "aui_session_stalls")).toBe("PSI some Unavailable full 0.00%");
    expect(q(c, "aui_session_working_set")?.hasAttribute("data-bytes")).toBe(false);
    expect(q(c, "aui_session_composition")).toBeNull();
    expect(q(c, "aui_session_composition_unavailable")).not.toBeNull();

    sample.session = { ...sample.session, currentAvailable: false, inactiveFileBytes: 0 };
    rendered.rerender(<PerformanceTab controller={controller} memoryMonitor={{ state: "normal", sample, setVisible }} />);
    expect(text(c, "aui_session_raw_usage")).toBe("raw total Unavailable / Unavailable");
    expect(text(c, "aui_session_working_set")).toBe("Working set estimate Unavailable");
    sample.cgroupCurrentBytes = 0;
    sample.session = { ...sample.session, currentAvailable: true, limitKind: "unlimited" };
    rendered.rerender(<PerformanceTab controller={controller} memoryMonitor={{ state: "normal", sample, setVisible }} />);
    expect(text(c, "aui_session_raw_usage")).toBe("raw total 0 B / Unlimited");
    expect(text(c, "aui_session_working_set")).toBe("Working set estimate 0 B");
    controller.dispose();
  });

  it("quick popover: three tiles with sparklines from received samples, Open in panel in the footer", () => {
    const controller = createPerformanceOrbController({ document, performance: {} });
    const sample = cacheHeavySample();
    const history = [
      { t: 1000, cgroupAt: 1000, workingSetBytes: 1.9 * 1024 ** 3, cores: 0.5, lagMs: 0 },
      { t: 11000, cgroupAt: 11000, workingSetBytes: 2 * 1024 ** 3, cores: 0.7, lagMs: 300 },
    ];
    const onOpen = vi.fn();
    const rendered = render(<PerformanceOrb controller={controller} onOpenPanel={onOpen}
      memoryMonitor={{ state: "normal", sample, history, setVisible: vi.fn() }} />);
    fireEvent.click(screen.getByRole("button", { name: "Performance diagnostics" }));
    const c = rendered.container;
    expect(q(c, "aui_perf_mini_memory")?.querySelector("svg.aui-perf-spark")?.getAttribute("data-points")).toBe("2");
    expect(q(c, "aui_perf_mini_cpu")?.querySelector("svg.aui-perf-spark")?.getAttribute("data-points")).toBe("2");
    expect(q(c, "aui_perf_mini_ui")?.querySelector("svg.aui-perf-spark")?.getAttribute("data-points")).toBe("0");
    expect(q(c, "aui_perf_mini_memory")?.textContent).toContain("2.00 GiB of 30.00 GiB");
    // No cpu block in this sample: CPU tile says Unavailable, status stays Unknown (not Normal).
    expect(q(c, "aui_perf_mini_cpu")?.getAttribute("data-status")).toBe("unknown");
    expect(text(c, "aui_performance_status")).toBe("Normal");
    expect(text(c, "aui_performance_reason")).toBe("Chat Idle");
    // The popover keeps the drawer details out; the footer chip opens them.
    expect(q(c, "aui_backend_memory")).toBeNull();
    fireEvent.click(q(c, "aui_performance_open_panel")!);
    expect(onOpen).toHaveBeenCalled();
    controller.dispose();
  });

  it("is collapsed and accessible by default, then removes expanded work on hide/unmount", () => {
    const cancel = vi.fn();
    const controller = createPerformanceOrbController({
      document,
      performance: {},
      requestAnimationFrame: () => 7,
      cancelAnimationFrame: cancel,
    });
    const rendered = render(<PerformanceOrb controller={controller} />);
    const trigger = screen.getByRole("button", { name: "Performance diagnostics" });
    expect(trigger.getAttribute("aria-expanded")).toBe("false");
    expect(trigger.getAttribute("aria-controls")).toBeTruthy();

    fireEvent.click(trigger);
    expect(trigger.getAttribute("aria-expanded")).toBe("true");
    expect(screen.getByRole("status").textContent).toContain("No prompts, paths, IDs, or error text.");
    expect(screen.getByRole("button", { name: "Refresh backend memory" })).toBeTruthy();
    rendered.unmount();
    expect(controller.snapshot().expanded).toBe(false);
    expect(cancel).toHaveBeenCalledWith(7);
    controller.dispose();
  });

  it("shows backend CPU: loop lag, admission, cores, cpu.max scale, throttling and CPU PSI", () => {
    const controller = createPerformanceOrbController({ document, performance: {} });
    const sample = cacheHeavySample();
    sample.cpu = {
      usageUsec: 1_000_000, nrThrottled: 3, throttledUsec: 5000,
      usageDeltaUsec: 15_000_000, nrThrottledDelta: 2, throttledUsecDelta: 4000, intervalMs: 10000,
      psiSomeAvg10: 62.5, psiFullAvg10: 0, loopLagMs: 2004, loopLagMaxMs: 2500, admission: "paused",
      quotaUsec: 400000, periodUsec: 100000,
    };
    const setVisible = vi.fn();
    const history = [
      { t: 1000, cgroupAt: 1000, workingSetBytes: null, cores: 1.2, lagMs: 100 },
      { t: 11000, cgroupAt: 11000, workingSetBytes: null, cores: 1.5, lagMs: 2004 },
    ];
    const rendered = render(<PerformanceTab controller={controller} memoryMonitor={{
      state: "normal", sample, history, setVisible,
    }} />);
    const c = rendered.container;
    expect(q(c, "aui_cpu_admission")?.getAttribute("data-state")).toBe("paused");
    expect(q(c, "aui_cpu_admission")?.getAttribute("data-status")).toBe("warning");
    expect(text(c, "aui_cpu_admission")).toBe("Background work Paused (CPU busy)");
    expect(q(c, "aui_loop_lag")?.getAttribute("data-ms")).toBe("2004");
    expect(q(c, "aui_loop_lag")?.getAttribute("data-max-ms")).toBe("2500");
    expect(text(c, "aui_loop_lag")).toBe("now 2.00 s · max 2.50 s / 60 s");
    expect(q(c, "aui_loop_lag_chart")?.getAttribute("data-points")).toBe("2");
    expect(q(c, "aui_chart_max")).not.toBeNull();
    expect(text(c, "aui_cpu_usage")).toBe("1.50 cores over 10 s · limit 4.00 cores");
    expect(q(c, "aui_cpu_cores_bar")?.getAttribute("data-max")).toBe("4");
    expect(text(c, "aui_cpu_throttled")).toBe("Throttled +2 periods +4 ms");
    expect(text(c, "aui_cpu_stalls")).toBe("CPU PSI some 62.50% full 0.00%");
    expect(text(c, "aui_performance_status")).toBe("Warning");

    sample.cpu = { ...sample.cpu, quotaUsec: null };
    rendered.rerender(<PerformanceTab controller={controller} memoryMonitor={{ state: "normal", sample, setVisible }} />);
    expect(text(c, "aui_cpu_usage")).toBe("1.50 cores over 10 s · no CPU quota");
    expect(q(c, "aui_cpu_cores_bar")).toBeNull();

    sample.cpu = { ...sample.cpu, usageDeltaUsec: null, nrThrottledDelta: null, throttledUsecDelta: null,
      intervalMs: null, psiSomeAvg10: null, psiFullAvg10: null, loopLagMs: null, loopLagMaxMs: null,
      admission: "unknown", quotaUsec: undefined, periodUsec: undefined };
    rendered.rerender(<PerformanceTab controller={controller} memoryMonitor={{ state: "normal", sample, setVisible }} />);
    expect(text(c, "aui_cpu_admission")).toBe("Background work Unknown");
    expect(text(c, "aui_loop_lag")).toBe("Unavailable");
    expect(q(c, "aui_loop_lag")?.hasAttribute("data-ms")).toBe(false);
    expect(text(c, "aui_cpu_usage")).toBe("Unavailable");
    expect(text(c, "aui_cpu_stalls")).toBe("CPU PSI some Unavailable full Unavailable");
    delete sample.cpu;
    rendered.rerender(<PerformanceTab controller={controller} memoryMonitor={{ state: "normal", sample, setVisible }} />);
    expect(text(c, "aui_cpu_admission")).toBe("Background work Unknown");
    controller.dispose();
  });
});
