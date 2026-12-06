"use client";

// Plan 205: consecutive calls of the same tool show as one row, "WebSearch ×4 ·
// 3.4s", that expands to the individual cards. Collapsed, the cards stay mounted
// (their state is kept) and only the ones that need the user stay visible:
// running, awaiting approval, or failed (CSS on [data-tool-attention]).
// Two places use it: ToolRun for several tool calls inside one message, and the
// run header in the first of several single-tool messages (thread.tsx).
import { useState, type FC, type ReactNode } from "react";
import { ChevronDownIcon, LoaderIcon } from "lucide-react";
import { useAuiState } from "@assistant-ui/react";
import { cn } from "@/lib/utils";
import { TOOL_KIND_ICONS, formatToolDuration } from "./tool-fallback";
import { runToolName, toolHeaderName, toolKind } from "../../tool-ui/tool-header";
import { runSearchResults } from "../../tool-ui/tool-runs";
import { toolDepthOf } from "../../tool-ui/tool-card-frame";

type RunGroup = { indices: readonly number[] };
type PartLike = {
  type?: string;
  toolName?: string;
  toolCallId?: string;
  result?: unknown;
  isError?: boolean;
  status?: { type?: string; reason?: string };
  artifact?: unknown;
  timing?: { startedAt?: number; completedAt?: number };
};

const isRunning = (p: PartLike) => p.result === undefined &&
  (p.status?.type === undefined || p.status.type === "running" || p.status.type === "complete");
const isFailed = (p: PartLike) => (p.status?.type === "incomplete" && p.status.reason !== "cancelled") ||
  (p.artifact as { isError?: unknown } | undefined)?.isError === true || p.isError === true;

export function runDuration(parts: readonly PartLike[]): number | undefined {
  const starts = parts.map((p) => p.timing?.startedAt).filter((t): t is number => typeof t === "number");
  const ends = parts.map((p) => p.timing?.completedAt).filter((t): t is number => typeof t === "number");
  if (!starts.length || ends.length !== parts.length) return undefined;
  return Math.max(0, Math.max(...ends) - Math.min(...starts));
}

export const ToolRunHeader: FC<{
  name: string; count: number; running: boolean; failed: number; duration?: number;
  open: boolean; onToggle: () => void; depth?: number; runId?: string; results?: number;
}> = ({ name, count, running, failed, duration, open, onToggle, depth = 0, runId, results }) => {
  const Icon = running ? LoaderIcon : TOOL_KIND_ICONS[toolKind(name)];
  return (
    <button
      type="button"
      data-slot="aui_tool_run_trigger"
      data-tool-run-id={runId}
      data-tool-name={name}
      data-count={count}
      aria-expanded={open}
      aria-label={`${toolHeaderName(name)} ×${count}`}
      onClick={onToggle}
      style={depth > 0 ? { marginInlineStart: `${Math.min(depth, 4) * 16}px` } : undefined}
      className="aui-tool-run-trigger text-muted-foreground hover:text-foreground flex w-fit max-w-full items-center gap-2 py-1.5 text-sm transition-colors"
    >
      <Icon
        aria-hidden
        data-tool-kind={toolKind(name)}
        className={cn("size-4 shrink-0", running && "animate-spin [animation-duration:0.6s]")}
      />
      <span className="text-foreground/90">{toolHeaderName(name)}</span>
      <span data-slot="aui_tool_run_count" className="tabular-nums">×{count}</span>
      {results !== undefined && (
        <span data-slot="aui_tool_run_results" className="text-muted-foreground text-xs tabular-nums">
          {results} {results === 1 ? "result" : "results"}
        </span>
      )}
      {failed > 0 && (
        <span data-slot="aui_tool_run_failed" className="text-destructive text-xs">{failed} failed</span>
      )}
      {duration !== undefined && (
        <span className="text-muted-foreground text-xs tabular-nums">{formatToolDuration(duration)}</span>
      )}
      <ChevronDownIcon
        aria-hidden
        className={cn("size-4 shrink-0 transition-transform motion-reduce:transition-none", !open && "-rotate-90")}
      />
    </button>
  );
};

const openInMessage = new Map<string, boolean>();

/** Several tool calls of one tool inside a single message. */
export const ToolRun: FC<{ group: RunGroup; children?: ReactNode }> = ({ group, children }) => {
  const parts = useAuiState((s) => s.message.parts) as unknown as readonly PartLike[];
  const members = group.indices.map((i) => parts[i]).filter((p): p is PartLike => !!p);
  const key = members[0]?.toolCallId ?? group.indices.join(",");
  const [open, setOpenState] = useState(() => openInMessage.get(key) ?? false);
  if (members.length < 2) return <>{children}</>;
  const { name, count } = runToolName(members.map((p) => p.toolName));
  const running = members.some(isRunning);
  const first = members[0];
  const depth = first?.toolCallId
    ? toolDepthOf((first.artifact as { inputId?: string } | undefined)?.inputId, first.toolCallId)
    : 0;
  return (
    <div className="aui-tool-run" data-slot="aui_tool_run" data-open={open ? "true" : "false"}
      data-tool-name={name} data-count={count} data-tool-depth={depth}>
      <ToolRunHeader
        name={name} count={count} running={running} failed={members.filter(isFailed).length}
        duration={running ? undefined : runDuration(members)} open={open} depth={depth}
        results={runSearchResults(name, members)}
        onToggle={() => { openInMessage.set(key, !open); setOpenState(!open); }}
      />
      <div data-slot="aui_tool_run_items" className="aui-tool-run-items flex flex-col gap-2">
        {children}
      </div>
    </div>
  );
};
