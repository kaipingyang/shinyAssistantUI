import { useEffect, useId, useRef, useState } from "react";
import { ChevronDownIcon, SettingsIcon, XIcon } from "lucide-react";
import { useAgentLabel, useShinyConfig } from "../../shiny-config-context";
import { openClaudeKiroInstaller } from "./claude-kiro-notice";
import { ModelSelector } from "@/components/assistant-ui/model-selector";
import { RunROutputReviewToggle } from "@/components/assistant-ui/run-r-review-panel";
import type {
  AssistantTextSize,
  PermissionModeOption,
} from "../../shiny-config-context";

// 危险模式可见性过滤(Plan 45):关掉 Show Bypass/YOLO 时从选择器隐藏对应项,
// 但【当前选中值】永不隐藏(否则 select 显示错乱)。
function visibleModeOptions(
  options: PermissionModeOption[],
  visibility: { showBypass: boolean; showYolo: boolean } | undefined,
  currentValue?: string,
): PermissionModeOption[] {
  if (!visibility) return options;
  return options.filter(
    (o) =>
      (o.value !== "bypassPermissions" || visibility.showBypass || o.value === currentValue) &&
      (o.value !== "yolo" || visibility.showYolo || o.value === currentValue),
  );
}

export function PermissionModeControl({ compact = false }: { compact?: boolean }) {
  const { permissionMode, modeVisibility } = useShinyConfig();
  const selectId = useId();
  if (!permissionMode) return null;

  const opts = visibleModeOptions(permissionMode.options, modeVisibility, permissionMode.value);
  const selected = permissionMode.options.find((option) => option.value === permissionMode.value);
  return (
    <div className={compact ? "aui-permission-mode flex min-w-0 items-center" : "aui-permission-mode space-y-1.5"}>
      {!compact && (
        <div>
          <label className="text-foreground text-xs font-medium" htmlFor={selectId}>
            Permission mode
          </label>
          <p className="text-muted-foreground mt-0.5 text-[11px] leading-4">
            {selected?.description ?? "Controls how the assistant may modify your project."}
          </p>
        </div>
      )}
      <select
        id={selectId}
        aria-label="Permission mode"
        className={compact
          ? "border-input bg-background text-foreground h-7 max-w-32 rounded-md border px-2 text-xs outline-none focus:ring-1 focus:ring-ring disabled:opacity-60"
          : "border-input bg-background text-foreground h-8 w-full rounded-md border px-2 text-xs outline-none focus:ring-1 focus:ring-ring disabled:opacity-60"}
        value={permissionMode.value}
        disabled={permissionMode.pending}
        title={permissionMode.error ?? selected?.description}
        onChange={(event) => permissionMode.setValue(event.target.value)}
      >
        {opts.map((option) => (
          <option key={option.value} value={option.value} disabled={option.disabled}>
            {option.label}
          </option>
        ))}
      </select>
      {permissionMode.pending && (
        <span className="text-muted-foreground ml-1 text-[10px]" aria-live="polite">Submitting...</span>
      )}
      {permissionMode.error && !compact && (
        <p className="text-destructive text-[11px]" role="alert">{permissionMode.error}</p>
      )}
    </div>
  );
}

export function ThinkingControl() {
  const { thinking } = useShinyConfig();
  const selectId = useId();
  if (!thinking) return null;
  const selected = thinking.options.find((o) => o.value === thinking.value);
  return (
    <div className="aui-thinking-mode mt-3 space-y-1.5">
      <div>
        <label className="text-foreground text-xs font-medium" htmlFor={selectId}>
          Thinking
        </label>
        <p className="text-muted-foreground mt-0.5 text-[11px] leading-4">
          {selected?.description ?? "How much the assistant thinks before responding."}
        </p>
      </div>
      <select
        id={selectId}
        aria-label="Thinking level"
        className="border-input bg-background text-foreground h-8 w-full rounded-md border px-2 text-xs outline-none focus:ring-1 focus:ring-ring"
        value={thinking.value}
        title={selected?.description}
        onChange={(event) => thinking.setValue(event.target.value)}
      >
        {thinking.options.map((option) => (
          <option key={option.value} value={option.value}>
            {option.label}
          </option>
        ))}
      </select>
    </div>
  );
}

