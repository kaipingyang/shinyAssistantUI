// 共享工具卡"外壳":chrome(Root/Trigger/Content)+ 参数视图 + 结果 + 审批门禁 + 子agent
// 缩进 + 决策记忆。ShinyToolFallback(默认审批体)和各 per-tool 交互组件(如 AskUserQuestion)
// 都复用它,交互体经 `approvalBody` 插槽注入 —— 这是官方"per-message inline tool render
// override"模式的落地(替代已 deprecated 的 makeAssistantToolUI/useAssistantToolUI 注册表)。
import { useContext, useState, useEffect, useLayoutEffect, useMemo, useRef, type ReactNode, type RefObject, type UIEvent } from "react";
import { ApprovalDockRoleContext } from "@/approval-dock-context";
import { dockableTool } from "@/approval-dock";
import { PreviewFileButton, useFilePreview, usePreviewableFile } from "@/components/assistant-ui/file-preview-ui";
import { fileChangesFromParts, toolFilePath } from "@/file-preview";
import { useThreadViewport, type ToolCallMessagePartProps } from "@assistant-ui/react";
import { ToolFallback, type ToolHeader } from "@/components/assistant-ui/tool-fallback";
import { toolHeaderName, toolKind, toolResultSummary } from "./tool-header";
import { SendMessageResult, ShinyToolResult } from "@/shiny-tool-result";
import { computeToolDepth, toolHistoryDefaultOpen, toolCallSummary, isPreviewImagePath } from "@/helpers";
import { hasDedicatedToolView, resolveToolView } from "@/tool-views/resolve";
import { ToolArgsView } from "@/tool-views/ToolArgsView";
import { useShinyConfig } from "@/shiny-config-context";
import { resolveApprovalHandler } from "@/approval-registry";
import {
  SearchIcon, DatabaseIcon, CodeIcon, FileTextIcon, GlobeIcon, TerminalIcon,
  WrenchIcon, FolderIcon, PencilIcon, BookOpenIcon, ZapIcon, ExternalLinkIcon,
  LoaderCircleIcon,
  type LucideIcon,
} from "lucide-react";
import { useOpeningFile } from "@/hooks/use-opening-file";
import { followTargetScrollTop, isAwayFromNativeBottom, isViewportFollowing } from "@/viewport-bottom";
import { isLazyToolResultDescriptor, useLazyToolResult } from "@/lazy-tool-result";
import { useLazyFullText } from "@/lazy-full-text";
import { NEAR_VIEWPORT_MARGIN, threadScrollRoot } from "@/viewport-roots";

// Plan 179: lazy arguments / full results load only once the card is near the
// viewport (sticky: never unloads). Without IntersectionObserver, load at once.
function useNearViewport(ref: RefObject<HTMLElement | null>, enabled: boolean): boolean {
  const [near, setNear] = useState(() => typeof IntersectionObserver === "undefined");
  useEffect(() => {
    const element = ref.current;
    if (!enabled || near || !element || typeof IntersectionObserver === "undefined") return;
    const observer = new IntersectionObserver((entries) => {
      if (entries.some((entry) => entry.isIntersecting)) setNear(true);
    }, { root: threadScrollRoot(element), rootMargin: NEAR_VIEWPORT_MARGIN });
    observer.observe(element);
    return () => observer.disconnect();
  }, [ref, enabled, near]);
  return near;
}

const parseArgsObject = (text: string | null): Record<string, unknown> | undefined => {
  if (text === null) return undefined;
  try {
    const value = JSON.parse(text) as unknown;
    return value && typeof value === "object" && !Array.isArray(value)
      ? value as Record<string, unknown> : undefined;
  } catch {
    return undefined;
  }
};

// annotations.icon(lucide 名)→ 组件,对齐 v0.1.0 的 per-tool 图标。
const TOOL_ICONS: Record<string, LucideIcon> = {
  search: SearchIcon, database: DatabaseIcon, code: CodeIcon, file: FileTextIcon,
  "file-text": FileTextIcon, globe: GlobeIcon, terminal: TerminalIcon, bash: TerminalIcon,
  wrench: WrenchIcon, folder: FolderIcon, pencil: PencilIcon, edit: PencilIcon,
  read: BookOpenIcon, zap: ZapIcon,
};

// 模块级 toolCallId→parentToolCallId 注册表(按 inputId 命名空间隔离多 widget),
// 供 computeToolDepth 计算子agent嵌套缩进(对齐 v0.1.0)。
const _parentRegistry = new Map<string, string | null | undefined>();
export const _regKey = (inputId: string | undefined, id: string) => `${inputId ?? "_"}::${id}`;

