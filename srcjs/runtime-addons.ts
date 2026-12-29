// Addon hooks of useShinyRuntime (runtime.ts): copilot-api / claude-kiro service
// bridges, the backend memory monitor, the diagnostics settings bridge and the
// Performance Orb controller. Moved out of runtime.ts unchanged (0.5.9.9025). Each
// hook is called at the position its hooks had in runtime.ts, so effects keep their
// order. Members of the returned objects are stable (refs, setters, useCallbacks) or
// plain state; callers destructure and never put the returned object in deps.
// `parseDiagnosticsLaunchConfig` stays in runtime.ts (manifest addon owner).
import { useCallback, useEffect, useMemo, useRef, useState, type Dispatch, type MutableRefObject, type SetStateAction } from "react";
import {
  createCopilotServiceBridge,
  parseCopilotServiceAddon,
} from "./copilot-service-addon";
import type { CopilotServiceBridge } from "./copilot-service-addon";
import {
  createClaudeKiroBridge,
  parseClaudeKiroAddon,
  type ClaudeKiroBridge,
  type ClaudeKiroState,
} from "./claude-kiro-addon";
import {
  createMemoryMonitorBridge,
  parseMemoryMonitorAddon,
  type MemoryGuardState,
  type MemoryMonitorBridge,
  type MemoryMonitorFrame,
  type MemoryMonitorSample,
} from "./memory-monitor-addon";
import { appendBackendPoint, backendPoint, type BackendPoint } from "./performance-model";
import {
  createDiagnosticsSettingsBridge,
  parseDiagnosticsSettingsAddon,
  type DiagnosticsSettingsBridge,
  type DiagnosticsSettingsSnapshot,
  type DiagnosticsSettingField,
  type DiagnosticsSettingValue,
} from "./diagnostics-settings-addon";
import {
  createPerformanceOrbController,
  type PerformanceOrbController,
} from "./performance-orb";
import type { DiagnosticsMonitor } from "./diagnostics";
import type { AssistantTextSize } from "./shiny-config-context";

type RuntimeConfig = Record<string, unknown>;
type Setter<T> = Dispatch<SetStateAction<T>>;

/** copilot-api and claude-kiro service bridges (one per widget, created on first render). */
export function useServiceAddonBridges(inputId: string, config: RuntimeConfig) {
  const copilotServiceConfig = useMemo(() => parseCopilotServiceAddon(config), [config]);
  const copilotBridge = useRef<CopilotServiceBridge | null>(null);
  const claudeKiroInitial = useMemo(() => parseClaudeKiroAddon(config), [config]);
  const claudeKiroBridge = useRef<ClaudeKiroBridge | null>(null);
  if (claudeKiroInitial && !claudeKiroBridge.current) {
    claudeKiroBridge.current = createClaudeKiroBridge(inputId);
  }
  const [claudeKiroState, setClaudeKiroState] = useState<ClaudeKiroState | undefined>(
    () => claudeKiroInitial,
  );
  if (copilotServiceConfig && !copilotBridge.current) {
    copilotBridge.current = createCopilotServiceBridge(inputId);
  }
  return { copilotServiceConfig, copilotBridge, claudeKiroBridge, claudeKiroState, setClaudeKiroState };
}

export type MemoryMonitorView = {
  state: MemoryGuardState | "waiting";
  sample: MemoryMonitorSample | null;
  frame: MemoryMonitorFrame | null;
  receivedAt: number | null;
  refreshing: boolean;
  /** Performance view sparklines: snapshots received so far, bounded (no polling). */
  history: readonly BackendPoint[];
};

