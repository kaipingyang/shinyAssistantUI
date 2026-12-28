// @vitest-environment jsdom
import { useRef, useState } from "react";
import { act, cleanup, render, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  AssistantRuntimeProvider,
  useAuiState,
  useExternalStoreRuntime,
  type AssistantRuntime,
  type ThreadMessageLike,
} from "@assistant-ui/react";
import { VirtualizedMessages, useMessageFooterState } from "./virtualized-messages";
import {
  JUMP_HIGHLIGHT_MS,
  JUMP_MAX_OLDER_PAGES,
  MessageJumpContext,
  createMessageJumpStore,
  type MessageJumpStore,
} from "@/message-jump";
import { ShinyConfigContext } from "@/shiny-config-context";
import { useUserBubbleExpanded } from "@/user-bubble";

let runtime: AssistantRuntime;
class TestResizeObserver implements ResizeObserver {
  observe() {}
  unobserve() {}
  disconnect() {}
}

const turns = (count: number, prefix = ""): ThreadMessageLike[] => Array.from({ length: count }, (_, i) => ({
  id: `${prefix}m${i}`,
  role: i % 2 ? "assistant" : "user",
  content: [{ type: "text", text: `${prefix}Message ${i}` }],
}));

function Message() {
  const id = useAuiState((s) => s.message.id);
  const footer = useMessageFooterState();
  const [expanded] = useUserBubbleExpanded(id);
  return <div data-testid={id} data-footer-state={footer ?? ""} data-bubble-expanded={String(expanded)}>{id}</div>;
}

type HarnessProps = {
  store: MessageJumpStore;
  items: ThreadMessageLike[];
  hasMore?: boolean;
  loadingOlder?: boolean;
  onLoadOlder?: () => void;
  followingRef?: { current: boolean };
};
function Harness({ store, items, hasMore = false, loadingOlder = false, onLoadOlder, followingRef }: HarnessProps) {
  const viewportRef = useRef<HTMLDivElement>(null);
  const ownFollowing = useRef(true);
  runtime = useExternalStoreRuntime({
    messages: items,
    convertMessage: (message) => message,
    isRunning: false,
    onNew: async () => {},
  });
  const [config] = useState(() => ({}));
  void config;
  return (
    <AssistantRuntimeProvider runtime={runtime}>
      <ShinyConfigContext.Provider value={{
        historyHasMore: hasMore, loadingOlder, loadOlderHistory: onLoadOlder ?? (() => {}),
      } as never}>
        <MessageJumpContext.Provider value={store}>
          <div ref={viewportRef} data-testid="viewport">
            <VirtualizedMessages viewportRef={viewportRef} followingRef={followingRef ?? ownFollowing}>
              {Message}
            </VirtualizedMessages>
          </div>
        </MessageJumpContext.Provider>
      </ShinyConfigContext.Provider>
    </AssistantRuntimeProvider>
  );
}

const threadId = () => runtime.threads.getState().mainThreadId;
const row = (view: ReturnType<typeof render>, id: string) =>
  view.container.querySelector<HTMLElement>(`[data-message-id="${id}"]`);

beforeEach(() => {
  vi.stubGlobal("ResizeObserver", TestResizeObserver);
  vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockReturnValue(600);
  vi.spyOn(HTMLElement.prototype, "clientWidth", "get").mockReturnValue(800);
  vi.spyOn(HTMLElement.prototype, "getBoundingClientRect").mockImplementation(function (this: HTMLElement) {
    const isRow = this.dataset.slot === "aui_message-slot";
    const height = isRow ? 100 + Number.parseFloat(this.style.paddingBottom || "0") : 600;
    const top = this.dataset.slot === "aui_virtualized-messages"
      ? -(this.parentElement?.scrollTop ?? 0) : 0;
    return new DOMRect(0, top, 800, height);
  });
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
  vi.useRealTimers();
});