// `/model` 命令触发的模型选择器弹窗（选中即 set_model，热切换）。由 runtime 的
// model.pickerOpen 控制显隐；渲染在 composer 附近（见 thread.tsx）。
export function ModelPickerDialog() {
  const { model } = useShinyConfig();
  if (!model) return null;
  // 用官方 @assistant-ui ModelSelector(base-ui)渲染,喂 R 的 model 配置。保留 /model 命令触发
  // (受控 open=pickerOpen);trigger 常驻显示当前模型(相比旧的纯命令弹窗,多了一个可见入口)。
  const models = model.options.map((o) => ({
    id: o.value,
    name: o.label,
    ...(o.description ? { description: o.description } : {}),
    ...(o.disabled ? { disabled: true } : {}),
  }));
  const requestedLabel = model.options.find((option) => option.value === model.requested)?.label
    ?? model.requested;
  return (
    <div
      data-slot="aui_model_control"
      data-pending={model.pending ? "true" : "false"}
      className="flex items-center gap-1.5"
    >
      <ModelSelector
        models={models}
        value={model.value}
        onValueChange={(v) => model.setValue(v)}
        open={model.pickerOpen}
        onOpenChange={model.setPickerOpen}
        searchable={models.length > 8}
        variant="ghost"
        size="sm"
      />
      {model.pending && (
        <span data-slot="aui_model_pending" role="status" className="text-muted-foreground text-[11px]">
          Applying {requestedLabel || "model"}…
        </span>
      )}
      {!model.pending && model.error && (
        <span data-slot="aui_model_error" role="alert" className="text-destructive text-[11px]" title={model.error}>
          Model change failed
        </span>
      )}
    </div>
  );
}

// Plan 45:新会话默认权限模式(持久化偏好,和 composer 内联的"本会话即时切换"不同)。
function DefaultModeControl() {
  const { permissionMode, defaultPermissionMode, setDefaultPermissionMode, modeVisibility } = useShinyConfig();
  const selectId = useId();
  if (!permissionMode || defaultPermissionMode === undefined || !setDefaultPermissionMode) return null;
  const opts = visibleModeOptions(permissionMode.options, modeVisibility, defaultPermissionMode);
  const selected = permissionMode.options.find((o) => o.value === defaultPermissionMode);
  return (
    <div className="aui-default-mode space-y-1.5">
      <div>
        <label className="text-foreground text-xs font-medium" htmlFor={selectId}>New-conversation default</label>
        <p className="text-muted-foreground mt-0.5 text-[11px] leading-4">
          {selected?.description ?? "Permission mode new conversations start in."}
        </p>
      </div>
      <select
        id={selectId}
        aria-label="Default permission mode"
        data-slot="aui_default_permission_mode"
        className="border-input bg-background text-foreground h-8 w-full rounded-md border px-2 text-xs outline-none focus:ring-1 focus:ring-ring"
        value={defaultPermissionMode}
        onChange={(e) => setDefaultPermissionMode(e.target.value)}
      >
        {opts.map((o) => (
          <option key={o.value} value={o.value} disabled={o.disabled}>{o.label}</option>
        ))}
      </select>
    </div>
  );
}

