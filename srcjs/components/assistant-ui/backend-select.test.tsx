// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import type { ReactElement } from "react";
import { cleanup, fireEvent, render } from "@testing-library/react";
import { ShinyConfigContext, type ShinyConfigCtx } from "../../shiny-config-context";
import { BackendSelect, CopilotAutoStartToggle } from "./settings-controls";
import { parseClaudeKiroState } from "../../claude-kiro-addon";
import { parseCopilotServiceAddon } from "../../copilot-service-addon";
import { serviceStatusLabel } from "./thread";

afterEach(() => cleanup());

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
