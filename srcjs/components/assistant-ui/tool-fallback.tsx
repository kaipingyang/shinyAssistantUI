"use client";

import { memo, useCallback, useEffect, useRef, useState } from "react";
import {
  ActivityIcon,
  AlertCircleIcon,
  BellIcon,
  BotIcon,
  CalendarClockIcon,
  CheckIcon,
  ChevronDownIcon,
  CircleStopIcon,
  ClipboardListIcon,
  FilePenIcon,
  FileSearchIcon,
  FileTextIcon,
  GitBranchIcon,
  GlobeIcon,
  ListTodoIcon,
  LoaderIcon,
  MessageCircleQuestionMarkIcon,
  PackageSearchIcon,
  PaletteIcon,
  PanelsTopLeftIcon,
  PlugIcon,
  ScrollTextIcon,
  SearchIcon,
  SendIcon,
  SparklesIcon,
  SquareTerminalIcon,
  UsersIcon,
  WorkflowIcon,
  WrenchIcon,
  XCircleIcon,
} from "lucide-react";
import type { ToolKind, ToolSummary } from "../../tool-ui/tool-header";
import {
  useScrollLock,
  useToolCallElapsed,
  type ToolApprovalOption,
  type ToolCallMessagePart,
  type ToolCallMessagePartProps,
  type ToolCallMessagePartStatus,
  type ToolCallMessagePartComponent,
} from "@assistant-ui/react";
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/components/ui/collapsible";
import { cn } from "@/lib/utils";
import { Button } from "@/components/ui/button";

const ANIMATION_DURATION = 200;

const pressable = "active:scale-[0.98]";

export type ToolFallbackRootProps = Omit<
  React.ComponentProps<typeof Collapsible>,
  "open" | "onOpenChange"
> & {
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  defaultOpen?: boolean;
};

function ToolFallbackRoot({
  className,
  open: controlledOpen,
  onOpenChange: controlledOnOpenChange,
  defaultOpen = false,
  children,
  ...props
}: ToolFallbackRootProps) {
  const collapsibleRef = useRef<HTMLDivElement>(null);
  const [uncontrolledOpen, setUncontrolledOpen] = useState(defaultOpen);
  const lockScroll = useScrollLock(collapsibleRef, ANIMATION_DURATION);

  const isControlled = controlledOpen !== undefined;
  const isOpen = isControlled ? controlledOpen : uncontrolledOpen;

  const handleOpenChange = useCallback(
    (open: boolean) => {
      lockScroll();
      if (!isControlled) {
        setUncontrolledOpen(open);
      }
      controlledOnOpenChange?.(open);
    },
    [lockScroll, isControlled, controlledOnOpenChange],
  );

  return (
    <Collapsible
      ref={collapsibleRef}
      data-slot="tool-fallback-root"
      open={isOpen}
      onOpenChange={handleOpenChange}
      className={cn(
        "aui-tool-fallback-root group/tool-fallback-root w-full",
        className,
      )}
      style={
        {
          "--animation-duration": `${ANIMATION_DURATION}ms`,
        } as React.CSSProperties
      }
      {...props}
    >
      {children}
    </Collapsible>
  );
}

type ToolStatus = ToolCallMessagePartStatus["type"];

const statusIconMap: Record<ToolStatus, React.ElementType> = {
  running: LoaderIcon,
  complete: CheckIcon,
  incomplete: XCircleIcon,
  "requires-action": AlertCircleIcon,
};

// Plan 205: one line icon per tool kind (same style as the rest of the widget).
export const TOOL_KIND_ICONS: Record<ToolKind, React.ElementType> = {
  terminal: SquareTerminalIcon,
  file: FileTextIcon,
  edit: FilePenIcon,
  search: SearchIcon,
  web: GlobeIcon,
  "code-search": FileSearchIcon,
  agent: BotIcon,
  todo: ListTodoIcon,
  mcp: PlugIcon,
  other: WrenchIcon,
};

/**
 * Built-in Claude Code tools that have no kind of their own (they would all get the
 * wrench). The kind still sets the tile colour; only the icon changes. Names come from
 * the CLI's init tool list (2.1.346) plus a few older names.
 */
