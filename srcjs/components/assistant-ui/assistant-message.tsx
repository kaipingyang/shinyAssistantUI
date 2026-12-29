import { useContext, useMemo, type FC, type ReactNode } from "react";
import {
  ActionBarMorePrimitive,
  ActionBarPrimitive,
  AuiIf,
  ErrorPrimitive,
  groupPartByType,
  MessagePrimitive,
  useAuiState,
} from "@assistant-ui/react";
import {
  CheckIcon,
  CopyIcon,
  DownloadIcon,
  MoreHorizontalIcon,
  RefreshCwIcon,
  ThumbsDownIcon,
  ThumbsUpIcon,
} from "lucide-react";
import { safeUrl as shinySafeUrl } from "@/helpers";
import { useShinyConfig } from "@/shiny-config-context";
import { MarkdownText } from "@/components/assistant-ui/markdown-text";
import {
  Reasoning,
  ReasoningContent,
  ReasoningRoot,
  ReasoningText,
  ReasoningTrigger,
} from "@/components/assistant-ui/reasoning";
import { useMessageFooterOverlay, useMessageFooterState } from "@/components/assistant-ui/virtualized-messages";
import { ToolFallback } from "@/components/assistant-ui/tool-fallback";
import { renderToolPart } from "@/tool-ui/registry";
import { toolRunKeys } from "@/tool-ui/tool-header";
import { ToolRun, ToolRunHeader } from "./tool-run";
import { messageRunKey, setRunOpen, useRunOpen, type RunInfo } from "@/tool-ui/tool-runs";
import { renderDataPart } from "@/generative/data-ui";
import { A2uiRuntimeView } from "@/a2ui/render";
import { askFormSummaryInfo, askFormSummaryShownByCard, type AskFormSummaryInfo } from "@/tool-ui/ask-user-form-result";
import { turnSummaryFor } from "@/turn-files";
import { TurnFilesCard, TurnRefsContext, useTurnFiles } from "./file-preview-ui";
import {
  classifyCanonicalPart,
  normalizeCanonicalA2uiPart,
} from "@/a2ui/protocol";
import { shinyAllowlist, GenerativeUiFallback } from "@/generative/allowlist";
import {
  ToolGroupContent,
  ToolGroupRoot,
  ToolGroupTrigger,
} from "@/components/assistant-ui/tool-group";
import { TooltipIconButton } from "@/components/assistant-ui/tooltip-icon-button";
import { cn } from "@/lib/utils";
import { ShinyTimestamp } from "./composer-footer";
import { ThreadComponentsContext } from "./thread-components-context";
import { MessageCliNotice } from "./cli-notice-divider";
import { BranchPicker } from "./user-message";

const MessageError: FC = () => {
  return (
    <MessagePrimitive.Error>
      <ErrorPrimitive.Root className="aui-message-error-root border-destructive bg-destructive/10 text-destructive dark:bg-destructive/5 mt-2 rounded-md border p-3 text-sm dark:text-red-200">
        <ErrorPrimitive.Message className="aui-message-error-message line-clamp-2" />
      </ErrorPrimitive.Root>
    </MessagePrimitive.Error>
  );
};

const BASE_GROUP_BY = groupPartByType({
  reasoning: ["group-chainOfThought", "group-reasoning"],
  "tool-call:present": [],
  "tool-call": ["group-chainOfThought", "group-tool"],
  "standalone-tool-call": [],
});

/**
 * Plan 205: inside a tool group, consecutive calls of the same tool (same parent)
 * form a `group-run:<tool>::<parent>` group, rendered by ToolRun as one row.
 */
function useToolRunGroupBy() {
  const parts = useAuiState((s) => s.message.parts);
  return useMemo(() => {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const keys = toolRunKeys(parts as any);
    const byPart = new Map<unknown, string>();
    parts.forEach((p, i) => { const k = keys[i]; if (k) byPart.set(p, k); });
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const fn = ((part: any, context: any) => {
      const path = BASE_GROUP_BY(part, context) ?? [];
      const key = byPart.get(part);
      return key && path.length === 2 && path[1] === "group-tool" ? [...path, key] : path;
    }) as typeof BASE_GROUP_BY;
    return fn;
  }, [parts]);
}