// 审批决策注册表：按 inputId::toolCallId 记住 approved/denied，使工具卡在结果到达后
// 重渲染/重挂载时不丢失"✓ Approved"指示。
const _decisionRegistry = new Map<string, "approved" | "denied">();
const _decisionOptsRegistry = new Map<string, ToolDecideOpts>();

const _openRegistry = new Map<string, boolean>();
export type ToolScrollState = {
  scrollTop: number;
  scrollLeft: number;
  atBottom: boolean;
  atRight: boolean;
};
const MAX_TOOL_SCROLL_STATES = 512;
const _scrollRegistry = new Map<string, ToolScrollState>();

export const _toolScrollKey = (
  inputId: string | undefined,
  threadId: string,
  toolCallId: string,
) => _regKey(inputId, `${threadId}::${toolCallId}`);

export function _rememberToolScrollState(key: string, state: ToolScrollState) {
  _scrollRegistry.delete(key);
  _scrollRegistry.set(key, state);
  while (_scrollRegistry.size > MAX_TOOL_SCROLL_STATES) {
    const oldest = _scrollRegistry.keys().next().value;
    if (oldest === undefined) break;
    _scrollRegistry.delete(oldest);
  }
}
export const _toolScrollStateCountForTests = () => _scrollRegistry.size;

// Plan 178: a card whose argument regions have a remembered inner scroll position
// renders fully, so the saved scrollTop is restored exactly (never into a placeholder).
export function _hasSavedArgsScroll(registryKey: string): boolean {
  const prefix = `${registryKey}::`;
  for (const key of _scrollRegistry.keys()) {
    if (key.startsWith(prefix) && key !== `${prefix}result`) return true;
  }
  return false;
}

export function _clearToolCardStateForTests() {
  _parentRegistry.clear();
  _decisionRegistry.clear();
  _decisionOptsRegistry.clear();
  _openRegistry.clear();
  _scrollRegistry.clear();
}

export type ToolDecideOpts = {
  updatedInput?: Record<string, unknown>;
  suggestionIdx?: number;
  suggestionIdxs?: number[];
  customMessage?: string;
  answers?: Record<string, string | string[]>;
};

type ToolCardOptions = {
  collapseOnSettle?: boolean;
  completedDefaultOpen?: boolean;
  pendingDefaultOpen?: boolean;
  /** 0.5.8.9059: open when the user decides and when the result arrives (AskUserQuestion). */
  openOnSettle?: boolean;
  /** 0.5.9.9002: open while pending and after the result, live and from history (AskUserForm). */
  alwaysOpen?: boolean;
};

// 共享工具卡状态 + 审批决策派发(供外壳与各交互体消费)。
/** Plan 205: depth of a known tool call (for a merged run's header indent). */
export function toolDepthOf(inputId: string | undefined, toolCallId: string): number {
  const scoped = new Map<string, string | null | undefined>();
  const prefix = `${inputId ?? "_"}::`;
  for (const [k, v] of _parentRegistry) {
    if (k.startsWith(prefix)) scoped.set(k.slice(prefix.length), v);
  }
  return computeToolDepth(toolCallId, scoped);
}

