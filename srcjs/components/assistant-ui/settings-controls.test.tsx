// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { ShinyConfigContext, type ShinyConfigCtx } from "../../shiny-config-context";
import { PermissionModeControl, ThinkingControl, ModelPickerDialog, SidebarSettings } from "./settings-controls";
import { InspectorProvider } from "../../inspector";

const baseContext: ShinyConfigCtx = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
};

afterEach(cleanup);

function renderWithContext(
  component: React.ReactNode,
  permissionMode?: ShinyConfigCtx["permissionMode"],
) {
  return render(
    <ShinyConfigContext.Provider value={{ ...baseContext, permissionMode }}>
      {component}
    </ShinyConfigContext.Provider>,
  );
}

describe("PermissionModeControl", () => {
  it("is absent when the backend has no capability", () => {
    renderWithContext(<PermissionModeControl compact />);
    expect(screen.queryByLabelText("Permission mode")).toBeNull();
  });

  it("shows options, pending state, and delegates selection", () => {
    const setValue = vi.fn();
    renderWithContext(<PermissionModeControl compact />, {
      value: "plan",
      options: [
        { value: "default", label: "Manual" },
        { value: "plan", label: "Plan" },
        { value: "acceptEdits", label: "Auto-edit" },
      ],
      pending: false,
      error: null,
      setValue,
    });
    const select = screen.getByLabelText("Permission mode") as HTMLSelectElement;
    expect(select.value).toBe("plan");
    fireEvent.change(select, { target: { value: "acceptEdits" } });
    expect(setValue).toHaveBeenCalledWith("acceptEdits");
  });

  it("exposes bypass as a selectable option", () => {
    const setValue = vi.fn();
    renderWithContext(<PermissionModeControl compact />, {
      value: "default",
      options: [
        { value: "default", label: "Manual" },
        { value: "bypassPermissions", label: "Bypass" },
      ],
      pending: false,
      error: null,
      setValue,
    });
    const option = screen.getByRole("option", { name: "Bypass" });
    expect((option as HTMLOptionElement).disabled).toBe(false);
    fireEvent.change(screen.getByLabelText("Permission mode"), {
      target: { value: "bypassPermissions" },
    });
    expect(setValue).toHaveBeenCalledWith("bypassPermissions");
  });

  it("uses unique label targets when multiple widgets render controls", () => {
    const permissionMode = {
      value: "default",
      options: [{ value: "default", label: "Manual" }],
      pending: false,
      error: null,
      setValue: () => {},
    };
    const { container } = renderWithContext(
      <><PermissionModeControl /><PermissionModeControl /></>,
      permissionMode,
    );
    const selects = [...container.querySelectorAll("select")];
    const labels = [...container.querySelectorAll("label")];
    expect(selects).toHaveLength(2);
    expect(new Set(selects.map((select) => select.id)).size).toBe(2);
    expect(labels.map((label) => label.htmlFor)).toEqual(selects.map((select) => select.id));
  });
});

describe("ModelPickerDialog", () => {
  const modelOpts = [
    { value: "default", label: "Default" },
    { value: "haiku", label: "Haiku" },
    { value: "sonnet", label: "Sonnet" },
    { value: "opus", label: "Opus" },
  ];
  const mk = (over = {}) => ({ value: "default", options: modelOpts, setValue: vi.fn(), pickerOpen: false, setPickerOpen: vi.fn(), ...over });
  it("renders nothing without model capability", () => {
    render(<ShinyConfigContext.Provider value={baseContext}><ModelPickerDialog /></ShinyConfigContext.Provider>);
    expect(screen.queryByRole("combobox")).toBeNull();
  });
  // ModelPickerDialog 现在渲染官方 @assistant-ui ModelSelector(需 AssistantRuntimeProvider 的
  // useAui;渲染 combobox trigger + 受控 popover)。trigger 显示当前模型、打开/选择交互由 headless
  // verify(真实 runtime)覆盖,不在此 jsdom 单测里重复(base-ui popover + portal 不适合 jsdom)。
});

