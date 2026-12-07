// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import type { ReactElement } from "react";
import { cleanup, fireEvent, render } from "@testing-library/react";
import { ShinyConfigContext, type ShinyConfigCtx } from "../../shiny-config-context";
import { BackendSelect, ClaudeKiroSetupButton, CopilotAutoStartToggle } from "./settings-controls";
import { ClaudeKiroNotice, resetClaudeKiroInstallerPending } from "./claude-kiro-notice";
import { parseClaudeKiroState } from "../../claude-kiro-addon";
import { parseCopilotServiceAddon } from "../../copilot-service-addon";
import { serviceStatusLabel, ShinyServiceStatus } from "./thread";

afterEach(() => { cleanup(); resetClaudeKiroInstallerPending(); vi.restoreAllMocks(); });

const withCtx = (ctx: Partial<ShinyConfigCtx>, node: ReactElement) =>
  render(<ShinyConfigContext.Provider value={ctx as ShinyConfigCtx}>{node}</ShinyConfigContext.Provider>);

describe("model backend", () => {
  it("parses the backend on the claude-kiro state", () => {
    expect(parseClaudeKiroState({ status: "hidden", backend: "copilot" }))
      .toEqual({ status: "hidden", backend: "copilot" });
    expect(parseClaudeKiroState({ status: "hidden", backend: "x" })).toEqual({ status: "hidden" });
  });

  it("parses an optional service label", () => {
    expect(parseCopilotServiceAddon({ addons: { copilotService: { version: 1,
      state: { status: "starting", autoStart: true, label: "Kiro proxy" } } } })?.state.label)
      .toBe("Kiro proxy");
  });

  it("labels the banner by service", () => {
    expect(serviceStatusLabel({ status: "failed", autoStart: true, label: "Kiro proxy" }))
      .toBe("Kiro proxy is not ready");
    expect(serviceStatusLabel({ status: "starting", autoStart: true })).toBe("Starting copilot-api…");
    expect(serviceStatusLabel({ status: "ready", autoStart: true, label: "Kiro proxy" })).toBe("Kiro proxy is ready");
  });

  it("selects the backend and hides the copilot toggle for Kiro", () => {
    const act = vi.fn();
    const ctx = { claudeKiro: { state: { status: "hidden" as const, backend: "kiro" as const }, act },
      autoStartCopilotApi: true, setAutoStartCopilotApi: () => {} };
    const { container } = withCtx(ctx, <><BackendSelect /><CopilotAutoStartToggle /></>);
    const select = container.querySelector("[data-slot=aui_backend_select] select") as HTMLSelectElement;
    expect(select.value).toBe("kiro");
    expect(container.querySelector("[data-slot=aui_copilot_auto_start]")).toBeNull();
    fireEvent.change(select, { target: { value: "copilot" } });
    expect(act).toHaveBeenCalledWith("set_backend", { value: "copilot" });
  });

  it("shows the copilot toggle for copilot and nothing without the addon", () => {
    const ctx = { claudeKiro: { state: { status: "hidden" as const, backend: "copilot" as const }, act: () => {} },
      autoStartCopilotApi: true, setAutoStartCopilotApi: () => {} };
    const { container } = withCtx(ctx, <><BackendSelect /><CopilotAutoStartToggle /></>);
    expect(container.querySelector("[data-slot=aui_copilot_auto_start]")).not.toBeNull();
    cleanup();
    const r = withCtx({}, <BackendSelect />);
    expect(r.container.innerHTML).toBe("");
  });
});

// Field report 2026-12-02: with claude-kiro current there was no way back into
// the installer to set the Kiro API key.
describe("claude-kiro setup entry points", () => {
  const fakeTab = () => ({ closed: false, opener: {}, location: { href: "" }, close: vi.fn() });

  it("Settings always offers the installer on the Kiro backend, and the notice points the tab at it", () => {
    const act = vi.fn();
    const tab = fakeTab();
    vi.spyOn(window, "open").mockReturnValue(tab as unknown as Window);
    const ctx = { claudeKiro: { state: { status: "hidden" as const, backend: "kiro" as const }, act } };
    const { container } = withCtx(ctx, <ClaudeKiroSetupButton />);
    const button = container.querySelector("[data-slot=aui_claude_kiro_setup] button") as HTMLButtonElement;
    expect(button.textContent).toBe("claude-kiro setup");
    fireEvent.click(button);
    expect(window.open).toHaveBeenCalledTimes(1);
    expect(act).toHaveBeenCalledWith("upgrade", { requestId: expect.stringMatching(/^kiro-/) });
    const requestId = act.mock.calls[0][1].requestId as string;
    cleanup();
    render(<ClaudeKiroNotice act={act}
      state={{ status: "installer", url: "https://example.test/p/abcd/", requestId }} />);
    expect(tab.location.href).toBe("https://example.test/p/abcd/");
  });

  it("Settings shows nothing on copilot or without the addon", () => {
    const ctx = { claudeKiro: { state: { status: "hidden" as const, backend: "copilot" as const }, act: () => {} } };
    expect(withCtx(ctx, <ClaudeKiroSetupButton />).container.innerHTML).toBe("");
    cleanup();
    expect(withCtx({}, <ClaudeKiroSetupButton />).container.innerHTML).toBe("");
  });

  it("a failed Kiro proxy offers Open setup next to Retry; copilot-api does not", () => {
    const act = vi.fn();
    vi.spyOn(window, "open").mockReturnValue(fakeTab() as unknown as Window);
    const kiro = { claudeKiro: { state: { status: "hidden" as const, backend: "kiro" as const }, act },
      retryService: () => {},
      serviceState: { status: "failed" as const, autoStart: true, label: "Kiro proxy",
        message: "claude-kiro: no Kiro API key found" } };
    const { container } = withCtx(kiro, <ShinyServiceStatus />);
    const open = container.querySelector("[data-slot=aui_service_open_setup]") as HTMLButtonElement;
    expect(open).not.toBeNull();
    fireEvent.click(open);
    expect(act).toHaveBeenCalledWith("upgrade", { requestId: expect.stringMatching(/^kiro-/) });
    cleanup();
    const copilot = { ...kiro, serviceState: { status: "failed" as const, autoStart: true } };
    expect(withCtx(copilot, <ShinyServiceStatus />).container
      .querySelector("[data-slot=aui_service_open_setup]")).toBeNull();
  });
});
