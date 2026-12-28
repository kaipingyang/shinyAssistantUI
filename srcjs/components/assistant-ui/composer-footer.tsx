"use client";
// Composer footer (project path, git branch, usage, status entries) and the
// composer action row with the send group, moved out of thread.tsx unchanged
// (0.5.9.9018).
import { useContext, useEffect, useState, type FC } from "react";
import { AuiIf, ComposerPrimitive, useAui, useAuiState } from "@assistant-ui/react";
import {
  ArrowUpIcon,
  ClockIcon,
  FolderIcon,
  GitBranchIcon,
  MicIcon,
  RefreshCwIcon,
  SquareIcon,
} from "lucide-react";
import { useShinyConfig } from "@/shiny-config-context";
import { formatMessageTime } from "@/helpers";
import { ComposerAddAttachment } from "@/components/assistant-ui/attachment";
import { StopConfirmContext } from "@/components/assistant-ui/stop-confirm";
import { PermissionModeControl, ModelPickerDialog } from "@/components/assistant-ui/settings-controls";
import { ShinyContextDisplay } from "@/components/assistant-ui/context-display";
import { TooltipIconButton } from "@/components/assistant-ui/tooltip-icon-button";
import { Button } from "@/components/ui/button";
import { ShinyMcpStatus } from "./mcp-status";
import { ShinyContextEntry } from "./context-view";
import { ArtifactsStatusEntry } from "./artifacts-tab";
import { useInspector } from "../../inspector";
import { ShinyServiceReadyLine } from "./thread-status";

const ShinyUsageFooter: FC = () => {
  const { usage } = useShinyConfig();
  if (!usage || (usage.costUsd == null && usage.tokens == null)) return null;
  const parts: string[] = [];
  if (usage.costUsd != null) parts.push(`$${usage.costUsd.toFixed(4)}`);
  if (usage.tokens != null) parts.push(`${usage.tokens.toLocaleString()} tokens`);
  if (usage.turns != null) parts.push(`${usage.turns} turn${usage.turns === 1 ? "" : "s"}`);
  if (usage.durationMs != null) parts.push(`${(usage.durationMs / 1000).toFixed(1)}s`);
  return (
    <div
      className="aui-usage-footer ms-auto flex min-w-0 shrink items-center justify-end gap-2 whitespace-nowrap text-xs text-muted-foreground"
      data-slot="aui_usage_footer"
      data-cost-usd={usage.costUsd ?? ""}
    >
      <span className="truncate" title={parts.join(" · ")}>{parts.join(" · ")}</span>
    </div>
  );
};

const ShinyGitBranchFooter: FC = () => {
  const { gitBranch } = useShinyConfig();
  if (!gitBranch) return null;
  return (
    <div
      className="aui-git-branch flex min-w-0 items-center gap-1.5 text-xs font-medium text-muted-foreground"
      data-slot="aui_git_branch"
      title={`Git branch: ${gitBranch}`}
    >
      <GitBranchIcon className="size-3.5 shrink-0" aria-hidden="true" />
      <span className="truncate">{gitBranch}</span>
    </div>
  );
};

// Plan 192: the absolute project path, so the user always knows where the
// agent works. The folder name stays visible; the parent path is truncated.
// Hover shows the full path, click copies it.
export const ProjectPathFooter: FC<{ path?: string }> = ({ path }) => {
  const [copied, setCopied] = useState(false);
  useEffect(() => {
    if (!copied) return undefined;
    const timer = window.setTimeout(() => setCopied(false), 1500);
    return () => window.clearTimeout(timer);
  }, [copied]);
  if (!path) return null;
  const trimmed = path.length > 1 ? path.replace(/[\\/]+$/, "") : path;
  const cut = Math.max(trimmed.lastIndexOf("/"), trimmed.lastIndexOf("\\"));
  const parent = cut >= 0 ? trimmed.slice(0, cut + 1) : "";
  const name = cut >= 0 ? trimmed.slice(cut + 1) : trimmed;
  return (
    <button
      type="button"
      className="aui-project-path flex min-w-0 items-center gap-1.5 text-xs font-medium text-emerald-700 hover:text-emerald-800 dark:text-emerald-400 dark:hover:text-emerald-300"
      data-slot="aui_project_path"
      data-path={trimmed}
      title={`${trimmed}\nClick to copy`}
      aria-label={`Project folder ${trimmed}. Click to copy the path.`}
      onClick={() => {
        const done = () => setCopied(true);
        try {
          void navigator.clipboard?.writeText(trimmed).then(done, done);
        } catch {
          done();
        }
      }}
    >
      <FolderIcon className="size-3.5 shrink-0" aria-hidden="true" />
      {copied ? (
        <span data-slot="aui_project_path_copied">Copied</span>
      ) : (
        <span className="flex min-w-0" data-slot="aui_project_path_text">
          {/* The parent path gives way first; the folder name truncates only
              once the parent is gone, so it never spills over the entries
              on the right (0.5.8.9022). */}
          <span className="min-w-0 truncate" dir="ltr">{parent}</span>
          <span className="max-w-full shrink-0 truncate">{name}</span>
        </span>
      )}
    </button>
  );
};

