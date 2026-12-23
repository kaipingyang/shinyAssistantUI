/** @vitest-environment jsdom */
// 0.5.9.9002: the addin's AskUserForm card stays open like AskUserQuestion and never
// joins a collapsed "Tool ×N" run (a ToolSearch loading it used to fold it away).
import { cleanup, render } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import { ShinyToolFallback } from "@/shiny-tool-fallback";
import { _clearToolCardStateForTests } from "./tool-card-frame";
import { toolRunKeys } from "./tool-header";
import { computeMessageRuns } from "./tool-runs";
import { askUserFormSettled } from "./ask-user-form-result";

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

// 0.5.9.9005/9006: a settled form shows its answers (or the cancelled state) in place
// of the args and raw Result (see ask-user-form-answers.test.tsx). Args and the raw Result block stay for
// results we cannot read, errors and refusals.
describe("AskUserForm settled card", () => {
  const wrap = (body: unknown) => [{ type: "text", text: JSON.stringify(body) }];
  const argsShown = (c: HTMLElement) => c.querySelector('[data-slot="tool-fallback-content"] [data-slot="tool-fallback-args"]') !== null;
  const rawShown = (c: HTMLElement) => c.querySelector(".aui-shiny-tool-result") !== null;

  it("recognises submitted and cancelled results only", () => {
    expect(askUserFormSettled(wrap({ submitted: true, values: { name: "A" } }))).toBe(true);
    expect(askUserFormSettled('{"submitted":true,"values":{}}')).toBe(true);
    expect(askUserFormSettled({ submitted: true, values: {} })).toBe(true);
    expect(askUserFormSettled(wrap({ submitted: false, values: {}, reason: "user" }))).toBe(true);
    expect(askUserFormSettled(wrap({ submitted: false, values: {}, reason: "timeout" }))).toBe(true);
    expect(askUserFormSettled(wrap({ submitted: false, values: {}, reason: "unavailable" }))).toBe(false);
    expect(askUserFormSettled(wrap({ submitted: true }))).toBe(false);
    expect(askUserFormSettled("[AskUserForm] Invalid form.")).toBe(false);
    expect(askUserFormSettled(undefined)).toBe(false);
    expect(askUserFormSettled([{ type: "text", text: "{" }])).toBe(false);
  });

  it("hides args and the raw result once submitted, keeps the header", () => {
    const view = render(<ShinyToolFallback {...props("s1", wrap({ submitted: true, values: { name: "A" } }))} />);
    expect(view.container.querySelector('[data-slot="tool-fallback-trigger"]')).not.toBeNull();
    expect(expanded(view.container)).toBe("true");
    expect(argsShown(view.container)).toBe(false);
    expect(rawShown(view.container)).toBe(false);
    expect(view.container.textContent).not.toContain("submitted");
  });

  it("hides them for a cancelled form too", () => {
    const view = render(<ShinyToolFallback {...props("s2", wrap({ submitted: false, values: {}, reason: "user" }))} />);
    expect(argsShown(view.container)).toBe(false);
    expect(rawShown(view.container)).toBe(false);
  });

  it("keeps args and raw result while pending, for unknown results, errors and refusals", () => {
    const pending = render(<ShinyToolFallback {...props("p1")} />);
    expect(argsShown(pending.container)).toBe(true);
    cleanup();
    const unknown = render(<ShinyToolFallback {...props("u1", "[AskUserForm] Invalid form.")} />);
    expect(argsShown(unknown.container)).toBe(true);
    expect(rawShown(unknown.container)).toBe(true);
    cleanup();
    const unavailable = render(<ShinyToolFallback {...props("u2", wrap({ submitted: false, values: {}, reason: "unavailable" }))} />);
    expect(rawShown(unavailable.container)).toBe(true);
    cleanup();
    const failed = render(<ShinyToolFallback {...props("e1", wrap({ submitted: true, values: {} }), { isError: true })} />);
    expect(argsShown(failed.container)).toBe(true);
    expect(rawShown(failed.container)).toBe(true);
    cleanup();
    const denied = render(<ShinyToolFallback {...props("d1", wrap({ submitted: true, values: {} }), { approvalResult: "denied" })} />);
    expect(rawShown(denied.container)).toBe(true);
  });
});
