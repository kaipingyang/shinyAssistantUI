/** @vitest-environment jsdom */
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { ToolArgsView } from "@/tool-views/ToolArgsView";
import {
  _clearProgressiveMemoryForTests,
  splitLineChunks,
  splitMarkdownChunks,
} from "./progressive-lines";

type Observed = { element: Element; callback: IntersectionObserverCallback; observer: IntersectionObserver };
let observed: Observed[] = [];

class FakeIntersectionObserver {
  callback: IntersectionObserverCallback;
  constructor(callback: IntersectionObserverCallback) { this.callback = callback; }
  observe(element: Element) {
    observed.push({ element, callback: this.callback, observer: this as unknown as IntersectionObserver });
  }
  unobserve() {}
  disconnect() { observed = observed.filter((entry) => entry.observer !== (this as unknown)); }
  takeRecords() { return []; }
}

const intersectIndex = (index: number) => {
  const current = observed.filter((entry) => (entry.element as HTMLElement).dataset.progressiveIndex === String(index));
  act(() => {
    for (const entry of current) {
      entry.callback([{ isIntersecting: true, target: entry.element } as IntersectionObserverEntry], entry.observer);
    }
  });
};

const intersectAll = () => {
  const current = [...observed];
  act(() => {
    for (const entry of current) {
      entry.callback([{ isIntersecting: true, target: entry.element } as IntersectionObserverEntry], entry.observer);
    }
  });
};

const lines = (n: number, prefix = "line") =>
  Array.from({ length: n }, (_, i) => `${prefix}_${i + 1} <- ${i + 1}`).join("\n");

beforeEach(() => {
  observed = [];
  (globalThis as { IntersectionObserver?: unknown }).IntersectionObserver = FakeIntersectionObserver;
});
afterEach(() => {
  cleanup();
  _clearProgressiveMemoryForTests();
  delete (globalThis as { IntersectionObserver?: unknown }).IntersectionObserver;
});

const codeView = (n: number) => ({ kind: "code", code: lines(n), lang: "r", fileName: "big.R" }) as const;
const renderedCodeLines = (container: HTMLElement) =>
  Array.from(container.querySelectorAll("[data-progressive-chunk]"))
    .reduce((sum, chunk) => sum + (chunk.textContent ?? "").split("\n").length, 0);

describe("progressive chunk helpers", () => {
  it("splits code into fixed 200-line chunks without losing bytes", () => {
    const text = lines(450);
    const chunks = splitLineChunks(text, 200);
    expect(chunks.map((c) => c.split("\n").length)).toEqual([200, 200, 50]);
    expect(chunks.join("\n")).toBe(text);
  });

  it("splits Markdown only at blank lines outside fences", () => {
    const fence = ["```r", ...Array.from({ length: 30 }, (_, i) => `x${i}`), "", "y", "```"];
    const text = [...Array.from({ length: 190 }, (_, i) => `para ${i}`), ...fence, "", "tail", "", "end"].join("\n");
    const chunks = splitMarkdownChunks(text, 200);
    expect(chunks.join("\n")).toBe(text);
    expect(chunks.length).toBe(2);
    expect(chunks[0]).toContain("```r");
    expect(chunks[0].trimEnd().endsWith("```")).toBe(true);
  });
});