export const TOOL_NAME_ICONS: Record<string, React.ElementType> = {
  ToolSearch: PackageSearchIcon,
  TaskStop: CircleStopIcon, KillShell: CircleStopIcon, KillBash: CircleStopIcon,
  Monitor: ActivityIcon,
  BashOutput: ScrollTextIcon, TaskOutput: ScrollTextIcon,
  SendMessage: SendIcon,
  ListAgents: UsersIcon,
  Skill: SparklesIcon,
  AskUserQuestion: MessageCircleQuestionMarkIcon,
  EnterPlanMode: ClipboardListIcon, ExitPlanMode: ClipboardListIcon,
  EnterWorktree: GitBranchIcon, ExitWorktree: GitBranchIcon,
  CronCreate: CalendarClockIcon, CronDelete: CalendarClockIcon, CronList: CalendarClockIcon,
  PushNotification: BellIcon,
  Workflow: WorkflowIcon,
  DesignSync: PaletteIcon,
  Artifact: PanelsTopLeftIcon,
  TaskCreate: ListTodoIcon, TaskUpdate: ListTodoIcon, TaskList: ListTodoIcon, TaskGet: ListTodoIcon,
};

/** Icon for a tool: its own icon when it has one, else the icon of its kind. */
export const toolIcon = (kind: ToolKind, name?: string): React.ElementType =>
  (name ? TOOL_NAME_ICONS[name] : undefined) ?? TOOL_KIND_ICONS[kind];

/** LOCAL-004: tile colour family per tool kind (colours live in globals.css). */
export type ToolTileTone = "shell" | "read" | "edit" | "web" | "agent" | "mcp" | "plan" | "other";

const TILE_TONE_BY_KIND: Record<ToolKind, ToolTileTone> = {
  terminal: "shell",
  file: "read",
  "code-search": "read",
  edit: "edit",
  search: "web",
  web: "web",
  agent: "agent",
  mcp: "mcp",
  todo: "plan",
  other: "other",
};

/**
 * Tools without a kind of their own take the colour of the family they belong to
 * (0.5.8.9005). Tools that address the user (AskUserQuestion, PushNotification,
 * Cron*) stay grey on purpose.
 */
const TILE_TONE_BY_NAME: Record<string, ToolTileTone> = {
  TaskStop: "shell", KillShell: "shell", KillBash: "shell", BashOutput: "shell", TaskOutput: "shell",
  Monitor: "shell", EnterWorktree: "shell", ExitWorktree: "shell",
  SendMessage: "agent", ListAgents: "agent", Workflow: "agent",
  Skill: "mcp",
  ToolSearch: "read",
  Artifact: "web", DesignSync: "web",
  EnterPlanMode: "plan", ExitPlanMode: "plan",
  TaskCreate: "plan", TaskUpdate: "plan", TaskList: "plan", TaskGet: "plan",
};

export const toolTileTone = (kind: ToolKind, name?: string): ToolTileTone =>
  (name ? TILE_TONE_BY_NAME[name] : undefined) ?? TILE_TONE_BY_KIND[kind] ?? "other";

/**
 * LOCAL-004: the kind icon in a small light tile tinted by kind. Running → the
 * icon becomes a spinner; failed → a red dot in the tile's corner.
 */
export function ToolKindTile({
  kind,
  name,
  running = false,
  failed = false,
  icon,
  className,
}: {
  kind: ToolKind;
  /** Raw tool name; picks a tool's own icon from TOOL_NAME_ICONS. */
  name?: string;
  running?: boolean;
  failed?: boolean;
  /** Overrides the kind icon (cards with a custom icon annotation). */
  icon?: React.ElementType;
  className?: string;
}) {
  const Icon = running ? LoaderIcon : icon ?? toolIcon(kind, name);
  const state = running ? "running" : failed ? "failed" : "idle";
  return (
    <span
      aria-hidden
      data-slot="aui_tool_tile"
      data-tool-kind={kind}
      data-tone={toolTileTone(kind, name)}
      data-state={state}
      className={cn("aui-tool-tile", className)}
    >
      <Icon
        data-slot="tool-fallback-trigger-icon"
        className={cn(
          "aui-tool-fallback-trigger-icon aui-tool-tile-icon shrink-0",
          running && "animate-spin [animation-duration:0.6s] motion-reduce:animate-none",
        )}
      />
      {failed && !running ? <span data-slot="aui_tool_tile_failed" className="aui-tool-tile-failed" /> : null}
    </span>
  );
}

