// @vitest-environment jsdom
// 0.5.8.9052: closing a "Bash ×2" run hides every card in it, also while a later
// tool keeps streaming and after the user opened one of the cards. Only a card
// that waits for the user's approval stays visible.
import { readFileSync } from "node:fs";
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import {
  AssistantRuntimeProvider,
  useExternalStoreRuntime,
  type ThreadMessageLike,
} from "@assistant-ui/react";
import { ShinyConfigContext, type ShinyConfigCtx } from "../../shiny-config-context";
import type { ReactNode } from "react";
import { Thread } from "./thread";
import { ShinyToolFallback } from "../../shiny-tool-fallback";
import { _clearToolCardStateForTests } from "../../tool-ui/tool-card-frame";
import { _clearRunStateForTests, computeMessageRuns } from "../../tool-ui/tool-runs";

globalThis.ResizeObserver ??= class {
  observe() {}
  unobserve() {}
  disconnect() {}
} as any;
globalThis.IntersectionObserver ??= class {
  observe() {}
  unobserve() {}
  disconnect() {}
  takeRecords() { return []; }
} as any;
HTMLElement.prototype.scrollTo ??= vi.fn();
Element.prototype.scrollIntoView ??= vi.fn();

// The rules that hide the cards of a closed run, taken from globals.css as is.
const cssLines = readFileSync("srcjs/globals.css", "utf8").split("\n");
const runRules = cssLines.flatMap((line, start) => {
  if (!/\{\s*$/.test(line) || line.includes("::")) return [];
  if (!/aui-tool-run\[data-open="false"\]|data-tool-run-open="false"/.test(line)) return [];
  const end = cssLines.findIndex((l, k) => k > start && l.trim() === "}");
  return [cssLines.slice(start, end + 1).join("\n")];
});

const baseContext: ShinyConfigCtx = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {},
};

type Part = Record<string, unknown>;
const bash = (id: string, command: string, extra: Part = {}): ThreadMessageLike => ({
  id, role: "assistant",
  status: { type: "complete", reason: "stop" } as any,
  content: [{
    type: "tool-call", toolCallId: `tc-${id}`, toolName: "Bash",
    args: { command }, argsText: JSON.stringify({ command }),
    result: "Exit code 1\nboom", isError: true, artifact: { isError: true, inputId: "chat" },
    ...extra,
  } as any],
});
const running = (id: string, argsText: string, result?: string): ThreadMessageLike => ({
  id, role: "assistant",
  status: (result === undefined ? { type: "running" } : { type: "complete", reason: "stop" }) as any,
  content: [{
    type: "tool-call", toolCallId: `tc-${id}`, toolName: "Bash",
    args: { command: "sleep 20" }, argsText,
    ...(result === undefined ? {} : { result }),
    artifact: { inputId: "chat" },
  } as any],
});
const text = (id: string, body: string): ThreadMessageLike => ({
  id, role: "assistant", status: { type: "complete", reason: "stop" } as any,
  content: [{ type: "text", text: body } as any],
});
const user: ThreadMessageLike = { id: "u1", role: "user", content: [{ type: "text", text: "go" } as any] };

// The components AssistantUI.tsx passes to the thread.
const StableToolGroup = ({ children }: { children?: ReactNode }) => (
  <div className="aui-tool-group flex flex-col gap-2">{children}</div>
);
const components = { ToolFallback: ShinyToolFallback, ToolGroup: StableToolGroup } as any;

function Harness({ messages, isRunning }: { messages: ThreadMessageLike[]; isRunning: boolean }) {
  const runtime = useExternalStoreRuntime({
    messages, isRunning, convertMessage: (m) => m, onNew: async () => {},
  });
  return (
    <div className="aui-root">
      <style>{runRules.join("\n")}</style>
      <AssistantRuntimeProvider runtime={runtime}>
        <ShinyConfigContext.Provider value={baseContext}>
          <Thread components={components} />
        </ShinyConfigContext.Provider>
      </AssistantRuntimeProvider>
    </div>
  );
}