// Plan 45:危险模式可见性 —— 关掉后 Bypass/YOLO 不出现在选择器(受限环境防误触)。
function ModeVisibilityControl() {
  const { modeVisibility, setModeVisibility } = useShinyConfig();
  if (!modeVisibility || !setModeVisibility) return null;
  const row = (label: string, key: "showBypass" | "showYolo") => (
    <label className="flex cursor-pointer items-center gap-2 text-xs" data-mode-vis={key}>
      <input
        type="checkbox"
        checked={modeVisibility[key]}
        onChange={(e) => setModeVisibility({ ...modeVisibility, [key]: e.target.checked })}
      />
      <span>{label}</span>
    </label>
  );
  return (
    <div className="aui-mode-visibility mt-3 space-y-1.5">
      <div>
        <span className="text-foreground text-xs font-medium">Available modes</span>
        <p className="text-muted-foreground mt-0.5 text-[11px] leading-4">
          Show these risky modes in the mode selector.
        </p>
      </div>
      {row("Show Bypass", "showBypass")}
      {row("Show YOLO", "showYolo")}
    </div>
  );
}

// Plan 45:输入框高度两档(Compact 扁平 ≈ shinychat / Comfortable 现状),只改起始高度。
function ComposerDensityControl() {
  const { composerDensity, setComposerDensity } = useShinyConfig();
  const selectId = useId();
  if (composerDensity === undefined || !setComposerDensity) return null;
  return (
    <div className="aui-composer-density mt-3 space-y-1.5">
      <div>
        <label htmlFor={selectId} className="text-foreground text-xs font-medium">Composer height</label>
        <p className="text-muted-foreground mt-0.5 text-[11px] leading-4">
          Compact keeps a flat single-line input (grows as you type).
        </p>
      </div>
      <select
        id={selectId}
        aria-label="Composer height"
        data-slot="aui_composer_density"
        className="border-input bg-background text-foreground h-8 w-full rounded-md border px-2 text-xs outline-none focus:ring-1 focus:ring-ring"
        value={composerDensity}
        onChange={(e) => setComposerDensity(e.target.value === "compact" ? "compact" : "comfortable")}
      >
        <option value="comfortable">Comfortable</option>
        <option value="compact">Compact</option>
      </select>
    </div>
  );
}

function AssistantTextSizeControl() {
  const { assistantTextSize, setAssistantTextSize } = useShinyConfig();
  const selectId = useId();
  if (assistantTextSize === undefined || !setAssistantTextSize) return null;
  return (
    <div className="aui-assistant-text-size mt-3 space-y-1.5">
      <div>
        <label htmlFor={selectId} className="text-foreground text-xs font-medium">
          Assistant text size
        </label>
        <p className="text-muted-foreground mt-0.5 text-[11px] leading-4">
          Smaller text shows more of each response on compact screens.
        </p>
      </div>
      <select
        id={selectId}
        aria-label="Assistant text size"
        data-slot="aui_assistant_text_size"
        className="border-input bg-background text-foreground h-8 w-full rounded-md border px-2 text-xs outline-none focus:ring-1 focus:ring-ring"
        value={assistantTextSize}
        onChange={(event) => setAssistantTextSize(event.target.value as AssistantTextSize)}
      >
        <option value="small">Small</option>
        <option value="compact">Medium</option>
        <option value="medium">Default</option>
      </select>
    </div>
  );
}

// Plan 45:run_r MCP 工具开关(默认开;关掉后 Claude 无法在你的 R 会话执行代码)。
function RunRToggle() {
  const { runREnabled, setRunREnabled } = useShinyConfig();
  if (runREnabled === undefined || !setRunREnabled) return null;
  return (
    <label className="aui-run-r-toggle mt-3 flex cursor-pointer items-center gap-2 text-xs" data-slot="aui_run_r_toggle">
      <input
        type="checkbox"
        checked={runREnabled}
        onChange={(e) => setRunREnabled(e.target.checked)}
      />
      <span className="text-foreground font-medium">Enable R console tool (run_r)</span>
    </label>
  );
}

function ShowClaudeEditsInRStudioToggle() {
  const {
    showClaudeEditsInRStudio,
    setShowClaudeEditsInRStudio,
  } = useShinyConfig();
  const agentLabel = useAgentLabel();
  if (showClaudeEditsInRStudio === undefined || !setShowClaudeEditsInRStudio) {
    return null;
  }
  return (
    <label
      className="aui-show-claude-edits-in-rstudio mt-3 flex cursor-pointer items-center gap-2 text-xs"
      data-slot="aui_show_claude_edits_in_rstudio"
    >
      <input
        type="checkbox"
        checked={showClaudeEditsInRStudio}
        onChange={(event) => setShowClaudeEditsInRStudio(event.target.checked)}
      />
      <span className="text-foreground font-medium">
        Show {agentLabel} edits in RStudio
      </span>
    </label>
  );
}

