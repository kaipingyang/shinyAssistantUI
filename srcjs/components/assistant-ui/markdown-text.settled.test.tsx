// @vitest-environment jsdom
import { cleanup, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { MarkdownText, markdownRevealProps } from "./markdown-text";

const fixture = vi.hoisted(() => ({ state: { message: { isLast: true } } as unknown }));
vi.mock("@assistant-ui/react", async (importOriginal) => ({
  ...await importOriginal<typeof import("@assistant-ui/react")>(),
  useAuiState: (selector: (s: unknown) => unknown) => selector(fixture.state),
}));
vi.mock("@assistant-ui/react-markdown", async (importOriginal) => ({
  ...await importOriginal<typeof import("@assistant-ui/react-markdown")>(),
  unstable_memoizeMarkdownComponents: (components: unknown) => components,
  MarkdownTextPrimitive: ({ smooth, defer }: { smooth?: boolean; defer?: boolean }) =>
    <span data-smooth={String(smooth)} data-defer={String(defer)} />,
}));
afterEach(() => {
  cleanup();
  fixture.state = { message: { isLast: true } };
});

const props = () => {
  const el = render(<MarkdownText />).container.querySelector("span")!;
  return { smooth: el.getAttribute("data-smooth"), defer: el.getAttribute("data-defer") };
};

describe("settled assistant text", () => {
  it("keeps the typewriter reveal and deferred render on the last message", () => {
    expect(markdownRevealProps(true)).toEqual({ smooth: true, defer: true });
    expect(props()).toEqual({ smooth: "true", defer: "true" });
  });

  it("renders text above a later message in full in the same frame", () => {
    // A tool call appended right after a text chunk: the text message stops being
    // last; revealing it later would push the new card down after its first paint.
    fixture.state = { message: { isLast: false } };
    expect(markdownRevealProps(false)).toEqual({ smooth: false, defer: false });
    expect(props()).toEqual({ smooth: "false", defer: "false" });
  });

  it("keeps the defaults outside a message (file preview, reasoning)", () => {
    fixture.state = {
      get message(): never { throw new Error("no message scope"); },
    };
    expect(props()).toEqual({ smooth: "true", defer: "true" });
  });
});