const ShinyProjectPathFooter: FC = () => {
  const { currentProject } = useShinyConfig();
  return <ProjectPathFooter path={currentProject} />;
};

const ShinyArtifactsStatus: FC = () => {
  const { artifactCount } = useShinyConfig();
  const inspector = useInspector();
  if (!inspector || !artifactCount) return null;
  return <ArtifactsStatusEntry count={artifactCount} onOpen={() => inspector.openTab("artifacts")} />;
};

export const ShinyComposerMetaFooter: FC = () => {
  const { serviceState, usage, gitBranch, currentProject, mcp, artifactCount } = useShinyConfig();
  const showsReady = serviceState?.status === "ready";
  const showsUsage = Boolean(usage && (usage.costUsd != null || usage.tokens != null));
  if (!showsReady && !showsUsage && !gitBranch && !currentProject && !mcp && !artifactCount) return null;
  return (
    <div
      data-slot="aui_composer_meta_footer"
      data-layout="inline"
      className="flex min-h-5 items-center justify-between gap-x-3 gap-y-0.5 px-1 @max-[360px]:flex-wrap"
    >
      {/* Location shrinks (path truncates); the status entries keep their
          width and wrap to a second line on very narrow panes. */}
      <div className="flex min-w-[min(6rem,40%)] shrink items-center gap-3" data-slot="aui_composer_meta_location">
        <ShinyProjectPathFooter />
        <ShinyGitBranchFooter />
      </div>
      <ShinyServiceReadyLine />
      <div className="ms-auto flex min-w-0 shrink-[0.25] items-center gap-2 @max-[360px]:shrink" data-slot="aui_composer_meta_status">
        <ShinyArtifactsStatus />
        <ShinyMcpStatus />
        <ShinyUsageFooter />
      </div>
    </div>
  );
};

const ComposerQueue: FC = () => {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const aui = useAui() as any;
  const { onEnqueue } = useShinyConfig();
  return (
    <TooltipIconButton
      tooltip="Queue message (send after current reply)"
      side="bottom"
      type="button"
      variant="ghost"
      size="icon"
      className="aui-composer-queue-btn size-7 rounded-full"
      aria-label="Queue message"
      onClick={() => {
        const t = (aui.composer.getState().text as string) ?? "";
        if (t.trim()) {
          onEnqueue(t);
          aui.composer.setText("");
        }
      }}
    >
      <ClockIcon className="size-4" />
    </TooltipIconButton>
  );
};

// 消息时间戳(从 message id 尾部 epoch 解析),gated by config.show_timestamps
export const ShinyTimestamp: FC = () => {
  const { showTimestamps } = useShinyConfig();
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const id = useAuiState((s: any) => s.message?.id as string | undefined);
  if (!showTimestamps) return null;
  const t = formatMessageTime(id);
  if (!t) return null;
  return (
    <span className="aui-message-timestamp text-muted-foreground px-1 text-[10px]" data-timestamp={t}>
      {t}
    </span>
  );
};