describe("SidebarSettings", () => {
  const ctxWith = (over: Partial<ShinyConfigCtx> = {}): ShinyConfigCtx => ({
    ...baseContext,
    permissionMode: {
      value: "default",
      options: [
        { value: "default", label: "Manual", description: "Ask before edits" },
        { value: "bypassPermissions", label: "Bypass" },
        { value: "yolo", label: "YOLO" },
      ],
      pending: false, error: null, setValue: () => {},
    },
    defaultPermissionMode: "default",
    setDefaultPermissionMode: vi.fn(),
    modeVisibility: { showBypass: true, showYolo: true },
    setModeVisibility: vi.fn(),
    ...over,
  });

  it("opens an inline non-Portal panel with default-mode + visibility controls", () => {
    const { container } = render(
      <ShinyConfigContext.Provider value={ctxWith()}><SidebarSettings /></ShinyConfigContext.Provider>,
    );
    const settingsButton = screen.getByRole("button", { name: "Settings" });
    fireEvent.click(settingsButton);
    const panel = screen.getByRole("dialog", { name: "Settings" });
    expect(container.contains(panel)).toBe(true);
    // 重定位后:Settings 放"新会话默认模式" + 可见性开关(不再是 composer 的即时 Permission mode)
    expect(panel.querySelector('select[aria-label="Default permission mode"]')).toBeTruthy();
    expect(panel.querySelector('[data-mode-vis="showBypass"]')).toBeTruthy();
    expect(panel.querySelector('[data-mode-vis="showYolo"]')).toBeTruthy();
    expect(document.activeElement).toBe(panel);

    fireEvent.keyDown(panel, { key: "Escape" });
    expect(screen.queryByRole("dialog", { name: "Settings" })).toBeNull();
    expect(document.activeElement).toBe(settingsButton);
  });

  it("hides YOLO from the default-mode select when visibility is off", () => {
    render(
      <ShinyConfigContext.Provider value={ctxWith({ modeVisibility: { showBypass: true, showYolo: false } })}>
        <SidebarSettings />
      </ShinyConfigContext.Provider>,
    );
    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    const sel = screen.getByLabelText("Default permission mode") as HTMLSelectElement;
    const values = Array.from(sel.options).map((o) => o.value);
    expect(values).toContain("bypassPermissions");
    expect(values).not.toContain("yolo");
  });

  it("shows an enabled-by-default copilot-api auto-start toggle and delegates changes", () => {
    const setAutoStartCopilotApi = vi.fn();
    const context = {
      ...ctxWith(),
      autoStartCopilotApi: true,
      setAutoStartCopilotApi,
    } as ShinyConfigCtx;
    render(
      <ShinyConfigContext.Provider value={context}>
        <SidebarSettings />
      </ShinyConfigContext.Provider>,
    );

    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    const toggle = screen.getByRole("checkbox", {
      name: "Automatically start copilot-api",
    }) as HTMLInputElement;
    expect(toggle.checked).toBe(true);

    fireEvent.click(toggle);
    expect(setAutoStartCopilotApi).toHaveBeenCalledOnce();
    expect(setAutoStartCopilotApi).toHaveBeenCalledWith(false);
  });

  it("links to the Performance panel instead of embedding live memory data (Plan 196)", () => {
    const openTab = vi.fn();
    const inspector = { open: false, tab: "activity" as const, available: ["activity", "performance"] as ("activity" | "performance")[], openTab, close: vi.fn() };
    const context = ctxWith({ showPerformanceOrb: true, setShowPerformanceOrb: vi.fn() });
    render(
      <InspectorProvider value={inspector}>
        <ShinyConfigContext.Provider value={context}><SidebarSettings /></ShinyConfigContext.Provider>
      </InspectorProvider>,
    );
    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    expect(screen.queryByRole("button", { name: "Memory monitor" })).toBeNull();
    fireEvent.click(document.querySelector('[data-slot="aui_settings_open_performance"]') as HTMLButtonElement);
    expect(openTab).toHaveBeenCalledWith("performance");
    expect(screen.queryByRole("dialog", { name: "Settings" })).toBeNull();
  });

  it("shows confirmed diagnostics preference and truthful Job restart guidance", () => {
    const setEnabled = vi.fn();
    const context = ctxWith({
      diagnosticsLogging: {
        desired: false,
        launchEnabled: false,
        environmentOverride: "none",
        launchKind: "job",
        writerStartup: "off",
        saving: false,
        saveFailed: false,
        setEnabled,
      },
    });
    const rendered = render(
      <ShinyConfigContext.Provider value={context}><SidebarSettings /></ShinyConfigContext.Provider>,
    );
    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    const checkbox = screen.getByRole("checkbox", { name: "Save diagnostic logs" }) as HTMLInputElement;
    expect(checkbox.checked).toBe(false);
    expect(screen.getByText("Logging was not requested for this process.")).toBeTruthy();
    fireEvent.click(checkbox);
    expect(setEnabled).toHaveBeenCalledWith(true);

    rendered.rerender(
      <ShinyConfigContext.Provider value={ctxWith({
        diagnosticsLogging: {
          ...context.diagnosticsLogging!, desired: true,
        },
      })}><SidebarSettings /></ShinyConfigContext.Provider>,
    );
    expect(screen.getByText(/Restart Background Job to apply this change/)).toBeTruthy();
  });

  it("shows the Performance Orb preference default-on and delegates immediate hide", () => {
    const setShowPerformanceOrb = vi.fn();
    render(<ShinyConfigContext.Provider value={ctxWith({
      showPerformanceOrb: true,
      setShowPerformanceOrb,
    })}><SidebarSettings /></ShinyConfigContext.Provider>);
    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    const toggle = screen.getByRole("checkbox", { name: "Show Performance Orb" }) as HTMLInputElement;
    expect(toggle.checked).toBe(true);
    fireEvent.click(toggle);
    expect(setShowPerformanceOrb).toHaveBeenCalledWith(false);
  });

  it("distinguishes writer startup failure and environment override from restart", () => {
    const context = ctxWith({
      diagnosticsLogging: {
        desired: true,
        launchEnabled: true,
        environmentOverride: "on",
        launchKind: "foreground",
        writerStartup: "failed",
        saving: false,
        saveFailed: false,
        setEnabled: vi.fn(),
      },
    });
    render(
      <ShinyConfigContext.Provider value={context}><SidebarSettings /></ShinyConfigContext.Provider>,
    );
    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    const checkbox = screen.getByRole("checkbox", { name: "Save diagnostic logs" }) as HTMLInputElement;
    expect(checkbox.disabled).toBe(true);
    expect(screen.getByText(/Logging could not start for this browser session/)).toBeTruthy();
    expect(screen.getByText(/SHINYASSISTANTUI_DIAGNOSTICS controls startup/)).toBeTruthy();
    expect(screen.queryByText(/Restart Background Job/)).toBeNull();
  });

  it("shows a busy or stopped writer with its reason (0.5.8.9039)", () => {
    const logging = {
      desired: true, launchEnabled: true, environmentOverride: "none" as const,
      launchKind: "job" as const, saving: false, saveFailed: false, setEnabled: vi.fn(),
    };
    const rendered = render(
      <ShinyConfigContext.Provider value={ctxWith({ diagnosticsLogging: {
        ...logging, writerStartup: "busy", writerReason: "busy",
      } })}><SidebarSettings /></ShinyConfigContext.Provider>,
    );
    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    expect(screen.getByText(/Logging is waiting for another addin to finish pruning old logs \(busy\)/)).toBeTruthy();
    rendered.rerender(
      <ShinyConfigContext.Provider value={ctxWith({ diagnosticsLogging: {
        ...logging, writerStartup: "failed", writerReason: "closed",
      } })}><SidebarSettings /></ShinyConfigContext.Provider>,
    );
    expect(screen.getByText(/Logging stopped or could not start \(closed\)/)).toBeTruthy();
  });
});

