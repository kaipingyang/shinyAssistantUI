// Performance view (0.5.8.9014): (A) the quick popover body behind the Performance
// Orb and (B) the inspector drawer tab. Layout follows the approved prototype
// (.claude/artifacts/performance-prototype.html). Data: the latest memory-monitor
// snapshot, a bounded history of snapshots already received (open / Refresh), and
// the Orb controller's frame statistics. See performance-model.ts for the status
// mapping; derived numbers carry a "derived" label.
import { useId, type ReactNode } from "react";
import type { MemoryGuardState, MemoryMonitorSample } from "./memory-monitor-addon";
import type { PerformanceOrbSnapshot } from "./performance-orb";
import { useAgentLabel } from "./shiny-config-context";
import {
  type BackendPoint, type PerfStatus, cpuDerived, cpuStatus, formatAge, formatBytes, formatCores,
  formatGiBTick, formatInterval, formatMs, formatPercent, formatSeconds, formatSessionBytes, formatShare,
  memoryDerived, memoryStatus, overallStatus, statusReason, STATUS_WORD, uiStatus,
} from "./performance-model";
import {
  BrowserIcon, type ChartPoint, CpuIcon, InfoTip, LineChart, MemoryIcon, RefreshIcon, Sparkline,
  StatusChip, ThresholdBar, TileIcon,
} from "./performance-charts";

export type PerformanceOrbMemory = {
  state: MemoryGuardState | "waiting";
  sample: MemoryMonitorSample | null;
  receivedAt?: number | null;
  refreshing?: boolean;
  /** Snapshots received so far (newest last, bounded). */
  history?: readonly BackendPoint[];
  setVisible(visible: boolean): void;
  refresh?: () => void;
};

const GIB = 1024 ** 3;
const FRAME_BUDGET_MS = 1000 / 60;
const titleState = (value: string) => value === "waiting"
  ? "Waiting" : value.charAt(0).toUpperCase() + value.slice(1);
/** Plan 147 guard wording, unchanged. */
export const guardLabel = (
  state: MemoryGuardState | "waiting" | undefined,
  sample: MemoryMonitorSample | null | undefined,
) => {
  if (state !== "hard") return titleState(state ?? "waiting");
  if (!sample?.cgroupLimited || sample.cgroupMaxBytes <= 0 ||
      (sample.session ? !sample.session.currentAvailable : sample.cgroupCurrentBytes <= 0)) return "Hard";
  const headroom = sample.cgroupMaxBytes - sample.cgroupCurrentBytes;
  const critical = sample.cgroupCurrentBytes / sample.cgroupMaxBytes >= 0.9 ||
    headroom <= 1024 ** 3;
  return critical ? "Process high · raw session near limit" : "Process high · chat available";
};
const ADMISSION_LABEL = { normal: "Normal", paused: "Paused (CPU busy)", unknown: "Unknown" } as const;
const UI_WORD: Record<PerfStatus, string> = { normal: "Smooth", warning: "Janky", critical: "Critical", unknown: "Waiting" };
const timeFormatter = new Intl.DateTimeFormat(undefined, { hour: "2-digit", minute: "2-digit", second: "2-digit" });

/** Everything both views need, computed once per render. */
function buildModel(state: PerformanceOrbSnapshot, memoryMonitor: PerformanceOrbMemory | undefined, activity: string) {
  const sample = memoryMonitor?.sample ?? null;
  const memory = memoryDerived(sample);
  const cpu = cpuDerived(sample?.cpu);
  const guardText = guardLabel(memoryMonitor?.state, sample);
  const memStatus = memoryStatus(memoryMonitor?.state);
  const admission = sample?.cpu?.admission ?? "unknown";
  const cpuState = cpuStatus(admission);
  const ui = uiStatus(state.severity);
  const overall = overallStatus([memStatus, cpuState, ui]);
  const history = memoryMonitor?.history ?? [];
  const series = (pick: (point: BackendPoint) => number | null) => history.flatMap<ChartPoint>((point) => {
    const value = pick(point);
    return value == null ? [] : [{ t: point.t, v: value }];
  });
  return {
    sample, memory, cpu, guardText, memStatus, admission, cpuState, ui, overall,
    reason: statusReason({ memory: memStatus, guardText, cpu: cpuState, ui,
      jankCount: state.jankCount, longTaskCount: state.longTaskCount, activity }),
    workingSetSeries: series((p) => p.workingSetBytes == null ? null : p.workingSetBytes / GIB),
    coresSeries: series((p) => p.cores),
    lagSeries: series((p) => p.lagMs == null ? null : p.lagMs / 1000),
    frameSeries: state.frameHistory.map<ChartPoint>((p) => ({ t: p.t, v: p.p95Ms })),
  };
}
type Model = ReturnType<typeof buildModel>;