// Addin only: which service runs the Claude models.
export function BackendSelect() {
  const { claudeKiro } = useShinyConfig();
  const backend = claudeKiro?.state?.backend;
  if (!claudeKiro || !backend) return null;
  return (
    <label
      className="aui-backend-select mt-3 flex items-center justify-between gap-2 text-xs"
      data-slot="aui_backend_select"
    >
      <span className="text-foreground font-medium">Model backend</span>
      <select
        value={backend}
        onChange={(event) => claudeKiro.act("set_backend", { value: event.target.value })}
        className="rounded border bg-background px-1 py-0.5 text-xs"
      >
        <option value="kiro">Kiro (claude-kiro)</option>
        <option value="copilot">copilot-api</option>
      </select>
    </label>
  );
}

// Addin only: a permanent way back into the claude-kiro installer (install,
// upgrade, Kiro API key, end-to-end test), whatever the launcher state.
export function ClaudeKiroSetupButton() {
  const { claudeKiro } = useShinyConfig();
  if (!claudeKiro || claudeKiro.state?.backend !== "kiro") return null;
  const busy = claudeKiro.state?.status === "opening";
  return (
    <div
      className="aui-claude-kiro-setup mt-2 flex items-center justify-between gap-2 text-xs"
      data-slot="aui_claude_kiro_setup"
    >
      <span className="text-muted-foreground">Install, upgrade or set the Kiro API key</span>
      <button
        type="button"
        disabled={busy}
        onClick={() => openClaudeKiroInstaller(claudeKiro.act)}
        className="shrink-0 rounded border px-2 py-0.5 text-xs hover:bg-accent disabled:opacity-50"
      >
        {busy ? "Opening…" : "claude-kiro setup"}
      </button>
    </div>
  );
}

export function CopilotAutoStartToggle() {
  const { autoStartCopilotApi, setAutoStartCopilotApi, claudeKiro } = useShinyConfig();
  if (autoStartCopilotApi === undefined || !setAutoStartCopilotApi) return null;
  if (claudeKiro?.state?.backend === "kiro") return null;
  return (
    <label
      className="aui-copilot-auto-start mt-3 flex cursor-pointer items-center gap-2 text-xs"
      data-slot="aui_copilot_auto_start"
    >
      <input
        type="checkbox"
        checked={autoStartCopilotApi}
        onChange={(event) => setAutoStartCopilotApi(event.target.checked)}
      />
      <span className="text-foreground font-medium">Automatically start copilot-api</span>
    </label>
  );
}

function formatMemoryBytes(value: number | undefined): string {
  if (typeof value !== "number" || !Number.isFinite(value) || value < 0) return "Unavailable";
  if (value < 1024) return `${value} B`;
  const units = ["KB", "MB", "GB", "TB"];
  let amount = value;
  let unit = -1;
  do {
    amount /= 1024;
    unit += 1;
  } while (amount >= 1024 && unit < units.length - 1);
  const digits = amount >= 100 ? 0 : amount >= 10 ? 1 : 2;
  return `${amount.toFixed(digits)} ${units[unit]}`;
}