/** Plan 205: CLI-style header — `Name(args)`, a kind icon and a result summary. */
export type ToolHeader = {
  kind: ToolKind;
  name: string;
  args?: string;
  summary?: ToolSummary;
  /** LOCAL-004: the call failed (status or a live part.isError) → red dot on the tile. */
  failed?: boolean;
};

export const formatToolDuration = (ms: number) => {
  if (ms < 1000) return "<1s";
  const seconds = ms / 1000;
  if (seconds < 10) return `${(Math.floor(seconds * 10) / 10).toFixed(1)}s`;
  if (seconds < 60) return `${Math.floor(seconds)}s`;
  return `${Math.floor(seconds / 60)}m ${Math.floor(seconds % 60)}s`;
};

function ToolFallbackDuration({
  timing,
  running,
  className,
  ...props
}: React.ComponentProps<"span"> & {
  timing?: ToolCallMessagePart["timing"];
  running: boolean;
}) {
  const scopedElapsedMs = useToolCallElapsed();
  const needsFallback =
    scopedElapsedMs === undefined &&
    running &&
    timing !== undefined &&
    timing.completedAt === undefined;
  const [fallbackNow, setFallbackNow] = useState(() => Date.now());

  useEffect(() => {
    if (!needsFallback) return undefined;
    setFallbackNow(Date.now());
    const interval = window.setInterval(() => setFallbackNow(Date.now()), 1000);
    return () => window.clearInterval(interval);
  }, [needsFallback]);

  const elapsedMs = scopedElapsedMs ?? (
    timing?.completedAt !== undefined
      ? Math.max(0, timing.completedAt - timing.startedAt)
      : needsFallback
        ? Math.max(0, fallbackNow - timing.startedAt)
        : undefined
  );
  if (elapsedMs === undefined) return null;

  return (
    <span
      data-slot="tool-fallback-duration"
      className={cn(
        "aui-tool-fallback-duration text-muted-foreground text-xs tabular-nums",
        className,
      )}
      {...props}
    >
      {formatToolDuration(elapsedMs)}
    </span>
  );
}

/** 0.5.8.9043: the file a tool card works on, shown in its title (name opens it). */
export type ToolHeaderFile = { path: string; onOpen: () => void };

