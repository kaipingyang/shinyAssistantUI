import { useEffect, useId, useRef, useState, type ReactNode } from "react";
import { TrustedHtmlFoldersControl, useHtmlPreviewEnabled } from "./html-preview-ui";
import { AddinVersionLine } from "./addin-version-line";
import { createPortal } from "react-dom";
import { useInspector } from "../../inspector";
import { SettingsIcon, XIcon } from "lucide-react";
import { useAgentLabel, useShinyConfig } from "../../shiny-config-context";
import { openClaudeKiroInstaller } from "./claude-kiro-notice";
import { ModelSelector } from "@/components/assistant-ui/model-selector";
import { RunROutputReviewToggle } from "@/components/assistant-ui/run-r-review-panel";
import type { NotifyMode, NotifyState } from "../../desktop-notify";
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
        className="max-w-[16rem]"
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

// ── Settings layout (Plan 191 polish) ───────────────────────────────────────
// One pattern for every row: title, one muted line of description, then the
// control across the full width. Checkboxes put the box left of title +
// description. Rows are grouped in sections; a section without rows hides.
const SELECT_CLASS =
  "border-input bg-background text-foreground h-8 w-full rounded-md border px-2 text-xs outline-none focus:ring-1 focus:ring-ring disabled:opacity-60";

function SettingsSection({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section className="aui-settings-section space-y-3"
      data-settings-section={title}>
      <h3 className="aui-settings-section-title text-muted-foreground text-[10px] font-semibold uppercase tracking-wide">
        {title}
      </h3>
      {children}
    </section>
  );
}

function SettingField({ label, htmlFor, description, children, className, slot }: {
  label: ReactNode;
  htmlFor?: string;
  description?: ReactNode;
  children: ReactNode;
  className?: string;
  slot?: string;
}) {
  return (
    <div className={className ? `space-y-1.5 ${className}` : "space-y-1.5"} data-slot={slot}>
      <div>
        {htmlFor
          ? <label className="text-foreground block text-xs font-medium" htmlFor={htmlFor}>{label}</label>
          : <span className="text-foreground block text-xs font-medium">{label}</span>}
        {description && (
          <p className="text-muted-foreground mt-0.5 text-[11px] leading-4">{description}</p>
        )}
      </div>
      {children}
    </div>
  );
}

function SettingCheck({ checked, onChange, label, description, className, slot, ariaLabel, disabled, extra }: {
  checked: boolean;
  onChange: (value: boolean) => void;
  label: ReactNode;
  description?: ReactNode;
  className?: string;
  slot?: string;
  ariaLabel?: string;
  disabled?: boolean;
  extra?: Record<string, string>;
}) {
  return (
    <label
      className={`flex cursor-pointer items-start gap-2 text-xs ${className ?? ""}`}
      data-slot={slot}
      {...extra}
    >
      <input
        type="checkbox"
        className="mt-0.5 shrink-0"
        aria-label={ariaLabel ?? (typeof label === "string" ? label : undefined)}
        checked={checked}
        disabled={disabled}
        onChange={(event) => onChange(event.target.checked)}
      />
      <span className="flex min-w-0 flex-col">
        <span className="text-foreground font-medium">{label}</span>
        {description && (
          <span className="text-muted-foreground text-[11px] leading-4">{description}</span>
        )}
      </span>
    </label>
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
    <SettingField className="aui-default-mode" label="New-conversation default" htmlFor={selectId}
      description={selected?.description ?? "Permission mode new conversations start in."}>
      <select
        id={selectId}
        aria-label="Default permission mode"
        data-slot="aui_default_permission_mode"
        className={SELECT_CLASS}
        value={defaultPermissionMode}
        onChange={(e) => setDefaultPermissionMode(e.target.value)}
      >
        {opts.map((o) => (
          <option key={o.value} value={o.value} disabled={o.disabled}>{o.label}</option>
        ))}
      </select>
    </SettingField>
  );
}