function DiagnosticsControls() {
  const { diagnosticsLogging, showPerformanceOrb, setShowPerformanceOrb } = useShinyConfig();
  if (!diagnosticsLogging && showPerformanceOrb === undefined) return null;
  const startup = diagnosticsLogging?.writerStartup;
  const restartNeeded = diagnosticsLogging && diagnosticsLogging.desired !== diagnosticsLogging.launchEnabled;
  return (
    <div className="aui-diagnostics-settings mt-3 border-t pt-3" data-slot="aui_diagnostics_settings">
      {diagnosticsLogging && (
        <label className="flex items-center gap-2 text-xs">
          <input type="checkbox" aria-label="Save diagnostic logs"
            checked={diagnosticsLogging.desired}
            disabled={diagnosticsLogging.saving || diagnosticsLogging.environmentOverride !== "none"}
            onChange={(event) => diagnosticsLogging.setEnabled(event.target.checked)} />
          <span className="text-foreground font-medium">Save diagnostic logs</span>
        </label>
      )}
      {diagnosticsLogging && (
        <p className="text-muted-foreground mt-1 text-[10px] leading-4" role={diagnosticsLogging.saveFailed ? "alert" : undefined}>
          {diagnosticsLogging.saving ? "Saving…" : diagnosticsLogging.saveFailed ? "Setting was not saved." :
            startup === "failed" ? "Logging could not start for this browser session." :
            restartNeeded && diagnosticsLogging.environmentOverride === "none" ? `Restart ${diagnosticsLogging.launchKind === "job" ? "Background Job" : "the addin"} to apply this change.` :
            diagnosticsLogging.launchEnabled ? "Logging started for this process." : "Logging was not requested for this process."}
        </p>
      )}
      {diagnosticsLogging && diagnosticsLogging.environmentOverride !== "none" && (
        <p className="text-muted-foreground mt-1 text-[10px] leading-4">
          SHINYASSISTANTUI_DIAGNOSTICS controls startup for this process.
        </p>
      )}
      {showPerformanceOrb !== undefined && setShowPerformanceOrb && (
        <label className="mt-2 flex items-center gap-2 text-xs">
          <input type="checkbox" aria-label="Show Performance Orb" checked={showPerformanceOrb}
            onChange={(event) => setShowPerformanceOrb(event.target.checked)} />
          <span className="text-foreground font-medium">Show Performance Orb</span>
        </label>
      )}
      <p className="text-muted-foreground mt-1 text-[10px] leading-4">
        Aggregate performance only; no prompts, paths, IDs, or error text.
      </p>
    </div>
  );
}

function MemoryMonitorControl() {
  const { memoryMonitor } = useShinyConfig();
  const [expanded, setExpanded] = useState(false);
  const contentId = useId();
  const setVisible = memoryMonitor?.setVisible;
  useEffect(() => {
    if (!expanded || !setVisible) return;
    setVisible(true);
    return () => setVisible(false);
  }, [expanded, setVisible]);
  if (!memoryMonitor) return null;
  const latest = memoryMonitor.sample ?? undefined;
  const state = latest?.state ?? memoryMonitor.state;
  const stateLabel = {
    waiting: "Waiting", normal: "Normal", soft: "Elevated", hard: "High",
    recovering: "Recovering", disabled: "Disabled", unknown: "Unknown",
  }[state];
  return (
    <div className="aui-memory-monitor mt-3 border-t pt-3" data-slot="aui_memory_monitor">
      <button type="button" aria-label="Memory monitor" aria-expanded={expanded} aria-controls={contentId}
        className="hover:bg-accent flex w-full items-center justify-between rounded px-1 py-1 text-left"
        onClick={() => setExpanded((value) => !value)}>
        <span><span className="text-foreground block text-xs font-medium">Memory monitor</span>
          <span className="text-muted-foreground block text-[10px] leading-4">Frozen latest guard snapshot</span></span>
        <ChevronDownIcon aria-hidden="true" className={`size-3.5 transition-transform ${expanded ? "rotate-180" : ""}`} />
      </button>
      {expanded && (
        <div id={contentId} data-slot="aui_memory_monitor_content" className="mt-2 space-y-2 px-1">
          <div className="flex items-center justify-between text-[11px]"><span className="text-muted-foreground">Guard state</span>
            <span className="text-foreground font-medium" data-memory-state={state}>{stateLabel}</span></div>
          <div className="grid grid-cols-2 gap-2 text-[11px] tabular-nums">
            <span className="bg-muted rounded px-2 py-1">PSS {formatMemoryBytes(latest?.pssBytes)}</span>
            <span className="bg-muted rounded px-2 py-1">RSS {formatMemoryBytes(latest?.rssBytes)}</span>
          </div>
          {latest && <p className="text-muted-foreground text-[10px] leading-4 tabular-nums">
            PSS soft {formatMemoryBytes(latest.softPssBytes)} · hard {formatMemoryBytes(latest.hardPssBytes)}<br />
            RSS soft {formatMemoryBytes(latest.softRssBytes)} · hard {formatMemoryBytes(latest.hardRssBytes)}
          </p>}
          <p className="text-muted-foreground text-[10px] leading-4">One snapshot per opening. No history, prompts, paths, IDs, or error text.</p>
        </div>
      )}
    </div>
  );
}

