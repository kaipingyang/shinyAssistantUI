// @vitest-environment jsdom
// OPT-021 (Plan 184): bottom-first progressive mount of heavy history batches.
import { useRef } from "react";
import { act, cleanup, fireEvent, render, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  AssistantRuntimeProvider,
  useAuiState,
  useExternalStoreRuntime,
  type AssistantRuntime,
  type ThreadMessageLike,
} from "@assistant-ui/react";
import { VirtualizedMessages } from "./virtualized-messages";
import { MessageJumpContext, createMessageJumpStore, type MessageJumpStore } from "@/message-jump";
import { ShinyConfigContext } from "@/shiny-config-context";

let runtime: AssistantRuntime;
const mounts: string[] = [];
class TestResizeObserver implements ResizeObserver {
  observe() {}
  unobserve() {}
  disconnect() {}
}

// ~10k characters each: only the newest row fits the synchronous budget, one per idle chunk.
const heavy = (count: number, prefix = ""): ThreadMessageLike[] => Array.from({ length: count }, (_, i) => ({
  id: `${prefix}h${i}`,
  role: i % 2 ? "assistant" : "user",
  content: [{ type: "text", text: `${prefix}Heavy ${i} ` + "x".repeat(10_000) }],
}));

function Message() {
  const id = useAuiState((s) => s.message.id);
  const ref = useRef(false);
  if (!ref.current) {
    ref.current = true;
    mounts.push(id);
  }
  return <div data-testid={id}>{id}</div>;
}

function Harness({ items, following, store }: {
  items: ThreadMessageLike[]; following: { current: boolean }; store?: MessageJumpStore;
}) {
  const viewportRef = useRef<HTMLDivElement>(null);
  runtime = useExternalStoreRuntime({
    messages: items,
    convertMessage: (message) => message,
    isRunning: false,
    onNew: async () => {},
  });
  return (
    <AssistantRuntimeProvider runtime={runtime}>
      <ShinyConfigContext.Provider value={{ historyHasMore: false, loadingOlder: false } as never}>
        <MessageJumpContext.Provider value={store ?? null}>
          <div ref={viewportRef} data-testid="viewport">
            <VirtualizedMessages viewportRef={viewportRef} followingRef={following}>
              {Message}
            </VirtualizedMessages>
          </div>
        </MessageJumpContext.Provider>
      </ShinyConfigContext.Provider>
    </AssistantRuntimeProvider>
  );
}

const pending = (view: ReturnType<typeof render>) => Number(
  view.container.querySelector<HTMLElement>("[data-slot=aui_virtualized-messages]")?.dataset.progressivePending,
);
const mountedIds = (view: ReturnType<typeof render>) => Array.from(
  view.container.querySelectorAll<HTMLElement>("[data-slot=aui_message-slot]"),
  (row) => row.dataset.messageId,
);

beforeEach(() => {
  mounts.length = 0;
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
});