function Sampled({ timestamp, className }: { timestamp?: number | null; className?: string }) {
  const valid = typeof timestamp === "number" && timestamp > 0 && Number.isFinite(new Date(timestamp).getTime());
  return (
    <span className={className} data-slot="aui_performance_sampled" data-timestamp={valid ? timestamp : undefined}>
      {valid ? `sampled ${formatAge(timestamp!)}` : "not sampled yet"}
    </span>
  );
}
/** Exact times live in the ⓘ description (slots kept for the browser gates). */
function SnapshotTime({ label, timestamp, slot, age = true }: {
  label: string; timestamp?: number | null; slot: string; age?: boolean;
}) {
  const date = typeof timestamp === "number" && timestamp > 0 ? new Date(timestamp) : null;
  const valid = date !== null && Number.isFinite(date.getTime());
  return (
    <span data-slot={slot} data-timestamp={valid ? timestamp : undefined}>
      {" "}{label} {valid ? `${timeFormatter.format(date!)}${age ? ` (${formatAge(date!.getTime())})` : ""}` : "Unavailable"}.
    </span>
  );
}

// ---------------------------------------------------------------------------
// (A) Quick popover body
// ---------------------------------------------------------------------------
function MiniTile({ tone, icon, name, status, value, unit, spark, children, slot }: {
  tone: "mem" | "cpu" | "web"; icon: ReactNode; name: string; status: PerfStatus;
  value: string; unit?: string; spark: ReactNode; children?: ReactNode; slot: string;
}) {
  const flagged = status === "warning" || status === "critical";
  return (
    <div className="aui-perf-mini" data-flag={flagged ? status : undefined} data-slot={slot} data-status={status}>
      <div className="min-w-0">
        <div className="aui-perf-mini-lab">
          <TileIcon tone={tone}>{icon}</TileIcon>{name}
          {flagged && <StatusChip status={status} small />}
        </div>
        <div className="aui-perf-mini-val">{value}{unit && <small> {unit}</small>}</div>
      </div>
      <div className="aui-perf-mini-spark">{spark}</div>
      <div className="aui-perf-mini-sub">{children}</div>
    </div>
  );
}

export function PerformanceQuickBody({ state, memoryMonitor, activity, model: given }: {
  state: PerformanceOrbSnapshot; memoryMonitor?: PerformanceOrbMemory; activity: string; model?: Model;
}) {
  const m = given ?? buildModel(state, memoryMonitor, activity);
  const { memory, cpu } = m;
  const wsPercent = memory.workingSetPercentOfLimit;
  return (
    <div className="aui-perf-pop-body">
      <MiniTile tone="mem" icon={<MemoryIcon />} name="Memory" status={m.memStatus} slot="aui_perf_mini_memory"
        value={formatSessionBytes(memory.workingSetBytes)}
        unit={memory.workingSetBytes != null && memory.limitBytes != null ? `of ${formatBytes(memory.limitBytes)}`
          : memory.workingSetBytes != null && memory.limitKind === "unlimited" ? "no limit" : undefined}
        spark={<Sparkline points={m.workingSetSeries} name="Working set" status={m.memStatus}
          fmt={(v) => `${v.toFixed(2)} GiB`} />}>
        {wsPercent != null && <>
          <span className="aui-perf-meter" data-status={m.memStatus === "critical" ? "critical" : "neutral"}>
            <i style={{ width: `${Math.min(100, wsPercent)}%` }} />
          </span>
          <span className="tabular-nums">{Math.round(wsPercent)}%</span>
        </>}
        <span>{memory.guard ? `Plugin ${memory.guard.source} ${formatBytes(memory.guard.bytes)} · guard ${m.guardText}`
          : `Plugin guard ${m.guardText}`}</span>
      </MiniTile>
      <MiniTile tone="cpu" icon={<CpuIcon />} name="CPU" status={m.cpuState} slot="aui_perf_mini_cpu"
        value={cpu.cores == null ? "Unavailable" : formatCores(cpu.cores)}
        unit={cpu.cores == null ? undefined : cpu.coreLimit != null ? `of ${formatCores(cpu.coreLimit)} cores` : "cores"}
        spark={<Sparkline points={m.coresSeries} name="CPU used" status={m.cpuState} fmt={(v) => `${formatCores(v)} cores`} />}>
        <span>{m.sample?.cpu?.nrThrottledDelta != null
          ? `Throttled +${m.sample.cpu.nrThrottledDelta} periods · +${Math.round((m.sample.cpu.throttledUsecDelta ?? 0) / 1000)} ms`
          : `Background work ${ADMISSION_LABEL[m.admission]}`}</span>
      </MiniTile>
      <MiniTile tone="web" icon={<BrowserIcon />} name="UI" status={m.ui} slot="aui_perf_mini_ui"
        value={state.p95IntervalMs == null ? "Waiting" : state.p95IntervalMs.toFixed(1)}
        unit={state.p95IntervalMs == null ? undefined : "ms p95"}
        spark={<Sparkline points={m.frameSeries} name="Frame p95" status={m.ui} fmt={formatMs} />}>
        <span>Jank {state.jankCount} · long tasks {state.longTaskState === "supported" ? state.longTaskCount : titleState(state.longTaskState)}</span>
      </MiniTile>
    </div>
  );
}

