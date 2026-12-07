// @vitest-environment jsdom
import { afterEach, describe, expect, it } from "vitest";
import { cleanup, render } from "@testing-library/react";
import { ShinyToolFallback } from "./shiny-tool-fallback";
import { _clearToolCardStateForTests } from "./tool-ui/tool-card-frame";
import { runDuration } from "./components/assistant-ui/tool-run";

afterEach(() => { cleanup(); _clearToolCardStateForTests(); });

// eslint-disable-next-line @typescript-eslint/no-explicit-any
const card = (props: Record<string, unknown>) => render(<ShinyToolFallback {...(props as any)} />);

describe("Plan 205 tool card header", () => {
  it("shows Tool(args) without 'Used tool:' and keeps the aria-label", () => {
    const view = card({
      toolName: "Bash", toolCallId: "h1", args: { command: "ls -la" }, argsText: "{}",
      result: "a\nb", status: { type: "complete" }, artifact: {},
    });
    const trigger = view.container.querySelector("[data-slot=tool-fallback-trigger]")!;
    expect(trigger.textContent).not.toContain("Used tool");
    expect(view.container.querySelector("[data-slot=tool-fallback-name]")?.textContent).toBe("Bash");
    expect(view.container.querySelector("[data-slot=tool-fallback-args]")?.textContent).toBe("(ls -la)");
    expect(trigger.getAttribute("aria-label")).toBe("Used tool: Bash(ls -la)");
    expect(view.container.querySelector("[data-tool-kind=terminal]")).toBeTruthy();
    expect(view.container.querySelector("[data-slot=tool-fallback-summary]")?.textContent).toBe("exit 0");
  });

  it("marks a failed Bash exit code red and flags the card for attention", () => {
    const view = card({
      toolName: "Bash", toolCallId: "h2", args: { command: "false" }, argsText: "{}",
      result: "Exit code 1\nboom", status: { type: "incomplete", reason: "error" }, artifact: { isError: true },
    });
    const summary = view.container.querySelector("[data-slot=tool-fallback-summary]")!;
    expect(summary.textContent).toBe("exit 1");
    expect(summary.getAttribute("data-tone")).toBe("error");
    expect(view.container.querySelector(".aui-shiny-tool")?.getAttribute("data-tool-attention")).toBe("true");
  });

  it("names MCP tools server · tool with a plug icon", () => {
    const view = card({
      toolName: "mcp__r_session__run_r", toolCallId: "h3", args: {}, argsText: "{}",
      result: "ok", status: { type: "complete" }, artifact: {},
    });
    expect(view.container.querySelector("[data-slot=tool-fallback-name]")?.textContent).toBe("r_session · run_r");
    expect(view.container.querySelector("[data-tool-kind=mcp]")).toBeTruthy();
  });

  it("flags running and approval cards, not finished ones", () => {
    const running = card({
      toolName: "WebSearch", toolCallId: "h4", args: { query: "q" }, argsText: "{}",
      result: undefined, status: { type: "running" }, artifact: {},
    });
    expect(running.container.querySelector(".aui-shiny-tool")?.getAttribute("data-tool-attention")).toBe("true");
    cleanup();
    const approval = card({
      toolName: "Bash", toolCallId: "h5", args: { command: "rm x" }, argsText: "{}",
      result: undefined, status: { type: "requires-action" }, artifact: { requiresApproval: true, inputId: "i" },
    });
    expect(approval.container.querySelector(".aui-shiny-tool")?.getAttribute("data-tool-attention")).toBe("true");
    cleanup();
    // A decided approval keeps its "✓ Approved" line visible inside a collapsed run.
    const decided = card({
      toolName: "Bash", toolCallId: "h7", args: { command: "rm x" }, argsText: "{}",
      result: "done", status: { type: "complete" },
      artifact: { requiresApproval: true, approvalResult: "approved", inputId: "i" },
    });
    expect(decided.container.querySelector("[data-approval-result=approved]")).toBeTruthy();
    expect(decided.container.querySelector(".aui-shiny-tool")?.getAttribute("data-tool-attention")).toBe("true");
    cleanup();
    // A live error on part.isError flags the card but leaves the expanded body unchanged.
    const liveError = card({
      toolName: "Bash", toolCallId: "h8", args: { command: "false" }, argsText: "{}",
      result: "The user declined this command.", status: { type: "complete" }, isError: true, artifact: {},
    });
    expect(liveError.container.querySelector(".aui-shiny-tool")?.getAttribute("data-tool-attention")).toBe("true");
    expect(liveError.container.querySelector("pre.text-destructive")).toBeNull();
    cleanup();
    const done = card({
      toolName: "Read", toolCallId: "h6", args: { file_path: "a.R" }, argsText: "{}",
      result: "     1\tx\n     2\ty", status: { type: "complete" }, artifact: {},
    });
    expect(done.container.querySelector(".aui-shiny-tool")?.hasAttribute("data-tool-attention")).toBe(false);
    expect(done.container.querySelector("[data-slot=tool-fallback-summary]")?.textContent).toBe("2 lines");
  });

  it("totals a run from its first start to its last end, only when all finished", () => {
    expect(runDuration([
      { timing: { startedAt: 1000, completedAt: 1500 } },
      { timing: { startedAt: 1600, completedAt: 4400 } },
    ])).toBe(3400);
    expect(runDuration([{ timing: { startedAt: 1000 } }, { timing: { startedAt: 2000, completedAt: 3000 } }]))
      .toBeUndefined();
  });
});
