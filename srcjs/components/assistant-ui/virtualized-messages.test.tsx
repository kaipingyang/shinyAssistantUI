// @vitest-environment jsdom
import { stableJsonSha256 } from "@/a2ui/protocol";
import { useRef } from "react";
import { act, cleanup, fireEvent, render, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  AssistantRuntimeProvider,
  ComposerPrimitive,
  useAuiState,
  useExternalStoreRuntime,
  type AssistantRuntime,
  type ThreadMessageLike,
} from "@assistant-ui/react";
import { VirtualizedMessages, useMessageFooterState } from "./virtualized-messages";
import { COMFORTABLE_MESSAGE_SPACING, type MessageSpacing } from "./message-spacing";

const renders = vi.fn();
const observed = vi.fn();
let runtime: AssistantRuntime;
const messages: ThreadMessageLike[] = Array.from({ length: 240 }, (_, i) => ({
  id: `m${i}`,
  role: i % 2 ? "assistant" : "user",
  content: [{ type: "text", text: `Message ${i}` }],
}));


const withA2uiMessage = (): ThreadMessageLike[] => {
  const snapshot = [
    { version: "v0.9", createSurface: { surfaceId: "pinned-surface" } },
    { version: "v0.9", updateComponents: {
      surfaceId: "pinned-surface",
      components: [{ id: "root", component: "Text", text: "Pinned surface" }],
    } },
  ];
  return messages.map((message, index) => index !== 200 ? message : {
    id: "m200",
    role: "assistant",
    content: [{
      type: "generative-ui",
      spec: { $type: "Markdown", value: "Pinned surface" },
      a2ui: {
        kind: "surface", schemaVersion: 1, transportVersion: 1,
        protocolVersion: "v0.9", surfaceId: "pinned-surface",
        epoch: 1, revision: 1, lastSequence: 1,
        recentEventIds: ["event-1"], snapshot,
        snapshotDigest: stableJsonSha256(snapshot),
        anchor: { runId: "run-1", messageId: "m200" },
      },
    } as never],
  });
};
class TestResizeObserver implements ResizeObserver {
  observe(element: Element) { observed(element); }
  unobserve() {}
  disconnect() {}
}

function Message() {
  const id = useAuiState((s) => s.message.id);
  const editing = useAuiState((s) => s.message.composer.isEditing);
  const footer = useMessageFooterState();
  renders(id);
  return editing
    ? <ComposerPrimitive.Input data-testid={`edit-${id}`} />
    : <div data-testid={id} data-footer-state={footer ?? ""}>{id}</div>;
}

function Harness({ items = messages, spacing, running = false }: {
  items?: ThreadMessageLike[]; spacing?: MessageSpacing; running?: boolean;
}) {
  const viewportRef = useRef<HTMLDivElement>(null);
  const followingRef = useRef(false);
  runtime = useExternalStoreRuntime({
    messages: items,
    convertMessage: (message) => message,
    isRunning: running,
    onNew: async () => {},
    onEdit: async () => {},
  });
  return (
    <AssistantRuntimeProvider runtime={runtime}>
      <div ref={viewportRef} data-testid="viewport">
        <VirtualizedMessages viewportRef={viewportRef} followingRef={followingRef} spacing={spacing}>
          {Message}
        </VirtualizedMessages>
      </div>
    </AssistantRuntimeProvider>
  );
}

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
  renders.mockClear();
  observed.mockClear();
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

describe("virtualized messages use the real assistant-ui runtime", () => {
  it("mounts a bounded window and spacer runs, not 240 observed placeholders", async () => {
    const view = render(<Harness />);
    await waitFor(() => {
      const rows = view.container.querySelectorAll('[data-slot="aui_message-slot"]');
      expect(rows.length).toBeGreaterThan(0);
      expect(rows.length).toBeLessThanOrEqual(48);
    });
    expect(view.getByTestId("m239")).toBeTruthy();
    expect(view.container.querySelector('[data-slot="aui_message-spacer"]')).not.toBeNull();
    expect(view.container.querySelectorAll('[data-mounted="false"]')).toHaveLength(0);
  });

  it("keeps short threads complete and does not rerender messages on composer input", async () => {
    const view = render(<Harness items={messages.slice(0, 20)} />);
    await waitFor(() => expect(view.queryAllByTestId(/^m\d+$/)).toHaveLength(20));
    renders.mockClear();
    act(() => runtime.thread.composer.setText("typing without touching the list"));
    expect(renders).not.toHaveBeenCalled();
  });

  it("subscribes after the ancestor viewport ref is attached", () => {
    const view = render(<Harness />);
    expect(observed).toHaveBeenCalledWith(view.getByTestId("viewport"));
  });

  it("retains an offscreen edited message and its draft", async () => {
    const view = render(<Harness />);
    act(() => {
      runtime.thread.getMessageById("m0").composer.beginEdit();
      runtime.thread.getMessageById("m0").composer.setText("unsent edit");
    });
    await waitFor(() => expect(view.getByTestId("edit-m0")).toBeTruthy());
    const input = view.getByTestId("edit-m0");
    input.blur();
    fireEvent.scroll(view.getByTestId("viewport"), { target: { scrollTop: 10000 } });
    await waitFor(() => {
      const indices = Array.from(
        view.container.querySelectorAll<HTMLElement>("[data-message-index]"),
        (element) => Number(element.dataset.messageIndex),
      );
      expect(indices.some((index) => index >= 60 && index < 120)).toBe(true);
    });
    expect(view.getByTestId("edit-m0")).toBe(input);
    expect(runtime.thread.getMessageById("m0").composer.getState().text).toBe("unsent edit");
  });

  it("does not transiently unmount the reading window while prepending history", async () => {
    const original = messages.slice(0, 90);
    const view = render(<Harness items={original} />);

    fireEvent.scroll(view.getByTestId("viewport"), { target: { scrollTop: 6000 } });
    await waitFor(() => expect(view.getByTestId("m42")).toBeTruthy());
    const readingNode = view.getByTestId("m42");
    const older = Array.from({ length: 60 }, (_, i): ThreadMessageLike => ({
      id: `older-${i}`, role: "user", content: [{ type: "text", text: `Older ${i}` }],
    }));
    view.rerender(<Harness items={[...older, ...original]} />);
    await waitFor(() => expect(view.getByTestId("m42")).toBeTruthy());
    expect(view.getByTestId("m42")).toBe(readingNode);
    expect(readingNode.isConnected).toBe(true);
  });

  it("pins a mounted A2UI surface across virtual-window scrolls", async () => {
    const view = render(<Harness items={withA2uiMessage()} />);
    fireEvent.scroll(view.getByTestId("viewport"), { target: { scrollTop: 28800 } });
    await waitFor(() => expect(view.getByTestId("m200")).toBeTruthy());
    const surfaceMessage = view.getByTestId("m200");
    fireEvent.scroll(view.getByTestId("viewport"), { target: { scrollTop: 5000 } });
    await waitFor(() => expect(view.getByTestId("m42")).toBeTruthy());
    expect(view.getByTestId("m200")).toBe(surfaceMessage);
    expect(surfaceMessage.isConnected).toBe(true);
  });

  it("drops removed IDs on history replacement without stale message providers", async () => {
    const view = render(<Harness />);
    view.rerender(<Harness items={[{
      id: "replacement", role: "user", content: [{ type: "text", text: "New history" }],
    }]} />);
    await waitFor(() => expect(view.getByTestId("replacement")).toBeTruthy());
    expect(view.queryByTestId("m239")).toBeNull();
    expect(view.container.querySelectorAll('[data-slot="aui_message-slot"]')).toHaveLength(1);
  });
});