export const AssistantMessage: FC = () => {
  const {
    ToolFallback: ToolFallbackComponent = ToolFallback,
    ToolGroup,
    ReasoningGroup,
  } = useContext(ThreadComponentsContext);
  const toolRunGroupBy = useToolRunGroupBy();
  // Plan 205: runs of the same tool across single-tool messages.
  const runKey = useAuiState((s) => messageRunKey(
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    s.thread.messages as any, s.message.id,
  ));
  const runInfo = useMemo(() => (runKey ? JSON.parse(runKey) as RunInfo : null), [runKey]);
  const runOpen = useRunOpen(runInfo?.run);
  // 0.5.8.9003 / 0.5.8.9020: the turn's last row lists the files the turn changed
  // (its Edit/Write calls, its agents' and, after a git check, its commands').
  const turnSummary = useAuiState((s) => turnSummaryFor(
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    s.thread.messages as any, s.message.id, s.thread.isRunning,
  ));
  const isTurnEnd = useAuiState((s) => turnSummary?.endId === s.message.id);
  const turnFiles = useTurnFiles(turnSummary);
  const turnRefs = useMemo(
    () => (turnSummary ? { rows: turnFiles.rows, project: turnFiles.project } : null),
    [turnSummary, turnFiles.rows, turnFiles.project],
  );
  const {
    assistantTextSize = "medium",
    currentThreadId,
    dispatchA2uiAction,
  } = useShinyConfig();
  const hasActionableText = useAuiState((s) =>
    s.message.content.some(
      (part) => part.type === "text" && part.text.trim().length > 0,
    ),
  );
  // Plan 172: inside the message list only a turn's last row owns the footer, open on the
  // last turn and on hover/focus of an earlier turn. Outside the list keep the text-only footer.
  const footerState = useMessageFooterState();
  // 0.5.8.9006: a hover-only footer floats in the row gap (reserved by the list), so
  // showing or hiding it never changes the row's height.
  const footerOverlay = useMessageFooterOverlay();
  const showFooter = footerState === null ? hasActionableText : footerState === "open";

  // reserves space for action bar and compensates with `-mb` for consistent msg spacing
  // keeps hovered action bar from shifting layout (autohide doesn't support absolute positioning well)
  // for pt-[n] use -mb-[n + 6] & min-h-[n + 6] to preserve compensation
  const ACTION_BAR_PT = "pt-1.5";
  // Keep the action bar inside the contained root's paint box, then cancel its reserved space in flow.
  const ACTION_BAR_HEIGHT = `min-h-7.5 ${ACTION_BAR_PT}`;

  const renderCanonicalA2ui = (candidate: unknown): ReactNode | undefined => {
    const classification = classifyCanonicalPart(candidate);
    if (classification === "legacy") return undefined;
    const canonical = normalizeCanonicalA2uiPart(candidate);
    if (classification !== "valid" || !canonical) {
      return (
        <span data-slot="aui_a2ui_invalid" role="alert" className="text-destructive text-sm">
          Invalid A2UI surface
        </span>
      );
    }
    const marker = canonical.a2ui;
    const surface = (
      <div
        data-slot="aui_a2ui_surface"
        data-surface-id={marker.surfaceId}
        data-surface-epoch={marker.epoch}
        data-surface-revision={marker.revision}
      >
        <A2uiRuntimeView
          spec={canonical.spec}
          surfaceId={marker.surfaceId}
          operations={marker.snapshot}
          dispatch={dispatchA2uiAction && currentThreadId
            ? (action) => dispatchA2uiAction(currentThreadId, canonical, action)
            : undefined}
        />
      </div>
    );
    // 0.5.9.9006: an AskUserForm card that shows the answers itself hides the
    // read-only summary surface of the same form (the pending form stays).
    const summary = askFormSummaryInfo(marker.surfaceId, marker.snapshot);
    return summary ? <AskFormSummaryGate info={summary}>{surface}</AskFormSummaryGate> : surface;
  };

  return (
    <MessagePrimitive.Root
      data-slot="aui_assistant-message-root"
      data-role="assistant"
      data-tool-run={runInfo?.run}
      data-tool-run-role={runInfo?.role}
      data-tool-run-open={runInfo ? (runOpen ? "true" : "false") : undefined}
      className={cn(
        "fade-in slide-in-from-bottom-1 animate-in relative duration-150",
        showFooter && !footerOverlay && "-mb-7.5 pb-7.5",
      )}
    >
      <MessageCliNotice />
      <div
        data-slot="aui_assistant-message-content"
        data-assistant-text-size={assistantTextSize}
        className="text-foreground px-2 leading-relaxed wrap-break-word"
      >
        {runInfo?.role === "head" && (
          <ToolRunHeader
            name={runInfo.name}
            count={runInfo.count}
            running={runInfo.running}
            failed={runInfo.failed}
            results={runInfo.results}
            duration={runInfo.duration}
            open={runOpen}
            onToggle={() => setRunOpen(runInfo.run, !runOpen)}
            runId={runInfo.run}
            depth={runInfo.depth}
          />
        )}
        <TurnRefsContext.Provider value={turnRefs}>
        <MessagePrimitive.GroupedParts groupBy={toolRunGroupBy}>
          {({ part, children }) => {
            if (typeof part.type === "string" && part.type.startsWith("group-run:")) {
              return <ToolRun group={part as unknown as { indices: readonly number[] }}>{children}</ToolRun>;
            }
            switch (part.type) {
              case "group-chainOfThought":
                return <div data-slot="aui_chain-of-thought">{children}</div>;
              case "group-tool":
                if (ToolGroup) {
                  return <ToolGroup group={part}>{children}</ToolGroup>;
                }
                return (
                  <ToolGroupRoot variant="ghost">
                    <ToolGroupTrigger
                      count={part.indices.length}
                      active={part.status.type === "running"}
                    />
                    <ToolGroupContent>{children}</ToolGroupContent>
                  </ToolGroupRoot>
                );
              case "group-reasoning": {
                if (ReasoningGroup) {
                  return (
                    <ReasoningGroup group={part}>{children}</ReasoningGroup>
                  );
                }
                const running = part.status.type === "running";
                return (
                  <ReasoningRoot streaming={running}>
                    <ReasoningTrigger active={running} />
                    <ReasoningContent aria-busy={running}>
                      <ReasoningText>{children}</ReasoningText>
                    </ReasoningContent>
                  </ReasoningRoot>
                );
              }
              case "text":
                return (
                  <div
                    data-slot="aui_assistant-text"
                    data-text-size={assistantTextSize}
                    className="[&_.aui-md-h1]:text-[1.25em] [&_.aui-md-h2]:text-[1.125em] [&_.aui-md-h3]:text-[1em] [&_.aui-md-h4]:text-[1em] [&_.aui-md-h5]:text-[0.875em] [&_.aui-md-h6]:text-[0.875em]"
                  >
                    <MarkdownText />
                  </div>
                );
              case "reasoning":
                return <Reasoning {...part} />;
              case "tool-call": {
                const a2ui = renderCanonicalA2ui(part);
                return a2ui ?? part.toolUI ?? renderToolPart(part, ToolFallbackComponent);
              }
              case "data":
                // Plan 47 A0 — R-driven Data UI: look up our own component table by
                // the data-event name (NOT part.dataRendererUI, which needs an unwired scope).
                return renderDataPart(part as unknown as { name?: string; data?: unknown });
              case "generative-ui": {
                const a2ui = renderCanonicalA2ui(part);
                if (a2ui) return a2ui;
                // Legacy one-shot Generative UI keeps its original allowlist.
                return (
                  <MessagePrimitive.GenerativeUI
                    components={shinyAllowlist as never}
                    Fallback={GenerativeUiFallback}
                  />
                );
              }
              case "indicator":
                return (
                  <span
                    data-slot="aui_assistant-message-indicator"
                    className="animate-pulse font-sans"
                    aria-label="Assistant is working"
                  >
                    {"●"}
                  </span>
                );
              case "source": {
                // eslint-disable-next-line @typescript-eslint/no-explicit-any
                const p = part as any;
                const href = p.url ? shinySafeUrl(p.url) : null;
                const label = p.title || p.url || "source";
                return (
                  <span className="aui-source-cite bg-muted text-muted-foreground me-1 mb-1 inline-flex items-center gap-1 rounded-full border px-2 py-0.5 text-xs" data-source-url={p.url ?? ""}>
                    {href ? <a href={href} target="_blank" rel="noopener noreferrer" className="text-inherit no-underline">{label}</a> : <span>{label}</span>}
                  </span>
                );
              }
              case "image":
                // eslint-disable-next-line @typescript-eslint/no-explicit-any
                return <img src={(part as any).image} alt="assistant image" className="aui-message-image my-1 max-w-full rounded-lg border" />;
              default:
                return null;
            }
          }}
        </MessagePrimitive.GroupedParts>
        </TurnRefsContext.Provider>
        <MessageError />
        {isTurnEnd && <TurnFilesCard summary={turnSummary} />}
      </div>

      {showFooter && (
        <div
          data-slot="aui_assistant-message-footer"
          data-footer-overlay={footerOverlay ? "true" : undefined}
          className={cn(
            "ms-2 flex items-center",
            ACTION_BAR_HEIGHT,
            footerOverlay && "absolute start-0 top-full z-10",
          )}
        >
          <BranchPicker />
          <AssistantActionBar
            copy={hasActionableText}
            autohide={footerState === null ? "not-last" : "never"}
          />
          {hasActionableText && <ShinyTimestamp />}
        </div>
      )}
    </MessagePrimitive.Root>
  );
};