function ToolFallbackTrigger({
  toolName,
  status,
  timing,
  header,
  file,
  actions,
  className,
  ...props
}: React.ComponentProps<typeof CollapsibleTrigger> & {
  toolName: string;
  status?: ToolCallMessagePartStatus;
  timing?: ToolCallMessagePart["timing"];
  header?: ToolHeader;
  /** The args show this file's name; its title is the full path and a click opens it. */
  file?: ToolHeaderFile;
  /** Buttons after the summary / duration and before the chevron, outside the toggle button. */
  actions?: React.ReactNode;
}) {
  const statusType = status?.type ?? "complete";
  const isRunning = statusType === "running";
  const isCancelled =
    status?.type === "incomplete" && status.reason === "cancelled";

  const isFailed = status?.type === "incomplete" && !isCancelled;
  const Icon = header && !isRunning ? TOOL_KIND_ICONS[header.kind] : statusIconMap[statusType];
  const isAgent = /^Agent(?:\(|$)/i.test(toolName);
  const label = isCancelled
    ? "Cancelled tool"
    : isRunning
      ? isAgent ? "Agent working" : "Running tool"
      : "Used tool";

  const chevronClass = cn(
    "aui-tool-fallback-trigger-chevron size-4 shrink-0",
    "transition-transform duration-(--animation-duration) ease-[cubic-bezier(0.32,0.72,0,1)] motion-reduce:transition-none",
    "-rotate-90",
    "group-data-open/trigger:rotate-0",
    "group-data-panel-open/trigger:rotate-0",
  );
  const trigger = (
    <CollapsibleTrigger
      data-slot="tool-fallback-trigger"
      data-status={statusType}
      aria-label={`${label}: ${toolName}`}
      className={cn(
        "aui-tool-fallback-trigger group/trigger text-muted-foreground hover:text-foreground flex w-fit max-w-full min-w-0 origin-left items-center gap-2 py-1 text-sm transition-[color,scale] active:scale-[0.98]",
        className,
      )}
      {...props}
    >
      {header ? (
        <ToolKindTile
          kind={header.kind}
          name={header.name}
          running={isRunning}
          failed={!isCancelled && (isFailed || header.failed === true)}
        />
      ) : (
        <Icon
          data-slot="tool-fallback-trigger-icon"
          className={cn(
            "aui-tool-fallback-trigger-icon size-4 shrink-0",
            isCancelled && "text-muted-foreground",
            isRunning && "animate-spin [animation-duration:0.6s]",
          )}
        />
      )}
      <span
        data-slot="tool-fallback-trigger-label"
        className={cn(
          "aui-tool-fallback-trigger-label-wrapper relative inline-block min-w-0 overflow-hidden text-start leading-tight",
          isCancelled && "text-muted-foreground line-through",
        )}
      >
        {header ? <ToolHeaderText header={header} file={file} /> : (
          <span>
            {label}: <b>{toolName}</b>
          </span>
        )}
        {isRunning && (
          <span
            aria-hidden
            data-slot="tool-fallback-trigger-shimmer"
            className="aui-tool-fallback-trigger-shimmer shimmer pointer-events-none absolute inset-0 motion-reduce:animate-none"
          >
            {header ? <ToolHeaderText header={header} /> : <>{label}: <b>{toolName}</b></>}
          </span>
        )}
      </span>
      {header?.summary && (
        <span
          data-slot="tool-fallback-summary"
          data-tone={header.summary.tone}
          className={cn(
            "aui-tool-fallback-summary shrink-0 text-xs tabular-nums",
            header.summary.tone === "error" ? "text-destructive" : "text-muted-foreground",
          )}
        >
          {header.summary.text}
        </span>
      )}
      <ToolFallbackDuration timing={timing} running={isRunning} className="shrink-0" />
      {actions ? null : <ChevronDownIcon data-slot="tool-fallback-trigger-chevron" className={chevronClass} />}
    </CollapsibleTrigger>
  );
  if (!actions) return trigger;
  // 0.5.8.9043: buttons can't nest in the toggle button, so the row is
  // [toggle: tile, title, summary, duration] [actions] [chevron toggle].
  // The chevron is a second trigger, kept out of the tab order (the first one is the control).
  return (
    <div data-slot="tool-fallback-header-row" className="flex w-fit max-w-full min-w-0 flex-nowrap items-center gap-1.5">
      {trigger}
      <span data-slot="tool-file-actions" className="inline-flex shrink-0 items-center gap-1"
        onClick={(event) => event.stopPropagation()}
        onPointerDown={(event) => event.stopPropagation()}>
        {actions}
      </span>
      <CollapsibleTrigger
        data-slot="tool-fallback-chevron-trigger"
        aria-hidden="true"
        tabIndex={-1}
        className="group/trigger text-muted-foreground hover:text-foreground inline-flex shrink-0 items-center py-1"
      >
        <ChevronDownIcon data-slot="tool-fallback-trigger-chevron" className={chevronClass} />
      </CollapsibleTrigger>
    </div>
  );
}

function ToolHeaderText({ header, file }: { header: ToolHeader; file?: ToolHeaderFile }) {
  return (
    <span data-slot="tool-fallback-title" className="flex min-w-0 items-baseline">
      <span data-slot="tool-fallback-name" className="text-foreground shrink-0 font-semibold">{header.name}</span>
      {header.args ? (
        <span
          data-slot="tool-fallback-args"
          title={file ? file.path : header.args}
          data-tool-file={file ? file.path : undefined}
          onClick={file ? (event) => { event.stopPropagation(); event.preventDefault(); file.onOpen(); } : undefined}
          className={cn(
            "text-muted-foreground min-w-0 truncate font-mono text-[0.85em]",
            file && "cursor-pointer hover:text-foreground hover:underline",
          )}
        >
          ({header.args})
        </span>
      ) : null}
    </span>
  );
}

function ToolFallbackContent({
  className,
  children,
  ...props
}: React.ComponentProps<typeof CollapsibleContent>) {
  return (
    <CollapsibleContent
      data-slot="tool-fallback-content"
      className={cn(
        "aui-tool-fallback-content relative overflow-hidden text-sm outline-none",
        // LOCAL-004: animate base-ui's measured height (the Radix-family keyframes
        // animated from `auto` and jumped half-way, which read as a flicker).
        "group/collapsible-content h-(--collapsible-panel-height) transition-[height] duration-(--animation-duration) ease-[cubic-bezier(0.32,0.72,0,1)]",
        "data-[starting-style]:h-0 data-[ending-style]:h-0 motion-reduce:transition-none",
        "data-closed:pointer-events-none",
        className,
      )}
      {...props}
    >
      <div
        className={cn(
          "flex flex-col gap-2 ps-6 pt-1 pb-2",
        )}
      >
        {children}
      </div>
    </CollapsibleContent>
  );
}

function ToolFallbackArgs({
  argsText,
  className,
  ...props
}: React.ComponentProps<"div"> & {
  argsText?: string;
}) {
  if (!argsText) return null;

  return (
    <div
      data-slot="tool-fallback-args"
      className={cn("aui-tool-fallback-args", className)}
      {...props}
    >
      <pre className="aui-tool-fallback-args-value bg-muted/50 text-foreground/90 rounded-md p-2.5 text-xs whitespace-pre-wrap">
        {argsText}
      </pre>
    </div>
  );
}

function ToolFallbackResult({
  result,
  className,
  ...props
}: React.ComponentProps<"div"> & {
  result?: unknown;
}) {
  if (result === undefined) return null;

  return (
    <div
      data-slot="tool-fallback-result"
      className={cn("aui-tool-fallback-result", className)}
      {...props}
    >
      <p className="aui-tool-fallback-result-header text-muted-foreground text-xs font-medium">
        Result:
      </p>
      <pre className="aui-tool-fallback-result-content bg-muted/50 text-foreground/90 mt-1 rounded-md p-2.5 text-xs whitespace-pre-wrap">
        {typeof result === "string" ? result : JSON.stringify(result, null, 2)}
      </pre>
    </div>
  );
}

function ToolFallbackError({
  status,
  className,
  ...props
}: React.ComponentProps<"div"> & {
  status?: ToolCallMessagePartStatus;
}) {
  if (status?.type !== "incomplete") return null;

  const error = status.error;
  const errorText = error
    ? typeof error === "string"
      ? error
      : JSON.stringify(error)
    : null;

  if (!errorText) return null;

  const isCancelled = status.reason === "cancelled";
  const headerText = isCancelled ? "Cancelled reason:" : "Error:";

  return (
    <div
      data-slot="tool-fallback-error"
      className={cn("aui-tool-fallback-error", className)}
      {...props}
    >
      <p className="aui-tool-fallback-error-header text-muted-foreground font-semibold">
        {headerText}
      </p>
      <p className="aui-tool-fallback-error-reason text-muted-foreground">
        {errorText}
      </p>
    </div>
  );
}

const APPROVED_RESULT = "Approved by user";
const DENIED_RESULT = "User denied tool execution";

const APPROVAL_OPTION_DEFAULT_LABELS: Record<string, string> = {
  "allow-once": "Allow",
  "allow-always": "Always allow",
  "reject-once": "Deny",
  "reject-always": "Always deny",
};

const isAllowKind = (kind: string) =>
  kind === "allow-once" || kind === "allow-always";

const approvalOptionLabel = (option: ToolApprovalOption) =>
  option.label ??
  (Object.hasOwn(APPROVAL_OPTION_DEFAULT_LABELS, option.kind)
    ? APPROVAL_OPTION_DEFAULT_LABELS[option.kind]
    : undefined) ??
  option.id;

function ToolFallbackApproval({
  className,
  addResult,
  resume,
  interrupt,
  approval,
  respondToApproval,
  ...props
}: React.ComponentProps<"div"> &
  Partial<
    Pick<ToolCallMessagePartProps, "addResult" | "resume" | "respondToApproval">
  > & {
    interrupt?: ToolCallMessagePart["interrupt"];
    approval?: ToolCallMessagePart["approval"];
  }) {
  const [submitted, setSubmitted] = useState(false);
  const [confirmingId, setConfirmingId] = useState<string | null>(null);

  if (
    approval != null &&
    (approval.approved !== undefined || approval.resolution !== undefined)
  )
    return null;

  // Custom (`_`-prefixed) kinds cannot be resolved to a boolean by the kit;
  // hosts using custom kinds render their own bar. A declared option list is
  // a host constraint: the kit never adds an approval path beyond it, but
  // always preserves a refusal path.
  const declaredOptions = respondToApproval ? approval?.options : undefined;
  const options = declaredOptions?.filter((o) =>
    Object.hasOwn(APPROVAL_OPTION_DEFAULT_LABELS, o.kind),
  );

  const respond = (approved: boolean) => {
    if (submitted) return;
    if (
      approval != null &&
      approval.approved === undefined &&
      respondToApproval
    ) {
      respondToApproval({ approved });
    } else if (interrupt) {
      resume?.({ approved });
    } else {
      addResult?.(approved ? APPROVED_RESULT : DENIED_RESULT);
    }
    setSubmitted(true);
  };

  const respondWithOption = (option: ToolApprovalOption) => {
    if (submitted) return;
    respondToApproval?.({ optionId: option.id });
    setSubmitted(true);
    setConfirmingId(null);
  };

  const handleOption = (option: ToolApprovalOption) => {
    if (option.confirm) {
      setConfirmingId(option.id);
    } else {
      respondWithOption(option);
    }
  };

  const confirming =
    confirmingId != null
      ? options?.find((o) => o.id === confirmingId)
      : undefined;

  if (confirming) {
    const confirmMeta =
      typeof confirming.confirm === "object" ? confirming.confirm : undefined;
    const confirmDescription =
      confirmMeta?.description ?? confirming.description;
    return (
      <div
        data-slot="tool-fallback-approval-confirm"
        className={cn(
          "aui-tool-fallback-approval-confirm flex flex-col gap-2 pt-1",
          className,
        )}
        {...props}
      >
        <p className="aui-tool-fallback-approval-confirm-title font-semibold">
          {confirmMeta?.title ?? `${approvalOptionLabel(confirming)}?`}
        </p>
        {confirmDescription && (
          <p className="aui-tool-fallback-approval-confirm-description text-muted-foreground">
            {confirmDescription}
          </p>
        )}
        {confirming.grants && confirming.grants.length > 0 && (
          <ul className="aui-tool-fallback-approval-confirm-grants flex flex-col gap-1">
            {confirming.grants.map((grant) => (
              <li key={grant}>
                <code className="aui-tool-fallback-approval-confirm-grant bg-muted rounded px-1.5 py-0.5 text-xs">
                  {grant}
                </code>
              </li>
            ))}
          </ul>
        )}
        <div className="flex items-center gap-2">
          <Button
            size="sm"
            className={pressable}
            onClick={() => respondWithOption(confirming)}
            disabled={submitted}
          >
            Confirm
          </Button>
          <Button
            size="sm"
            variant="outline"
            className={pressable}
            onClick={() => setConfirmingId(null)}
            disabled={submitted}
          >
            Back
          </Button>
        </div>
      </div>
    );
  }

  if (declaredOptions && declaredOptions.length > 0) {
    const allowOptions = options?.filter((o) => isAllowKind(o.kind)) ?? [];
    const rejectOptions = options?.filter((o) => !isAllowKind(o.kind)) ?? [];
    return (
      <div
        data-slot="tool-fallback-approval"
        className={cn(
          "aui-tool-fallback-approval flex flex-wrap items-center gap-2 pt-1",
          className,
        )}
        {...props}
      >
        {[...allowOptions, ...rejectOptions].map((option) => (
          <Button
            key={option.id}
            size="sm"
            variant={option === allowOptions[0] ? "default" : "outline"}
            className={pressable}
            onClick={() => handleOption(option)}
            disabled={submitted}
          >
            {approvalOptionLabel(option)}
          </Button>
        ))}
        {rejectOptions.length === 0 && (
          <Button
            size="sm"
            variant="outline"
            className={pressable}
            onClick={() => respond(false)}
            disabled={submitted}
          >
            Deny
          </Button>
        )}
      </div>
    );
  }

  return (
    <div
      data-slot="tool-fallback-approval"
      className={cn(
        "aui-tool-fallback-approval flex items-center gap-2 pt-1",
        className,
      )}
      {...props}
    >
      <Button
        size="sm"
        className={pressable}
        onClick={() => respond(true)}
        disabled={submitted}
      >
        Allow
      </Button>
      <Button
        size="sm"
        variant="outline"
        className={pressable}
        onClick={() => respond(false)}
        disabled={submitted}
      >
        Deny
      </Button>
    </div>
  );
}

const ToolFallbackImpl: ToolCallMessagePartComponent = ({
  toolName,
  argsText,
  result,
  status,
  addResult,
  resume,
  interrupt,
  approval,
  respondToApproval,
}) => {
  const isCancelled =
    status?.type === "incomplete" && status.reason === "cancelled";
  const isRequiresAction = status?.type === "requires-action";

  const [open, setOpen] = useState(isRequiresAction);
  const [prevRequiresAction, setPrevRequiresAction] =
    useState(isRequiresAction);
  if (isRequiresAction !== prevRequiresAction) {
    setPrevRequiresAction(isRequiresAction);
    if (isRequiresAction) setOpen(true);
  }

  return (
    <ToolFallbackRoot open={open} onOpenChange={setOpen}>
      <ToolFallbackTrigger toolName={toolName} status={status} />
      <ToolFallbackContent>
        <ToolFallbackError status={status} />
        <ToolFallbackArgs
          argsText={argsText}
          className={cn(isCancelled && "opacity-60")}
        />
        {isRequiresAction && (
          <ToolFallbackApproval
            addResult={addResult}
            resume={resume}
            interrupt={interrupt}
            approval={approval}
            respondToApproval={respondToApproval}
          />
        )}
        {!isCancelled && <ToolFallbackResult result={result} />}
      </ToolFallbackContent>
    </ToolFallbackRoot>
  );
};

const ToolFallback = memo(
  ToolFallbackImpl,
) as unknown as ToolCallMessagePartComponent & {
  Root: typeof ToolFallbackRoot;
  Trigger: typeof ToolFallbackTrigger;
  Content: typeof ToolFallbackContent;
  Args: typeof ToolFallbackArgs;
  Result: typeof ToolFallbackResult;
  Error: typeof ToolFallbackError;
  Approval: typeof ToolFallbackApproval;
};

ToolFallback.displayName = "ToolFallback";
ToolFallback.Root = ToolFallbackRoot;
ToolFallback.Trigger = ToolFallbackTrigger;
ToolFallback.Content = ToolFallbackContent;
ToolFallback.Args = ToolFallbackArgs;
ToolFallback.Result = ToolFallbackResult;
ToolFallback.Error = ToolFallbackError;
ToolFallback.Approval = ToolFallbackApproval;

export {
  ToolFallback,
  ToolFallbackRoot,
  ToolFallbackTrigger,
  ToolFallbackContent,
  ToolFallbackArgs,
  ToolFallbackResult,
  ToolFallbackError,
  ToolFallbackApproval,
};