describe("ThinkingControl", () => {
  const thinkingOpts = [
    { value: "default", label: "Default" },
    { value: "adaptive", label: "Adaptive" },
    { value: "enabled", label: "Extended" },
    { value: "disabled", label: "Off" },
  ];
  it("absent without capability", () => {
    render(<ShinyConfigContext.Provider value={baseContext}><ThinkingControl /></ShinyConfigContext.Provider>);
    expect(screen.queryByLabelText("Thinking level")).toBeNull();
  });
  it("renders options and delegates selection", () => {
    const setValue = vi.fn();
    render(
      <ShinyConfigContext.Provider value={{ ...baseContext, thinking: { value: "default", options: thinkingOpts, setValue } }}>
        <ThinkingControl />
      </ShinyConfigContext.Provider>,
    );
    const select = screen.getByLabelText("Thinking level") as HTMLSelectElement;
    expect(select.value).toBe("default");
    expect(screen.getByRole("option", { name: "Extended" })).toBeTruthy();
    fireEvent.change(select, { target: { value: "enabled" } });
    expect(setValue).toHaveBeenCalledWith("enabled");
  });
});


describe("Assistant text size and constrained Settings layout", () => {
  it("offers three assistant text sizes and delegates the selected value", () => {
    const setAssistantTextSize = vi.fn();
    const context = {
      ...baseContext,
      assistantTextSize: "small",
      setAssistantTextSize,
    } as ShinyConfigCtx;
    render(
      <ShinyConfigContext.Provider value={context}>
        <SidebarSettings />
      </ShinyConfigContext.Provider>,
    );

    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    const select = screen.getByLabelText("Assistant text size") as HTMLSelectElement;
    expect(select.value).toBe("small");
    expect(Array.from(select.options).map((option) => option.value))
      .toEqual(["small", "compact", "medium"]);
    expect(Array.from(select.options).map((option) => option.textContent))
      .toEqual(["Small", "Medium", "Default"]);
    fireEvent.change(select, { target: { value: "compact" } });
    expect(setAssistantTextSize).toHaveBeenCalledWith("compact");
  });

  it("lays settings out as a page with a section list that jumps and closes on Escape or backdrop (Plan 196)", () => {
    const context = {
      ...baseContext,
      assistantTextSize: "medium",
      setAssistantTextSize: vi.fn(),
    } as ShinyConfigCtx;
    const { container } = render(
      <div className="aui-root relative h-96">
        <ShinyConfigContext.Provider value={context}>
          <SidebarSettings />
        </ShinyConfigContext.Provider>
      </div>,
    );
    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    const dialog = container.querySelector('[data-slot="aui_settings_dialog"]') as HTMLElement;
    expect(dialog.getAttribute("aria-modal")).toBe("true");
    expect(container.querySelector('[data-slot="aui_settings_body"]')?.className).toContain("overflow-y-auto");
    const nav = [...container.querySelectorAll('[data-slot="aui_settings_nav_item"]')].map((item) => item.getAttribute("data-section"));
    expect(nav).toEqual(["appearance"]);  // only sections with content are listed
    const appearance = container.querySelector('[data-section="appearance"]') as HTMLButtonElement;
    Element.prototype.scrollIntoView = vi.fn();
    fireEvent.click(appearance);
    expect(appearance.getAttribute("aria-current")).toBe("true");
    fireEvent.keyDown(dialog, { key: "Escape" });
    expect(container.querySelector('[data-slot="aui_settings_dialog"]')).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    fireEvent.pointerDown(container.querySelector('[data-slot="aui_settings_backdrop"]') as HTMLElement);
    expect(container.querySelector('[data-slot="aui_settings_dialog"]')).toBeNull();
  });
});