const ComposerSendGroup: FC = () => {
  const { blockingAction } = useShinyConfig();
  const stopGate = useContext(StopConfirmContext);
  if (blockingAction?.kind === "compact") {
    return (
      <div className="flex items-center gap-1.5">
        <Button
          type="button"
          variant="default"
          size="icon"
          disabled
          className="aui-composer-compact-blocked size-7 rounded-full"
          aria-label="Compacting conversation"
          title="Compacting conversation"
        >
          <RefreshCwIcon className="size-3.5 animate-spin" />
        </Button>
      </div>
    );
  }
  return (
    <div className="flex items-center gap-1.5">
      <AuiIf condition={(s) => s.thread.capabilities.dictation}>
        <AuiIf condition={(s) => s.composer.dictation == null}>
          <ComposerPrimitive.Dictate asChild>
            <TooltipIconButton
              tooltip="Voice input"
              side="bottom"
              type="button"
              variant="ghost"
              size="icon"
              className="aui-composer-dictate size-7 rounded-full"
              aria-label="Start voice input"
            >
              <MicIcon className="aui-composer-dictate-icon size-4" />
            </TooltipIconButton>
          </ComposerPrimitive.Dictate>
        </AuiIf>
        <AuiIf condition={(s) => s.composer.dictation != null}>
          <ComposerPrimitive.StopDictation asChild>
            <TooltipIconButton
              tooltip="Stop dictation"
              side="bottom"
              type="button"
              variant="ghost"
              size="icon"
              className="aui-composer-stop-dictation text-destructive size-7 rounded-full"
              aria-label="Stop voice input"
            >
              <SquareIcon className="aui-composer-stop-dictation-icon size-3.5 animate-pulse fill-current" />
            </TooltipIconButton>
          </ComposerPrimitive.StopDictation>
        </AuiIf>
      </AuiIf>
      <AuiIf condition={(s) => !s.thread.isRunning}>
        <ComposerPrimitive.Send asChild>
          <TooltipIconButton
            tooltip="Send message"
            side="bottom"
            type="button"
            variant="default"
            size="icon"
            className="aui-composer-send size-7 rounded-full"
            aria-label="Send message"
          >
            <ArrowUpIcon className="aui-composer-send-icon size-4.5" />
          </TooltipIconButton>
        </ComposerPrimitive.Send>
      </AuiIf>
      <AuiIf condition={(s) => s.thread.isRunning}>
        <ComposerQueue />
        <ComposerPrimitive.Cancel
          asChild
          onClick={(event) => {
            // 0.5.8.9057: ask first when Stop would also end background agents.
            // The dialog's outside-press listener is added while this click still
            // bubbles; stopping it here keeps the click from closing the dialog at once.
            if (stopGate?.confirmStop()) {
              event.preventDefault();
              event.stopPropagation();
            }
          }}
        >
          <Button
            type="button"
            variant="default"
            size="icon"
            className="aui-composer-cancel size-7 rounded-full"
            aria-label="Stop generating"
          >
            <SquareIcon className="aui-composer-cancel-icon size-3.5 fill-current" />
          </Button>
        </ComposerPrimitive.Cancel>
      </AuiIf>
    </div>
  );
};

// 0.5.8.9021: one context entry. Backends with the structured context view (Claude)
// get the ring with the quick popover and drawer link; others keep the usage ring.
const ShinyComposerContext: FC = () => {
  const { contextView } = useShinyConfig();
  return contextView ? <ShinyContextEntry /> : <ShinyContextDisplay />;
};

export const ComposerAction: FC = () => {
  return (
    // OPT-020 (Plan 186): at narrow widths (RStudio Viewer ~420 px with the sidebar open)
    // the controls wrap instead of overlapping. The control group is `display: contents`
    // so every control wraps individually and the send group (ml-auto) stays right-aligned
    // at the end of the last row. Nothing wraps at normal widths, so spacing is unchanged.
    <div className="aui-composer-action-wrapper relative flex flex-wrap items-center gap-x-1.5 gap-y-1">
      <div className="aui-composer-action-controls contents">
        <ComposerAddAttachment />
        <PermissionModeControl compact />
        <ModelPickerDialog />
        <ShinyComposerContext />
      </div>
      <div className="aui-composer-action-send ml-auto shrink-0">
        <ComposerSendGroup />
      </div>
    </div>
  );
};