const cardFor = (root: HTMLElement, command: string) =>
  [...root.querySelectorAll<HTMLElement>(".aui-shiny-tool")].find((c) =>
    c.querySelector("[data-slot=tool-fallback-trigger]")?.getAttribute("aria-label")?.includes(`Bash(${command})`))!;
// Hidden by the card's own rule, or by the rule on its message row.
const shown = (el: HTMLElement) => {
  for (let n: HTMLElement | null = el; n; n = n.parentElement) {
    if (getComputedStyle(n).display === "none") return false;
  }
  return true;
};
const trigger = (root: HTMLElement) => root.querySelector<HTMLElement>("[data-slot=aui_tool_run_trigger]")!;
// The card belongs to the run: its message row carries the run id of the header.
const runOf = (card: HTMLElement) =>
  card.closest<HTMLElement>("[data-slot=aui_assistant-message-root]")?.dataset.toolRun;

afterEach(() => { cleanup(); _clearToolCardStateForTests(); _clearRunStateForTests(); });

describe("closing a tool run while a later tool runs", () => {
  it("picks up the run rules from globals.css", () => {
    expect(runRules.length).toBe(3);
  });

  it("keeps the run key while the later Bash streams and after it ends", () => {
    const base = [user, bash("a", "make one"), bash("b", "make two"), text("t", "between")];
    const before = computeMessageRuns([...base, running("c", "{\"comm")] as any);
    const during = computeMessageRuns([...base, running("c", "{\"command\":\"sleep 20\"}")] as any);
    const after = computeMessageRuns([...base, running("c", "{}", "slept")] as any);
    for (const runs of [before, during, after]) {
      expect(runs.get("a")).toMatchObject({ role: "head", run: "tc-a", count: 2, failed: 2 });
      expect(runs.get("b")).toEqual({ role: "member", run: "tc-a" });
      expect(runs.has("c")).toBe(false);
    }
  });

  it("hides both failed cards of a closed run, opened card included, during and after the run", () => {
    const base = [user, bash("a", "make one"), bash("b", "make two"), text("t", "between")];
    const view = render(<Harness messages={[...base, running("c", "{\"comm")]} isRunning />);
    const root = view.container;
    expect(trigger(root).getAttribute("aria-label")).toBe("Bash ×2");

    fireEvent.click(trigger(root));
    expect(shown(cardFor(root, "make one")) && shown(cardFor(root, "make two"))).toBe(true);
    // The user opens the first card, then closes the run.
    fireEvent.click(cardFor(root, "make one").querySelector("[data-slot=tool-fallback-trigger]")!);
    fireEvent.click(trigger(root));
    expect(trigger(root).getAttribute("aria-expanded")).toBe("false");

    // A streaming update of the later Bash (its arguments grow).
    view.rerender(<Harness messages={[...base, running("c", "{\"command\":\"sleep 20\"}")]} isRunning />);
    const runId = trigger(root).dataset.toolRunId;
    for (const command of ["make one", "make two"]) {
      const card = cardFor(root, command);
      expect(runOf(card)).toBe(runId);
      expect(shown(card), command).toBe(false);
    }
    expect(trigger(root).getAttribute("aria-expanded")).toBe("false");
    expect(shown(cardFor(root, "sleep 20"))).toBe(true);

    // The later Bash ends.
    act(() => { view.rerender(<Harness messages={[...base, running("c", "{}", "slept")]} isRunning={false} />); });
    expect(shown(cardFor(root, "make one")) || shown(cardFor(root, "make two"))).toBe(false);
    fireEvent.click(trigger(root));
    expect(shown(cardFor(root, "make one")) && shown(cardFor(root, "make two"))).toBe(true);
    fireEvent.click(trigger(root));
    expect(shown(cardFor(root, "make one")) || shown(cardFor(root, "make two"))).toBe(false);
  });

  it("hides every card of a closed run that holds the running Bash, and once it finished", () => {
    const base = [user, bash("a", "make one", { result: "ok", isError: false, artifact: { inputId: "chat" } }),
      bash("b", "make two", { result: "ok", isError: false, artifact: { inputId: "chat" } })];
    const view = render(<Harness messages={[...base, running("c", "{\"comm")]} isRunning />);
    const root = view.container;
    expect(trigger(root).getAttribute("aria-label")).toBe("Bash ×3");
    fireEvent.click(trigger(root));
    fireEvent.click(cardFor(root, "make one").querySelector("[data-slot=tool-fallback-trigger]")!);
    fireEvent.click(trigger(root));
    view.rerender(<Harness messages={[...base, running("c", "{\"command\":\"sleep 20\"}")]} isRunning />);
    const runId = trigger(root).dataset.toolRunId;
    for (const command of ["make one", "make two", "sleep 20"]) {
      expect(runOf(cardFor(root, command))).toBe(runId);
      expect(shown(cardFor(root, command)), command).toBe(false);
    }
    act(() => { view.rerender(<Harness messages={[...base, running("c", "{}", "slept")]} isRunning={false} />); });
    for (const command of ["make one", "make two", "sleep 20"]) expect(shown(cardFor(root, command)), command).toBe(false);
  });

  // 0.5.9.9008: a waiting approval is answered in the dock above the composer; its
  // row in the closed run stays hidden before and after the answer (stable height).
  it("hides approved cards of a closed run and shows the waiting one in the dock", () => {
    const decided = { result: "ok", isError: false, artifact: { inputId: "chat", requiresApproval: true, approvalResult: "approved" } };
    const messages = [user, bash("a", "make one", decided), bash("b", "make two", decided),
      bash("c", "rm x", { result: undefined, isError: false, status: { type: "requires-action" },
        artifact: { inputId: "chat", requiresApproval: true } })];
    const view = render(<Harness messages={messages} isRunning />);
    const root = view.container;
    expect(trigger(root).getAttribute("aria-label")).toBe("Bash ×3");
    expect(trigger(root).getAttribute("aria-expanded")).toBe("false");
    expect(shown(cardFor(root, "make one")) || shown(cardFor(root, "make two"))).toBe(false);
    const listCard = [...root.querySelectorAll<HTMLElement>("[data-slot=aui_message-group] .aui-shiny-tool")]
      .find((c) => c.querySelector("[data-slot=tool-fallback-trigger]")?.getAttribute("aria-label")?.includes("Bash(rm x)"))!;
    expect(listCard.querySelector("[data-approval-docked]")).not.toBeNull();
    expect(shown(listCard)).toBe(false);
    const dock = root.querySelector<HTMLElement>("[data-slot=aui_approval_dock]")!;
    expect(dock.querySelector("[data-approval-count]")?.textContent).toBe("1 / 1");
    expect(dock.querySelector("[data-approval-agent]")?.textContent).toBe("Main conversation");
    expect(shown(dock)).toBe(true);
    expect([...dock.querySelectorAll("button")].some((b) => /Approve/.test(b.textContent ?? ""))).toBe(true);
  });

  it("hides failed cards of a closed run inside one message", () => {
    const one: ThreadMessageLike = {
      id: "m", role: "assistant", status: { type: "running" } as any,
      content: [
        ...(bash("a", "make one").content as any[]),
        ...(bash("b", "make two").content as any[]),
      ],
    };
    const view = render(<Harness messages={[user, one, text("t", "between"), running("c", "{}")]} isRunning />);
    const root = view.container;
    const run = root.querySelector<HTMLElement>("[data-slot=aui_tool_run]")!;
    expect(run.dataset.open).toBe("false");
    for (const command of ["make one", "make two"]) {
      expect(cardFor(root, command).closest("[data-slot=aui_tool_run]")).toBe(run);
      expect(shown(cardFor(root, command)), command).toBe(false);
    }
  });
});