export function PerformanceQuick({ state, memoryMonitor, activity, onOpenPanel }: {
  state: PerformanceOrbSnapshot; memoryMonitor?: PerformanceOrbMemory; activity: string; onOpenPanel?: () => void;
}) {
  const m = buildModel(state, memoryMonitor, activity);
  return (
    <div className="aui-perf" data-slot="aui_performance_quick" data-status={m.overall}>
      <div data-slot="aui_popover_header" className="aui-popover-header aui-perf-pop-head">
        <span className="aui-perf-title">Performance</span>
        <StatusChip status={m.overall} slot="aui_performance_status" />
        <Sampled timestamp={m.sample?.sampledAt} className="aui-perf-sampled" />
      </div>
      <div data-slot="aui_popover_body" className="aui-perf-pop-scroll">
        <PerformanceQuickBody state={state} memoryMonitor={memoryMonitor} activity={activity} model={m} />
        {/* No drawer (modal widget): the full view sits below the tiles. */}
        {!onOpenPanel && <div className="aui-perf-inline-details"><PerformanceDrawer state={state}
          memoryMonitor={memoryMonitor} activity={activity} /></div>}
      </div>
      <div className="aui-perf-pop-foot">
        <span className="aui-perf-why" data-slot="aui_performance_reason">{m.reason}</span>
        {onOpenPanel && (
          <button type="button" data-slot="aui_performance_open_panel" onClick={onOpenPanel}
            className="aui-open-panel-chip shrink-0 rounded-full px-2.5 py-0.5 text-xs font-medium">
            Open in panel →
          </button>
        )}
      </div>
    </div>
  );
}

// ---------------------------------------------------------------------------
// (B) Drawer tab
// ---------------------------------------------------------------------------
function Counter({ label, total, delta, intervalMs, slot }: {
  label: string; total?: number | null; delta?: number | null; intervalMs?: number | null; slot: string;
}) {
  return (
    <span className="aui-perf-pill" data-slot={slot} data-total={total ?? undefined} data-delta={delta ?? undefined}
      data-interval-ms={intervalMs ?? undefined}
      title={`Change between two background cgroup samples${total == null ? "" : `; total since boot ${total}`}. Not current pressure.`}>
      {label} <b>{delta != null && intervalMs != null ? `+${delta}` : "Unavailable"}</b>
    </span>
  );
}
function Kv({ label, info, value, slot, na, data }: {
  label: string; info?: ReactNode; value: ReactNode; slot?: string; na?: boolean; data?: Record<string, string | number | undefined>;
}) {
  return (
    <>
      <dt>{label}{info}</dt>
      <dd data-slot={slot} data-na={na ? "true" : undefined} {...data}>{value}</dd>
    </>
  );
}