describe("OPT-021 bottom-first progressive mount", () => {
  it("mounts only the newest rows of a heavy page in the opening commit", () => {
    const view = render(<Harness items={heavy(50)} following={{ current: true }} />);
    expect(mountedIds(view)).toEqual(["h49"]);
    expect(pending(view)).toBe(49);
    // Deferred rows are per-row estimated-height placeholders (120px + 24px gap), so the
    // list keeps its height and releasing a row never inserts a sibling into the list.
    const placeholders = view.container.querySelectorAll<HTMLElement>("[data-slot=aui_message-placeholder]");
    expect(placeholders).toHaveLength(49);
    expect(placeholders[0]?.style.height).toBe("144px");
    expect(view.container.querySelector("[data-slot=aui_message-spacer]")).toBeNull();
  });

  it("fills the remaining rows bottom-first in idle chunks until complete", async () => {
    const view = render(<Harness items={heavy(50)} following={{ current: true }} />);
    const list = view.container.querySelector("[data-slot=aui_virtualized-messages]")!;
    const elementFor = (id: string) => list.querySelector(`[data-message-id="${id}"]`);
    const h10 = elementFor("h10");
    await waitFor(() => expect(pending(view)).toBe(0), { timeout: 5000 });
    expect(mountedIds(view)).toHaveLength(50);
    // The placeholder element itself becomes the row: no list-level insertion.
    expect(elementFor("h10")).toBe(h10);
    expect(list.children).toHaveLength(50);
    expect(mounts[0]).toBe("h49");
    const order = mounts.slice(1).filter(Boolean).map((id) => Number(id.slice(1)));
    expect(order).toEqual([...order].sort((a, b) => b - a));
  });

  it("keeps a light thread fully mounted in one commit", () => {
    const light = heavy(50).map((message) => ({ ...message, content: [{ type: "text" as const, text: "short" }] }));
    const view = render(<Harness items={light} following={{ current: true }} />);
    expect(mountedIds(view)).toHaveLength(50);
    expect(pending(view)).toBe(0);
  });

  it("never delays a live row appended after the page opened", async () => {
    const items = heavy(50);
    const view = render(<Harness items={items} following={{ current: true }} />);
    const live: ThreadMessageLike = { id: "live", role: "assistant", content: [{ type: "text", text: "y".repeat(40_000) }] };
    view.rerender(<Harness items={[...items, live]} following={{ current: true }} />);
    expect(view.getByTestId("live")).toBeTruthy();
    expect(pending(view)).toBeGreaterThan(0);
  });

  it("keeps the reading anchor while older rows fill in above it", async () => {
    const following = { current: false };
    const view = render(<Harness items={heavy(50)} following={following} />);
    const viewport = view.getByTestId("viewport");
    // h49 measured 100px; h0..h48 estimated 120px. Gaps: 24px below the 25 user rows,
    // 30px below the 24 assistant turn ends (floating hover footer, 0.5.8.9006).
    const gaps = 25 * 24 + 24 * 30;
    const h49Top = 49 * 120 + gaps;
    fireEvent.scroll(viewport, { target: { scrollTop: h49Top + 10 } });
    await waitFor(() => expect(pending(view)).toBe(0), { timeout: 5000 });
    await waitFor(() => expect(viewport.scrollTop).toBe(49 * 100 + gaps + 10));
    expect(following.current).toBe(false);
  });

  it("mounts a deferred jump target immediately (OPT-008 pin)", async () => {
    const store = createMessageJumpStore();
    const items = heavy(50);
    items[10] = { id: "h10", role: "user", content: [{ type: "text", text: "the RARE needle " + "z".repeat(10_000) }] };
    const view = render(<Harness items={items} following={{ current: true }} store={store} />);
    expect(pending(view)).toBe(49);
    act(() => { store.request(runtime.threads.getState().mainThreadId, "rare needle"); });
    await waitFor(() => expect(view.container.querySelector('[data-message-id="h10"]')?.getAttribute("data-jump-highlight")).toBe("true"));
    expect(pending(view)).toBeGreaterThan(0);
  });

  it("defers a whole heavy prepended page, then fills it bottom-first", async () => {
    const page = heavy(50);
    const view = render(<Harness items={page} following={{ current: false }} />);
    view.rerender(<Harness items={[...heavy(50, "o"), ...page]} following={{ current: false }} />);
    // Nothing of the older page mounts in the prepend commit (the reader stays on
    // mounted rows); the fill then starts with the rows next to the existing content.
    expect(mountedIds(view).filter((id) => id?.startsWith("o"))).toEqual([]);
    expect(pending(view)).toBeGreaterThan(0);
    await waitFor(() => expect(mountedIds(view).some((id) => id?.startsWith("o"))).toBe(true));
    expect(mountedIds(view).filter((id) => id?.startsWith("o"))[0]).toBe("oh49");
  });

  it("defers kept rows that all become mountable when a windowed thread shrinks to <= 60", async () => {
    const all = heavy(100);
    const view = render(<Harness items={all} following={{ current: false }} />);
    await waitFor(() => expect(pending(view)).toBe(0), { timeout: 5000 });
    const before = mountedIds(view).length;
    expect(before).toBeLessThan(50);
    // History replaced by its newest page (e.g. reload restore, then the server page).
    view.rerender(<Harness items={all.slice(50)} following={{ current: false }} />);
    expect(mountedIds(view).length).toBeLessThan(50);
    expect(pending(view)).toBeGreaterThan(0);
    await waitFor(() => expect(pending(view)).toBe(0), { timeout: 5000 });
    expect(mountedIds(view)).toHaveLength(50);
  });
});