export function useToolCard(props: ToolCallMessagePartProps, options: ToolCardOptions = {}) {
  const { toolName, args, argsText, result, status, timing, artifact, toolCallId } = props;
  const ann = artifact as Record<string, unknown> | undefined;
  const pending = result === undefined;
  const needsApproval = ann?.requiresApproval === true;
  const editLikeTool = toolName === "Edit" || toolName === "MultiEdit" || toolName === "Write";
  const pendingForcedClosed = options.pendingDefaultOpen === false && pending;
  const defaultOpen = options.alwaysOpen
    ? true
    : pendingForcedClosed
    ? false
    : options.completedDefaultOpen === false && !pending
      ? false
      : options.completedDefaultOpen === true && !pending
        ? true
        : toolHistoryDefaultOpen(
        ann as { defaultOpen?: boolean } | undefined,
        status?.type === "requires-action" || (pending && needsApproval) || editLikeTool,
      );
  const resultType = (ann?.resultType as string | undefined) ?? "auto";
  const resultLang = (ann?.resultLang as string | undefined) ?? "text";
  const isServerTool = ann?.serverTool === true;
  const isError = (status?.type === "incomplete") || ann?.isError === true;
  // Plan 205: live errors arrive on part.isError. They count as failed for the header,
  // the run summary and attention only; the expanded body renders exactly as before.
  const failed = isError || (props as { isError?: boolean }).isError === true;

  const { currentThreadId } = useShinyConfig();
  const threadId = currentThreadId ??
    (typeof ann?.threadId === "string" ? ann.threadId : "unscoped");
  const registryKey = _toolScrollKey(
    ann?.inputId as string | undefined,
    threadId,
    toolCallId,
  );
  const [decisionState, setDecision] = useState<null | "approved" | "denied">(
    () =>
      _decisionRegistry.get(registryKey) ??
      (ann?.approvalResult as "approved" | "denied" | undefined) ??
      null,
  );
  // 0.5.9.9008: the dock's copy of a card may decide; the list's copy follows.
  const decision = decisionState ??
    _decisionRegistry.get(registryKey) ??
    (ann?.approvalResult as "approved" | "denied" | undefined) ??
    null;
  const [decisionOpts, setDecisionOpts] = useState<ToolDecideOpts | undefined>(
    () => _decisionOptsRegistry.get(registryKey),
  );
  // 0.5.9.9008: while the dock shows a request, the list keeps the card closed with
  // a one-line row, so answering it does not change the list's height. The dock's
  // copy neither reads nor writes the remembered open state.
  const dockRole = useContext(ApprovalDockRoleContext);
  const dockable = needsApproval && dockableTool(toolName);
  const docked = dockRole === "list" && dockable && pending && decision === null;
  const [open, setOpenState] = useState(() => {
    if (dockRole === "dock") return defaultOpen;
    const remembered = _openRegistry.get(registryKey);
    if (remembered !== undefined) return remembered;
    if (docked) {
      _openRegistry.set(registryKey, false);
      return false;
    }
    return defaultOpen;
  });
  const applyOpen = (next: boolean) => {
    if (dockRole !== "dock") _openRegistry.set(registryKey, next);
    setOpenState(next);
  };
  // 0.5.9.9021: a list row that waited for the dock stays closed while the user
  // answers (its height does not change); when the tool's result arrives, a
  // main-conversation card opens as it did before 0.5.9.9008, so the result is
  // visible. Background agents' cards stay closed (they sit higher in the list).
  const waitedInDock = useRef(false);
  const userToggled = useRef(false);
  if (docked) waitedInDock.current = true;
  const setOpen = (next: boolean) => {
    userToggled.current = true;
    applyOpen(next);
  };
  useEffect(() => {
    if (pending || !waitedInDock.current) return;
    waitedInDock.current = false;
    if (userToggled.current || ann?.backgroundApproval === true) return;
    if (options.collapseOnSettle || options.pendingDefaultOpen === false) return;
    applyOpen(true);
  }, [pending]);
  const awaitingDecision = pending && needsApproval && decision === null;
  const wasAwaitingDecision = useRef(awaitingDecision);
  const settlementClosed = useRef(false);
  useEffect(() => {
    if (awaitingDecision) {
      settlementClosed.current = false;
      if (options.pendingDefaultOpen !== false && !(dockRole === "list" && dockable)) applyOpen(true);
    } else if (options.collapseOnSettle && wasAwaitingDecision.current && !settlementClosed.current) {
      settlementClosed.current = true;
      applyOpen(false);
    } else if (options.openOnSettle && wasAwaitingDecision.current && !settlementClosed.current) {
      settlementClosed.current = true;
      applyOpen(true);
    }
    wasAwaitingDecision.current = awaitingDecision;
  }, [awaitingDecision, options.collapseOnSettle, options.openOnSettle, options.pendingDefaultOpen]);

  const argsSummary = toolCallSummary(toolName, args);
  const displayTitle = argsSummary ? `${toolName}(${argsSummary})` : toolName;
  // Plan 205: CLI-style header. aria-label keeps displayTitle; only the visible text changes.
  const header: ToolHeader = {
    kind: toolKind(toolName),
    name: toolHeaderName(toolName),
    args: argsSummary || undefined,
    summary: toolResultSummary(toolName, args, result, failed, pending, ann),
    failed,
  };

  const iconName = (ann?.icon as string | undefined)?.toLowerCase();
  const ToolIcon = iconName ? TOOL_ICONS[iconName] : undefined;

  const inputIdAnno = ann?.inputId as string | undefined;
  const parentToolCallId = ann?.parentToolCallId as string | null | undefined;
  _parentRegistry.set(_regKey(inputIdAnno, toolCallId), parentToolCallId);
  const depth = (() => {
    const scoped = new Map<string, string | null | undefined>();
    const prefix = `${inputIdAnno ?? "_"}::`;
    for (const [k, v] of _parentRegistry) {
      if (k.startsWith(prefix)) scoped.set(k.slice(prefix.length), v);
    }
    return computeToolDepth(toolCallId, scoped);
  })();

  // file_path, then notebook_path (0.5.8.9043: NotebookEdit), then path.
  const filePath = toolFilePath(args) ?? undefined;

  const decide = (approved: boolean, opts?: ToolDecideOpts) => {
    // Persist before dispatch: the message update can remount this card.
    if (options.collapseOnSettle) applyOpen(false);
    if (options.openOnSettle) applyOpen(true);
    resolveApprovalHandler(ann?.inputId as string | undefined)?.(toolCallId, approved, opts);
    _decisionRegistry.set(registryKey, approved ? "approved" : "denied");
    if (opts) _decisionOptsRegistry.set(registryKey, opts);
    else _decisionOptsRegistry.delete(registryKey);
    setDecisionOpts(opts);
    setDecision(approved ? "approved" : "denied");
  };

  const displayArgs = (() => {
    if (!args || typeof args !== "object" || Array.isArray(args)) return args;
    if (decisionOpts?.answers) return { ...args, answers: decisionOpts.answers };
    if (decisionOpts?.updatedInput) return { ...args, ...decisionOpts.updatedInput };
    return args;
  })();

  return {
    toolName, toolCallId, args, displayArgs, decisionOpts, argsText, result, status, timing, ann, registryKey,
    pending, needsApproval, decision, decide, depth, open, setOpen, docked, dockRole,
    displayTitle, header, resultType, resultLang, isError, failed, isServerTool, filePath, ToolIcon, iconName,
  };
}