function MemoryCard({ m, memoryMonitor }: { m: Model; memoryMonitor?: PerformanceOrbMemory }) {
  const headingId = useId();
  const agentLabel = useAgentLabel();
  const { sample, memory } = m;
  const session = sample?.session;
  const guard = memory.guard;
  const guardMax = guard ? Math.max(guard.bytes, guard.hardBytes) * 1.1 : 1;
  const rawText = `${formatSessionBytes(memory.rawBytes)} / ${memory.limitKind === "unlimited" ? "Unlimited" : formatSessionBytes(memory.limitBytes)}`
    + (memory.rawPercentOfLimit == null ? "" : ` (${Math.round(memory.rawPercentOfLimit)}%)`);
  const composition = memory.composition;
  const compositionTotal = composition?.reduce((sum, part) => sum + part.bytes, 0) ?? 0;
  const partLabel = (part: { label: string; derived: boolean }) => part.derived ? `${part.label} (derived)` : part.label;
  return (
    <article className="aui-perf-card" aria-labelledby={headingId} data-slot="aui_backend_memory">
      <div className="aui-perf-card-head">
        <TileIcon tone="mem"><MemoryIcon /></TileIcon>
        <h3 id={headingId}>Memory</h3>
      </div>

      <div className="aui-perf-block">
        <div className="aui-perf-sub-head">Plugin guard
          <InfoTip label="About plugin guard" text="Guard follows the plugin process PSS/RSS, not whole-session health. It compares PSS when the host reports it, otherwise RSS." />
          <StatusChip status={m.memStatus} small label={m.guardText} slot="aui_process_guard"
            state={memoryMonitor?.state ?? "waiting"} />
        </div>
        {guard && (
          <ThresholdBar slot="aui_guard_bar" value={guard.bytes} max={guardMax} status={m.memStatus}
            label={`Plugin ${guard.source} ${formatBytes(guard.bytes)}; soft limit ${formatBytes(guard.softBytes)}; hard limit ${formatBytes(guard.hardBytes)}`}
            markers={[{ value: guard.softBytes, label: `soft ${formatGiBTick(guard.softBytes)}` },
              { value: guard.hardBytes, label: `hard ${formatGiBTick(guard.hardBytes)}` }]}
            ticks={[0, ...[1, 2, 3, 4, 5, 6, 7, 8].map((g) => g * GIB).filter((b) => b <= guardMax)]}
            tickFmt={formatGiBTick} />
        )}
        <dl className="aui-perf-kv">
          <Kv label="RSS" value={formatBytes(sample?.rssBytes)} slot="aui_guard_rss" na={!sample?.rssBytes} />
          <Kv label="PSS" value={formatBytes(sample?.pssBytes)} slot="aui_guard_pss" na={!sample?.pssBytes}
            info={sample && !sample.pssBytes ? <InfoTip label="About PSS" text="PSS is unavailable for this sample (no smaps_rollup read). The guard falls back to RSS." /> : undefined} />
          {sample && <Kv label="Limits" slot="aui_memory_thresholds" value={<>
            <span className="aui-perf-muted">PSS</span> {formatBytes(sample.softPssBytes)} / {formatBytes(sample.hardPssBytes)} · <span className="aui-perf-muted">RSS</span> {formatBytes(sample.softRssBytes)} / {formatBytes(sample.hardRssBytes)}
          </>} />}
          <Kv label="Process tree" slot="aui_process_tree" na={!sample?.treeRssBytes}
            info={<InfoTip label="About process tree" text={`Addin R process plus the ${agentLabel} CLI it spawned. Shared pages are counted once per process, so this is an upper bound.`} />}
            value={`${formatBytes(sample?.treeRssBytes)}${typeof sample?.treeProcessCount === "number" && sample.treeProcessCount > 0 ? ` · ${sample.treeProcessCount} procs` : ""}`} />
        </dl>
      </div>

      <div className="aui-perf-block" data-slot="aui_session_memory">
        <div className="aui-perf-sub-head">Session memory (cgroup)
          <InfoTip label="About session memory" text="Working set is an estimate: raw total − inactive file pages. It is not process RSS, not guaranteed reclaimable memory and not an exact allocatable budget." />
        </div>
        <div className="aui-perf-hero">
          <span className="aui-perf-big" data-slot="aui_session_working_set" data-bytes={memory.workingSetBytes ?? undefined}>
            <span className="sr-only">Working set estimate </span>{formatSessionBytes(memory.workingSetBytes)}
          </span>
          <span className="aui-perf-of tabular-nums">working set estimate · <span data-slot="aui_session_raw_usage"
            data-bytes={memory.rawBytes ?? undefined} data-limit-bytes={memory.limitBytes ?? undefined}>raw total {rawText}</span></span>
        </div>
        {composition && memory.limitBytes != null && (
          <div className="aui-perf-thinbar" role="img" data-slot="aui_session_limit_bar"
            aria-label={`Raw total ${formatSessionBytes(memory.rawBytes)} of ${formatBytes(memory.limitBytes)} limit`}>
            {composition.map((part) => part.bytes > 0 && (
              <div key={part.key} data-kind={part.key} style={{ flex: `${part.bytes} 1 0` }}
                title={`${partLabel(part)} ${formatSessionBytes(part.bytes)} · ${formatShare(part.bytes / memory.limitBytes! * 100)} of limit`} />
            ))}
            <div data-kind="free" style={{ flex: `${memory.headroomBytes ?? 0} 1 0` }}
              title={`Free to limit (raw headroom) ${formatSessionBytes(memory.headroomBytes)}`} />
          </div>
        )}
        {composition ? <>
          <div className="aui-perf-faint">
            {memory.limitBytes != null ? `Above: share of the ${formatBytes(memory.limitBytes)} limit. ` : ""}
            Below: raw total {formatSessionBytes(memory.rawBytes)} split by kind.
          </div>
          <div className="aui-perf-segbar" role="img" data-slot="aui_session_composition"
            aria-label={`Raw total ${formatSessionBytes(memory.rawBytes)}: ${composition.map((p) => `${partLabel(p)} ${formatSessionBytes(p.bytes)}`).join(", ")}`}>
            {composition.map((part) => {
              const share = compositionTotal > 0 ? part.bytes / compositionTotal * 100 : 0;
              return part.bytes > 0 && (
                <div key={part.key} data-kind={part.key} style={{ flex: `${part.bytes} 1 0` }} tabIndex={0}
                  title={`${partLabel(part)} ${formatSessionBytes(part.bytes)} · ${formatShare(share)} of raw total${part.formula ? ` (${part.formula})` : ""}`}>
                  {share >= 12 ? formatShare(share) : ""}
                </div>
              );
            })}
          </div>
          <div className="aui-perf-legend">
            {composition.map((part) => (
              <span key={part.key} data-kind={part.key}><i />{partLabel(part)} <b>{formatSessionBytes(part.bytes)}</b></span>
            ))}
          </div>
        </> : (
          <div className="aui-perf-faint" data-slot="aui_session_composition_unavailable">
            Split by kind Unavailable{session ? " (counters missing or inconsistent in this sample)" : ""}.
          </div>
        )}
        <dl className="aui-perf-kv">
          <Kv label="Anon" value={formatSessionBytes(session?.anonBytes)} slot="aui_session_anon" data={{ "data-bytes": session?.anonBytes ?? undefined }} />
          <Kv label="File pages" value={formatSessionBytes(session?.fileBytes)} slot="aui_session_file" data={{ "data-bytes": session?.fileBytes ?? undefined }} />
          <Kv label="Inactive file" value={formatSessionBytes(session?.inactiveFileBytes)} slot="aui_session_inactive_file" data={{ "data-bytes": session?.inactiveFileBytes ?? undefined }} />
          <Kv label="Shmem" value={formatSessionBytes(session?.shmemBytes)} slot="aui_session_shmem" data={{ "data-bytes": session?.shmemBytes ?? undefined }}
            info={<InfoTip label="About shmem" text="File pages include shmem, so not all file pages are reclaimable at once." />} />
          <Kv label="Dirty · writeback" slot="aui_session_dirty"
            data={{ "data-dirty-bytes": session?.dirtyFileBytes ?? undefined, "data-writeback-bytes": session?.writebackFileBytes ?? undefined }}
            value={`${formatSessionBytes(session?.dirtyFileBytes)} · ${formatSessionBytes(session?.writebackFileBytes)}`} />
          <Kv label="Raw headroom" slot="aui_session_headroom"
            info={<InfoTip label="About raw headroom" text="Raw headroom (before reclaim) is not an allocation budget: limit − raw total, and raw total includes cache." />}
            value={memory.limitKind === "unlimited" ? "Unlimited" : formatSessionBytes(memory.headroomBytes)} />
        </dl>
        <div className="aui-perf-chips">
          <Counter label="Limit hits" slot="aui_session_limit_events" total={session?.limitEvents}
            delta={session?.limitEventsDelta} intervalMs={session?.intervalMs} />
          <Counter label="OOM events" slot="aui_session_oom_events" total={session?.oomEvents}
            delta={session?.oomEventsDelta} intervalMs={session?.intervalMs} />
          <Counter label="OOM kills" slot="aui_session_oom_kills" total={session?.oomKillEvents}
            delta={session?.oomKillEventsDelta} intervalMs={session?.intervalMs} />
          <span className="aui-perf-pill" data-slot="aui_session_stalls" data-some={session?.psiSomeAvg10 ?? undefined}
            data-full={session?.psiFullAvg10 ?? undefined}
            title="Memory PSI avg10: 10-second moving averages of memory-stalled time. Some: at least one task; full: all non-idle tasks.">
            PSI some <b>{formatPercent(session?.psiSomeAvg10)}</b> full <b>{formatPercent(session?.psiFullAvg10)}</b>
          </span>
          {session?.intervalMs != null && <span className="aui-perf-over">over {formatInterval(session.intervalMs)}</span>}
        </div>
        {composition && (
          <details className="aui-perf-table-view" data-slot="aui_session_table">
            <summary>Table view</summary>
            <div className="aui-perf-tv-wrap"><table>
              <thead><tr><th>Kind</th><th className="r">Size</th><th className="r">Share of raw</th><th className="r">Share of limit</th></tr></thead>
              <tbody>
                {composition.map((part) => (
                  <tr key={part.key} data-kind={part.key}>
                    <td>{partLabel(part)}{part.formula ? <span className="aui-perf-faint"> = {part.formula}</span> : null}</td>
                    <td className="r">{formatSessionBytes(part.bytes)}</td>
                    <td className="r">{formatShare(compositionTotal > 0 ? part.bytes / compositionTotal * 100 : null)}</td>
                    <td className="r">{memory.limitBytes != null ? formatShare(part.bytes / memory.limitBytes * 100) : "–"}</td>
                  </tr>
                ))}
                {memory.limitBytes != null && (
                  <tr data-kind="free"><td>Free to limit</td><td className="r">{formatSessionBytes(memory.headroomBytes)}</td>
                    <td className="r">–</td><td className="r">{formatShare((memory.headroomBytes ?? 0) / memory.limitBytes * 100)}</td></tr>
                )}
              </tbody>
            </table></div>
          </details>
        )}
      </div>
    </article>
  );
}

