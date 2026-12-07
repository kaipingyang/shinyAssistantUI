"use client";

// Plan 199 (OPT-038 step 5): a small context ring in the status line, a quick
// popover, and the inspector's Context tab (categories, breakdown, memory files).
import { PopoverHeader } from "./popover-header";
import { useEffect, useRef, useState, type FC } from "react";
import { RefreshCwIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { useShinyConfig } from "../../shiny-config-context";
import { useInspector } from "../../inspector";
import {
  contextPercent, isReserveCategory, type ContextCategory, type ContextViewApi, type ContextView,
} from "../../context-view";

export function formatTokens(value?: number): string {
  if (value === undefined) return "—";
  if (value >= 1_000_000) return `${(value / 1_000_000).toFixed(value % 1_000_000 === 0 ? 0 : 1)}M`;
  if (value >= 1000) return `${(value / 1000).toFixed(1)}k`;
  return String(Math.round(value));
}

// Stable palette by position; reserve categories are muted.
const PALETTE = ["#6366f1", "#0ea5e9", "#10b981", "#f59e0b", "#ec4899", "#8b5cf6", "#14b8a6", "#ef4444"];
const categoryColor = (category: ContextCategory, index: number) =>
  isReserveCategory(category) ? "var(--muted)" : PALETTE[index % PALETTE.length];

export const ContextRing: FC<{ percent?: number; size?: number }> = ({ percent, size = 14 }) => {
  const radius = size / 2 - 1.5;
  const circumference = 2 * Math.PI * radius;
  const value = percent ?? 0;
  const tone = value >= 85 ? "#ef4444" : value >= 60 ? "#f59e0b" : "#10b981";
  return (
    <svg width={size} height={size} viewBox={`0 0 ${size} ${size}`} aria-hidden className="shrink-0 -rotate-90">
      <circle cx={size / 2} cy={size / 2} r={radius} fill="none" stroke="currentColor" strokeOpacity={0.2} strokeWidth={2} />
      {percent !== undefined && (
        <circle cx={size / 2} cy={size / 2} r={radius} fill="none" stroke={tone} strokeWidth={2}
          strokeDasharray={`${(value / 100) * circumference} ${circumference}`} strokeLinecap="round" />
      )}
    </svg>
  );
};

const StackedBar: FC<{ view: ContextView }> = ({ view }) => {
  const total = view.categories.reduce((sum, category) => sum + category.tokens, 0);
  if (!total) return null;
  return (
    <div className="flex h-2 w-full overflow-hidden rounded-full bg-muted" data-slot="aui_context_bar">
      {view.categories.map((category, index) => (
        <span key={category.name} title={`${category.name}: ${formatTokens(category.tokens)}`}
          style={{ width: `${(category.tokens / total) * 100}%`, background: categoryColor(category, index) }} />
      ))}
    </div>
  );
};

const Summary: FC<{ view: ContextView }> = ({ view }) => {
  const percent = contextPercent(view.totalTokens, view.maxTokens, view.percentage);
  return (
    <div className="flex flex-col gap-1.5" data-slot="aui_context_summary">
      <div className="flex items-baseline justify-between gap-2 text-xs">
        <span className="font-medium text-foreground">
          {formatTokens(view.totalTokens)} / {formatTokens(view.maxTokens)} tokens
        </span>
        {percent !== undefined && <span className="text-muted-foreground" data-slot="aui_context_percent">{percent}%</span>}
      </div>
      <StackedBar view={view} />
      {view.model && <span className="text-[11px] text-muted-foreground">{view.model}</span>}
    </div>
  );
};

const CategoryTable: FC<{ view: ContextView }> = ({ view }) => (
  <ul className="!m-0 flex !list-none flex-col gap-0.5 !p-0" data-slot="aui_context_categories">
    {view.categories.map((category, index) => (
      <li key={category.name} data-slot="aui_context_category" data-name={category.name}
        className={cn("flex items-center gap-2 text-xs", isReserveCategory(category) && "text-muted-foreground")}>
        <span aria-hidden className="inline-block size-2 shrink-0 rounded-sm" style={{ background: categoryColor(category, index) }} />
        <span className="min-w-0 flex-1 truncate">{category.name}</span>
        <span className="tabular-nums">{formatTokens(category.tokens)}</span>
      </li>
    ))}
  </ul>
);

const EmptyText: FC<{ api: ContextViewApi }> = ({ api }) => (
  <p className="!mb-0 px-1 py-1 text-xs text-muted-foreground" data-slot="aui_context_empty">
    {api.state.loading ? "Reading context usage…"
      : api.state.error ? api.state.error
        : api.state.updatedAt ? "Start a conversation to see context usage."
          : "Context usage appears after the first reply."}
  </p>
);

/** Status-line entry: ring + percent; opens a quick popover. */
export const ContextStatusEntry: FC<{ api: ContextViewApi; percent?: number; onOpenPanel?: () => void }> = ({ api, percent, onOpenPanel }) => {
  const [open, setOpen] = useState(false);
  const rootRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return undefined;
    const onKey = (event: KeyboardEvent) => { if (event.key === "Escape") setOpen(false); };
    const onPointer = (event: PointerEvent) => {
      if (rootRef.current && !rootRef.current.contains(event.target as Node)) setOpen(false);
    };
    document.addEventListener("keydown", onKey);
    document.addEventListener("pointerdown", onPointer);
    return () => {
      document.removeEventListener("keydown", onKey);
      document.removeEventListener("pointerdown", onPointer);
    };
  }, [open]);
  const view = api.state.view;
  const shown = view ? contextPercent(view.totalTokens, view.maxTokens, view.percentage) ?? percent : percent;
  return (
    <div ref={rootRef} data-slot="aui_context_root" className="shrink-0">
      {open && (
        <div role="dialog" aria-label="Context usage" data-slot="aui_context_panel"
          className="absolute inset-x-0 bottom-full z-30 mb-2 flex max-h-[50vh] flex-col overflow-hidden rounded-xl border border-border bg-background shadow-lg">
          <PopoverHeader title="Context usage" chipSlot="aui_context_open_panel"
            onOpenPanel={onOpenPanel ? () => { setOpen(false); onOpenPanel(); } : undefined} />
          <div data-slot="aui_popover_body" className="min-h-0 flex-1 overflow-y-auto p-2">
            {view ? <Summary view={view} /> : <EmptyText api={api} />}
          </div>
        </div>
      )}
      <button type="button" data-slot="aui_context_status" aria-expanded={open} aria-haspopup="dialog"
        title="Context usage" data-percent={shown ?? ""}
        onClick={() => {
          const next = !open;
          setOpen(next);
          if (next) api.refresh();
        }}
        className="aui-status-entry flex items-center gap-1 rounded-md px-1 py-0.5 text-xs text-muted-foreground hover:bg-muted/60">
        <ContextRing percent={shown} />
        <span>{shown !== undefined ? `${shown}%` : "Context"}</span>
      </button>
    </div>
  );
};