const AssistantActionBar: FC<{
  /** A tool-only turn end has nothing to copy or export (Plan 172). */
  copy?: boolean;
  autohide?: "not-last" | "never";
}> = ({ copy = true, autohide = "not-last" }) => {
  return (
    <ActionBarPrimitive.Root
      hideWhenRunning
      autohide={autohide}
      className="aui-assistant-action-bar-root text-muted-foreground animate-in fade-in col-start-3 row-start-2 -ms-1 flex gap-1 duration-200"
    >
      {copy && <ActionBarPrimitive.Copy asChild>
        <TooltipIconButton tooltip="Copy">
          <AuiIf condition={(s) => s.message.isCopied}>
            <CheckIcon className="animate-in zoom-in-50 fade-in duration-200 ease-out" />
          </AuiIf>
          <AuiIf condition={(s) => !s.message.isCopied}>
            <CopyIcon className="animate-in zoom-in-75 fade-in duration-150" />
          </AuiIf>
        </TooltipIconButton>
      </ActionBarPrimitive.Copy>}
      <ActionBarPrimitive.Reload asChild>
        <TooltipIconButton tooltip="Refresh">
          <RefreshCwIcon />
        </TooltipIconButton>
      </ActionBarPrimitive.Reload>
      <AuiIf condition={(s) => s.thread.capabilities.feedback}>
        <ActionBarPrimitive.FeedbackPositive asChild>
          <TooltipIconButton
            tooltip="Good response"
            className="aui-feedback-positive data-[submitted]:text-green-600"
          >
            <ThumbsUpIcon />
          </TooltipIconButton>
        </ActionBarPrimitive.FeedbackPositive>
      </AuiIf>
      <AuiIf condition={(s) => s.thread.capabilities.feedback}>
        <ActionBarPrimitive.FeedbackNegative asChild>
          <TooltipIconButton
            tooltip="Bad response"
            className="aui-feedback-negative data-[submitted]:text-red-600"
          >
            <ThumbsDownIcon />
          </TooltipIconButton>
        </ActionBarPrimitive.FeedbackNegative>
      </AuiIf>
      {copy && <ActionBarMorePrimitive.Root>
        <ActionBarMorePrimitive.Trigger asChild>
          <TooltipIconButton
            tooltip="More"
            className="data-[state=open]:bg-accent"
          >
            <MoreHorizontalIcon />
          </TooltipIconButton>
        </ActionBarMorePrimitive.Trigger>
        <ActionBarMorePrimitive.Content
          side="bottom"
          align="start"
          sideOffset={6}
          className="aui-action-bar-more-content bg-popover/95 text-popover-foreground data-[state=open]:fade-in-0 data-[state=open]:zoom-in-95 data-[state=open]:animate-in data-[state=closed]:fade-out-0 data-[state=closed]:zoom-out-95 data-[state=closed]:animate-out data-[side=bottom]:slide-in-from-top-2 data-[side=left]:slide-in-from-right-2 data-[side=right]:slide-in-from-left-2 data-[side=top]:slide-in-from-bottom-2 z-50 min-w-[8rem] overflow-hidden rounded-xl border p-1.5 shadow-lg backdrop-blur-sm"
        >
          <ActionBarPrimitive.ExportMarkdown asChild>
            <ActionBarMorePrimitive.Item className="aui-action-bar-more-item hover:bg-accent hover:text-accent-foreground focus:bg-accent focus:text-accent-foreground flex cursor-pointer items-center gap-2 rounded-lg px-2.5 py-1.5 text-sm outline-none select-none">
              <DownloadIcon className="size-4" />
              Export as Markdown
            </ActionBarMorePrimitive.Item>
          </ActionBarPrimitive.ExportMarkdown>
        </ActionBarMorePrimitive.Content>
      </ActionBarMorePrimitive.Root>}
    </ActionBarPrimitive.Root>
  );
};

// 0.5.9.9006: renders the AskUserForm summary only when no settled card in the
// thread already shows that form's answers.
function AskFormSummaryGate({ info, children }: { info: AskFormSummaryInfo; children: ReactNode }) {
  const shown = useAuiState((s) => askFormSummaryShownByCard(info, s.thread.messages as readonly unknown[]));
  return shown ? null : <>{children}</>;
}