// Plan 45:危险模式可见性 —— 关掉后 Bypass/YOLO 不出现在选择器(受限环境防误触)。
function ModeVisibilityControl() {
  const { modeVisibility, setModeVisibility } = useShinyConfig();
  if (!modeVisibility || !setModeVisibility) return null;
  const row = (label: string, key: "showBypass" | "showYolo") => (
    <SettingCheck
      checked={modeVisibility[key]}
      onChange={(value) => setModeVisibility({ ...modeVisibility, [key]: value })}
      label={label}
      extra={{ "data-mode-vis": key }}
    />
  );
  return (
    <SettingField className="aui-mode-visibility" label="Available modes"
      description="Show these risky modes in the mode selector.">
      <div className="space-y-1.5">
        {row("Show Bypass", "showBypass")}
        {row("Show YOLO", "showYolo")}
      </div>
    </SettingField>
  );
}

function SettingsThinkingControl() {
  const { thinking } = useShinyConfig();
  const selectId = useId();
  if (!thinking) return null;
  const selected = thinking.options.find((o) => o.value === thinking.value);
  return (
    <SettingField className="aui-thinking-mode" label="Thinking" htmlFor={selectId}
      description={selected?.description ?? "How much the assistant thinks before responding."}>
      <select
        id={selectId}
        aria-label="Thinking level"
        className={SELECT_CLASS}
        value={thinking.value}
        title={selected?.description}
        onChange={(event) => thinking.setValue(event.target.value)}
      >
        {thinking.options.map((option) => (
          <option key={option.value} value={option.value}>{option.label}</option>
        ))}
      </select>
    </SettingField>
  );
}

// Plan 45:输入框高度两档(Compact 扁平 ≈ shinychat / Comfortable 现状),只改起始高度。
function ComposerDensityControl() {
  const { composerDensity, setComposerDensity } = useShinyConfig();
  const selectId = useId();
  if (composerDensity === undefined || !setComposerDensity) return null;
  return (
    <SettingField className="aui-composer-density" label="Composer height" htmlFor={selectId}
      description="Compact keeps a flat single-line input (grows as you type).">
      <select
        id={selectId}
        aria-label="Composer height"
        data-slot="aui_composer_density"
        className={SELECT_CLASS}
        value={composerDensity}
        onChange={(e) => setComposerDensity(e.target.value === "compact" ? "compact" : "comfortable")}
      >
        <option value="comfortable">Comfortable</option>
        <option value="compact">Compact</option>
      </select>
    </SettingField>
  );
}

function AssistantTextSizeControl() {
  const { assistantTextSize, setAssistantTextSize } = useShinyConfig();
  const selectId = useId();
  if (assistantTextSize === undefined || !setAssistantTextSize) return null;
  return (
    <SettingField className="aui-assistant-text-size" label="Assistant text size" htmlFor={selectId}
      description="Smaller text shows more of each response on compact screens.">
      <select
        id={selectId}
        aria-label="Assistant text size"
        data-slot="aui_assistant_text_size"
        className={SELECT_CLASS}
        value={assistantTextSize}
        onChange={(event) => setAssistantTextSize(event.target.value as AssistantTextSize)}
      >
        <option value="small">Small</option>
        <option value="compact">Medium</option>
        <option value="medium">Default</option>
      </select>
    </SettingField>
  );
}

// Plan 45:run_r MCP 工具开关(默认开;关掉后 Claude 无法在你的 R 会话执行代码)。
function RunRToggle() {
  const { runREnabled, setRunREnabled } = useShinyConfig();
  const agentLabel = useAgentLabel();
  if (runREnabled === undefined || !setRunREnabled) return null;
  return (
    <SettingCheck
      className="aui-run-r-toggle"
      slot="aui_run_r_toggle"
      checked={runREnabled}
      onChange={setRunREnabled}
      label="Enable R console tool (run_r)"
      description={`Lets ${agentLabel} run code in your R session.`}
    />
  );
}

function ShowClaudeEditsInRStudioToggle() {
  const { showClaudeEditsInRStudio, setShowClaudeEditsInRStudio } = useShinyConfig();
  const agentLabel = useAgentLabel();
  if (showClaudeEditsInRStudio === undefined || !setShowClaudeEditsInRStudio) return null;
  return (
    <SettingCheck
      className="aui-show-claude-edits-in-rstudio"
      slot="aui_show_claude_edits_in_rstudio"
      checked={showClaudeEditsInRStudio}
      onChange={setShowClaudeEditsInRStudio}
      label={`Show ${agentLabel} edits in RStudio`}
      description="List the files each reply edits in the RStudio Markers pane (click to jump)."
    />
  );
}