export const ShinyContextStatus: FC = () => {
  const { contextView, usage } = useShinyConfig();
  const inspector = useInspector();
  if (!contextView) return null;
  const percent = contextPercent(usage?.contextTokens, usage?.contextWindow);
  if (percent === undefined && !contextView.state.view) return null;
  return <ContextStatusEntry api={contextView} percent={percent}
    onOpenPanel={inspector ? () => inspector.openTab("context") : undefined} />;
};

/** The inspector's Context tab: refreshes when shown. */
export const ShinyContextTab: FC = () => {
  const { contextView } = useShinyConfig();
  const refreshRef = useRef(contextView?.refresh);
  refreshRef.current = contextView?.refresh;
  useEffect(() => { refreshRef.current?.(); }, []);
  if (!contextView) return <p className="!mb-0 px-2 py-1.5 text-xs text-muted-foreground">Context usage is not available for this backend.</p>;
  const { view, loading, error } = contextView.state;
  return (
    <div data-slot="aui_context_tab" className="flex flex-col gap-3">
      <div className="flex items-center justify-between gap-2 px-1">
        <span className="text-xs text-muted-foreground">Context window</span>
        <button type="button" aria-label="Refresh context usage" data-slot="aui_context_refresh"
          disabled={loading} onClick={() => contextView.refresh()}
          className="rounded p-1 text-muted-foreground hover:bg-muted disabled:opacity-50">
          <RefreshCwIcon className={cn("size-3.5", loading && "animate-spin")} />
        </button>
      </div>
      {!view ? <EmptyText api={contextView} /> : (
        <>
          <div className="px-1"><Summary view={view} /></div>
          {error && <p className="!mb-0 px-1 text-[11px] text-destructive" role="alert">{error}</p>}
          <section className="px-1">
            <h4 className="!mb-1 text-[11px] font-medium uppercase tracking-wide text-muted-foreground">Categories</h4>
            <CategoryTable view={view} />
          </section>
          {view.breakdown.length > 0 && (
            <section className="px-1" data-slot="aui_context_breakdown">
              <h4 className="!mb-1 text-[11px] font-medium uppercase tracking-wide text-muted-foreground">Messages</h4>
              {view.breakdown.map((row) => (
                <div key={row.label} className="flex justify-between text-xs"><span>{row.label}</span><span className="tabular-nums">{formatTokens(row.tokens)}</span></div>
              ))}
            </section>
          )}
          {view.memoryFiles.length > 0 && (
            <section className="px-1" data-slot="aui_context_memory">
              <h4 className="!mb-1 text-[11px] font-medium uppercase tracking-wide text-muted-foreground">Memory files</h4>
              {view.memoryFiles.map((file) => (
                <div key={file.name} className="flex justify-between gap-2 text-xs"><span className="truncate">{file.name}</span><span className="tabular-nums">{formatTokens(file.tokens)}</span></div>
              ))}
            </section>
          )}
          <p className="!mb-0 px-1 text-[11px] text-muted-foreground" data-slot="aui_context_autocompact">
            Auto-compact {view.autoCompact.enabled ? `on${view.autoCompact.threshold ? ` at ${formatTokens(view.autoCompact.threshold)}` : ""}` : "off"}
            {view.skillCount !== undefined ? ` · ${view.skillCount} skills` : ""}
            {view.mcpToolCount !== undefined ? ` · ${view.mcpToolCount} MCP tools` : ""}
          </p>
        </>
      )}
    </div>
  );
};