describe("Show Claude edits in RStudio setting", () => {
  it("renders only with capability and delegates the controlled checkbox", () => {
    const setShowClaudeEditsInRStudio = vi.fn();
    const context = {
      ...baseContext,
      showClaudeEditsInRStudio: true,
      setShowClaudeEditsInRStudio,
    } as ShinyConfigCtx;
    render(
      <ShinyConfigContext.Provider value={context}>
        <SidebarSettings />
      </ShinyConfigContext.Provider>,
    );

    fireEvent.click(screen.getByRole("button", { name: "Settings" }));
    const checkbox = screen.getByRole("checkbox", {
      name: "Show Claude edits in RStudio",
    }) as HTMLInputElement;
    expect(checkbox.checked).toBe(true);
    fireEvent.click(checkbox);
    expect(setShowClaudeEditsInRStudio).toHaveBeenCalledOnce();
    expect(setShowClaudeEditsInRStudio).toHaveBeenCalledWith(false);
  });

  it("does not expose the control without the RStudio capability", () => {
    render(
      <ShinyConfigContext.Provider value={baseContext}>
        <SidebarSettings />
      </ShinyConfigContext.Provider>,
    );
    expect(screen.queryByRole("button", { name: "Settings" })).toBeNull();
    expect(screen.queryByRole("checkbox", {
      name: "Show Claude edits in RStudio",
    })).toBeNull();
  });
});

