// @vitest-environment jsdom
// OPT-021 (Plan 184): an unrelated parent re-render (e.g. a ShinyConfig context flip
// such as "Loading older messages…") must not re-run Prism for every code block.
import { describe, expect, it, vi } from "vitest";
import { render } from "@testing-library/react";
import * as fast from "./fast-prism-renderer";

vi.mock("./fast-prism-renderer", async (importOriginal) => {
  const original = await importOriginal<typeof fast>();
  return { ...original, fastPrismRenderer: vi.fn(original.fastPrismRenderer) };
});

const { SyntaxHighlighter, JsonHighlighter } = await import("./syntax-highlighter");
const calls = () => vi.mocked(fast.fastPrismRenderer).mock.calls.length;

describe("memoized highlighters", () => {
  it("does not re-highlight when only non-output props change", () => {
    const first = { Pre: () => null, Code: () => null } as never;
    const second = { Pre: () => null, Code: () => null } as never;
    const view = render(<SyntaxHighlighter language="r" code={"x <- 1"} components={first} />);
    const before = calls();
    expect(before).toBeGreaterThan(0);
    view.rerender(<SyntaxHighlighter language="r" code={"x <- 1"} components={second} />);
    expect(calls()).toBe(before);
    view.rerender(<SyntaxHighlighter language="r" code={"x <- 2"} components={second} />);
    expect(calls()).toBeGreaterThan(before);
    expect(view.container.textContent).toContain("x <- 2");
    view.rerender(<SyntaxHighlighter language="python" code={"x <- 2"} components={second} />);
    expect(view.container.querySelector("[data-syntax-highlighter=prism]")).not.toBeNull();
  });

  it("memoizes the JSON highlighter by code", () => {
    const view = render(<JsonHighlighter code={'{"a": 1}'} />);
    const before = calls();
    view.rerender(<JsonHighlighter code={'{"a": 1}'} />);
    expect(calls()).toBe(before);
  });
});