export function SidebarSettings() {
  const {
    permissionMode,
    thinking,
    composerDensity,
    assistantTextSize,
    autoStartCopilotApi,
    showClaudeEditsInRStudio,
    memoryMonitor,
    diagnosticsLogging,
    showPerformanceOrb,
    runROutputReview,
  } = useShinyConfig();
  const [open, setOpen] = useState(false);
  const dialogId = useId();
  const dialogRef = useRef<HTMLDivElement>(null);
  const triggerRef = useRef<HTMLButtonElement>(null);

  useEffect(() => {
    if (open) dialogRef.current?.focus();
  }, [open]);

  if (!permissionMode && !thinking && composerDensity === undefined &&
      assistantTextSize === undefined && autoStartCopilotApi === undefined &&
      showClaudeEditsInRStudio === undefined && memoryMonitor === undefined &&
      diagnosticsLogging === undefined && showPerformanceOrb === undefined &&
      runROutputReview === undefined) return null;
  const close = () => {
    setOpen(false);
    triggerRef.current?.focus();
  };

  return (
    <div className="aui-sidebar-settings shrink-0 border-t pt-2">
      {open && (
        <div
          ref={dialogRef}
          id={dialogId}
          role="dialog"
          aria-label="Settings"
          data-slot="aui_settings_dialog"
          tabIndex={-1}
          onKeyDown={(event) => {
            if (event.key === "Escape") {
              event.preventDefault();
              close();
            }
          }}
          className="bg-popover text-popover-foreground absolute inset-x-2 bottom-12 z-20 max-h-[calc(100%-4rem)] w-auto overflow-y-auto overscroll-contain rounded-lg border p-3 shadow-lg outline-none [scrollbar-gutter:stable]"
        >
          <div
            data-slot="aui_settings_header"
            className="bg-popover sticky top-0 z-10 mb-3 flex items-center justify-between"
          >
            <h2 className="text-sm font-semibold">Settings</h2>
            <button
              type="button"
              className="hover:bg-accent rounded p-1"
              aria-label="Close settings"
              onClick={close}
            >
              <XIcon className="size-3.5" />
            </button>
          </div>
          <DefaultModeControl />
          <ModeVisibilityControl />
          <ThinkingControl />
          <ComposerDensityControl />
          <AssistantTextSizeControl />
          <RunRToggle />
          <RunROutputReviewToggle />
          <ShowClaudeEditsInRStudioToggle />
          <BackendSelect />
          <ClaudeKiroSetupButton />
          <CopilotAutoStartToggle />
          <DiagnosticsControls />
          <MemoryMonitorControl />
          <p className="text-muted-foreground mt-3 text-[10px] leading-4">
            Settings apply only after backend confirmation.
          </p>
        </div>
      )}
      <button
        ref={triggerRef}
        type="button"
        className="text-muted-foreground hover:bg-accent hover:text-accent-foreground flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-xs"
        aria-label="Settings"
        aria-expanded={open}
        aria-controls={dialogId}
        onClick={() => open ? close() : setOpen(true)}
      >
        <SettingsIcon className="size-3.5" />
        <span>Settings</span>
      </button>
    </div>
  );
}
