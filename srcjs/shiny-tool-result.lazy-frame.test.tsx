/** @vitest-environment jsdom */
import { act, cleanup, render } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { ShinyToolResult } from "./shiny-tool-result";

type Observed = { element: Element; callback: IntersectionObserverCallback; observer: unknown };
let observed: Observed[] = [];
class FakeIntersectionObserver {
  callback: IntersectionObserverCallback;
  options?: IntersectionObserverInit;
  constructor(callback: IntersectionObserverCallback, options?: IntersectionObserverInit) {
    this.callback = callback;
    this.options = options;
  }
  observe(element: Element) { observed.push({ element, callback: this.callback, observer: this }); }
  unobserve() {}
  disconnect() { observed = observed.filter((entry) => entry.observer !== this); }
  takeRecords() { return []; }
}
const setIntersecting = (isIntersecting: boolean) => act(() => {
  for (const entry of [...observed]) {
    entry.callback([{ isIntersecting, target: entry.element } as IntersectionObserverEntry],
      entry.observer as IntersectionObserver);
  }
});

const html = "<html><body><h3>Report</h3></body></html>";

beforeEach(() => {
  observed = [];
  (globalThis as { IntersectionObserver?: unknown }).IntersectionObserver = FakeIntersectionObserver;
});
afterEach(() => {
  cleanup();
  delete (globalThis as { IntersectionObserver?: unknown }).IntersectionObserver;
});

describe("sandboxed HTML results mount only near the viewport", () => {
  it("keeps a same-height placeholder until the slot is near the viewport", () => {
    const { container } = render(
      <ShinyToolResult result={html} resultType="html" resultLang="text" isError={false}
        annotations={{ resultHeight: 160 }} />,
    );
    const slot = container.querySelector<HTMLElement>("[data-html-frame-slot]");
    expect(slot).not.toBeNull();
    expect(slot!.style.height).toBe("160px");
    expect(slot!.getAttribute("data-html-frame-mounted")).toBe("false");
    expect(container.querySelector("iframe")).toBeNull();
    expect((observed[0]?.observer as FakeIntersectionObserver).options?.rootMargin).toBe("600px 0px");
  });

  it("mounts a lazy sandboxed iframe in view and unmounts it when it leaves", () => {
    const { container } = render(
      <ShinyToolResult result={html} resultType="html" resultLang="text" isError={false} />,
    );
    setIntersecting(true);
    const frame = container.querySelector("iframe");
    expect(frame).not.toBeNull();
    expect(frame!.getAttribute("loading")).toBe("lazy");
    expect(frame!.getAttribute("sandbox")).toBe("");
    expect(frame!.getAttribute("srcdoc")).toBe(html);
    expect(frame!.style.height).toBe("240px");
    expect(container.querySelector<HTMLElement>("[data-html-frame-slot]")!.style.height).toBe("240px");
    setIntersecting(false);
    expect(container.querySelector("iframe")).toBeNull();
    expect(container.querySelector<HTMLElement>("[data-html-frame-slot]")!.style.height).toBe("240px");
  });

  it("mounts immediately without IntersectionObserver", () => {
    delete (globalThis as { IntersectionObserver?: unknown }).IntersectionObserver;
    const { container } = render(
      <ShinyToolResult result={html} resultType="html" resultLang="text" isError={false} />,
    );
    expect(container.querySelector("iframe.aui-html-sandbox")).not.toBeNull();
  });

  it("leaves trusted (non-sandboxed) HTML inline", () => {
    const { container } = render(
      <ShinyToolResult result="<b>trusted</b>" resultType="html" resultLang="text" isError={false}
        annotations={{ htmlSandbox: false }} />,
    );
    expect(container.querySelector(".aui-html-trusted")?.innerHTML).toBe("<b>trusted</b>");
    expect(container.querySelector("[data-html-frame-slot]")).toBeNull();
  });
});

describe("sandboxed HTML observer root", () => {
  it("observes against the chat viewport so the 600px margin pre-mounts", () => {
    const viewport = document.createElement("div");
    viewport.setAttribute("data-slot", "aui_thread-viewport");
    document.body.appendChild(viewport);
    render(<ShinyToolResult result={html} resultType="html" resultLang="text" isError={false} />, { container: viewport });
    const options = (observed[0]?.observer as FakeIntersectionObserver).options;
    expect(options?.root).toBe(viewport);
    viewport.remove();
  });
});