/** Backend memory monitor: the bridge (re-created when the protocol key changes) and its view. */
export function useMemoryMonitorAddon(inputId: string, config: RuntimeConfig) {
  const memoryMonitorConfig = useMemo(() => parseMemoryMonitorAddon(config), [config]);
  const memoryMonitorKey = memoryMonitorConfig
    ? [memoryMonitorConfig.version, memoryMonitorConfig.ownerSeed, memoryMonitorConfig.lastRevision].join("|")
    : "";
  const memoryMonitorBridgeRef = useRef<MemoryMonitorBridge | null>(null);
  const [memoryMonitorView, setMemoryMonitorView] = useState<MemoryMonitorView | undefined>(
    () => memoryMonitorConfig ? { state: "waiting", sample: null, frame: null, receivedAt: null, refreshing: false, history: [] } : undefined,
  );
  const setMemoryMonitorVisible = useCallback((visible: boolean) => {
    memoryMonitorBridgeRef.current?.setVisible(visible === true);
  }, []);
  const refreshMemoryMonitor = useCallback(() => {
    memoryMonitorBridgeRef.current?.refresh();
  }, []);
  useEffect(() => {
    const parsed = parseMemoryMonitorAddon(config);
    if (!parsed || !memoryMonitorKey) {
      memoryMonitorBridgeRef.current = null;
      setMemoryMonitorView(undefined);
      return;
    }
    const monitorBridge = createMemoryMonitorBridge(inputId, parsed);
    memoryMonitorBridgeRef.current = monitorBridge;
    setMemoryMonitorView({ state: "waiting", sample: null, frame: null, receivedAt: null, refreshing: false, history: [] });
    monitorBridge.onPendingChange((refreshing) => {
      setMemoryMonitorView((previous) => {
        if (!previous || memoryMonitorBridgeRef.current !== monitorBridge ||
            previous.refreshing === refreshing) return previous;
        return { ...previous, refreshing };
      });
    });
    monitorBridge.onSample((frame) => {
      const receivedAt = Date.now();
      setMemoryMonitorView((previous) => {
        if (!previous || memoryMonitorBridgeRef.current !== monitorBridge) return previous;
        return {
          state: frame.sample.state, sample: frame.sample, frame, receivedAt, refreshing: false,
          history: appendBackendPoint(previous.history, backendPoint(frame.sample, receivedAt)),
        };
      });
    });
    return () => {
      monitorBridge.setVisible(false);
      if (memoryMonitorBridgeRef.current === monitorBridge) {
        memoryMonitorBridgeRef.current = null;
        setMemoryMonitorView(undefined);
      }
      monitorBridge.dispose();
    };
  }, [inputId, memoryMonitorKey]); // Every validated protocol primitive is included in the key.
  return { memoryMonitorView, setMemoryMonitorVisible, refreshMemoryMonitor };
}

/** Settings states owned by runtime.ts that the canonical settings bridge writes. */
export type DiagnosticsSettingSetters = {
  setAutoStartCopilotApiState: Setter<boolean | undefined>;
  setDefaultPermissionModeState: Setter<string | undefined>;
  setModeVisibilityState: Setter<{ showBypass: boolean; showYolo: boolean } | undefined>;
  setComposerDensityState: Setter<"comfortable" | "compact" | undefined>;
  setAssistantTextSizeState: Setter<AssistantTextSize | undefined>;
  setRunREnabledState: Setter<boolean | undefined>;
  setShowClaudeEditsInRStudioState: Setter<boolean | undefined>;
};