describe("ToolArgsView progressive rendering", () => {
  it("renders the first 200 lines of a 5,000-line Write and a measured placeholder", () => {
    const { container } = render(
      <ToolArgsView view={codeView(5000)} progressive={{ memoryKey: "w1", enabled: true }} />,
    );
    expect(renderedCodeLines(container)).toBe(200);
    const placeholders = Array.from(container.querySelectorAll<HTMLElement>("[data-progressive-placeholder]"));
    expect(placeholders.length).toBe(24);
    expect(placeholders.reduce((sum, p) => sum + Number(p.getAttribute("data-hidden-lines")), 0)).toBe(4800);
    expect(placeholders.reduce((sum, p) => sum + Number.parseFloat(p.style.height), 0)).toBeGreaterThan(4800 * 10);
    expect(container.querySelector("[data-arg-view=code]")?.getAttribute("data-progressive-total")).toBe("5000");
  });

  it("renders a chunk when its placeholder scrolls into view, until complete", () => {
    const { container } = render(
      <ToolArgsView view={codeView(1000)} progressive={{ memoryKey: "w2", enabled: true }} />,
    );
    expect(renderedCodeLines(container)).toBe(200);
    intersectIndex(3);
    expect(renderedCodeLines(container)).toBe(400);
    expect(container.textContent).toContain("line_601 <-");
    expect(container.textContent).not.toContain("line_201 <-");
    intersectAll();
    expect(renderedCodeLines(container)).toBe(1000);
    expect(container.querySelector("[data-progressive-placeholder]")).toBeNull();
  });

  it("Show all renders every line at once", () => {
    const { container, getAllByRole } = render(
      <ToolArgsView view={codeView(3000)} progressive={{ memoryKey: "w3", enabled: true }} />,
    );
    fireEvent.click(getAllByRole("button", { name: /show all 3000 lines/i })[0]!);
    expect(renderedCodeLines(container)).toBe(3000);
  });

  it("remembers the expanded amount across remounts (virtualized rows)", () => {
    const first = render(<ToolArgsView view={codeView(2000)} progressive={{ memoryKey: "w4", enabled: true }} />);
    intersectIndex(1);
    intersectIndex(2);
    expect(renderedCodeLines(first.container)).toBe(600);
    first.unmount();
    const second = render(<ToolArgsView view={codeView(2000)} progressive={{ memoryKey: "w4", enabled: true }} />);
    expect(renderedCodeLines(second.container)).toBe(600);
  });

  it("renders everything when disabled, small, streaming or without IntersectionObserver", () => {
    const disabled = render(<ToolArgsView view={codeView(2000)} progressive={{ memoryKey: "d1", enabled: false }} />);
    expect(disabled.container.querySelector("[data-progressive-placeholder]")).toBeNull();
    expect(disabled.container.textContent).toContain("line_2000");
    disabled.unmount();
    const small = render(<ToolArgsView view={codeView(400)} progressive={{ memoryKey: "d2", enabled: true }} />);
    expect(small.container.querySelector("[data-progressive-placeholder]")).toBeNull();
    small.unmount();
    const streaming = render(<ToolArgsView view={codeView(2000)} isRunning progressive={{ memoryKey: "d3", enabled: true }} />);
    expect(streaming.container.querySelector("[data-progressive-placeholder]")).toBeNull();
    streaming.unmount();
    delete (globalThis as { IntersectionObserver?: unknown }).IntersectionObserver;
    const noObserver = render(<ToolArgsView view={codeView(2000)} progressive={{ memoryKey: "d4", enabled: true }} />);
    expect(noObserver.container.querySelector("[data-progressive-placeholder]")).toBeNull();
    expect(noObserver.container.textContent).toContain("line_2000");
  });

  it("keeps true diff line numbers when only the first diff lines are rendered", () => {
    const oldText = lines(1200);
    const newText = oldText.replace("line_1100 <- 1100", "line_1100 <- 0");
    const { container } = render(
      <ToolArgsView
        view={{ kind: "diff", oldContent: oldText, newContent: newText, fileName: "big.R", startLine: 101 }}
        progressive={{ memoryKey: "diff1", enabled: true }}
      />,
    );
    const numbers = () => Array.from(container.querySelectorAll("[data-slot=diff-viewer-line-number]"))
      .map((e) => (e.textContent ?? "").trim());
    expect(numbers().length).toBe(200);
    expect(numbers()[0]).toBe("101");
    expect(container.querySelector("[data-progressive-placeholder]")).not.toBeNull();
    intersectAll();
    expect(numbers().length).toBe(1201);
    expect(numbers()).toContain("1300");
    expect(numbers()).toContain("1200");
  });

  it("chunks a large Markdown preview and its source view", () => {
    const md = Array.from({ length: 900 }, (_, i) => `Paragraph ${i}\n`).join("\n");
    const { container } = render(
      <ToolArgsView
        view={{ kind: "markdown", text: md, defaultMode: "preview", sourceControl: "prominent", sourceLanguage: "markdown" }}
        progressive={{ memoryKey: "md1", enabled: true }}
      />,
    );
    expect(container.textContent).toContain("Paragraph 0");
    expect(container.textContent).not.toContain("Paragraph 899");
    expect(container.querySelector("[data-progressive-placeholder]")).not.toBeNull();
  });
});

describe("ToolCardFrame progressive eligibility", () => {
  it("renders a history Edit progressively but fully when an inner scroll position is saved", async () => {
    const { ShinyToolFallback } = await import("@/shiny-tool-fallback");
    const { _rememberToolScrollState, _toolScrollKey, _clearToolCardStateForTests } =
      await import("@/tool-ui/tool-card-frame");
    const oldText = lines(1500);
    const args = { file_path: "big.R", old_string: oldText, new_string: oldText.replace("line_9 <-", "line_nine <-") };
    const props = (id: string) => ({
      toolName: "Edit", toolCallId: id, args, argsText: JSON.stringify(args), result: "ok",
      status: { type: "complete" }, artifact: { inputId: "chat_input", threadId: "t1" },
    }) as any; // eslint-disable-line @typescript-eslint/no-explicit-any
    const fresh = render(<ShinyToolFallback {...props("edit-a")} />);
    expect(fresh.container.querySelector("[data-progressive-placeholder]")).not.toBeNull();
    expect(fresh.container.querySelectorAll("[data-slot=diff-viewer-line]").length).toBe(200);
    fresh.unmount();

    _rememberToolScrollState(`${_toolScrollKey("chat_input", "t1", "edit-b")}::diff`, {
      scrollTop: 900, scrollLeft: 0, atBottom: false, atRight: true,
    });
    const saved = render(<ShinyToolFallback {...props("edit-b")} />);
    expect(saved.container.querySelector("[data-progressive-placeholder]")).toBeNull();
    expect(saved.container.querySelectorAll("[data-slot=diff-viewer-line]").length).toBe(1501);
    _clearToolCardStateForTests();
  });
});