function CpuCard({ m }: { m: Model }) {
  const headingId = useId();
  const cpuSample = m.sample?.cpu;
  const { cores, intervalMs, coreLimit, limitKind } = m.cpu;
  const lag = cpuSample?.loopLagMs ?? null;
  const lagMax = cpuSample?.loopLagMaxMs ?? null;
  return (
    <article className="aui-perf-card" aria-labelledby={headingId} data-slot="aui_backend_cpu">
      <div className="aui-perf-card-head">
        <TileIcon tone="cpu"><CpuIcon /></TileIcon>
        <h3 id={headingId}>Backend CPU</h3>
        <StatusChip status={m.cpuState} small slot="aui_cpu_admission" state={m.admission}
          label={`Background work ${ADMISSION_LABEL[m.admission]}`} />
      </div>
      <div className="aui-perf-block">
        <div className="aui-perf-sub-head">CPU used
          <span className="aui-perf-aside tabular-nums" data-slot="aui_cpu_usage" data-cores={cores ?? undefined}
            data-limit-kind={limitKind} data-core-limit={coreLimit ?? undefined}>
            {cores == null || intervalMs == null ? "Unavailable" : `${formatCores(cores)} cores over ${formatInterval(intervalMs)}`}
            {coreLimit != null ? ` · limit ${formatCores(coreLimit)} cores` : limitKind === "unlimited" ? " · no CPU quota" : ""}
          </span>
        </div>
        {cores != null && coreLimit != null && (
          <ThresholdBar slot="aui_cpu_cores_bar" value={cores} max={coreLimit} markers={[]}
            label={`${formatCores(cores)} cores used of ${formatCores(coreLimit)} cores`}
            ticks={Array.from({ length: Math.min(9, Math.floor(coreLimit) + 1) }, (_, i) => i * Math.max(1, Math.ceil(coreLimit / 8)))
              .filter((t) => t <= coreLimit)}
            tickFmt={(t) => `${t}${t === Math.floor(coreLimit) ? " cores" : ""}`} />
        )}
        <div className="aui-perf-chips">
          <span className="aui-perf-pill" data-slot="aui_cpu_throttled" data-delta={cpuSample?.nrThrottledDelta ?? undefined}
            title="cgroup CPU quota throttling between two background samples.">
            Throttled {cpuSample?.nrThrottledDelta != null && intervalMs != null
              ? <><b>+{cpuSample.nrThrottledDelta}</b> periods <b>+{Math.round((cpuSample.throttledUsecDelta ?? 0) / 1000)} ms</b></>
              : <b>Unavailable</b>}
          </span>
          <span className="aui-perf-pill" data-slot="aui_cpu_stalls" data-some={cpuSample?.psiSomeAvg10 ?? undefined}
            data-full={cpuSample?.psiFullAvg10 ?? undefined} title="CPU PSI avg10: 10-second moving averages of time tasks waited for CPU.">
            CPU PSI some <b>{formatPercent(cpuSample?.psiSomeAvg10)}</b> full <b>{formatPercent(cpuSample?.psiFullAvg10)}</b>
          </span>
          <InfoTip label="About background work" text="High CPU PSI or R event-loop lag pauses background work (warmup and similar). Chat turns never wait on CPU." />
        </div>
      </div>
      <div className="aui-perf-block">
        <div className="aui-perf-sub-head">R event-loop lag
          <InfoTip label="About event-loop lag" text="How late the guard's own timer fired: how long the R session was too busy to run scheduled work. Resolution equals the guard interval. The chart has one point per backend sample received (on open and Refresh)." />
          <span className="aui-perf-aside tabular-nums" data-slot="aui_loop_lag" data-ms={lag ?? undefined} data-max-ms={lagMax ?? undefined}>
            {lag == null ? "Unavailable" : `now ${formatSeconds(lag)}${lagMax == null ? "" : ` · max ${formatSeconds(lagMax)} / 60 s`}`}
          </span>
        </div>
        <LineChart slot="aui_loop_lag_chart" points={m.lagSeries} name="Event-loop lag" markMax
          fmt={(v) => `${v.toFixed(2)} s`} collecting={m.lagSeries.length ? "One sample so far. Refresh adds a point." : "No lag samples yet."} />
      </div>
    </article>
  );
}

