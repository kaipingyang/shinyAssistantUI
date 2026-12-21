"use client";

// Plan 199 (OPT-038 step 5) → 0.5.8.9021 (approved prototype
// .claude/artifacts/context-prototype.html): one entry for context usage, the ring in
// the composer. Click opens a quick popover (A); "Open in panel →" opens the
// inspector's Context tab (B). States (C) come from contextLevel(): used ÷ auto-compact
// threshold (or the window), Normal < 80 %, Warning 80–95 %, Critical ≥ 95 %.
import { PopoverHeader } from "./popover-header";
import { useEffect, useLayoutEffect, useRef, useState, type FC, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { useShinyConfig, type ShinyActionItem } from "../../shiny-config-context";
import { useInspector } from "../../inspector";
import {
  cacheSplit, categoryTone, contextEntryLabel, contextLevel, formatTokens, isReserveCategory, windowSegments,
  type ContextLevel, type ContextStatus, type ContextView, type ContextViewApi, type UsagePoint,
} from "../../context-view";
import { formatAge, type PerfStatus } from "../../performance-model";
import { InfoTip, RefreshIcon, Sparkline, StatusChip, StatusIcon, useWidth } from "../../performance-charts";

export { formatTokens };

type Usage = NonNullable<ReturnType<typeof useShinyConfig>["usage"]>;
const STATUS_WORD: Record<ContextStatus, string> = { normal: "Normal", warning: "Warning", critical: "Critical", unknown: "Waiting" };
const perfStatus = (status: ContextStatus): PerfStatus => status;
const pct = (value: number, of?: number) => of ? Math.round((value / of) * 100) : 0;
const formatCost = (value?: number) => value === undefined ? "—" : `$${value.toFixed(4)}`;
const formatDuration = (ms?: number) => ms === undefined ? "—" : `${(ms / 1000).toFixed(1)} s`;

export const CompactIcon = () => (
  <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M8 1.5v4.5M5.6 3.8L8 6l2.4-2.2M8 14.5V10M5.6 12.2L8 10l2.4 2.2M2.5 8h11" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" /></svg>
);

/** Ring: track, used arc (share of the window), auto-compact tick. */
export const ContextRing: FC<{ level?: ContextLevel; size?: number; thick?: boolean; label?: string }> = ({ level, size = 16, thick = false, label }) => {
  const r = 14; const circumference = 2 * Math.PI * r; const stroke = thick ? 4.5 : 4;
  const known = level && level.used !== undefined && level.window;
  const share = known ? Math.min(1, Math.max(0, level!.used! / level!.window!)) : 0;
  const tick = known && level!.threshold ? level!.threshold / level!.window! : undefined;
  const angle = tick !== undefined ? tick * 2 * Math.PI - Math.PI / 2 : 0;
  const inner = r - stroke / 2 - 1.5; const outer = r + stroke / 2 + 1.5;
  return (
    <svg width={size} height={size} viewBox="0 0 36 36" aria-hidden="true" className="shrink-0" data-slot="aui_context_ring">
      <circle cx={18} cy={18} r={r} fill="none" strokeWidth={stroke} className="aui-ctx-ring-track" data-empty={known ? undefined : "true"} />
      {known && share > 0 && (
        <circle cx={18} cy={18} r={r} fill="none" strokeWidth={stroke} strokeLinecap="round" className="aui-ctx-ring-used"
          data-status={level!.status} strokeDasharray={`${share * circumference} ${circumference}`} transform="rotate(-90 18 18)" />
      )}
      {tick !== undefined && (
        <line x1={18 + inner * Math.cos(angle)} y1={18 + inner * Math.sin(angle)} x2={18 + outer * Math.cos(angle)}
          y2={18 + outer * Math.sin(angle)} strokeWidth={1.6} strokeLinecap="round" className="aui-ctx-ring-tick" />
      )}
      {label && <text x={18} y={21.5} textAnchor="middle" className="aui-ctx-ring-label">{label}</text>}
    </svg>
  );
};

const Derived = () => <span className="aui-ctx-tag" data-slot="aui_context_derived">derived</span>;

function UpdatedAt({ at, className }: { at?: number | null; className?: string }) {
  return <span className={className ?? "aui-perf-sampled"} data-slot="aui_context_updated">
    {at ? `updated ${formatAge(at)}` : "not read yet"}
  </span>;
}

function useCompactAction(): { item: ShinyActionItem; run: () => void; busy: boolean } | undefined {
  const { actionItems, onInvokeAction, blockingAction } = useShinyConfig();
  const item = actionItems?.find((candidate) => candidate.id === "compact");
  if (!item) return undefined;
  return { item, run: () => onInvokeAction(item), busy: Boolean(blockingAction) };
}

const EmptyText: FC<{ api: ContextViewApi }> = ({ api }) => (
  <p className="!mb-0 text-xs text-muted-foreground" data-slot="aui_context_empty">
    {api.state.loading ? "Reading context usage…"
      : api.state.error ? api.state.error
        : api.state.updatedAt ? "Start a conversation to see context usage."
          : "Context usage appears after the first reply."}
  </p>
);

const WHY: Record<ContextStatus, string> = {
  normal: "Messages grow with each turn.",
  warning: "Compacting now keeps the summary under your control.",
  critical: "Auto-compact runs on the next turn.",
  unknown: "Context usage appears after the first reply.",
};

/** (A) Quick popover body (header and footer included). */
export const ContextQuickPanel: FC<{
  api: ContextViewApi; level: ContextLevel; usage?: Usage; compact?: ReturnType<typeof useCompactAction>;
  onOpenPanel?: () => void; onCompact?: () => void;
}> = ({ api, level, usage, compact, onOpenPanel, onCompact }) => {
  const view = api.state.view;
  const top = view ? view.categories.filter((c) => !isReserveCategory(c) && c.tokens > 0)
    .sort((a, b) => b.tokens - a.tokens).slice(0, 3) : [];
  const max = top[0]?.tokens ?? 1;
  const flagged = level.status === "warning" || level.status === "critical";
  const updated = level.source === "usage" ? usage?.receivedAt : api.state.updatedAt;
  return (
    <>
      <PopoverHeader title={<span className="flex w-full items-center gap-2">
        <span className="aui-perf-title">Context</span>
        {level.status !== "unknown" && <StatusChip status={perfStatus(level.status)} slot="aui_context_state_chip" />}
        <UpdatedAt at={updated} />
      </span>} chipSlot="aui_context_open_panel_header" className="aui-perf-pop-head" />
      <div data-slot="aui_popover_body" className="aui-perf-pop-scroll">
        <div className="aui-ctx-hero" data-slot="aui_context_summary">
          <ContextRing level={level} size={56} thick />
          <div className="grid min-w-0 gap-[3px]">
            {level.used !== undefined ? (
              <div className="big">{formatTokens(level.used)} <small>/ {formatTokens(level.window)} tokens{level.percent !== undefined ? ` · ${level.percent}%` : ""}</small></div>
            ) : <div className="big"><small>No reading yet</small></div>}
            {level.limit !== undefined && level.used !== undefined && (
              <div className="aui-ctx-line" data-slot="aui_context_to_go">
                {level.threshold !== undefined ? `Auto-compact at ${formatTokens(level.threshold)}` : "Window"} · <b className="tabular-nums">{formatTokens(level.left)} to go</b> <Derived />
              </div>
            )}
            {view?.model && <div className="aui-ctx-line aui-perf-faint">{view.model}</div>}
          </div>
        </div>
        <div className="aui-ctx-sec" data-slot="aui_context_top">
          <h4>Largest categories</h4>
          {top.length ? top.map((c) => (
            <div key={c.name} className="aui-ctx-toprow" data-ctx-tone={categoryTone(c.name)} title={`${c.name}: ${formatTokens(c.tokens)} · ${pct(c.tokens, view?.maxTokens)}% of window`}>
              <span className="aui-ctx-sw" /><span className="nm">{c.name}</span>
              <span className="aui-ctx-minibar"><i style={{ width: `${(c.tokens / max) * 100}%` }} /></span>
              <span className="tk">{formatTokens(c.tokens)}</span>
            </div>
          )) : <EmptyText api={api} />}
        </div>
        {(usage?.costUsd !== undefined || usage?.turns !== undefined) && (
          <div className="aui-ctx-sec">
            <div className="aui-ctx-costline"><span className="aui-perf-muted">Cost</span>
              <span><b>{formatCost(usage?.costUsd)}</b> <span className="aui-perf-muted">· {usage?.turns ?? "—"} turns · {formatDuration(usage?.durationMs)}</span></span>
            </div>
          </div>
        )}
      </div>
      <div className="aui-perf-pop-foot" data-slot="aui_context_foot">
        <span className="aui-perf-why">{WHY[level.status]}</span>
        <span className="aui-ctx-acts">
          {flagged && compact && (
            <button type="button" data-slot="aui_context_compact" disabled={compact.busy} onClick={onCompact}
              className={`aui-perf-btn${level.status === "critical" ? " aui-ctx-btn-primary" : ""}`}>
              <CompactIcon />Compact
            </button>
          )}
          {onOpenPanel && (
            <button type="button" data-slot="aui_context_open_panel" onClick={onOpenPanel}
              className="aui-open-panel-chip shrink-0 rounded-full px-2 py-0.5 text-xs font-medium">Open in panel →</button>
          )}
        </span>
      </div>
    </>
  );
};

/** The composer entry: ring + label (percent, or "Nk left" with an icon in Warning / Critical). */
export const ContextEntry: FC<{
  api: ContextViewApi; usage?: Usage; onOpenPanel?: () => void;
}> = ({ api, usage, onOpenPanel }) => {
  const [open, setOpen] = useState(false);
  const rootRef = useRef<HTMLSpanElement>(null);
  const panelRef = useRef<HTMLDivElement>(null);
  const [host, setHost] = useState<HTMLElement | null>(null);
  const compact = useCompactAction();
  useLayoutEffect(() => {
    setHost((rootRef.current?.closest(".aui-composer-root") as HTMLElement | null) ?? null);
  }, []);
  useEffect(() => {
    if (!open) return undefined;
    const onKey = (event: KeyboardEvent) => { if (event.key === "Escape") setOpen(false); };
    const onPointer = (event: PointerEvent) => {
      const target = event.target as Node;
      if (rootRef.current?.contains(target) || panelRef.current?.contains(target)) return;
      setOpen(false);
    };
    document.addEventListener("keydown", onKey);
    document.addEventListener("pointerdown", onPointer);
    return () => {
      document.removeEventListener("keydown", onKey);
      document.removeEventListener("pointerdown", onPointer);
    };
  }, [open]);
  const level = contextLevel(api.state.view, api.state.updatedAt, usage);
  const flagged = level.status === "warning" || level.status === "critical";
  const label = contextEntryLabel(level);
  const aria = flagged
    ? `Context ${STATUS_WORD[level.status]}: ${formatTokens(level.left)} tokens before ${level.threshold !== undefined ? "auto-compact" : "the window limit"}`
    : level.percent !== undefined ? `Context usage ${level.percent}%` : "Context usage";
  const title = level.used !== undefined
    ? `${formatTokens(level.used)} / ${formatTokens(level.window)} tokens${level.threshold !== undefined ? ` · Auto-compact at ${formatTokens(level.threshold)}` : ""} · click for details`
    : "Context usage";
  const panel = (
    <div ref={panelRef} role="dialog" aria-label="Context usage" data-slot="aui_context_panel"
      data-flag={flagged ? level.status : undefined} data-status={level.status}
      className="aui-perf aui-ctx-pop absolute bottom-full left-0 z-30 mb-2 flex max-h-[60vh] flex-col overflow-hidden rounded-xl border border-border bg-background shadow-lg">
      <ContextQuickPanel api={api} level={level} usage={usage} compact={compact}
        onOpenPanel={onOpenPanel ? () => { setOpen(false); onOpenPanel(); } : undefined}
        onCompact={compact ? () => { setOpen(false); compact.run(); } : undefined} />
    </div>
  );
  return (
    <span ref={rootRef} data-slot="aui_context_root" className="inline-flex shrink-0">
      <button type="button" data-slot="context-display-trigger" data-context-entry="true"
        data-status={level.status} data-percent={level.percent ?? ""} data-source={level.source}
        aria-expanded={open} aria-haspopup="dialog" aria-label={aria} title={title}
        onClick={() => {
          const next = !open;
          setOpen(next);
          if (next) api.refresh();
        }}
        className="aui-ctx-entry">
        <ContextRing level={level} />
        {flagged && <span className="aui-ctx-st" aria-hidden="true"><StatusIcon status={perfStatus(level.status)} /></span>}
        <span data-slot="aui_context_entry_label">{label}</span>
      </button>
      {open && (host ? createPortal(panel, host) : panel)}
    </span>
  );
};

/** Composer wrapper: reads config, refreshes once per thread when the first usage arrives. */
export const ShinyContextEntry: FC = () => {
  const { contextView, usage, currentThreadId, blockingAction } = useShinyConfig();
  const inspector = useInspector();
  const requested = useRef(new Set<string>());
  const thread = currentThreadId ?? "";
  const needsView = Boolean(contextView && !contextView.state.view && !contextView.state.loading &&
    !contextView.state.error && usage?.contextTokens !== undefined && !requested.current.has(thread));
  const refreshRef = useRef(contextView?.refresh);
  refreshRef.current = contextView?.refresh;
  useEffect(() => {
    if (!needsView) return;
    requested.current.add(thread);
    refreshRef.current?.();
  }, [needsView, thread]);
  // A finished /compact changes the context without a new usage event: read it again.
  const compacting = blockingAction?.kind === "compact";
  const wasCompacting = useRef(compacting);
  useEffect(() => {
    if (wasCompacting.current && !compacting) refreshRef.current?.();
    wasCompacting.current = compacting;
  }, [compacting]);
  if (!contextView) return null;
  return <ContextEntry api={contextView} usage={usage}
    onOpenPanel={inspector ? () => inspector.openTab("context") : undefined} />;
};

// ---------------------------------------------------------------------------
// (B) Drawer · Context tab
// ---------------------------------------------------------------------------
const WindowBar: FC<{ view: ContextView; level: ContextLevel }> = ({ view, level }) => {
  const [ref, W] = useWidth(500);
  const window = view.maxTokens;
  if (!window) return null;
  const { segments, used } = windowSegments(view, level);
  const H = 62; const top = 18; const bh = 22;
  const x = (t: number) => 1 + (Math.min(t, window) / window) * (W - 2);
  let at = 0;
  const xu = x(used);
  const xt = level.threshold !== undefined ? x(level.threshold) : undefined;
  const thresholdLow = xt !== undefined && xt - xu < 150;
  const ticks = [0, 0.25, 0.5, 0.75, 1].map((f) => Math.round(window * f));
  const summary = `Context window ${formatTokens(window)} tokens: used ${formatTokens(used)}${segments.filter((s) => s.reserve).map((s) => `, ${s.name.toLowerCase()} ${formatTokens(s.tokens)}`).join("")}${level.threshold !== undefined ? `; auto-compact at ${formatTokens(level.threshold)}` : ""}`;
  return (
    <div ref={ref} className="aui-perf-chart-wrap" data-slot="aui_context_bar" data-segments={segments.length}>
      <svg className="aui-perf-chart" width="100%" height={H} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={summary}>
        <defs>
          <pattern id="aui-ctx-hatch" width={5} height={5} patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
            <rect width={5} height={5} className="aui-ctx-hatch-bg" />
            <line x1={0} y1={0} x2={0} y2={5} strokeWidth={2} className="aui-ctx-hatch-line" />
          </pattern>
        </defs>
        {segments.map((segment) => {
          const x0 = x(at); const x1 = x(at + segment.tokens); at += segment.tokens;
          const width = Math.max(1, x1 - x0 - 2);
          return (
            <rect key={segment.name} x={x0} y={top} width={width} height={bh} rx={3} tabIndex={0}
              data-name={segment.name} data-ctx-tone={segment.tone}
              className={segment.tone === "free" ? "aui-ctx-win-free" : segment.tone === "buffer" ? "aui-ctx-win-buffer" : "aui-ctx-win-cat"}
              fill={segment.tone === "buffer" ? "url(#aui-ctx-hatch)" : undefined}>
              <title>{`${segment.name}: ${formatTokens(segment.tokens)} · ${pct(segment.tokens, window)}% of window`}</title>
            </rect>
          );
        })}
        <text x={Math.min(xu, W - 60)} y={11} textAnchor={xu < 40 ? "start" : "middle"} className="aui-ctx-win-used">Used {formatTokens(used)}</text>
        <line x1={xu - 1} x2={xu - 1} y1={14} y2={top} strokeWidth={1} className="aui-ctx-win-mark" />
        {xt !== undefined && <>
          <line x1={xt - 1} x2={xt - 1} y1={top - 4} y2={top + bh + 4} strokeWidth={1.5} strokeDasharray="3 2" className="aui-perf-ref" data-slot="aui_context_threshold" />
          {!thresholdLow && <text x={xt - 4} y={11} textAnchor="end">Auto-compact {formatTokens(level.threshold)}</text>}
        </>}
        {ticks.map((tick, index) => (
          <text key={index} x={x(tick)} y={H - 4} textAnchor={index === 0 ? "start" : index === ticks.length - 1 ? "end" : "middle"}>{formatTokens(tick)}</text>
        ))}
      </svg>
      <div className="aui-perf-legend">
        {segments.map((segment) => (
          <span key={segment.name} data-ctx-tone={segment.tone}><i className="aui-ctx-sw" data-ctx-tone={segment.tone} />
            {segment.tone === "buffer" ? "Auto-compact buffer" : segment.tone === "free" ? "Free" : segment.name} <b>{formatTokens(segment.tokens)}</b></span>
        ))}
        {thresholdLow && level.threshold !== undefined && <span>Auto-compact at <b>{formatTokens(level.threshold)}</b></span>}
      </div>
    </div>
  );
};

const CategoryTable: FC<{ view: ContextView; level: ContextLevel }> = ({ view, level }) => {
  const window = view.maxTokens;
  const { segments, used } = windowSegments(view, level);
  const share = (tokens: number) => window ? ((tokens / window) * 100).toFixed(1) : "—";
  return (
    <div className="aui-perf-tv-wrap">
      <table className="aui-ctx-table" data-slot="aui_context_categories">
        <thead><tr><th>Category</th><th className="r">Tokens</th><th className="r">%</th><th className="bar">Share of window</th></tr></thead>
        <tbody>
          {segments.map((segment) => (
            <tr key={segment.name} data-slot="aui_context_category" data-name={segment.name} data-reserve={segment.reserve ? "true" : undefined}
              data-ctx-tone={segment.tone}>
              <td><span className="aui-ctx-sw" data-ctx-tone={segment.tone} />{segment.name}</td>
              <td className="r">{formatTokens(segment.tokens)}</td>
              <td className="r">{share(segment.tokens)}</td>
              <td className="bar">{!segment.reserve && window ? <span className="aui-ctx-minibar"><i style={{ width: `${Math.min(100, (segment.tokens / window) * 100)}%` }} /></span> : null}</td>
            </tr>
          ))}
          <tr data-total="true"><td>Used</td><td className="r">{formatTokens(used)}</td><td className="r">{share(used)}</td><td className="bar" /></tr>
        </tbody>
      </table>
    </div>
  );
};

const FoldList: FC<{
  title: string; aside: ReactNode; rows: { name: string; tokens?: number; title?: string }[]; slot: string; rowSlot: string;
  defaultOpen?: boolean; total?: number; scroll?: boolean;
}> = ({ title, aside, rows, slot, rowSlot, defaultOpen = true, total, scroll = false }) => {
  if (!rows.length) return null;
  const max = Math.max(1, ...rows.map((row) => row.tokens ?? 0));
  return (
    <details className="aui-ctx-fold" open={defaultOpen} data-slot={slot}>
      <summary>{title} <span className="aui-perf-aside tabular-nums">{aside}</span></summary>
      <div className="aui-ctx-flist" data-scroll={scroll ? "true" : undefined}>
        {rows.map((row, index) => (
          <div key={`${row.name}-${index}`} className="aui-ctx-frow" data-slot={rowSlot}
            title={`${row.title ?? row.name}: ${formatTokens(row.tokens)}${total ? ` · ${pct(row.tokens ?? 0, total)}% of the group` : ""}`}>
            <span className="nm">{row.name}</span>
            <span className="aui-ctx-minibar" data-neutral="true"><i style={{ width: `${((row.tokens ?? 0) / max) * 100}%` }} /></span>
            <span className="tk">{formatTokens(row.tokens)}</span>
          </div>
        ))}
      </div>
    </details>
  );
};

const turnPoints = (history: readonly UsagePoint[], pick: (point: UsagePoint) => number | undefined) =>
  history.flatMap((point, index) => {
    const value = pick(point);
    return value === undefined ? [] : [{ t: index, v: value }];
  });

const TurnHistory: FC<{ history: readonly UsagePoint[]; status: ContextStatus }> = ({ history, status }) => {
  const context = turnPoints(history, (p) => p.contextTokens);
  const tokens = turnPoints(history, (p) => p.tokens);
  return (
    <article className="aui-perf-card" data-slot="aui_context_history" data-points={history.length}>
      <div className="aui-perf-card-head"><h3>Per turn</h3><span className="aui-perf-aside">{history.length} turn{history.length === 1 ? "" : "s"} on this page</span></div>
      {history.length < 2 ? (
        <p className="aui-perf-faint" data-slot="aui_context_history_collecting">Collecting: one point per reply while this page is open (up to 60).</p>
      ) : (
        <div className="aui-ctx-turns">
          <div><div className="k">Context used</div><div className="v">{formatTokens(context[context.length - 1]?.v)}</div></div>
          <Sparkline points={context} name="Context used per turn" fmt={(v) => formatTokens(v)} status={perfStatus(status)} />
          <div><div className="k">Tokens processed</div><div className="v">{formatTokens(tokens[tokens.length - 1]?.v)}</div></div>
          <Sparkline points={tokens} name="Tokens processed per turn" fmt={(v) => formatTokens(v)} status="normal" />
        </div>
      )}
    </article>
  );
};

const CostCard: FC<{ usage?: Usage }> = ({ usage }) => {
  const cache = cacheSplit(usage);
  return (
    <article className="aui-perf-card" data-slot="aui_context_cost">
      <div className="aui-perf-card-head"><h3>Cost and tokens</h3><span className="aui-perf-aside">last reply in this chat</span></div>
      {usage ? (
        <dl className="aui-perf-kv">
          <dt>Cost <InfoTip label="About cost" text="total_cost_usd from the last result message" /></dt><dd>{formatCost(usage.costUsd)}</dd>
          <dt>Turns</dt><dd>{usage.turns ?? "—"}</dd>
          <dt>Duration</dt><dd>{formatDuration(usage.durationMs)}</dd>
          <dt>Tokens processed <InfoTip label="About tokens processed" text="Input + cache read + cache write tokens of the last result. Output is not included." /></dt>
          <dd>{usage.tokens !== undefined ? usage.tokens.toLocaleString("en-US") : "—"}</dd>
        </dl>
      ) : <p className="aui-perf-faint">Cost appears after the first reply.</p>}
      {cache && (
        <div className="aui-perf-chips" data-slot="aui_context_cache" aria-label="Cache">
          {cache.read !== undefined && <span className="aui-perf-pill" data-slot="aui_context_cache_read">Cache read <b>{formatTokens(cache.read)}</b></span>}
          {cache.write !== undefined && <span className="aui-perf-pill" data-slot="aui_context_cache_write">Cache write <b>{formatTokens(cache.write)}</b></span>}
          {cache.input !== undefined && <span className="aui-perf-pill" data-slot="aui_context_cache_input">Uncached input <b>{formatTokens(cache.input)}</b></span>}
          {cache.hitPercent !== undefined && <span className="aui-perf-pill" data-slot="aui_context_cache_hit">Hit <b>{cache.hitPercent}%</b></span>}
          {cache.hitPercent !== undefined && <Derived />}
        </div>
      )}
    </article>
  );
};

/** The inspector's Context tab: refreshes when shown. */
export const ContextTabBody: FC<{
  api: ContextViewApi; usage?: Usage; history?: readonly UsagePoint[];
  compact?: ReturnType<typeof useCompactAction>;
}> = ({ api, usage, history = [], compact }) => {
  const { view, loading, error, updatedAt } = api.state;
  const level = contextLevel(view, updatedAt, usage);
  const messages = view?.categories.find((c) => /^messages/i.test(c.name));
  const mcpTokens = view?.mcpTools.reduce((sum, tool) => sum + (tool.tokens ?? 0), 0) ?? 0;
  const memoryTokens = view?.memoryFiles.reduce((sum, file) => sum + (file.tokens ?? 0), 0) ?? 0;
  const breakdownTotal = view?.breakdown.reduce((sum, row) => sum + row.tokens, 0) ?? 0;
  return (
    <div data-slot="aui_context_tab" data-status={level.status} className="aui-perf">
      <div className="aui-perf-toolbar">
        {level.status !== "unknown" && <StatusChip status={perfStatus(level.status)} slot="aui_context_tab_state" />}
        {view?.model && <span className="aui-ctx-model">{view.model}</span>}
        <UpdatedAt at={updatedAt} className="aui-perf-faint" />
        <span className="aui-ctx-acts">
          <button type="button" className="aui-perf-btn" aria-label="Refresh context usage" data-slot="aui_context_refresh"
            disabled={loading} onClick={() => api.refresh()}>
            <span className={loading ? "inline-flex animate-spin" : "inline-flex"}><RefreshIcon /></span>Refresh
          </button>
          {compact && (
            <button type="button" className="aui-perf-btn" data-slot="aui_context_tab_compact" disabled={compact.busy}
              onClick={() => compact.run()}><CompactIcon /><code>/compact</code></button>
          )}
        </span>
      </div>
      <div className="aui-perf-drawer-body">
        {error && <p className="!mb-0 text-[11px] text-destructive" role="alert">{error}</p>}
        <div className="aui-perf-overview" data-slot="aui_context_overview">
          <div className="aui-perf-ov"><span className="k">Used</span><span className="v">{formatTokens(level.used)}</span>
            <span className="d">{level.percent !== undefined ? `${level.percent}% of ${formatTokens(level.window)}` : "—"}</span></div>
          <div className="aui-perf-ov"><span className="k">{level.threshold !== undefined ? "To auto-compact" : "Window left"}</span>
            <span className="v">{formatTokens(level.left)}</span>
            <span className="d">derived{level.threshold !== undefined ? ` · at ${formatTokens(level.threshold)}` : ""}</span></div>
          <div className="aui-perf-ov"><span className="k">Messages</span><span className="v">{formatTokens(messages?.tokens)}</span>
            <span className="d">{messages && level.used ? `${pct(messages.tokens, level.used)}% of used` : "—"}</span></div>
          <div className="aui-perf-ov"><span className="k">Cost</span><span className="v">{formatCost(usage?.costUsd)}</span>
            <span className="d">{usage?.turns !== undefined ? `${usage.turns} turns` : "—"}</span></div>
        </div>
        {!view ? (
          <article className="aui-perf-card"><EmptyText api={api} /></article>
        ) : (
          <>
            <article className="aui-perf-card" data-slot="aui_context_window">
              <div className="aui-perf-card-head"><h3>Context window</h3>
                <span className="aui-perf-aside tabular-nums">{formatTokens(level.used)} used · {formatTokens(view.maxTokens)} window</span></div>
              <WindowBar view={view} level={level} />
            </article>
            <article className="aui-perf-card">
              <div className="aui-perf-card-head"><h3>Categories</h3><span className="aui-perf-aside">% of the {formatTokens(view.maxTokens)} window</span></div>
              <CategoryTable view={view} level={level} />
              <FoldList title="Messages" slot="aui_context_breakdown" rowSlot="aui_context_breakdown_row" aside={formatTokens(breakdownTotal)} total={breakdownTotal}
                rows={view.breakdown.map((row) => ({ name: row.label, tokens: row.tokens }))} />
              <FoldList title="Memory files" slot="aui_context_memory" rowSlot="aui_context_memory_row" total={memoryTokens}
                aside={`${view.memoryFiles.length} file${view.memoryFiles.length === 1 ? "" : "s"} · ${formatTokens(memoryTokens)}`}
                rows={view.memoryFiles.map((file) => ({ name: file.name, tokens: file.tokens }))} />
              <FoldList title="MCP tools" slot="aui_context_mcp" rowSlot="aui_context_mcp_row" defaultOpen={false} scroll total={mcpTokens}
                aside={`${view.mcpToolCount ?? view.mcpTools.length} tools · ${formatTokens(mcpTokens)}`}
                rows={view.mcpTools.map((tool) => ({
                  name: tool.name, tokens: tool.tokens, title: tool.server ? `${tool.server} · ${tool.name}` : tool.name,
                }))} />
              {view.mcpToolCount !== undefined && view.mcpToolCount > view.mcpTools.length && view.mcpTools.length > 0 && (
                <p className="aui-perf-faint">Showing the largest {view.mcpTools.length} of {view.mcpToolCount} MCP tools.</p>
              )}
            </article>
          </>
        )}
        <CostCard usage={usage} />
        <TurnHistory history={history} status={level.status} />
        {view && (
          <p className="aui-perf-faint" data-slot="aui_context_autocompact">
            Auto-compact {view.autoCompact.enabled ? `on${view.autoCompact.threshold ? ` at ${formatTokens(view.autoCompact.threshold)}` : ""}` : "off"}
            {view.skillCount !== undefined ? ` · ${view.skillCount} skills` : ""}
            {view.mcpToolCount !== undefined ? ` · ${view.mcpToolCount} MCP tools` : ""}
          </p>
        )}
      </div>
    </div>
  );
};

export const ShinyContextTab: FC = () => {
  const { contextView, usage, usageHistory } = useShinyConfig();
  const compact = useCompactAction();
  const refreshRef = useRef(contextView?.refresh);
  refreshRef.current = contextView?.refresh;
  useEffect(() => { refreshRef.current?.(); }, []);
  if (!contextView) return <p className="!mb-0 px-2 py-1.5 text-xs text-muted-foreground">Context usage is not available for this backend.</p>;
  return <ContextTabBody api={contextView} usage={usage} history={usageHistory} compact={compact} />;
};
