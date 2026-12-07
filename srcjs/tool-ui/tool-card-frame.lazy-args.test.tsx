/** @vitest-environment jsdom */
import { act, cleanup, render } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ShinyConfigContext } from "@/shiny-config-context";
import { ShinyToolFallback } from "@/shiny-tool-fallback";
import { createLazyFullTextClient } from "@/lazy-full-text";
import type { LazyToolResultDescriptor } from "@/lazy-tool-result";
import { _clearToolCardStateForTests } from "./tool-card-frame";
import { _clearProgressiveMemoryForTests } from "@/components/assistant-ui/progressive-lines";

type Observed = { element: Element; callback: IntersectionObserverCallback; observer: unknown };
let observed: Observed[] = [];
class FakeIntersectionObserver {
  callback: IntersectionObserverCallback;
  constructor(callback: IntersectionObserverCallback) { this.callback = callback; }
  observe(element: Element) { observed.push({ element, callback: this.callback, observer: this }); }
  unobserve() {}
  disconnect() { observed = observed.filter((entry) => entry.observer !== this); }
  takeRecords() { return []; }
}
const intersectCards = () => act(() => {
  for (const entry of [...observed]) {
    if (!(entry.element as HTMLElement).classList.contains("aui-shiny-tool")) continue;
    entry.callback([{ isIntersecting: true, target: entry.element } as IntersectionObserverEntry],
      entry.observer as IntersectionObserver);
  }
});

const baseConfig = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {},
};

const descriptor = (toolCallId: string, bytes: number): LazyToolResultDescriptor => ({
  kind: "lazy-tool-result", version: 1, handle: `full-${toolCallId}`, generation: 1,
  threadId: "thread-x", toolCallId, originalBytes: bytes, sourceBytes: bytes, truncated: false,
  chunkBytes: 256 * 1024, summary: "large",
});

beforeEach(() => {
  observed = [];
  (globalThis as { IntersectionObserver?: unknown }).IntersectionObserver = FakeIntersectionObserver;
});
afterEach(() => {
  cleanup();
  _clearToolCardStateForTests();
  _clearProgressiveMemoryForTests();
  delete (globalThis as { IntersectionObserver?: unknown }).IntersectionObserver;
});

function renderCard(props: Record<string, unknown>) {
  const send = vi.fn();
  const client = createLazyFullTextClient(send);
  const view = render(
    <ShinyConfigContext.Provider value={{ ...baseConfig, lazyFullText: client } as never}>
      {/* eslint-disable-next-line @typescript-eslint/no-explicit-any */}
      <ShinyToolFallback {...(props as any)} />
    </ShinyConfigContext.Provider>,
  );
  return { ...view, send, client };
}

const fullWrite = {
  file_path: "/tmp/big.R",
  content: Array.from({ length: 3000 }, (_, i) => `value_${i + 1} <- ${i + 1}`).join("\n"),
};
const previewWrite = { file_path: "/tmp/big.R", content: "value_1 <- 1\nvalue_2 <- 2" };