function BrowserCard({ m, state }: { m: Model; state: PerformanceOrbSnapshot }) {
  const headingId = useId();
  return (
    <article className="aui-perf-card" aria-labelledby={headingId} data-slot="aui_browser_performance">
      <div className="aui-perf-card-head">
        <TileIcon tone="web"><BrowserIcon /></TileIcon>
        <h3 id={headingId}>Browser UI</h3>
        <StatusChip status={m.ui} small label={UI_WORD[m.ui]} slot="aui_ui_status" />
      </div>
      <div className="aui-perf-block">
        <div className="aui-perf-sub-head">Frame time p95
          <InfoTip label="About frame time" text={`p95 of the latest 600 frame intervals, one point per second while this view is open. A frame over 50 ms counts as jank.`} />
          <span className="aui-perf-aside tabular-nums" data-slot="aui_frame_p95" data-ms={state.p95IntervalMs ?? undefined}>
            {state.p95IntervalMs == null ? "Waiting" : formatMs(state.p95IntervalMs)} · budget {formatMs(FRAME_BUDGET_MS)}
          </span>
        </div>
        <LineChart slot="aui_frame_chart" points={m.frameSeries} name="Frame p95" fmt={(v) => `${Math.round(v)} ms`}
          reference={{ value: FRAME_BUDGET_MS, label: `60 fps budget ${formatMs(FRAME_BUDGET_MS)}` }}
          collecting="Collecting frame samples (one per second)." />
        <div className="aui-perf-chips">
          <span className="aui-perf-pill" data-slot="aui_jank" data-count={state.jankCount}>Jank <b>{state.jankCount}</b></span>
          <span className="aui-perf-pill">Long tasks <b data-slot="aui_long_tasks" data-state={state.longTaskState}
            data-count={state.longTaskState === "supported" ? state.longTaskCount : undefined}>
            {state.longTaskState === "supported" ? state.longTaskCount : titleState(state.longTaskState)}</b></span>
          <span className="aui-perf-pill" data-slot="aui_page_heap">Page JS heap <b>{state.heapState === "supported" ? formatBytes(state.pageJsHeapBytes) : titleState(state.heapState)}</b></span>
        </div>
      </div>
    </article>
  );
}

