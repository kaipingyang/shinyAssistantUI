// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, waitFor } from "@testing-library/react";
import {
  AssistantRuntimeProvider,
  useExternalStoreRuntime,
  type ThreadMessageLike,
} from "@assistant-ui/react";
import { ShinyConfigContext, type ShinyConfigCtx } from "./shiny-config-context";
import { Thread } from "./components/assistant-ui/thread";
import { createUserBubbleStore, userBubbleCollapsible, userMessageText } from "./user-bubble";

globalThis.ResizeObserver ??= class { observe() {} unobserve() {} disconnect() {} } as any;
globalThis.IntersectionObserver ??= class {
  observe() {} unobserve() {} disconnect() {} takeRecords() { return []; }
} as any;
HTMLElement.prototype.scrollTo ??= vi.fn();
Element.prototype.scrollIntoView ??= vi.fn();

const baseContext = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {},
} as unknown as ShinyConfigCtx;

const LONG = Array.from({ length: 14 }, (_, i) => `prompt line ${i}`).join("\n");

function Harness({ messages, size }: { messages: ThreadMessageLike[]; size?: "small" | "compact" | "medium" }) {
  const runtime = useExternalStoreRuntime({
    messages, isRunning: false, convertMessage: (m) => m, onNew: async () => {},
  });
  return (
    <AssistantRuntimeProvider runtime={runtime}>
      <ShinyConfigContext.Provider value={{ ...baseContext, ...(size ? { assistantTextSize: size } : {}) }}>
        <Thread />
      </ShinyConfigContext.Provider>
    </AssistantRuntimeProvider>
  );
}

afterEach(cleanup);

describe("user bubble collapse thresholds", () => {
  it("collapses beyond 10 lines or 800 characters", () => {
    expect(userBubbleCollapsible(Array(10).fill("x").join("\n"))).toBe(false);
    expect(userBubbleCollapsible(Array(11).fill("x").join("\n"))).toBe(true);
    expect(userBubbleCollapsible("x".repeat(800))).toBe(false);
    expect(userBubbleCollapsible("x".repeat(801))).toBe(true);
  });

  it("joins text parts only", () => {
    expect(userMessageText([{ type: "text", text: "a" }, { type: "image", image: "x" }, { type: "text", text: "b" }]))
      .toBe("a\nb");
  });

  it("store keeps expansion per message and notifies", () => {
    const store = createUserBubbleStore();
    const listener = vi.fn();
    store.subscribe(listener);
    store.setExpanded("m1", true);
    store.setExpanded("m1", true);
    expect(store.isExpanded("m1")).toBe(true);
    expect(store.isExpanded("m2")).toBe(false);
    expect(listener).toHaveBeenCalledTimes(1);
  });
});

describe("user bubble in the thread", () => {
  it("collapses a long prompt to 6 lines and expands on click; full text stays in the DOM", async () => {
    const { container, getByText } = render(<Harness messages={[
      { id: "u1", role: "user", content: [{ type: "text", text: LONG }] },
      { id: "u2", role: "user", content: [{ type: "text", text: "short one" }] },
    ]} />);
    await waitFor(() => expect(container.querySelector('[data-slot="aui_user-message-collapsible"]')).not.toBeNull());
    const box = container.querySelector('[data-slot="aui_user-message-collapsible"]') as HTMLElement;
    const clip = box.querySelector('[data-slot="aui_user-message-clip"]') as HTMLElement;
    expect(box.dataset.collapsed).toBe("true");
    expect(clip.style.maxHeight).toBe("6lh");
    expect(clip.textContent).toContain("prompt line 13");
    expect(container.querySelectorAll('[data-slot="aui_user-message-collapsible"]').length).toBe(1);
    fireEvent.click(getByText("Show more"));
    expect(box.dataset.collapsed).toBe("false");
    expect(clip.style.maxHeight).toBe("");
    fireEvent.click(getByText("Show less"));
    expect(box.dataset.collapsed).toBe("true");
  });

  it.each(["small", "compact", "medium"] as const)("user bubble carries text size %s", async (size) => {
    const { container } = render(<Harness size={size} messages={[
      { id: "u1", role: "user", content: [{ type: "text", text: "hi" }] },
    ]} />);
    await waitFor(() => expect(container.querySelector('[data-slot="aui_user-message-content"]')).not.toBeNull());
    expect((container.querySelector('[data-slot="aui_user-message-content"]') as HTMLElement).dataset.assistantTextSize)
      .toBe(size);
  });
});
