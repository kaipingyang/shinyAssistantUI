/** @vitest-environment jsdom */
import { render } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { PrismLight } from "react-syntax-highlighter";
import { oneLight } from "react-syntax-highlighter/dist/esm/styles/prism";
import r from "react-syntax-highlighter/dist/esm/languages/prism/r";
import json from "react-syntax-highlighter/dist/esm/languages/prism/json";
import markdown from "react-syntax-highlighter/dist/esm/languages/prism/markdown";
import tsx from "react-syntax-highlighter/dist/esm/languages/prism/tsx";
import { fastPrismRenderer } from "./fast-prism-renderer";

PrismLight.registerLanguage("r", r);
PrismLight.registerLanguage("json", json);
PrismLight.registerLanguage("markdown", markdown);
PrismLight.registerLanguage("tsx", tsx);

const samples: Array<[string, string]> = [
  ["r", 'x <- function(a, b) {\n  paste0("row", a + b) # note\n}\n"multi\nline"\n'],
  ["json", '{\n  "a": [1, 2.5, true, null],\n  "b": {"c": "d"}\n}'],
  ["markdown", "# Title\n\n- **bold** `code`\n\n```r\nx <- 1\n```\n"],
  ["tsx", "const A = () => <div className=\"x\">{1 + 2}</div>;\n"],
  ["unknown-language", "plain text <b>not html</b>\n"],
];

describe("fastPrismRenderer", () => {
  it.each(samples)("renders %s byte-identically to the library default renderer", (language, code) => {
    const reference = render(
      <PrismLight language={language} style={oneLight}>{code}</PrismLight>,
    );
    const fast = render(
      <PrismLight language={language} style={oneLight} renderer={fastPrismRenderer as never} wrapLines={false}>
        {code}
      </PrismLight>,
    );
    expect(fast.container.innerHTML).toBe(reference.container.innerHTML);
    expect(fast.container.textContent).toBe(code);
  });

  it("matches the default renderer without inline styles", () => {
    const code = 'y <- c(1, "a")\n';
    const reference = render(
      <PrismLight language="r" style={oneLight} useInlineStyles={false}>{code}</PrismLight>,
    );
    const fast = render(
      <PrismLight language="r" style={oneLight} useInlineStyles={false}
        renderer={fastPrismRenderer as never} wrapLines={false}>{code}</PrismLight>,
    );
    expect(fast.container.innerHTML).toBe(reference.container.innerHTML);
  });

  it("enumerates the stylesheet once instead of once per token", () => {
    const code = Array.from({ length: 50 }, (_, i) =>
      `value_${i} <- function(a, b) { paste0("row-${i}", a + b) } # comment ${i}`).join("\n");
    const counting = () => {
      const counter = { calls: 0 };
      const sheet = new Proxy({ ...oneLight }, {
        ownKeys(target) { counter.calls += 1; return Reflect.ownKeys(target); },
      });
      return { counter, sheet };
    };
    const slow = counting();
    render(<PrismLight language="r" style={slow.sheet}>{code}</PrismLight>);
    const fast = counting();
    render(<PrismLight language="r" style={fast.sheet} renderer={fastPrismRenderer as never} wrapLines={false}>{code}</PrismLight>);
    expect(slow.counter.calls).toBeGreaterThan(500);
    expect(fast.counter.calls).toBeLessThanOrEqual(2);
  });
});