export function PerformanceDrawerBody({ state, memoryMonitor, activity, model: given }: {
  state: PerformanceOrbSnapshot; memoryMonitor?: PerformanceOrbMemory; activity: string; model?: Model;
}) {
  const m = given ?? buildModel(state, memoryMonitor, activity);
  const { memory, cpu } = m;
  return (
    <div className="aui-perf-drawer-body">
      <div className="aui-perf-overview" data-slot="aui_performance_overview">
        <div className="aui-perf-ov"><span className="k">Working set</span>
          <span className="v">{formatSessionBytes(memory.workingSetBytes)}</span>
          <span className="d tabular-nums">{memory.workingSetPercentOfLimit != null && memory.limitBytes != null
            ? `${Math.round(memory.workingSetPercentOfLimit)}% of ${formatBytes(memory.limitBytes)}` : "estimate"}</span></div>
        <div className="aui-perf-ov"><span className="k">Plugin {memory.guard?.source ?? "RSS"}</span>
          <span className="v">{formatBytes(memory.guard?.bytes)}</span>
          <span className="d tabular-nums">{memory.guard ? `soft ${formatBytes(memory.guard.softBytes)}` : STATUS_WORD[m.memStatus]}</span></div>
        <div className="aui-perf-ov"><span className="k">CPU used</span>
          <span className="v">{cpu.cores == null ? "Unavailable" : `${formatCores(cpu.cores)} cores`}</span>
          <span className="d tabular-nums">{cpu.intervalMs == null ? "–" : `over ${formatInterval(cpu.intervalMs)}`}</span></div>
        <div className="aui-perf-ov"><span className="k">Frame p95</span>
          <span className="v">{state.p95IntervalMs == null ? "Waiting" : formatMs(state.p95IntervalMs)}</span>
          <span className="d tabular-nums">jank {state.jankCount}</span></div>
      </div>
      <MemoryCard m={m} memoryMonitor={memoryMonitor} />
      <CpuCard m={m} />
      <BrowserCard m={m} state={state} />
      <p className="aui-perf-faint">Privacy-filtered metrics only. No prompts, paths, IDs, or error text.</p>
    </div>
  );
}

