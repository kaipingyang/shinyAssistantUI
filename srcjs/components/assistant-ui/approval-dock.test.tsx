// @vitest-environment jsdom
// 0.5.9.9008: the approval dock shows one waiting request at a time ("1 / 3 ·
// agent"); the list keeps a one-line row per request; answering advances the dock
// and the list keeps every row (the row shows the decision instead).
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import { useState, type ReactNode } from "react";
import {
  AssistantRuntimeProvider,
  useExternalStoreRuntime,
  type ThreadMessageLike,
} from "@assistant-ui/react";
import { ShinyConfigContext, type ShinyConfigCtx } from "../../shiny-config-context";
import { Thread } from "./thread";
import { ShinyToolFallback } from "../../shiny-tool-fallback";
import { _clearToolCardStateForTests } from "../../tool-ui/tool-card-frame";
import { _clearRunStateForTests } from "../../tool-ui/tool-runs";
import { registerApprovalHandler, unregisterApprovalHandler } from "../../approval-registry";
import { markToolApprovalSubmitted } from "../../helpers";
import type { ApprovalQueueEntry } from "../../approval-dock";
import { _clearDockBatchesForTests } from "./approval-dock";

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

const baseContext: ShinyConfigCtx = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {}, currentThreadId: "t1",
};

const approval = (id: string, command: string, agent?: string): ThreadMessageLike => ({
  id: `tool-${id}`, role: "assistant",
  status: { type: "complete", reason: "stop" } as any,
  content: [{
    type: "tool-call", toolCallId: id, toolName: "Bash",
    args: { command }, argsText: JSON.stringify({ command }),
    artifact: {
      inputId: "chat", requiresApproval: true, backgroundApproval: true,
      ...(agent ? { agentId: `agent-${id}`, agentLabel: agent } : {}),
    },
  } as any],
});
const text = (id: string, body: string): ThreadMessageLike => ({
  id, role: "assistant", status: { type: "complete", reason: "stop" } as any,
  content: [{ type: "text", text: body } as any],
});
const user: ThreadMessageLike = { id: "u1", role: "user", content: [{ type: "text", text: "go" } as any] };
const components = {
  ToolFallback: ShinyToolFallback,
  ToolGroup: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
} as any;

let decided: string[] = [];
let setHarnessMessages: (update: (previous: ThreadMessageLike[]) => ThreadMessageLike[]) => void = () => {};
function Harness({ initial, queue }: { initial: ThreadMessageLike[]; queue: ApprovalQueueEntry[] }) {
  const [messages, setMessages] = useState(initial);
  setHarnessMessages = setMessages;
  registerApprovalHandler("chat", (toolCallId, approved) => {
    decided.push(toolCallId);
    setMessages((previous) => markToolApprovalSubmitted(previous, toolCallId, approved));
  });
  const runtime = useExternalStoreRuntime({
    messages, isRunning: false, convertMessage: (m) => m, onNew: async () => {},
  });
  return (
    <div className="aui-root">
      <AssistantRuntimeProvider runtime={runtime}>
        <ShinyConfigContext.Provider value={{ ...baseContext, approvalQueue: queue }}>
          <Thread components={components} />
        </ShinyConfigContext.Provider>
      </AssistantRuntimeProvider>
    </div>
  );
}

const dock = (root: HTMLElement) => root.querySelector<HTMLElement>("[data-slot=aui_approval_dock]");
const listRows = (root: HTMLElement) =>
  [...root.querySelectorAll<HTMLElement>("[data-slot=aui_message-group] .aui-shiny-tool")];
const approveInDock = (root: HTMLElement) => {
  const button = [...dock(root)!.querySelectorAll("button")].find((b) => /^\s*Approve\s*$/.test(b.textContent ?? ""))!;
  fireEvent.click(button);
};