it("uses the given gap between messages and none after the last one", () => {
  const view = render(<Harness spacing={{ turn: 8, text: 4, tool: 2 }} />);
  const rows = [...view.container.querySelectorAll<HTMLElement>("[data-slot=aui_message-slot]")];
  expect(rows.length).toBeGreaterThan(1);
  // 0.5.8.9006: a hover-only turn end reserves the floating footer's 30 px.
  expect(rows.slice(0, -1).every((row) =>
    row.style.paddingBottom === (row.dataset.footer === "none" ? "8px" : "30px"))).toBe(true);
  expect(rows[rows.length - 1]?.style.paddingBottom).toBe("0px");
  view.unmount();
  const fallback = render(<Harness />);
  expect(fallback.container.querySelector<HTMLElement>("[data-slot=aui_message-slot]")?.style.paddingBottom).toBe("24px");
});

const turnMessages: ThreadMessageLike[] = [
  { id: "u1", role: "user", content: [{ type: "text", text: "turn one" }] },
  { id: "a1", role: "assistant", content: [{ type: "text", text: "intro" }] },
  ...["t1", "t2", "t3"].map((id): ThreadMessageLike => ({
    id, role: "assistant",
    content: [{ type: "tool-call", toolCallId: id, toolName: "Bash", args: {}, result: "ok" }],
  })),
  { id: "a2", role: "assistant", content: [{ type: "text", text: "final" }] },
  { id: "u2", role: "user", content: [{ type: "text", text: "turn two" }] },
  { id: "t4", role: "assistant",
    content: [{ type: "tool-call", toolCallId: "t4", toolName: "Bash", args: {}, result: "ok" }] },
];
const rowOf = (view: ReturnType<typeof render>, id: string) =>
  view.container.querySelector<HTMLElement>(`[data-message-id="${id}"]`)!;

describe("Plan 172 message spacing and turn footers", () => {
  it("derives row gaps from adjacent row kinds", () => {
    const view = render(<Harness items={turnMessages} spacing={COMFORTABLE_MESSAGE_SPACING} />);
    const pads = turnMessages.map((m) => rowOf(view, m.id!).style.paddingBottom);
    // a2 ends an earlier turn: its gap holds the floating footer (30 px, 0.5.8.9006).
    expect(pads).toEqual(["24px", "8px", "2px", "2px", "8px", "30px", "24px", "0px"]);
  });

  it("opens only the last turn footer, and an earlier turn's footer on hover", () => {
    vi.useFakeTimers();
    try {
      const view = render(<Harness items={turnMessages} />);
      const state = (id: string) => view.getByTestId(id).dataset.footerState;
      expect(turnMessages.map((m) => state(m.id!)))
        .toEqual(["none", "none", "none", "none", "none", "closed", "none", "open"]);
      fireEvent.pointerOver(view.getByTestId("t2"));
      expect(state("a2")).toBe("closed");
      act(() => { vi.advanceTimersByTime(200); });
      expect(state("a2")).toBe("open");
      fireEvent.pointerLeave(view.container.querySelector("[data-slot=aui_virtualized-messages]")!);
      act(() => { vi.advanceTimersByTime(100); });
      expect(state("a2")).toBe("open");
      act(() => { vi.advanceTimersByTime(200); });
      expect(state("a2")).toBe("closed");
      expect(state("t4")).toBe("open");
    } finally {
      vi.useRealTimers();
    }
  });

  it("does not open earlier footers while a run is active", () => {
    vi.useFakeTimers();
    try {
      const view = render(<Harness items={turnMessages} running />);
      fireEvent.pointerOver(view.getByTestId("t2"));
      act(() => { vi.advanceTimersByTime(500); });
      expect(view.getByTestId("a2").dataset.footerState).toBe("closed");
    } finally {
      vi.useRealTimers();
    }
  });
});
