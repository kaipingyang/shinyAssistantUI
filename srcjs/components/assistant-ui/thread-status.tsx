"use client";
// Status panels above the composer (warming, service, checklist, rate limit),
// moved out of thread.tsx unchanged (0.5.9.9018).
import { useEffect, useState, type FC } from "react";
import { useAgentLabel, useShinyConfig } from "@/shiny-config-context";
import type { CopilotServiceState } from "@/copilot-service-addon";
import { cn } from "@/lib/utils";
import { ClaudeKiroNotice, openClaudeKiroInstaller } from "./claude-kiro-notice";

// Per-thread connection / scheduler indicator.
export const ShinyWarmingIndicator: FC = () => {
  const { warming, warmingResuming, warmingLabel, runPhase, runStage, runQueuePosition, cancelRun } = useShinyConfig();
  const agentLabel = useAgentLabel();
  const waiting = runPhase === "queued";
  const active = waiting || runPhase === "connecting" || (runPhase === "running" && Boolean(runStage));
  if (!warming && !active) return null;
  const ordinal = (value: number) => {
    const mod100 = value % 100;
    if (mod100 >= 11 && mod100 <= 13) return `${value}th`;
    return `${value}${value % 10 === 1 ? "st" : value % 10 === 2 ? "nd" : value % 10 === 3 ? "rd" : "th"}`;
  };
  const stageLabels: Record<string, string> = {
    submitting: "Preparing request…",
    "model-switch": "Applying model…",
    "cold-connect": warmingResuming ? "Resuming session…" : `Starting ${agentLabel}…`,
    "consumer-acquire": "Waiting for conversation stream…",
    sending: "Sending request…",
    "awaiting-model": `Waiting for ${agentLabel}…`,
    streaming: "Generating…",
    finalizing: "Finalizing…",
  };
  const label = warming
    ? (warmingLabel || (runStage ? stageLabels[runStage] : undefined) || (warmingResuming ? "Resuming session…" : "Starting…"))
    : waiting
      ? (runQueuePosition ? `${ordinal(runQueuePosition)} in queue…` : "Waiting for an available run slot…")
      : stageLabels[runStage ?? ""] || "Sending request…";
  return (
    <div
      data-slot="aui_warming"
      data-run-phase={runPhase}
      data-run-stage={runStage}
      data-queue-position={runQueuePosition}
      data-resuming={warmingResuming ? "true" : "false"}
      className="aui-warming-indicator flex items-center gap-2 rounded-lg border border-border bg-muted/40 px-3 py-2 text-sm text-muted-foreground"
    >
      <span className={cn(
        "inline-block size-3 shrink-0 rounded-full border-2 border-primary",
        waiting ? "border-dotted" : "animate-spin border-t-transparent",
      )} />
      <span>{label}</span>
      {(waiting || runPhase === "connecting") && cancelRun && (
        <button
          type="button"
          data-slot="aui_run_cancel"
          className="ms-auto rounded px-1.5 py-0.5 text-xs text-foreground hover:bg-muted"
          onClick={cancelRun}
        >
          Cancel
        </button>
      )}
    </div>
  );
};

export const ShinyClaudeKiroNotice: FC = () => {
  const { claudeKiro } = useShinyConfig();
  if (!claudeKiro) return null;
  return <ClaudeKiroNotice state={claudeKiro.state} act={claudeKiro.act} />;
};

export function serviceStatusLabel(state: CopilotServiceState): string {
  const name = state.label ?? "copilot-api";
  const labels = {
    disabled: `${name} auto-start is disabled`,
    checking: `Checking ${name}…`,
    starting: `Starting ${name}…`,
    ready: `${name} is ready`,
    failed: `${name} is not ready`,
  } as const;
  return labels[state.status];
}

