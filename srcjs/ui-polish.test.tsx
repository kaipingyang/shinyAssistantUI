// @vitest-environment jsdom
// Plan 186: OPT-018 (light-only colour scheme), OPT-019 (backend-aware agent label).
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render } from "@testing-library/react";
import { resolveAgentLabel, resolveColorScheme } from "./helpers";
import { applyWidgetTheme } from "./widget-theme";
import { ShinyToolFallback } from "./shiny-tool-fallback";
import { ShinyConfigContext, type ShinyConfigCtx } from "./shiny-config-context";
import { _clearApprovalHandlers } from "./approval-registry";

afterEach(() => {
  cleanup();
  _clearApprovalHandlers();
  vi.unstubAllGlobals();
});

describe("resolveColorScheme (OPT-018: dark temporarily disabled)", () => {
  it.each([false, true, "auto", undefined, null, "dark"])(
    "dark_mode=%s renders the light scheme even when the system prefers dark",
    (value) => {
      expect(resolveColorScheme(value, true)).toBe("light");
      expect(resolveColorScheme(value, false)).toBe("light");
    },
  );
});

describe("applyWidgetTheme", () => {
  it("never adds a dark class, pins Bootstrap/native light and installs no media listener", () => {
    const listen = vi.fn();
    const matchMedia = vi.fn(() => ({ matches: true, addEventListener: listen, removeEventListener: vi.fn() }));
    vi.stubGlobal("matchMedia", matchMedia);
    for (const dark_mode of [true, "auto", false]) {
      const el = document.createElement("div");
      el.classList.add("dark", "aui-dark");
      const cleanupFn = applyWidgetTheme(el, { dark_mode, theme: { primary: "#a21caf" } });
      expect(el.classList.contains("dark")).toBe(false);
      expect(el.classList.contains("aui-dark")).toBe(false);
      expect(el.getAttribute("data-bs-theme")).toBe("light");
      expect(el.style.colorScheme).toBe("light");
      expect(el.style.getPropertyValue("--primary")).toBe("#a21caf");
      cleanupFn?.();
    }
    expect(listen).not.toHaveBeenCalled();
  });
});

describe("resolveAgentLabel (OPT-019)", () => {
  it("defaults to Claude when the backend does not name itself", () => {
    expect(resolveAgentLabel(undefined)).toBe("Claude");
    expect(resolveAgentLabel({})).toBe("Claude");
    expect(resolveAgentLabel({ ui_capabilities: { agent_label: "  " } })).toBe("Claude");
    expect(resolveAgentLabel({ ui_capabilities: { agent_label: 3 } })).toBe("Claude");
  });
  it("uses the backend label from ui_capabilities", () => {
    expect(resolveAgentLabel({ ui_capabilities: { agent_label: "Kiro" } })).toBe("Kiro");
    expect(resolveAgentLabel({ ui_capabilities: { agent_label: " Claude " } })).toBe("Claude");
  });
});

function renderApproval(agentLabel?: string) {
  const props = {
    toolName: "Bash",
    toolCallId: `tc-${agentLabel ?? "default"}`,
    argsText: "{}",
    args: { command: "ls" },
    result: undefined,
    status: { type: "requires-action" },
    artifact: { requiresApproval: true, inputId: "chat_input" },
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
  } as any;
  const card = <ShinyToolFallback {...props} />;
  if (agentLabel === undefined) return render(card);
  const ctx = { agentLabel } as unknown as ShinyConfigCtx;
  return render(<ShinyConfigContext.Provider value={ctx}>{card}</ShinyConfigContext.Provider>);
}

describe("approval card wording follows the backend", () => {
  it("Kiro: Deny & tell Kiro…, no Claude anywhere", () => {
    const { container, getByText, getByPlaceholderText } = renderApproval("Kiro");
    fireEvent.click(getByText(/Deny & tell Kiro/));
    expect(getByPlaceholderText(/Tell Kiro what to do differently/)).toBeTruthy();
    expect(container.innerHTML).not.toMatch(/Claude/);
  });
  it("Claude (explicit and default) keeps its text", () => {
    expect(renderApproval("Claude").getByText(/Deny & tell Claude/)).toBeTruthy();
    cleanup();
    expect(renderApproval().getByText(/Deny & tell Claude/)).toBeTruthy();
  });
});