export type ToolCard = ReturnType<typeof useToolCard>;

// 工具卡外壳:头部(图标/server badge/文件路径)+ 折叠 chrome(参数 + 结果)+ 审批区
// (pending && needsApproval && 未决策 时显示 meta + 传入的 approvalBody)+ 决策指示。
export function ToolCardFrame({ card, approvalBody, resultBody, hideDecision, hideArgs }: {
  card: ToolCard;
  approvalBody?: ReactNode;
  /** 0.5.8.9059: replaces the Result block once the call has a result (null = none). */
  resultBody?: ReactNode;
  /** 0.5.8.9059: the card body shows the decision itself (AskUserQuestion). */
  hideDecision?: boolean;
  /** 0.5.9.9005: the card shows no argument block (a settled AskUserForm). */
  hideArgs?: boolean;
}) {
  const { onOpenFile, lazyToolResults, lazyFullText } = useShinyConfig();
  const { opening, failed, open: openFile } = useOpeningFile(onOpenFile);
  const filePreview = useFilePreview();
  const {
    toolName, displayArgs, argsText, result, status, timing, ann, registryKey,
    pending, needsApproval, decision, depth, open, setOpen,
    displayTitle, header, resultType, resultLang, isError, failed: cardFailed, isServerTool, filePath, ToolIcon, iconName,
  } = card;
  const lazyDescriptor = isLazyToolResultDescriptor(result) && result.toolCallId === card.toolCallId
    ? result
    : undefined;
  const lazyResult = useLazyToolResult(
    lazyToolResults,
    lazyDescriptor,
    open,
    lazyDescriptor?.threadId ?? "",
    card.toolCallId,
  );
  const rootRef = useRef<HTMLDivElement>(null);
  // 0.5.8.9003 (LOCAL-016): this call's own change, for the Files tab's diff view.
  const previewChange = useMemo(() => fileChangesFromParts([{
    type: "tool-call", toolName, args: card.args, result, isError: cardFailed,
  }])[0], [toolName, card.args, result, cardFailed]);
  // Plan 179 (OPT-005): large args / html-table-image results arrive as descriptors.
  const lazyArgsDescriptor = isLazyToolResultDescriptor(ann?.lazyArgs) &&
    ann.lazyArgs.toolCallId === `${card.toolCallId}::args`
    ? ann.lazyArgs
    : undefined;
  const fullResultDescriptor = isLazyToolResultDescriptor(result) &&
    result.toolCallId === `${card.toolCallId}::full`
    ? result
    : undefined;
  // 0.5.8.9043: the file's Open / Preview buttons sit in the title row (the separate
  // path row is gone); the full path is the name's tooltip and clicking the name opens it.
  // An image the Files tab can show previews instead (RStudio's editor refuses binary
  // files; same rule as the inline references in 0.5.8.9040).
  const previewable = usePreviewableFile(filePath ?? "");
  const imagePreview = !!filePath && previewable && isPreviewImagePath(filePath);
  const headerFile = filePath && onOpenFile ? {
    path: filePath,
    onOpen: imagePreview
      ? () => filePreview?.open(filePath, previewChange ? { change: previewChange } : {})
      : () => openFile(filePath),
  } : undefined;
  const fileActions = headerFile ? (
    <>
      {!imagePreview && (
        <button
          type="button"
          data-open-file={filePath}
          data-file-open-state={opening ? "opening" : failed ? "failed" : "idle"}
          aria-busy={opening}
          aria-label={opening ? `Opening ${filePath}` : failed ? `Could not open ${filePath}. Retry` : `Open ${filePath} in RStudio`}
          title={opening ? `Opening ${filePath}…` : failed ? `Could not open ${filePath}. Click to retry.` : `Open ${filePath} in RStudio`}
          onClick={(event) => { event.stopPropagation(); openFile(filePath!); }}
          className={"border-border bg-background hover:text-foreground hover:border-[var(--aui-link-color)] inline-flex h-[22px] w-6 shrink-0 items-center justify-center rounded-md border transition-colors " +
            (failed ? "text-destructive" : "text-muted-foreground")}
        >
          {opening
            ? <LoaderCircleIcon aria-hidden="true" className="size-3.5 animate-spin" />
            : <ExternalLinkIcon aria-hidden="true" className="size-3.5" />}
        </button>
      )}
      <PreviewFileButton path={filePath!} change={previewChange} />
    </>
  ) : undefined;
  const nearViewport = useNearViewport(rootRef, !!(lazyArgsDescriptor || fullResultDescriptor));
  const lazyArgs = useLazyFullText(lazyFullText, lazyArgsDescriptor, open && nearViewport);
  const fullResult = useLazyFullText(lazyFullText, fullResultDescriptor, open && nearViewport);
  const fullArgs = useMemo(() => parseArgsObject(lazyArgs.text), [lazyArgs.text]);
  const viewArgs = (() => {
    if (!fullArgs) return displayArgs;
    const opts = card.decisionOpts;
    if (opts?.answers) return { ...fullArgs, answers: opts.answers };
    if (opts?.updatedInput) return { ...fullArgs, ...opts.updatedInput };
    return fullArgs;
  })();
  const argsView = resolveToolView(
    toolName, viewArgs, fullArgs ? lazyArgs.text ?? argsText : argsText, ann,
  );
  const argsPending = !!lazyArgsDescriptor && !fullArgs;
  const objectFields = !hasDedicatedToolView(toolName, ann);
  const pointerRegionRef = useRef<string | null>(null);
  const upwardIntentRegionsRef = useRef(new Set<string>());
  const regionTarget = (target: EventTarget | null): HTMLElement | null =>
    target instanceof HTMLElement
      ? target.closest<HTMLElement>("[data-tool-scroll-region]")
      : null;
  const suspendRegionFollow = (target: EventTarget | null) => {
    const region = regionTarget(target);
    const name = region?.dataset.toolScrollRegion;
    if (!region || !name) return;
    const key = `${registryKey}::${name}`;
    const previous = _scrollRegistry.get(key) ?? {
      scrollTop: region.scrollTop, scrollLeft: region.scrollLeft,
      atBottom: true, atRight: true,
    };
    _rememberToolScrollState(key, { ...previous, scrollTop: region.scrollTop, atBottom: false });
    upwardIntentRegionsRef.current.add(key);
  };
  const captureScroll = (event: UIEvent<HTMLDivElement>) => {
    const target = event.target as HTMLElement;
    const region = target.dataset.toolScrollRegion;
    if (!region) return;
    const key = `${registryKey}::${region}`;
    const previous = _scrollRegistry.get(key);
    const maxTop = Math.max(0, target.scrollHeight - target.clientHeight);
    const maxLeft = Math.max(0, target.scrollWidth - target.clientWidth);
    const atBottomNow = maxTop - target.scrollTop <= 2;
    const explicitUp = upwardIntentRegionsRef.current.delete(key) ||
      (pointerRegionRef.current === key && previous !== undefined &&
        target.scrollTop < previous.scrollTop - 1);
    _rememberToolScrollState(key, {
      scrollTop: target.scrollTop,
      scrollLeft: target.scrollLeft,
      // A delayed programmatic scroll event can arrive after content grew again.
      // Preserve the prior follow latch unless the user explicitly moved upward;
      // reaching the bottom always reattaches.
      atBottom: explicitUp ? false : atBottomNow ? true : (previous?.atBottom ?? false),
      atRight: maxLeft - target.scrollLeft <= 2,
    });
    if (region === "result" && lazyDescriptor && maxTop - target.scrollTop <= 128) {
      lazyResult.requestNext();
    }
  };
  const liveScroll = pending || ann?.argsStreaming === true || lazyResult.snapshot.loading;
  // The render that ends a live phase also carries its final content (e.g. a lazy
  // chunk lands as loading flips false), so it must still honour the bottom latch.
  const wasLiveRef = useRef(liveScroll);
  useLayoutEffect(() => {
    const root = rootRef.current;
    const follow = liveScroll || wasLiveRef.current;
    wasLiveRef.current = liveScroll;
    if (!root) return;
    for (const target of root.querySelectorAll<HTMLElement>("[data-tool-scroll-region]")) {
      const region = target.dataset.toolScrollRegion;
      if (!region) continue;
      const key = `${registryKey}::${region}`;
      let saved = _scrollRegistry.get(key);
      if (!saved && liveScroll) {
        saved = { scrollTop: 0, scrollLeft: 0, atBottom: true, atRight: true };
        _rememberToolScrollState(key, saved);
      }
      if (!saved) continue;
      target.scrollTop = saved.atBottom && follow
        ? Math.max(0, target.scrollHeight - target.clientHeight)
        : saved.scrollTop;
      target.scrollLeft = saved.atRight
        ? Math.max(0, target.scrollWidth - target.clientWidth)
        : saved.scrollLeft;
    }
  });

  // Markdown's progressive renderer can grow after this card's own layout
  // effect has completed. Observe the real content boxes (not only the capped
  // scroll container) so every later height step follows while pinned.
  useEffect(() => {
    const root = rootRef.current;
    if (!root || !liveScroll || typeof ResizeObserver === "undefined") return;
    const observers: ResizeObserver[] = [];
    for (const target of root.querySelectorAll<HTMLElement>("[data-tool-scroll-region]")) {
      const region = target.dataset.toolScrollRegion;
      if (!region) continue;
      const key = `${registryKey}::${region}`;
      if (!_scrollRegistry.has(key)) {
        _rememberToolScrollState(key, { scrollTop: 0, scrollLeft: 0, atBottom: true, atRight: true });
      }
      const observer = new ResizeObserver(() => {
        const saved = _scrollRegistry.get(key);
        if (!saved?.atBottom) return;
        target.scrollTop = Math.max(0, target.scrollHeight - target.clientHeight);
        saved.scrollTop = target.scrollTop;
      });
      observer.observe(target);
      for (const child of target.children) observer.observe(child);
      observers.push(observer);
    }
    return () => {
      for (const observer of observers) observer.disconnect();
    };
  }, [liveScroll, registryKey]);

  // 审批卡只在用户原本跟随底部时主动 reveal；如果用户正在上方阅读历史，
  // 不再用无条件 scrollIntoView 把视口劫持回来。审批完成后再次滚到底，
  // 让后续 tool/text stream 重新进入 assistant-ui 的 auto-follow 状态。
  const showApproval = pending && needsApproval && decision === null && !card.docked;
  // ExternalStore marks earlier assistant messages complete when a newer tool
  // message is appended. A tool without a result is still running; preserve
  // requires-action/incomplete, but never present a pending sibling as done.
  const triggerStatus = pending && (!status || status.type === "complete")
    ? ({ type: "running" } as const)
    : status;
  const approvalRef = useRef<HTMLDivElement>(null);
  const viewport = useThreadViewport({ optional: true });
  const scrollToBottom = viewport?.scrollToBottom;
  const previousShowApprovalRef = useRef(false);
  const approvalWasFollowingRef = useRef(false);
  useLayoutEffect(() => {
    // 0.5.9.9008: the dock sits in the footer; it never scrolls the thread.
    if (card.dockRole === "dock") return;
    const justOpened = showApproval && !previousShowApprovalRef.current;
    const justSettled = !showApproval && previousShowApprovalRef.current && decision !== null;
    previousShowApprovalRef.current = showApproval;
    // Native bottom, same rule as the thread's follow logic: assistant-ui >= 0.15.30
    // counts the sticky footer as "at bottom", which would pull a reader down.
    const outer = rootRef.current?.closest<HTMLElement>("[data-slot=aui_thread-viewport]");
    // Plan 190: the thread's follow intent (cleared only by scrolling up); the 8 px
    // native-bottom rule is the fallback outside the thread (it lags while streaming).
    const following = outer
      ? (isViewportFollowing(outer) ?? !isAwayFromNativeBottom(outer))
      : false;
    if (justOpened) approvalWasFollowingRef.current = following;
    if (!((justOpened && following) || (justSettled && approvalWasFollowingRef.current))) return;
    if (!outer) {
      if (!scrollToBottom) return;
      const scroll = scrollToBottom;
      const fallback = window.setTimeout(() => scroll({ behavior: "smooth" }), 50);
      return () => window.clearTimeout(fallback);
    }
    // Reveal: the bottom, capped so the approval block stays below the sticky
    // question header when cards keep arriving after it (followTargetScrollTop).
    const id = window.setTimeout(() => {
      outer.scrollTo({ top: followTargetScrollTop(outer), behavior: "smooth" });
    }, 50);
    return () => window.clearTimeout(id);
  }, [showApproval, decision, scrollToBottom]);

  return (
    <div
      ref={rootRef}
      onScrollCapture={captureScroll}
      onWheelCapture={(event) => {
        if (event.deltaY < 0) suspendRegionFollow(event.target);
      }}
      onKeyDownCapture={(event) => {
        if (["PageUp", "ArrowUp", "Home"].includes(event.key)) {
          suspendRegionFollow(event.target);
        }
      }}
      onPointerDownCapture={(event) => {
        const target = regionTarget(event.target);
        const region = target?.dataset.toolScrollRegion;
        pointerRegionRef.current = target && region ? `${registryKey}::${region}` : null;
      }}
      onPointerUpCapture={() => { pointerRegionRef.current = null; }}
      onPointerCancelCapture={() => { pointerRegionRef.current = null; }}
      className="aui-shiny-tool"
      data-tool-depth={depth}
      data-tool-name={toolName}
      // 0.5.8.9052: a closed run hides every card except one waiting for the user's
      // approval. Running, failed and decided cards used to stay out, so closing
      // "Bash ×2 · 2 failed" left both cards showing; the run header shows the
      // spinner and the failure count instead.
      data-tool-attention={showApproval ? "true" : undefined}
      // 0.5.8.9005: indentation and the rails are drawn in CSS from --aui-tool-depth.
      style={depth > 0 ? ({ "--aui-tool-depth": Math.min(depth, 4) } as React.CSSProperties) : undefined}
    >
      {(isServerTool || ToolIcon) && (
        <div className="mb-1 flex items-center gap-1.5">
          {ToolIcon && <ToolIcon className="text-muted-foreground size-3.5 shrink-0" data-tool-icon={iconName} />}
          {isServerTool && (
            <span
              data-server-tool
              className="aui-server-tool-badge inline-flex w-fit items-center gap-1 rounded bg-primary/10 px-1.5 py-0.5 text-[10px] font-medium text-primary"
            >
              🌐 server tool
            </span>
          )}
        </div>
      )}
      <ToolFallback.Root open={open} onOpenChange={setOpen}>
        <ToolFallback.Trigger toolName={displayTitle} status={triggerStatus} timing={timing} header={header}
          file={headerFile} actions={fileActions} />
        <ToolFallback.Content>
          {!hideArgs && lazyArgsDescriptor && argsPending && (
            <p
              data-lazy-args={lazyArgs.error ? "error" : "loading"}
              role={lazyArgs.error ? "alert" : undefined}
              className={(lazyArgs.error ? "text-destructive" : "text-muted-foreground") + " text-xs"}
            >
              {lazyArgs.error
                ? `Full arguments unavailable (${lazyArgs.error}). Showing a preview.`
                : `Loading full arguments (${Math.round(lazyArgsDescriptor.originalBytes / 1024)} KB)…`}
            </p>
          )}
          {!hideArgs && !(argsPending && argsView.kind === "diff") && (
            <ToolArgsView
              key={fullArgs ? "full-args" : "args"}
              view={argsView}
              isRunning={ann?.argsStreaming === true}
              progressive={{ memoryKey: registryKey, enabled: !_hasSavedArgsScroll(registryKey) }}
              result={result}
            />
          )}

          {!pending && resultBody !== undefined && resultBody}
          {!pending && resultBody === undefined && (
            <div className="aui-shiny-tool-result">
              <p className="text-muted-foreground text-xs font-medium">Result:</p>
              {/* 0.5.9.9000: horizontal containment only. With `overscroll-contain`, Chrome
                  stops a vertical wheel at this box even when it has nothing to scroll,
                  so the conversation would not scroll while the pointer is over a result. */}
              <div
                data-slot="tool-result-scroll"
                data-tool-scroll-region="result"
                className="mt-1 max-h-96 overflow-auto overscroll-x-contain"
              >
                {fullResultDescriptor ? (
                  <div data-lazy-full-result={fullResultDescriptor.handle}>
                    {fullResult.text !== null ? (
                      <ShinyToolResult
                        result={fullResult.text}
                        resultType={resultType}
                        resultLang={resultLang}
                        isError={isError}
                        annotations={ann}
                        objectFields={objectFields}
                        toolName={toolName} failed={cardFailed}
                      />
                    ) : fullResult.error ? (
                      <p role="alert" className="text-destructive text-xs">{fullResult.error}</p>
                    ) : (
                      <p data-lazy-result-loading className="text-muted-foreground text-xs">
                        Loading {Math.round(fullResultDescriptor.originalBytes / 1024)} KB result…
                      </p>
                    )}
                  </div>
                ) : lazyDescriptor ? (
                  <div
                    data-lazy-tool-result={lazyDescriptor.handle}
                    className="flex flex-col gap-1 [&_pre]:whitespace-pre [&_pre]:leading-4"
                  >
                    <p className="text-muted-foreground text-xs">{lazyDescriptor.summary}</p>
                    {lazyResult.snapshot.droppedLineBreaks > 0 && (
                      <div
                        aria-hidden="true"
                        data-lazy-result-spacer
                        style={{ height: `${lazyResult.snapshot.droppedLineBreaks}rem`, flexShrink: 0 }}
                      />
                    )}
                    {lazyResult.snapshot.droppedBytes > 0 && (
                      <p data-lazy-result-dropped className="text-muted-foreground text-[11px]">
                        Earlier output released to keep this view memory-bounded.
                      </p>
                    )}
                    {lazyResult.snapshot.error && (
                      <p role="alert" className="text-destructive text-xs">{lazyResult.snapshot.error}</p>
                    )}
                    {lazyResult.snapshot.text && (
                      <ShinyToolResult
                        result={lazyResult.snapshot.text}
                        resultType={resultType}
                        resultLang={resultLang}
                        isError={isError}
                        annotations={ann}
                        objectFields={objectFields}
                        toolName={toolName} failed={cardFailed}
                      />
                    )}
                    {lazyResult.snapshot.loading && (
                      <p data-lazy-result-loading className="text-muted-foreground text-xs">Loading…</p>
                    )}
                  </div>
                ) : toolName === "SendMessage" && !isError ? (
                  <SendMessageResult result={result}>
                    <ShinyToolResult result={result} resultType={resultType} resultLang={resultLang} isError={isError} annotations={ann} toolName={toolName} failed={cardFailed} />
                  </SendMessageResult>
                ) : (
                  <ShinyToolResult result={result} resultType={resultType} resultLang={resultLang} isError={isError} annotations={ann} toolName={toolName} failed={cardFailed}
                    objectFields={objectFields} />
                )}
              </div>
            </div>
          )}
        </ToolFallback.Content>
      </ToolFallback.Root>
      {/* 审批 / 交互体放在折叠内容【外面】：待处理时始终可见,即使卡被折叠也能操作。 */}
      {card.docked && (
        <div
          data-approval-docked
          className="aui-shiny-approval-docked text-muted-foreground mt-1 text-xs"
        >
          Waiting for approval below
        </div>
      )}
      {showApproval && (
        <div ref={approvalRef} className="aui-shiny-approval mt-1 flex flex-col gap-2">
          {Boolean(ann?.title || ann?.description || ann?.displayName) && (
            <div className="aui-approval-meta flex flex-col gap-0.5">
              {ann?.title != null && String(ann.title) !== "" && (
                <p data-approval-title className="text-sm font-medium text-foreground">
                  {String(ann.title)}
                </p>
              )}
              {ann?.displayName != null && String(ann.displayName) !== "" && (
                <p data-approval-displayname className="text-xs font-medium text-muted-foreground">
                  {String(ann.displayName)}
                </p>
              )}
              {ann?.description != null && String(ann.description) !== "" && (
                <p data-approval-description className="text-xs text-muted-foreground">
                  {String(ann.description)}
                </p>
              )}
            </div>
          )}
          {approvalBody}
        </div>
      )}
      {decision && !hideDecision && (
        <div
          data-approval-result={decision}
          className={"aui-shiny-approval-result mt-1 text-xs font-medium " + (decision === "approved" ? "text-green-600" : "text-destructive")}
        >
          {decision === "approved" ? "✓ Approved" : "✕ Denied"}
        </div>
      )}
    </div>
  );
}