export const ShinyServiceStatus: FC = () => {
  const {
    serviceState, pendingServiceSubmissions, retryService,
    cancelPendingServiceSubmissions, claudeKiro,
  } = useShinyConfig();
  if (!serviceState || serviceState.status === "ready") return null;
  const title = serviceStatusLabel(serviceState);
  const busy = serviceState.status === "checking" || serviceState.status === "starting";
  return (
    <div
      data-slot="aui_service_status"
      data-status={serviceState.status}
      role="status"
      aria-live="polite"
      className="aui-service-status flex flex-wrap items-center gap-2 rounded-lg border border-border bg-muted/40 px-3 py-2 text-sm"
    >
      {busy ? (
        <span className="inline-block size-3 shrink-0 animate-spin rounded-full border-2 border-primary border-t-transparent" />
      ) : (
        <span aria-hidden="true">{serviceState.status === "failed" ? "⚠" : "○"}</span>
      )}
      <span className="aui-notice-text">
        <span className="font-medium">{title}</span>
        {serviceState.message && serviceState.message !== title ? (
          <span className="text-muted-foreground ms-2">{serviceState.message}</span>
        ) : null}
        {(pendingServiceSubmissions ?? 0) > 0 ? (
          <span data-slot="aui_service_pending" className="text-muted-foreground ms-2">
            · {pendingServiceSubmissions} submission{pendingServiceSubmissions === 1 ? "" : "s"} waiting
          </span>
        ) : null}
      </span>
      {serviceState.status === "failed" && serviceState.label === "Kiro proxy" && claudeKiro ? (
        <button
          type="button"
          data-slot="aui_service_open_setup"
          onClick={() => openClaudeKiroInstaller(claudeKiro.act)}
          className="rounded border px-2 py-0.5 text-xs hover:bg-accent"
        >
          Open setup
        </button>
      ) : null}
      {serviceState.status === "failed" && retryService ? (
        <button
          type="button"
          onClick={retryService}
          className="rounded border px-2 py-0.5 text-xs hover:bg-accent"
        >
          Retry
        </button>
      ) : null}
      {(pendingServiceSubmissions ?? 0) > 0 && cancelPendingServiceSubmissions ? (
        <button
          type="button"
          onClick={() => cancelPendingServiceSubmissions()}
          className="rounded px-2 py-0.5 text-xs text-destructive hover:bg-destructive/10"
        >
          Cancel waiting
        </button>
      ) : null}
    </div>
  );
};

export const ShinyServiceReadyLine: FC = () => {
  const {
    serviceState, pendingServiceSubmissions, cancelPendingServiceSubmissions,
  } = useShinyConfig();
  if (serviceState?.status !== "ready") return null;
  return (
    <div
      data-slot="aui_service_status"
      data-status="ready"
      data-compact="true"
      role="status"
      aria-live="polite"
      className="aui-service-ready flex shrink-0 items-center gap-1.5 whitespace-nowrap py-0.5 text-[11px] text-green-700 dark:text-green-400"
    >
      <span data-slot="aui_service_ready_icon" className="shrink-0 font-bold text-green-600 dark:text-green-400" aria-hidden="true">✓</span>
      <span className="font-medium">{serviceStatusLabel(serviceState)}</span>
      {(pendingServiceSubmissions ?? 0) > 0 ? (
        <span data-slot="aui_service_pending" className="text-muted-foreground">
          · {pendingServiceSubmissions} submission{pendingServiceSubmissions === 1 ? "" : "s"} waiting
        </span>
      ) : null}
      {(pendingServiceSubmissions ?? 0) > 0 && cancelPendingServiceSubmissions ? (
        <button
          type="button"
          onClick={() => cancelPendingServiceSubmissions()}
          className="ms-auto rounded px-1.5 py-0.5 text-destructive hover:bg-destructive/10"
        >
          Cancel waiting
        </button>
      ) : null}
    </div>
  );
};