describe("OPT-008 jump to a history message", () => {
  it("scrolls to the newest loaded match, opens its turn footer and highlights it briefly", async () => {
    const store = createMessageJumpStore();
    const following = { current: true };
    const items = turns(200);
    items[41] = { id: "m41", role: "assistant", content: [{ type: "text", text: "The BLUE heron answer" }] };
    const view = render(<Harness store={store} items={items} followingRef={following} />);
    await waitFor(() => expect(row(view, "m199")).not.toBeNull());
    const viewport = view.getByTestId("viewport");
    act(() => { store.request(threadId(), "blue heron"); });
    await waitFor(() => expect(row(view, "m41")?.dataset.jumpHighlight).toBe("true"));
    expect(following.current).toBe(false);
    // 41 rows above (measured 100px or estimated 120px, plus 24px gaps) minus a quarter viewport.
    expect(viewport.scrollTop).toBeGreaterThan(41 * 100 - 600);
    expect(viewport.scrollTop).toBeLessThan(41 * 144);
    expect(view.getByTestId("m41").dataset.footerState).toBe("open");
    expect(store.current(threadId())).toBeNull();
    await waitFor(() => expect(row(view, "m41")?.dataset.jumpHighlight).toBeUndefined(),
      { timeout: JUMP_HIGHLIGHT_MS + 1500 });
    expect(view.getByTestId("m41").dataset.footerState).toBe("closed");
  });

  it("opens the following turn's footer when the match is a user prompt", async () => {
    const store = createMessageJumpStore();
    const items = turns(10);
    items[2] = { id: "m2", role: "user", content: [{ type: "text", text: "first prompt needle" }] };
    const view = render(<Harness store={store} items={items} />);
    await waitFor(() => expect(row(view, "m9")).not.toBeNull());
    act(() => { store.request(threadId(), "NEEDLE"); });
    await waitFor(() => expect(row(view, "m2")?.dataset.jumpHighlight).toBe("true"));
    expect(view.getByTestId("m3").dataset.footerState).toBe("open");
  });

  it("expands a collapsed user prompt it jumps to (0.5.8.9012)", async () => {
    const store = createMessageJumpStore();
    const items = turns(10);
    items[4] = { id: "m4", role: "user", content: [{ type: "text", text: `${"line\n".repeat(30)}long needle` }] };
    const view = render(<Harness store={store} items={items} />);
    await waitFor(() => expect(row(view, "m9")).not.toBeNull());
    expect(view.getByTestId("m4").dataset.bubbleExpanded).toBe("false");
    act(() => { store.request(threadId(), "long needle"); });
    await waitFor(() => expect(row(view, "m4")?.dataset.jumpHighlight).toBe("true"));
    expect(view.getByTestId("m4").dataset.bubbleExpanded).toBe("true");
    expect(view.getByTestId("m2").dataset.bubbleExpanded).toBe("false");
  });

  it("loads older pages (bounded) and then reports a miss honestly", async () => {
    const store = createMessageJumpStore();
    const onLoadOlder = vi.fn();
    const view = render(<Harness store={store} items={turns(20)} hasMore onLoadOlder={onLoadOlder} />);
    await waitFor(() => expect(row(view, "m19")).not.toBeNull());
    act(() => { store.request(threadId(), "never written"); });
    await waitFor(() => expect(onLoadOlder).toHaveBeenCalledTimes(1));
    // Each older page arrives (prepended) and the search continues, up to the bound.
    let items = turns(20);
    for (let page = 1; page <= JUMP_MAX_OLDER_PAGES + 2; page += 1) {
      items = [...turns(4, `p${page}`), ...items];
      view.rerender(<Harness store={store} items={items} hasMore onLoadOlder={onLoadOlder} />);
      await act(async () => { await Promise.resolve(); });
    }
    await waitFor(() => expect(view.container.querySelector("[data-slot=aui_jump_notice]")?.textContent)
      .toBe("Match not in loaded history"));
    expect(onLoadOlder).toHaveBeenCalledTimes(JUMP_MAX_OLDER_PAGES);
    expect(store.current(threadId())).toBeNull();
  });

  it("keeps paging when a full window slides (same length, new oldest message; 0.5.9.9021)", async () => {
    const store = createMessageJumpStore();
    const onLoadOlder = vi.fn();
    const view = render(<Harness store={store} items={turns(20)} hasMore onLoadOlder={onLoadOlder} />);
    await waitFor(() => expect(row(view, "m19")).not.toBeNull());
    act(() => { store.request(threadId(), "never written"); });
    await waitFor(() => expect(onLoadOlder).toHaveBeenCalledTimes(1));
    // Each older page evicts as many of the newest messages: the length never changes.
    let items = turns(20);
    for (let page = 1; page <= JUMP_MAX_OLDER_PAGES + 2; page += 1) {
      items = [...turns(4, `p${page}`), ...items.slice(0, -4)];
      view.rerender(<Harness store={store} items={items} hasMore onLoadOlder={onLoadOlder} />);
      await act(async () => { await Promise.resolve(); });
    }
    await waitFor(() => expect(view.container.querySelector("[data-slot=aui_jump_notice]")?.textContent)
      .toBe("Match not in loaded history"), { timeout: 2000 });
    expect(onLoadOlder).toHaveBeenCalledTimes(JUMP_MAX_OLDER_PAGES);
  });

  it("finds a match that arrives with an older page", async () => {
    const store = createMessageJumpStore();
    const onLoadOlder = vi.fn();
    const view = render(<Harness store={store} items={turns(20)} hasMore onLoadOlder={onLoadOlder} />);
    await waitFor(() => expect(row(view, "m19")).not.toBeNull());
    act(() => { store.request(threadId(), "old phrase"); });
    await waitFor(() => expect(onLoadOlder).toHaveBeenCalledTimes(1));
    const older: ThreadMessageLike[] = [
      { id: "o0", role: "user", content: [{ type: "text", text: "an OLD phrase here" }] },
      { id: "o1", role: "assistant", content: [{ type: "text", text: "reply" }] },
    ];
    view.rerender(<Harness store={store} items={[...older, ...turns(20)]} hasMore onLoadOlder={onLoadOlder} />);
    await waitFor(() => expect(row(view, "o0")?.dataset.jumpHighlight).toBe("true"));
    expect(onLoadOlder).toHaveBeenCalledTimes(1);
  });

  it("does nothing without a request or without a provider", async () => {
    const store = createMessageJumpStore();
    const following = { current: true };
    const view = render(<Harness store={store} items={turns(30)} followingRef={following} />);
    await waitFor(() => expect(row(view, "m29")).not.toBeNull());
    expect(following.current).toBe(true);
    expect(view.container.querySelector("[data-jump-highlight]")).toBeNull();
    expect(view.container.querySelector("[data-slot=aui_jump_notice]")).toBeNull();
  });
});