// Plan 214 (addin only): OS notifications; "When to notify" picks other conversations (default), always, or away.
// On by default (0.5.8.9056); the first Send asks the browser once. Turning it on here
// asks from this click (a user gesture); an explicit Off is stored and respected.
const DESKTOP_NOTIFY_HINTS: Record<NotifyState, string> = {
  off: "Notify when a reply ends, fails or waits for approval.",
  on: "On. Shown when a reply ends, fails or waits for approval, as chosen below.",
  needs_permission: "Waiting for the browser's permission. Your first message asks once; turning this off and on asks again.",
  blocked: "Blocked by the browser. Allow notifications for this site in the browser's site settings (the icon left of the address), then reload the page.",
  unsupported: "This browser does not support desktop notifications.",
};

// "When to notify" (stored with the switch in localStorage; default "other").
const DESKTOP_NOTIFY_MODES: Array<{ value: NotifyMode; label: string; hint: string }> = [
  { value: "other", label: "Other conversations, or when I'm away",
    hint: "Any conversation not shown here, and the one shown while this page is hidden or you work outside the addin (another IDE pane or window)." },
  { value: "always", label: "Always", hint: "Every reply, error and approval, also for the conversation you are watching." },
  { value: "away", label: "Only when I'm away", hint: "Only while this page is hidden or you work outside the addin (another IDE pane or window)." },
];

function DesktopNotificationsControl() {
  const { desktopNotifier } = useShinyConfig();
  const [, setRevision] = useState(0);
  const modeId = useId();
  useEffect(() => desktopNotifier?.subscribe(() => setRevision((value) => value + 1)), [desktopNotifier]);
  if (!desktopNotifier) return null;
  const state = desktopNotifier.state();
  const checked = desktopNotifier.preference() && state !== "unsupported";
  const mode = desktopNotifier.mode();
  const modeHint = DESKTOP_NOTIFY_MODES.find((option) => option.value === mode)?.hint;
  return (
    <>
    <SettingCheck
      className="aui-desktop-notify"
      slot="aui_desktop_notify"
      checked={checked}
      disabled={state === "unsupported"}
      onChange={(on) => { void desktopNotifier.setPreference(on); }}
      label="Desktop notifications"
      description={<span data-slot="aui_desktop_notify_state" data-state={state}>{DESKTOP_NOTIFY_HINTS[state]}</span>}
    />
    <SettingField className="aui-desktop-notify-mode mt-2 pl-5" slot="aui_desktop_notify_mode"
      label="When to notify" htmlFor={modeId} description={modeHint}>
      <select
        id={modeId}
        value={mode}
        disabled={!checked}
        onChange={(event) => desktopNotifier.setMode(event.target.value as NotifyMode)}
        className={SELECT_CLASS}
      >
        {DESKTOP_NOTIFY_MODES.map((option) => (
          <option key={option.value} value={option.value}>{option.label}</option>
        ))}
      </select>
    </SettingField>
    </>
  );
}

// Addin only: which service runs the Claude models.
export function BackendSelect() {
  const { claudeKiro } = useShinyConfig();
  const selectId = useId();
  const backend = claudeKiro?.state?.backend;
  if (!claudeKiro || !backend) return null;
  return (
    <SettingField className="aui-backend-select" slot="aui_backend_select" label="Model backend"
      htmlFor={selectId} description="The service that runs the Claude models.">
      <select
        id={selectId}
        value={backend}
        onChange={(event) => claudeKiro.act("set_backend", { value: event.target.value })}
        className={SELECT_CLASS}
      >
        <option value="kiro">Kiro (claude-kiro)</option>
        <option value="copilot">copilot-api</option>
      </select>
    </SettingField>
  );
}

// Addin only: a permanent way back into the claude-kiro installer (install,
// upgrade, Kiro API key, end-to-end test), whatever the launcher state.
export function ClaudeKiroSetupButton() {
  const { claudeKiro } = useShinyConfig();
  if (!claudeKiro || claudeKiro.state?.backend !== "kiro") return null;
  const busy = claudeKiro.state?.status === "opening";
  return (
    <SettingField className="aui-claude-kiro-setup" slot="aui_claude_kiro_setup" label="Kiro proxy"
      description="Install, upgrade or set the Kiro API key.">
      <button
        type="button"
        disabled={busy}
        onClick={() => openClaudeKiroInstaller(claudeKiro.act)}
        className="hover:bg-accent h-8 w-full rounded-md border px-2 text-xs disabled:opacity-50"
      >
        {busy ? "Opening…" : "claude-kiro setup"}
      </button>
    </SettingField>
  );
}