export function PerformanceDrawer({ state, memoryMonitor, activity }: {
  state: PerformanceOrbSnapshot; memoryMonitor?: PerformanceOrbMemory; activity: string;
}) {
  const m = buildModel(state, memoryMonitor, activity);
  const sample = m.sample;
  return (
    <div className="aui-perf" data-slot="aui_performance_drawer" data-status={m.overall}>
      <div className="aui-perf-toolbar">
        <StatusChip status={m.overall} slot="aui_performance_status" />
        <span className="aui-perf-muted" data-slot="aui_performance_activity">Chat {activity}</span>
        {m.overall === "warning" || m.overall === "critical"
          ? <span className="aui-perf-why" data-slot="aui_performance_reason">{m.reason}</span> : null}
        <Sampled timestamp={sample?.sampledAt} className="aui-perf-sampled" />
        <InfoTip label="About sample times" text="Refresh reads the latest background sample; it does not take a new one.">
          <SnapshotTime label="Refreshed" timestamp={memoryMonitor?.receivedAt} slot="aui_memory_refresh_time" age={false} />
          <SnapshotTime label="Process sampled" timestamp={sample?.sampledAt} slot="aui_memory_sample_time" />
          <SnapshotTime label="Tree sampled" timestamp={sample?.treeSampledAt} slot="aui_memory_tree_time" />
          <SnapshotTime label="Session sampled" timestamp={sample?.cgroupSampledAt} slot="aui_memory_cgroup_time" />
        </InfoTip>
        <button type="button" aria-label="Refresh backend memory" className="aui-perf-btn"
          onClick={() => memoryMonitor?.refresh?.()} disabled={!memoryMonitor?.refresh || memoryMonitor.refreshing}>
          <RefreshIcon />{memoryMonitor?.refreshing ? "Refreshing…" : "Refresh"}
        </button>
      </div>
      <PerformanceDrawerBody state={state} memoryMonitor={memoryMonitor} activity={activity} model={m} />
    </div>
  );
}