/** Diagnostics settings bridge: snapshot, desired logging state, Orb visibility, requestSetting. */
export function useDiagnosticsSettingsAddon(
  inputId: string,
  config: RuntimeConfig,
  diagnosticsSettingsConfig: ReturnType<typeof parseDiagnosticsSettingsAddon>,
  diagnosticsSettingsKey: string,
  setters: DiagnosticsSettingSetters,
) {
  const diagnosticsSettingsBridgeRef = useRef<DiagnosticsSettingsBridge | null>(null);
  const [diagnosticsSettingsSnapshot, setDiagnosticsSettingsSnapshot] =
    useState<DiagnosticsSettingsSnapshot | undefined>(undefined);
  const [diagnosticsDesired, setDiagnosticsDesired] = useState<boolean | undefined>(
    () => diagnosticsSettingsConfig?.fields.diagnosticsEnabled.value,
  );
  const [showPerformanceOrb, setShowPerformanceOrbState] = useState<boolean | undefined>(
    () => diagnosticsSettingsConfig?.fields.showPerformanceOrb.value,
  );
  useEffect(() => {
    const {
      setAutoStartCopilotApiState, setDefaultPermissionModeState, setModeVisibilityState,
      setComposerDensityState, setAssistantTextSizeState, setRunREnabledState,
      setShowClaudeEditsInRStudioState,
    } = setters;
    const parsed = parseDiagnosticsSettingsAddon(config);
    if (!parsed || !diagnosticsSettingsKey) {
      diagnosticsSettingsBridgeRef.current = null;
      setDiagnosticsSettingsSnapshot(undefined);
      setDiagnosticsDesired(undefined);
      setShowPerformanceOrbState(undefined);
      return;
    }
    const settingsBridge = createDiagnosticsSettingsBridge(inputId, parsed);
    diagnosticsSettingsBridgeRef.current = settingsBridge;
    const apply = (next: DiagnosticsSettingsSnapshot) => {
      if (diagnosticsSettingsBridgeRef.current !== settingsBridge) return;
      setDiagnosticsSettingsSnapshot(next);
      setAutoStartCopilotApiState(next.fields.autoStartCopilotApi.value as boolean);
      setDefaultPermissionModeState(next.fields.defaultPermissionMode.value as string);
      setModeVisibilityState(next.fields.modeVisibility.value as { showBypass: boolean; showYolo: boolean });
      setComposerDensityState(next.fields.composerDensity.value as "comfortable" | "compact");
      setAssistantTextSizeState(next.fields.assistantTextSize.value as AssistantTextSize);
      setRunREnabledState(next.fields.runREnabled.value as boolean);
      setShowClaudeEditsInRStudioState(next.fields.showClaudeEditsInRStudio.value as boolean);
      setDiagnosticsDesired(next.fields.diagnosticsEnabled.value as boolean);
      setShowPerformanceOrbState(next.fields.showPerformanceOrb.value as boolean);
    };
    apply(settingsBridge.snapshot());
    const unsubscribe = settingsBridge.subscribe(apply);
    return () => {
      unsubscribe();
      if (diagnosticsSettingsBridgeRef.current === settingsBridge) diagnosticsSettingsBridgeRef.current = null;
      settingsBridge.dispose();
    };
  }, [inputId, diagnosticsSettingsKey]); // eslint-disable-line react-hooks/exhaustive-deps
  const requestSetting = useCallback((field: DiagnosticsSettingField, value: DiagnosticsSettingValue) =>
    diagnosticsSettingsBridgeRef.current?.request(field, value) ?? null, []);
  return {
    diagnosticsSettingsBridgeRef, diagnosticsSettingsSnapshot, diagnosticsDesired, showPerformanceOrb,
    requestSetting,
  };
}

/** Performance Orb controller, re-created when the settings or diagnostics key changes. */
export function usePerformanceOrb(
  inputId: string,
  diagnosticsSettingsKey: string,
  diagnosticsKey: string,
  diagnosticsMonitorRef: MutableRefObject<DiagnosticsMonitor | null>,
) {
  const performanceOrbControllerRef = useRef<PerformanceOrbController | null>(null);
  const [performanceOrbController, setPerformanceOrbController] = useState<PerformanceOrbController>();
  useEffect(() => {
    if (!diagnosticsSettingsKey) {
      setPerformanceOrbController(undefined);
      return;
    }
    const monitor = diagnosticsMonitorRef.current;
    const controller = createPerformanceOrbController({
      observeLongTasks: !monitor,
      onFrameSummary: (metrics) => diagnosticsMonitorRef.current?.record("frame_summary", metrics),
      onPageHeap: () => diagnosticsMonitorRef.current?.samplePageHeap(),
    });
    const unsubscribe = monitor?.subscribeLongTasks(controller.acceptLongTasks);
    performanceOrbControllerRef.current = controller;
    setPerformanceOrbController(controller);
    return () => {
      unsubscribe?.();
      if (performanceOrbControllerRef.current === controller) performanceOrbControllerRef.current = null;
      controller.dispose();
    };
  }, [inputId, diagnosticsSettingsKey, diagnosticsKey]); // eslint-disable-line react-hooks/exhaustive-deps
  return { performanceOrbControllerRef, performanceOrbController };
}
