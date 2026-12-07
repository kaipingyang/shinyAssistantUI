"use client";

// Plan 197 (OPT-038 step 3): MCP entry under the composer ("MCP 3/4"), a quick
// popover listing the servers, and the inspector's MCP tab with the actions.
import { useEffect, useRef, useState, type FC } from "react";
import { ChevronDownIcon, ChevronUpIcon, RefreshCwIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { useShinyConfig } from "../../shiny-config-context";
import { useInspector } from "../../inspector";
import type { McpApi, McpServerView } from "../../mcp-status";
import { PopoverHeader } from "./popover-header";

const STATUS_LABEL: Record<McpServerView["status"], string> = {
  connected: "Connected", failed: "Failed", "needs-auth": "Needs sign-in",
  pending: "Connecting", disabled: "Disabled", unknown: "Unknown",
};
const STATUS_DOT: Record<McpServerView["status"], string> = {
  connected: "bg-emerald-500", failed: "bg-destructive", "needs-auth": "bg-amber-500",
  pending: "bg-amber-400 animate-pulse", disabled: "bg-muted-foreground/40", unknown: "bg-muted-foreground/40",
};

export const McpServerList: FC<{ api: McpApi; actions?: boolean }> = ({ api, actions = false }) => {
  const { state } = api;
  if (!state.servers) {
    return (
      <p className="!mb-0 px-2 py-1.5 text-xs text-muted-foreground" data-slot="aui_mcp_empty">
        {state.loading ? "Reading MCP status…"
          : state.error ? state.error
            : state.updatedAt ? "Start a conversation to connect MCP servers."
              : "MCP status appears after the first reply."}
      </p>
    );
  }
  if (state.servers.length === 0) {
    return <p className="!mb-0 px-2 py-1.5 text-xs text-muted-foreground" data-slot="aui_mcp_empty">No MCP servers configured.</p>;
  }
  return (
    <ul className="!m-0 flex !list-none flex-col gap-1 !p-0" data-slot="aui_mcp_list">
      {state.servers.map((server) => {
        const busy = state.busy[server.name];
        const disabled = server.status === "disabled";
        return (
          <li key={server.name} data-slot="aui_mcp_server" data-server={server.name} data-status={server.status}
            className="rounded-md border border-border/60 px-2 py-1.5 text-xs">
            <div className="flex items-center gap-2">
              <span aria-hidden className={cn("inline-block size-2 shrink-0 rounded-full", STATUS_DOT[server.status])} />
              <span className="min-w-0 flex-1 truncate font-medium text-foreground" title={server.name}>{server.name}</span>
              <span className="shrink-0 text-muted-foreground">{STATUS_LABEL[server.status]}</span>
            </div>
            <div className="mt-0.5 flex flex-wrap gap-x-2 ps-4 text-[11px] text-muted-foreground">
              {server.toolCount != null && <span data-slot="aui_mcp_tools">{server.toolCount} tool{server.toolCount === 1 ? "" : "s"}</span>}
              {server.version && <span>v{server.version}</span>}
              {server.scope && <span>{server.scope}</span>}
            </div>
            {server.error && (
              <p className="!mb-0 mt-0.5 ps-4 text-[11px] leading-4 text-destructive break-words" data-slot="aui_mcp_error">{server.error}</p>
            )}
            {busy && <p className="!mb-0 mt-0.5 ps-4 text-[11px] text-muted-foreground" role="status" data-slot="aui_mcp_busy">{busy}</p>}
            {actions && (
              <div className="mt-1 flex gap-1.5 ps-4">
                {!disabled && (
                  <button type="button" disabled={Boolean(busy)} data-slot="aui_mcp_reconnect"
                    onClick={() => api.reconnect(server.name)}
                    className="rounded border border-border px-1.5 py-0.5 text-[11px] hover:bg-muted disabled:opacity-50">
                    Reconnect
                  </button>
                )}
                {api.canToggle && (
                  <button type="button" disabled={Boolean(busy)} data-slot="aui_mcp_toggle"
                    data-next={disabled ? "on" : "off"}
                    onClick={() => api.setEnabled(server.name, disabled)}
                    className="rounded border border-border px-1.5 py-0.5 text-[11px] hover:bg-muted disabled:opacity-50">
                    {disabled ? "Enable" : "Disable"}
                  </button>
                )}
              </div>
            )}
          </li>
        );
      })}
    </ul>
  );
};

/** Status-line entry: "MCP 3/4"; amber when a server failed. */
export const McpStatusChip: FC<{ api: McpApi; onOpenPanel?: () => void }> = ({ api, onOpenPanel }) => {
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
  const { summary } = api;
  return (
    <div ref={rootRef} data-slot="aui_mcp_root" className="shrink-0">
      {open && (
        <div role="dialog" aria-label="MCP servers" data-slot="aui_mcp_panel"
          className="absolute inset-x-0 bottom-full z-30 mb-2 flex max-h-[50vh] flex-col overflow-hidden rounded-xl border border-border bg-background shadow-lg">
          <PopoverHeader title="MCP servers" chipSlot="aui_mcp_open_panel"
            onOpenPanel={onOpenPanel ? () => { setOpen(false); onOpenPanel(); } : undefined} />
          <div data-slot="aui_popover_body" className="min-h-0 flex-1 overflow-y-auto p-2">
            <McpServerList api={api} />
          </div>
        </div>
      )}
      <button type="button" data-slot="aui_mcp_status" data-severity={summary.severity}
        aria-expanded={open} aria-haspopup="dialog" title="MCP servers"
        onClick={() => {
          const next = !open;
          setOpen(next);
          if (next) api.refresh();
        }}
        className={cn("aui-status-entry flex items-center gap-1 rounded-md px-1 py-0.5 text-xs hover:bg-muted/60",
          summary.severity === "warn" ? "text-amber-700 dark:text-amber-400" : "text-muted-foreground")}>
        <span aria-hidden className={cn("inline-block size-1.5 rounded-full",
          summary.severity === "warn" ? "bg-amber-500" : summary.severity === "ok" ? "bg-emerald-500" : "bg-muted-foreground/50")} />
        <span>{summary.label}</span>
        {open ? <ChevronDownIcon className="size-3" /> : <ChevronUpIcon className="size-3" />}
      </button>
    </div>
  );
};

export const ShinyMcpStatus: FC = () => {
  const { mcp } = useShinyConfig();
  const inspector = useInspector();
  if (!mcp) return null;
  return <McpStatusChip api={mcp} onOpenPanel={inspector ? () => inspector.openTab("mcp") : undefined} />;
};

/** The inspector's MCP tab: refreshes when shown. */
export const ShinyMcpTab: FC = () => {
  const { mcp } = useShinyConfig();
  const refresh = mcp?.refresh;
  const refreshRef = useRef(refresh);
  refreshRef.current = refresh;
  useEffect(() => { refreshRef.current?.(); }, []);
  if (!mcp) return <p className="!mb-0 px-2 py-1.5 text-xs text-muted-foreground">MCP status is not available for this backend.</p>;
  return (
    <div data-slot="aui_mcp_tab" className="flex flex-col gap-2">
      <div className="flex items-center justify-between gap-2 px-1">
        <span className="text-xs text-muted-foreground">{mcp.summary.label}</span>
        <button type="button" aria-label="Refresh MCP status" data-slot="aui_mcp_refresh"
          disabled={mcp.state.loading} onClick={() => mcp.refresh()}
          className="rounded p-1 text-muted-foreground hover:bg-muted disabled:opacity-50">
          <RefreshCwIcon className={cn("size-3.5", mcp.state.loading && "animate-spin")} />
        </button>
      </div>
      {mcp.state.error && mcp.state.servers && (
        <p className="!mb-0 px-1 text-[11px] text-destructive" role="alert">{mcp.state.error}</p>
      )}
      <McpServerList api={mcp} actions />
    </div>
  );
};