export function CopilotAutoStartToggle() {
  const { autoStartCopilotApi, setAutoStartCopilotApi, claudeKiro } = useShinyConfig();
  if (autoStartCopilotApi === undefined || !setAutoStartCopilotApi) return null;
  if (claudeKiro?.state?.backend === "kiro") return null;
  return (
    <SettingCheck
      className="aui-copilot-auto-start"
      slot="aui_copilot_auto_start"
      checked={autoStartCopilotApi}
      onChange={setAutoStartCopilotApi}
      label="Automatically start copilot-api"
      description="Start the local copilot-api proxy when it is not running."
    />
  );
}

function DiagnosticsControls() {
  const { diagnosticsLogging, showPerformanceOrb, setShowPerformanceOrb } = useShinyConfig();
  if (!diagnosticsLogging && showPerformanceOrb === undefined) return null;
  const startup = diagnosticsLogging?.writerStartup;
  const restartNeeded = diagnosticsLogging && diagnosticsLogging.desired !== diagnosticsLogging.launchEnabled;
  const logStatus = diagnosticsLogging && (
    diagnosticsLogging.saving ? "Saving…" : diagnosticsLogging.saveFailed ? "Setting was not saved." :
      startup === "busy" ? `Logging is waiting for another addin to finish pruning old logs (${diagnosticsLogging.writerReason ?? "busy"}).` :
      startup === "failed" && diagnosticsLogging.writerReason ? `Logging stopped or could not start (${diagnosticsLogging.writerReason}). Restart the addin to log again.` :
      startup === "failed" ? "Logging could not start for this browser session." :
      restartNeeded && diagnosticsLogging.environmentOverride === "none" ? `Restart ${diagnosticsLogging.launchKind === "job" ? "Background Job" : "the addin"} to apply this change.` :
      diagnosticsLogging.launchEnabled ? "Logging started for this process." : "Logging was not requested for this process.");
  return (
    <div className="aui-diagnostics-settings space-y-3" data-slot="aui_diagnostics_settings">
      {diagnosticsLogging && (
        <div>
          <SettingCheck
            ariaLabel="Save diagnostic logs"
            checked={diagnosticsLogging.desired}
            disabled={diagnosticsLogging.saving || diagnosticsLogging.environmentOverride !== "none"}
            onChange={(value) => diagnosticsLogging.setEnabled(value)}
            label="Save diagnostic logs"
            description={
              <span role={diagnosticsLogging.saveFailed ? "alert" : undefined}>{logStatus}</span>
            }
          />
          {diagnosticsLogging.environmentOverride !== "none" && (
            <p className="text-muted-foreground mt-1 ps-5 text-[11px] leading-4">
              SHINYASSISTANTUI_DIAGNOSTICS controls startup for this process.
            </p>
          )}
        </div>
      )}
      {showPerformanceOrb !== undefined && setShowPerformanceOrb && (
        <SettingCheck
          ariaLabel="Show Performance Orb"
          checked={showPerformanceOrb}
          onChange={setShowPerformanceOrb}
          label="Show Performance Orb"
          description="Aggregate performance only; no prompts, paths, IDs, or error text."
        />
      )}
    </div>
  );
}

// Plan 196 step 2: live monitoring moved to the inspector drawer; Settings only
// links to it.
function PerformancePanelLink({ onOpen }: { onOpen?: () => void }) {
  const inspector = useInspector();
  if (!inspector || !inspector.available.includes("performance")) return null;
  return (
    <SettingField className="aui-performance-link" label="Performance and memory"
      description="Live memory, CPU and browser metrics open in the side panel.">
      <button type="button" data-slot="aui_settings_open_performance"
        onClick={() => { onOpen?.(); inspector.openTab("performance"); }}
        className="hover:bg-accent h-8 w-full rounded-md border px-2 text-left text-xs">
        Open the Performance panel →
      </button>
    </SettingField>
  );
}