export const ShinyChecklistPanel: FC = () => {
  const { checklist, dismissChecklist } = useShinyConfig();
  const agentLabel = useAgentLabel();
  const [collapsed, setCollapsed] = useState(false);
  const [showAll, setShowAll] = useState(false);
  const allItems = checklist?.items ?? checklist?.visibleItems ?? [];
  const taskIdentity = allItems.map((item) => item.id).join("\u001f");

  // New task identities should be visible, while status-only revisions must not
  // repeatedly override a user's explicit collapse/show-all choice.
  useEffect(() => {
    setCollapsed(false);
    setShowAll(false);
  }, [checklist?.threadId, taskIdentity]);

  if (!checklist || allItems.length === 0) return null;
  const shownItems = showAll ? allItems : checklist.visibleItems;
  return (
    <div
      data-slot="aui_claude_checklist"
      data-checklist-revision={checklist.revision}
      data-all-completed={checklist.allCompleted ? "true" : "false"}
      data-collapsed={collapsed ? "true" : "false"}
      className="aui-claude-checklist overflow-hidden rounded-lg border border-border bg-background/95 text-sm shadow-sm"
    >
      <div className={`flex items-center gap-2 px-3 py-2 text-xs font-semibold ${collapsed ? "" : "border-b"}`}>
        <button
          type="button"
          aria-label={collapsed ? "Expand checklist" : "Collapse checklist"}
          aria-expanded={!collapsed}
          title={collapsed ? "Expand checklist" : "Collapse checklist"}
          onClick={() => setCollapsed((value) => !value)}
          className="hover:bg-accent inline-flex min-w-0 items-center gap-1.5 rounded px-1 py-0.5 text-start"
        >
          <span aria-hidden="true" className="text-muted-foreground w-3">
            {collapsed ? "\u25B8" : "\u25BE"}
          </span>
          <span>{agentLabel} checklist</span>
          <span className="text-muted-foreground font-normal">({allItems.length})</span>
        </button>
        {dismissChecklist ? (
          <button
            type="button"
            aria-label="Close checklist"
            title="Close checklist"
            onClick={() => dismissChecklist(checklist.threadId, checklist.revision)}
            className="text-muted-foreground hover:bg-accent hover:text-foreground ms-auto inline-flex size-5 items-center justify-center rounded"
          >
            <span aria-hidden="true">×</span>
          </button>
        ) : null}
      </div>
      {!collapsed && (
        <div
          data-slot="aui_checklist_body"
          className="max-h-[min(9rem,28vh)] overflow-y-auto px-3 py-2"
        >
          <ul className="flex flex-col gap-1">
            {shownItems.map((item) => {
              const status = String(item.status).trim().toLowerCase();
              const complete = ["completed", "complete", "done"].includes(status);
              const running = ["in_progress", "in-progress", "in progress", "running"].includes(status);
              return (
                <li key={item.id} data-checklist-status={item.status} className="flex items-start gap-2 text-xs">
                  <span className={complete ? "text-green-600" : running ? "text-blue-600" : "text-muted-foreground"}>
                    {complete ? "✓" : running ? "◐" : "○"}
                  </span>
                  <span className={complete ? "text-muted-foreground line-through" : ""}>
                    {running && item.activeForm ? item.activeForm : item.content}
                  </span>
                </li>
              );
            })}
          </ul>
          {checklist.overflowCount > 0 ? (
            <button
              type="button"
              data-slot="aui_checklist_overflow"
              aria-label={showAll
                ? "Show fewer checklist items"
                : `Show ${checklist.overflowCount} more checklist items`}
              aria-expanded={showAll}
              onClick={() => setShowAll((value) => !value)}
              className="text-muted-foreground hover:text-foreground hover:bg-accent mt-1 rounded px-1 py-0.5 text-[11px]"
            >
              {showAll ? "Show less" : `+${checklist.overflowCount} more`}
            </button>
          ) : null}
        </div>
      )}
    </div>
  );
};

export const ShinyStatusPanels: FC = () => {
  // Plan 191: background tasks moved to the activity bar under the composer.
  const { rateLimit, statusText } = useShinyConfig();
  const hasAny = rateLimit || statusText;
  if (!hasAny) return null;
  return (
    <div className="aui-sdk-panels flex flex-col gap-2">
      {rateLimit && (
        <div
          className="aui-rate-limit-banner flex items-center gap-2 rounded-lg border border-amber-300 bg-amber-50 px-3 py-2 text-sm text-amber-800 dark:border-amber-700 dark:bg-amber-950/40 dark:text-amber-200"
          data-slot="aui_rate_limit"
        >
          <span>⚠️ Rate limited{rateLimit.type ? ` (${rateLimit.type})` : ""}</span>
          {typeof rateLimit.utilization === "number" && <span>· {Math.round(rateLimit.utilization)}% used</span>}
          {rateLimit.resetsAt && <span>· resets {rateLimit.resetsAt}</span>}
        </div>
      )}
      {statusText && (
        <div
          className="aui-status-line flex items-center gap-2 px-1 text-xs text-muted-foreground"
          data-slot="aui_status_line"
        >
          <span className="inline-block h-2 w-2 animate-pulse rounded-full bg-primary" />
          <span>{statusText}</span>
        </div>
      )}
    </div>
  );
};