describe("Desktop notifications setting (Plan 214)", () => {
  const fakeNotifier = (initial: { pref: boolean; state: string }) => {
    let pref = initial.pref;
    let state = initial.state;
    let mode = "other";
    const listeners = new Set<() => void>();
    return {
      mode: () => mode,
      setMode: vi.fn((next: string) => { mode = next; listeners.forEach((fn) => fn()); }),
      preference: () => pref,
      state: () => state,
      subscribe: (fn: () => void) => { listeners.add(fn); return () => listeners.delete(fn); },
      setPreference: vi.fn(async (on: boolean) => {
        pref = on;
        state = on ? "on" : "off";
        listeners.forEach((fn) => fn());
      }),
    } as unknown as NonNullable<ShinyConfigCtx["desktopNotifier"]>;
  };
  const open = (desktopNotifier?: ShinyConfigCtx["desktopNotifier"]) => {
    render(
      <InspectorProvider>
        <ShinyConfigContext.Provider value={{ ...baseContext, desktopNotifier }}>
          <SidebarSettings />
        </ShinyConfigContext.Provider>
      </InspectorProvider>,
    );
    const trigger = screen.queryByRole("button", { name: "Settings" });
    if (trigger) fireEvent.click(trigger);
  };

  it("is absent without the addon", () => {
    open(undefined);
    expect(screen.queryByLabelText("Desktop notifications")).toBeNull();
  });

  it("turns on from the click and shows the state", () => {
    const notifier = fakeNotifier({ pref: false, state: "off" });
    open(notifier);
    const box = screen.getByLabelText("Desktop notifications") as HTMLInputElement;
    expect(box.checked).toBe(false);
    fireEvent.click(box);
    expect(notifier.setPreference).toHaveBeenCalledWith(true);
    expect(box.checked).toBe(true);
    expect(document.querySelector("[data-slot='aui_desktop_notify_state']")?.getAttribute("data-state")).toBe("on");
  });

  it("explains a browser block and disables an unsupported browser", () => {
    open(fakeNotifier({ pref: true, state: "blocked" }));
    expect(screen.getByText(/Blocked by the browser/)).toBeTruthy();
    cleanup();
    open(fakeNotifier({ pref: false, state: "unsupported" }));
    expect((screen.getByLabelText("Desktop notifications") as HTMLInputElement).disabled).toBe(true);
    expect((screen.getByLabelText("When to notify") as HTMLSelectElement).disabled).toBe(true);
  });

  it("offers when to notify: other conversations by default, always, or only when away", () => {
    const notifier = fakeNotifier({ pref: true, state: "on" });
    open(notifier);
    const select = screen.getByLabelText("When to notify") as HTMLSelectElement;
    expect(select.disabled).toBe(false);
    expect(select.value).toBe("other");
    expect([...select.options].map((o) => o.value)).toEqual(["other", "always", "away"]);
    fireEvent.change(select, { target: { value: "always" } });
    expect(notifier.setMode).toHaveBeenCalledWith("always");
    expect((screen.getByLabelText("When to notify") as HTMLSelectElement).value).toBe("always");
    // Off: the choice stays visible but cannot be changed.
    fireEvent.click(screen.getByLabelText("Desktop notifications"));
    expect((screen.getByLabelText("When to notify") as HTMLSelectElement).disabled).toBe(true);
  });
});
