/** @vitest-environment jsdom */
// 0.5.9.9002: the addin's AskUserForm card stays open like AskUserQuestion and never
// joins a collapsed "Tool ×N" run (a ToolSearch loading it used to fold it away).
import { cleanup, render } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import { ShinyToolFallback } from "@/shiny-tool-fallback";
import { _clearToolCardStateForTests } from "./tool-card-frame";
import { toolRunKeys } from "./tool-header";
import { computeMessageRuns } from "./tool-runs";

const FORM = "mcp__ui__AskUserForm";

afterEach(() => {
  cleanup();
  _clearToolCardStateForTests();
});

function props(id: string, result?: unknown, artifact: Record<string, unknown> = {}) {
  const args = { title: "Setup", fields: [{ id: "name", type: "text", label: "Name" }] };
  return {
    type: "tool-call",
    toolName: FORM,
    toolCallId: id,
    args,
    argsText: JSON.stringify(args),
    result,
    status: result === undefined ? { type: "running" } : { type: "complete" },
    artifact: { inputId: "chat-f", ...artifact },
  } as never;
}
const expanded = (c: HTMLElement) =>
  c.querySelector('[data-slot="tool-fallback-trigger"]')!.getAttribute("aria-expanded");

describe("AskUserForm card", () => {
  it("is open while waiting and stays open when the result arrives", () => {
    const view = render(<ShinyToolFallback {...props("form-live")} />);
    expect(expanded(view.container)).toBe("true");
    view.rerender(<ShinyToolFallback {...props("form-live", '{"submitted":true,"values":{"name":"A"}}')} />);
    expect(expanded(view.container)).toBe("true");
  });

  it("opens from history", () => {
    const view = render(<ShinyToolFallback {...props("form-hist", '{"submitted":true}')} />);
    expect(expanded(view.container)).toBe("true");
  });

  it("other tools keep their default (closed when done)", () => {
    const view = render(<ShinyToolFallback {...({ ...(props("bash-1", "ok") as object), toolName: "Bash" } as never)} />);
    expect(expanded(view.container)).toBe("false");
  });

  it("is never merged into a run, also after the ToolSearch that loads it", () => {
    const tc = (toolName: string, artifact?: Record<string, unknown>) => ({ type: "tool-call", toolName, artifact });
    expect(toolRunKeys([tc(FORM), tc(FORM)])).toEqual([null, null]);
    const surface = tc("present", { shinyA2ui: { surfaceId: "ask-form-1" } });
    expect(toolRunKeys([surface, surface])).toEqual([null, null]);
    const msg = (id: string, toolName: string) => ({
      id, role: "assistant", content: [{ type: "tool-call", toolName, toolCallId: id }],
    });
    const runs = computeMessageRuns([msg("t1", "ToolSearch"), msg("f1", FORM), msg("f2", FORM)] as never);
    expect(runs.size).toBe(0);
  });
});