type SectionKey = "permissions" | "model" | "r" | "appearance" | "notifications" | "files" | "diagnostics";
const SECTION_LABELS: Record<SectionKey, string> = {
  permissions: "Permissions", model: "Model", r: "R and RStudio", appearance: "Appearance",
  notifications: "Notifications", files: "Files", diagnostics: "Diagnostics",
};

export function SidebarSettings() {
  const config = useShinyConfig();
  const {
    permissionMode, thinking, composerDensity, assistantTextSize, autoStartCopilotApi,
    showClaudeEditsInRStudio, memoryMonitor, diagnosticsLogging, showPerformanceOrb,
    runROutputReview, defaultPermissionMode, modeVisibility, claudeKiro, runREnabled,
    desktopNotifier,
  } = config;
  const inspector = useInspector();
  const htmlPreview = useHtmlPreviewEnabled();
  const [open, setOpen] = useState(false);
  const [active, setActive] = useState<SectionKey>("permissions");
  const [narrow, setNarrow] = useState(false);
  const dialogId = useId();
  const dialogRef = useRef<HTMLDivElement>(null);
  const bodyRef = useRef<HTMLDivElement>(null);
  const triggerRef = useRef<HTMLButtonElement>(null);

  const sections: SectionKey[] = [];
  if (permissionMode && (defaultPermissionMode !== undefined || modeVisibility)) sections.push("permissions");
  if (thinking || claudeKiro?.state?.backend || autoStartCopilotApi !== undefined) sections.push("model");
  if (runREnabled !== undefined || runROutputReview || showClaudeEditsInRStudio !== undefined) sections.push("r");
  if (composerDensity !== undefined || assistantTextSize !== undefined) sections.push("appearance");
  if (desktopNotifier) sections.push("notifications");
  if (htmlPreview) sections.push("files");
  if (diagnosticsLogging || showPerformanceOrb !== undefined || inspector?.available.includes("performance")) {
    sections.push("diagnostics");
  }

  useEffect(() => {
    if (!open) return undefined;
    dialogRef.current?.focus();
    const root = dialogRef.current?.closest(".aui-root") as HTMLElement | null;
    const measure = () => setNarrow((root?.getBoundingClientRect().width ?? window.innerWidth) < 560);
    measure();
    window.addEventListener("resize", measure);
    return () => window.removeEventListener("resize", measure);
  }, [open]);

  const current: SectionKey | undefined = sections.includes(active) ? active : sections[0];
  // Highlight the section being read (VS Code-style table of contents).
  const onScroll = () => {
    const body = bodyRef.current;
    if (!body) return;
    const top = body.getBoundingClientRect().top + 8;
    let reading = sections[0];
    for (const key of sections) {
      const element = body.querySelector<HTMLElement>(`[data-settings-key="${key}"]`);
      if (element && element.getBoundingClientRect().top <= top) reading = key;
    }
    if (reading && reading !== active) setActive(reading);
  };

  if (!permissionMode && !thinking && composerDensity === undefined &&
      assistantTextSize === undefined && autoStartCopilotApi === undefined &&
      showClaudeEditsInRStudio === undefined && memoryMonitor === undefined &&
      diagnosticsLogging === undefined && showPerformanceOrb === undefined &&
      runROutputReview === undefined && !desktopNotifier && !htmlPreview) return null;
  const close = () => {
    setOpen(false);
    triggerRef.current?.focus();
  };
  const jump = (key: SectionKey) => {
    setActive(key);
    bodyRef.current?.querySelector<HTMLElement>(`[data-settings-key="${key}"]`)
      ?.scrollIntoView({ block: "start", behavior: "smooth" });
  };
  const host = typeof document === "undefined" ? null
    : (triggerRef.current?.closest(".aui-root") as HTMLElement | null) ?? null;

  const dialog = (
    <div
      className="aui-settings-backdrop absolute inset-0 z-50 flex items-center justify-center bg-black/20 p-2"
      data-slot="aui_settings_backdrop"
      onPointerDown={(event) => { if (event.target === event.currentTarget) close(); }}
    >
      <div
        ref={dialogRef}
        id={dialogId}
        role="dialog"
        aria-label="Settings"
        aria-modal="true"
        data-slot="aui_settings_dialog"
        data-layout={narrow ? "stacked" : "split"}
        tabIndex={-1}
        onKeyDown={(event) => {
          if (event.key === "Escape") {
            event.preventDefault();
            close();
          }
        }}
        className="bg-popover text-popover-foreground flex h-[min(600px,100%)] w-[min(760px,100%)] flex-col overflow-hidden rounded-xl border shadow-2xl outline-none"
      >
        <div data-slot="aui_settings_header" className="flex shrink-0 items-center justify-between border-b px-4 py-2.5">
          <h2 className="text-sm font-semibold">Settings</h2>
          <button type="button" className="hover:bg-accent rounded p-1" aria-label="Close settings" onClick={close}>
            <XIcon className="size-4" />
          </button>
        </div>
        <div className={narrow ? "flex min-h-0 flex-1 flex-col" : "flex min-h-0 flex-1"}>
          <nav
            aria-label="Settings sections"
            data-slot="aui_settings_nav"
            className={narrow
              ? "flex shrink-0 gap-1 overflow-x-auto border-b px-2 py-1.5"
              : "w-40 shrink-0 space-y-0.5 border-e p-2"}
          >
            {sections.map((key) => (
              <button
                key={key}
                type="button"
                data-slot="aui_settings_nav_item"
                data-section={key}
                aria-current={current === key ? "true" : undefined}
                onClick={() => jump(key)}
                className={`${narrow ? "shrink-0" : "w-full text-left"} rounded-md px-2 py-1 text-xs ${
                  current === key ? "bg-muted text-foreground font-medium" : "text-muted-foreground hover:bg-muted/60"}`}
              >
                {SECTION_LABELS[key]}
              </button>
            ))}
          </nav>
          <div ref={bodyRef} onScroll={onScroll} data-slot="aui_settings_body"
            className="min-h-0 flex-1 overflow-y-auto overscroll-contain p-4 [scrollbar-gutter:stable]">
            <div className="space-y-6">
              {sections.includes("permissions") && (
              <div data-settings-key="permissions">
                <SettingsSection title="Permissions">
                  <DefaultModeControl />
                  <ModeVisibilityControl />
                </SettingsSection>
              </div>
              )}
              {sections.includes("model") && (
              <div data-settings-key="model">
                <SettingsSection title="Model">
                  <SettingsThinkingControl />
                  <BackendSelect />
                  <ClaudeKiroSetupButton />
                  <CopilotAutoStartToggle />
                </SettingsSection>
              </div>
              )}
              {sections.includes("r") && (
              <div data-settings-key="r">
                <SettingsSection title="R and RStudio">
                  <RunRToggle />
                  <RunROutputReviewToggle />
                  <ShowClaudeEditsInRStudioToggle />
                </SettingsSection>
              </div>
              )}
              {sections.includes("appearance") && (
              <div data-settings-key="appearance">
                <SettingsSection title="Appearance">
                  <ComposerDensityControl />
                  <AssistantTextSizeControl />
                </SettingsSection>
              </div>
              )}
              {sections.includes("notifications") && (
              <div data-settings-key="notifications">
                <SettingsSection title="Notifications">
                  <DesktopNotificationsControl />
                </SettingsSection>
              </div>
              )}
              {sections.includes("files") && (
              <div data-settings-key="files">
                <SettingsSection title="Files">
                  <TrustedHtmlFoldersControl />
                </SettingsSection>
              </div>
              )}
              {sections.includes("diagnostics") && (
              <div data-settings-key="diagnostics">
                <SettingsSection title="Diagnostics">
                  <DiagnosticsControls />
                  <PerformancePanelLink onOpen={close} />
                </SettingsSection>
              </div>
              )}
            </div>
            <p className="text-muted-foreground mt-6 text-[11px] leading-4">
              Settings apply only after backend confirmation.
            </p>
            {config.addinVersion && (
              <div className="mt-3 border-t pt-2">
                <AddinVersionLine info={config.addinVersion} />
              </div>
            )}
          </div>
        </div>
      </div>
    </div>
  );

  return (
    <div className="aui-sidebar-settings shrink-0 border-t pt-2">
      {open && (host ? createPortal(dialog, host) : dialog)}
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