describe("approval dock", () => {
  afterEach(() => {
    cleanup();
    unregisterApprovalHandler("chat");
    _clearToolCardStateForTests();
    _clearRunStateForTests();
    _clearDockBatchesForTests();
    decided = [];
  });

  it("shows 1 / 3, advances on Approve, and keeps every list row", async () => {
    const messages = [user, approval("a", "one", "Review tests"), text("m", "between")];
    // Two more requests wait in R (not cards yet).
    const queue = [{ requestId: "r2", toolCallId: "b" }, { requestId: "r3", toolCallId: "c" }];
    const view = render(<Harness initial={messages} queue={queue} />);
    const root = view.container;
    expect(dock(root)!.querySelector("[data-approval-count]")!.textContent).toBe("1 / 3");
    expect(dock(root)!.querySelector("[data-approval-agent]")!.textContent).toBe("Review tests");
    // The list row: closed, one line, no buttons.
    const rows = listRows(root);
    expect(rows).toHaveLength(1);
    expect(rows[0].querySelector("[data-approval-docked]")).not.toBeNull();
    expect(rows[0].querySelector("button[data-approval-deny-send], .aui-shiny-approval")).toBeNull();

    await act(async () => approveInDock(root));
    expect(decided).toEqual(["a"]);
    // Only R's queue remains: nothing to answer until the next card arrives.
    expect(dock(root)).toBeNull();
    const after = listRows(root);
    expect(after).toHaveLength(1);
    expect(after[0].querySelector("[data-approval-docked]")).toBeNull();
    expect(after[0].querySelector("[data-approval-result=approved]")).not.toBeNull();
  });

  it("walks through waiting cards on the page in order (no queue: Kiro)", async () => {
    const messages = [user, approval("a", "one"), approval("b", "two", "Docs"), approval("c", "three")];
    const view = render(<Harness initial={messages} queue={[]} />);
    const root = view.container;
    const count = () => dock(root)?.querySelector("[data-approval-count]")?.textContent;
    const agent = () => dock(root)?.querySelector("[data-approval-agent]")?.textContent;
    expect([count(), agent()]).toEqual(["1 / 3", "Main conversation"]);
    expect(listRows(root).filter((r) => r.querySelector("[data-approval-docked]"))).toHaveLength(3);
    await act(async () => approveInDock(root));
    expect([count(), agent()]).toEqual(["2 / 3", "Docs"]);
    await act(async () => approveInDock(root));
    expect([count(), agent()]).toEqual(["3 / 3", "Main conversation"]);
    await act(async () => approveInDock(root));
    expect(dock(root)).toBeNull();
    expect(decided).toEqual(["a", "b", "c"]);
    expect(listRows(root)).toHaveLength(3);
    expect(root.querySelectorAll("[data-approval-result=approved]").length).toBe(3);
  });

  // 0.5.9.9022: answering keeps the row's height; the result that follows opens a
  // main-conversation card again (as before 0.5.9.9008), so the user sees it.
  const withResult = (messages: ThreadMessageLike[], id: string, result: string) =>
    messages.map((m) => m.id !== `tool-${id}` ? m : {
      ...m, content: (m.content as any[]).map((p) => p.toolCallId === id ? { ...p, result } : p),
    });
  const foreground = (id: string, command: string): ThreadMessageLike => {
    const m = approval(id, command);
    const part = (m.content as any[])[0];
    return { ...m, content: [{ ...part, artifact: { inputId: "chat", requiresApproval: true } }] };
  };

  it("opens a main-conversation card when its result arrives after the dock answer", async () => {
    const view = render(<Harness initial={[user, foreground("a", "one")]} queue={[]} />);
    const root = view.container;
    await act(async () => approveInDock(root));
    expect(listRows(root)[0].textContent).not.toContain("FOREGROUND_RESULT");
    await act(async () => setHarnessMessages((previous) => withResult(previous, "a", "FOREGROUND_RESULT")));
    expect(listRows(root)[0].textContent).toContain("FOREGROUND_RESULT");
  });

  it("keeps a background agent's answered card closed when its result arrives", async () => {
    const view = render(<Harness initial={[user, approval("a", "one", "Review tests")]} queue={[]} />);
    const root = view.container;
    await act(async () => approveInDock(root));
    await act(async () => setHarnessMessages((previous) => withResult(previous, "a", "BACKGROUND_RESULT")));
    expect(listRows(root)[0].textContent).not.toContain("BACKGROUND_RESULT");
  });

  it("does not take focus from the composer", () => {
    const view = render(<Harness initial={[user, approval("a", "one")]} queue={[]} />);
    expect(dock(view.container)!.contains(document.activeElement)).toBe(false);
  });
});
