// @vitest-environment jsdom
// 0.5.9.9011: queued messages above the composer: one row per queued message of
// the current thread, × removes, ✎ edits (not for a recovery continuation),
// "Cancel all" from two items; placed between the approval dock and the composer.
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import type { ReactNode } from "react";
import {
  AssistantRuntimeProvider,
  useExternalStoreRuntime,
  type ThreadMessageLike,
} from "@assistant-ui/react";
import { ShinyConfigContext, type ShinyConfigCtx } from "../../shiny-config-context";
import { createMessageQueueStore, composerTextWithQueued } from "../../message-queue";
import { QueuedMessages } from "./queued-messages";
import { Thread } from "./thread";
import { ShinyToolFallback } from "../../shiny-tool-fallback";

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

const rows = (root: HTMLElement) =>
  [...root.querySelectorAll<HTMLElement>("[data-slot=aui_queued_message]")];

describe("queued messages", () => {
  afterEach(() => cleanup());

  it("shows only the current thread's queue and removes, edits and cancels all", () => {
    const store = createMessageQueueStore();
    store.push("t1", { text: "first line\nsecond line\nthird", sendText: "x" });
    store.push("t1", { text: "edit me", sendText: "y" });
    store.push("t2", { text: "other thread", sendText: "z" });
    const edited: string[] = [];
    const ctx: ShinyConfigCtx = {
      ...baseContext, messageQueue: store,
      removeQueuedMessage: (id) => store.remove("t1", id),
      editQueuedMessage: (id) => { edited.push(id); store.remove("t1", id); },
      clearQueuedMessages: () => store.delete("t1"),
    };
    const view = render(
      <ShinyConfigContext.Provider value={ctx}><QueuedMessages /></ShinyConfigContext.Provider>,
    );
    const root = view.container;
    expect(rows(root).map((row) => row.textContent)).toEqual(["first line\nsecond line\nthird", "edit me"]);
    expect(rows(root)[0].querySelector("[data-slot=aui_queued_message_text]")!.getAttribute("title"))
      .toBe("first line\nsecond line\nthird");
    expect(root.querySelector("[data-slot=aui_queued_cancel_all]")).not.toBeNull();
    fireEvent.click(rows(root)[0].querySelector("[data-slot=aui_queued_remove]")!);
    expect(rows(root).map((row) => row.textContent)).toEqual(["edit me"]);
    expect(root.querySelector("[data-slot=aui_queued_cancel_all]")).toBeNull();
    fireEvent.click(rows(root)[0].querySelector("[data-slot=aui_queued_edit]")!);
    expect(edited).toHaveLength(1);
    expect(root.querySelector("[data-slot=aui_queued_messages]")).toBeNull();
    act(() => { store.push("t1", { text: "a", sendText: "a" }); store.push("t1", { text: "b", sendText: "b" }); });
    fireEvent.click(root.querySelector("[data-slot=aui_queued_cancel_all]")!);
    expect(rows(root)).toHaveLength(0);
    expect(store.get("t2")).toHaveLength(1);
  });

  it("a recovery continuation shows Continue… with remove only", () => {
    const store = createMessageQueueStore();
    store.push("t1", { text: "internal prompt", sendText: "internal prompt", continuationKind: "generic" });
    const view = render(
      <ShinyConfigContext.Provider value={{
        ...baseContext, messageQueue: store,
        removeQueuedMessage: () => {}, editQueuedMessage: () => {},
      }}><QueuedMessages /></ShinyConfigContext.Provider>,
    );
    const [row] = rows(view.container);
    expect(row.textContent).toBe("Continue…");
    expect(row.querySelector("[data-slot=aui_queued_edit]")).toBeNull();
    expect(row.querySelector("[data-slot=aui_queued_remove]")).not.toBeNull();
  });

  it("keeps the same snapshot when another thread changes", () => {
    const store = createMessageQueueStore();
    store.push("t1", { text: "a", sendText: "a" });
    const before = store.get("t1");
    store.push("t2", { text: "b", sendText: "b" });
    expect(store.get("t1")).toBe(before);
    expect(composerTextWithQueued("", "q")).toBe("q");
    expect(composerTextWithQueued("draft  \n", "q")).toBe("draft\nq");
  });

  it("sits between the approval dock and the composer", () => {
    const store = createMessageQueueStore();
    store.push("t1", { text: "later", sendText: "later" });
    const messages: ThreadMessageLike[] = [
      { id: "u1", role: "user", content: [{ type: "text", text: "go" } as any] },
      {
        id: "tool-a", role: "assistant", status: { type: "complete", reason: "stop" } as any,
        content: [{
          type: "tool-call", toolCallId: "a", toolName: "Bash", args: { command: "ls" },
          argsText: "{\"command\":\"ls\"}",
          artifact: { inputId: "chat", requiresApproval: true, backgroundApproval: true },
        } as any],
      },
    ];
    const components = {
      ToolFallback: ShinyToolFallback,
      ToolGroup: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
    } as any;
    function Harness() {
      const runtime = useExternalStoreRuntime({
        messages, isRunning: false, convertMessage: (m) => m, onNew: async () => {},
      });
      return (
        <div className="aui-root">
          <AssistantRuntimeProvider runtime={runtime}>
            <ShinyConfigContext.Provider value={{ ...baseContext, messageQueue: store }}>
              <Thread components={components} />
            </ShinyConfigContext.Provider>
          </AssistantRuntimeProvider>
        </div>
      );
    }
    const view = render(<Harness />);
    const footer = view.container.querySelector("[data-slot=aui_thread-viewport-footer]")!;
    const order = [...footer.querySelectorAll("[data-slot=aui_approval_dock],[data-slot=aui_queued_messages],[data-slot=aui_composer-stack]")]
      .map((el) => el.getAttribute("data-slot"));
    expect(order).toEqual(["aui_approval_dock", "aui_queued_messages", "aui_composer-stack"]);
  });
});