describe("ToolCardFrame lazy arguments", () => {
  it("fetches full Write args only when the card nears the viewport, then renders them", () => {
    const text = JSON.stringify(fullWrite);
    const d = descriptor("write-1::args", new TextEncoder().encode(text).byteLength);
    const view = renderCard({
      toolName: "Write", toolCallId: "write-1", args: previewWrite, argsText: JSON.stringify(previewWrite),
      result: "File written", status: { type: "complete" },
      artifact: { inputId: "chat_input", threadId: "thread-x", lazyArgs: d },
    });
    expect(view.send).not.toHaveBeenCalled();
    expect(view.container.querySelector("[data-lazy-args=loading]")).not.toBeNull();
    expect(view.container.textContent).toContain("value_2 <- 2");
    expect(view.container.textContent).toContain("Write(");

    intersectCards();
    expect(view.send).toHaveBeenCalledTimes(1);
    const request = view.send.mock.calls[0][0];
    expect(request.toolCallId).toBe("write-1::args");
    act(() => view.client.accept({ ...request, text, nextOffset: d.originalBytes, done: true }));
    expect(view.container.querySelector("[data-lazy-args]")).toBeNull();
    // Full content is progressive (OPT-004): 3,000 lines → chunks with placeholders.
    const code = view.container.querySelector("[data-arg-view=code] [data-progressive-total]");
    expect(code?.getAttribute("data-progressive-total")).toBe("3000");
  });

  it("does not render a truncated diff while full Edit args are loading", () => {
    const d = descriptor("edit-1::args", 200_000);
    const view = renderCard({
      toolName: "Edit", toolCallId: "edit-1",
      args: { file_path: "a.R", old_string: "a", new_string: "b" },
      argsText: "{}", result: "ok", status: { type: "complete" },
      artifact: { inputId: "chat_input", threadId: "thread-x", lazyArgs: d },
    });
    expect(view.container.querySelector("[data-arg-view=diff]")).toBeNull();
    expect(view.container.querySelector("[data-lazy-args=loading]")?.textContent).toContain("195 KB");
  });

  it("shows an error and the preview when the descriptor is stale", () => {
    const d = descriptor("write-2::args", 100_000);
    const view = renderCard({
      toolName: "Write", toolCallId: "write-2", args: previewWrite, argsText: "{}",
      result: "ok", status: { type: "complete" },
      artifact: { inputId: "chat_input", threadId: "thread-x", lazyArgs: d },
    });
    intersectCards();
    act(() => view.client.accept({ ...view.send.mock.calls[0][0], error: "Tool result chunk is unavailable or stale." }));
    expect(view.container.querySelector("[data-lazy-args=error]")).not.toBeNull();
    expect(view.container.textContent).toContain("value_1 <- 1");
  });

  it("ignores a descriptor that belongs to another tool call", () => {
    const view = renderCard({
      toolName: "Write", toolCallId: "write-3", args: previewWrite, argsText: "{}",
      result: "ok", status: { type: "complete" },
      artifact: { lazyArgs: descriptor("other::args", 100_000) },
    });
    expect(view.container.querySelector("[data-lazy-args]")).toBeNull();
  });
});

describe("ToolCardFrame full-fetch results", () => {
  it("loads a large html result only when open and visible, then renders the sandbox", () => {
    const html = `<html><body>${"<p>cell</p>".repeat(100)}</body></html>`;
    const d = descriptor("html-1::full", html.length);
    const view = renderCard({
      toolName: "render_report", toolCallId: "html-1", args: { i: 1 }, argsText: '{"i":1}',
      result: d, status: { type: "complete" },
      artifact: { inputId: "chat_input", threadId: "thread-x", resultType: "html", defaultOpen: true },
    });
    expect(view.container.querySelector("iframe")).toBeNull();
    expect(view.container.querySelector("[data-lazy-result-loading]")).not.toBeNull();
    intersectCards();
    const request = view.send.mock.calls[0][0];
    expect(request.toolCallId).toBe("html-1::full");
    act(() => view.client.accept({ ...request, text: html, nextOffset: html.length, done: true }));
    // OPT-006: the sandboxed iframe itself mounts only once its slot is near the viewport.
    expect(view.container.querySelector("[data-html-frame-slot]")).not.toBeNull();
    act(() => {
      for (const entry of [...observed]) {
        if (!(entry.element as HTMLElement).hasAttribute("data-html-frame-slot")) continue;
        entry.callback([{ isIntersecting: true, target: entry.element } as IntersectionObserverEntry],
          entry.observer as IntersectionObserver);
      }
    });
    expect(view.container.querySelector("iframe.aui-html-sandbox")).not.toBeNull();
  });

  it("does not fetch a collapsed full result", () => {
    const d = descriptor("img-1::full", 90_000);
    const view = renderCard({
      toolName: "plot", toolCallId: "img-1", args: {}, argsText: "{}",
      result: d, status: { type: "complete" },
      artifact: { inputId: "chat_input", threadId: "thread-x", resultType: "image", defaultOpen: false },
    });
    intersectCards();
    expect(view.send).not.toHaveBeenCalled();
  });
});
