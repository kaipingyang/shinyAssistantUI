// LOCAL-004: the three collapsible panels must not use tw-animate-css's
// collapsible-up/down keyframes (they read Radix-family variables, so with base-ui
// they animate from `auto` and jump half-way) nor blur their content.
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const files = [
  "srcjs/components/assistant-ui/tool-fallback.tsx",
  "srcjs/components/assistant-ui/tool-group.tsx",
  "srcjs/components/assistant-ui/reasoning.tsx",
];

describe.each(files)("%s", (file) => {
  const src = readFileSync(file, "utf8");
  it("animates the panel height from base-ui's measured height", () => {
    expect(src).not.toMatch(/animate-collapsible-(up|down)/);
    expect(src).toContain("h-(--collapsible-panel-height)");
    expect(src).toContain("data-[starting-style]:h-0");
    expect(src).toContain("data-[ending-style]:h-0");
    expect(src).toContain("transition-[height]");
  });
  it("does not blur the panel content", () => {
    expect(src).not.toMatch(/blur-(in|out)-/);
  });
});
