// @vitest-environment jsdom
import { describe, expect, it, vi } from "vitest";
import { fireEvent, render, screen } from "@testing-library/react";
import { effectiveModelOptions, NOT_OFFERED_NOTE, parseServerModelOptions } from "./model-options";
import {
  ModelSelectorContent,
  ModelSelectorRoot,
  ModelSelectorTrigger,
} from "./components/assistant-ui/model-selector";

const builtIn = [
  { value: "default", label: "Default", description: "Use the backend's default model" },
  { value: "haiku", label: "Haiku", description: "Switch to haiku" },
  { value: "sonnet", label: "Sonnet", description: "Switch to sonnet" },
  { value: "opus", label: "Opus", description: "Switch to opus" },
];
const cli = [
  { value: "default", label: "Default (recommended)", description: "Use the default model (currently Opus 5.5)" },
  { value: "opus", label: "claude-opus-5.5[1m]", description: "Custom Opus model (1M context)" },
  { value: "fable", label: "Fable" },
];

describe("parseServerModelOptions", () => {
  it("keeps well-formed entries verbatim and drops garbage", () => {
    const parsed = parseServerModelOptions([
      ...cli,
      { value: "" }, { value: 3 }, null, "opus", { label: "no value" },
      { value: "opus", label: "duplicate" },
      { value: "claude-x[1m]", label: "  " },
    ]);
    expect(parsed?.map((o) => o.value)).toEqual(["default", "opus", "fable", "claude-x[1m]"]);
    expect(parsed?.[1]).toEqual(cli[1]);
    expect(parsed?.[3].label).toBe("claude-x[1m]");
  });
  it("returns null for missing, empty or non-array models", () => {
    expect(parseServerModelOptions(undefined)).toBeNull();
    expect(parseServerModelOptions([])).toBeNull();
    expect(parseServerModelOptions({ value: "opus" })).toBeNull();
    expect(parseServerModelOptions([{ nope: 1 }])).toBeNull();
  });
});

describe("effectiveModelOptions", () => {
  it("uses the built-in list before the CLI reports models", () => {
    expect(effectiveModelOptions(builtIn, null, "default")).toEqual(builtIn);
  });
  it("replaces the built-in list with the CLI list", () => {
    expect(effectiveModelOptions(builtIn, cli, "opus")).toEqual(cli);
  });
  it("keeps a selection the CLI does not offer, marked and not silently switched", () => {
    const options = effectiveModelOptions(builtIn, cli, "haiku");
    expect(options.slice(0, 3)).toEqual(cli);
    expect(options[3]).toMatchObject({ value: "haiku", notOffered: true });
    expect(options[3].label).toBe(`Haiku ${NOT_OFFERED_NOTE}`);
  });
});

describe("model picker rendering", () => {
  // cmdk measures its list; jsdom has no ResizeObserver / scrollIntoView.
  globalThis.ResizeObserver ??= class { observe() {} unobserve() {} disconnect() {} } as never;
  Element.prototype.scrollIntoView ??= function () {};
  it("shows displayName as title, description as secondary text, with tooltips", () => {
    const options = effectiveModelOptions(builtIn, cli, "default");
    const models = options.map((o) => ({ id: o.value, name: o.label, ...(o.description ? { description: o.description } : {}) }));
    const onValueChange = vi.fn();
    render(
      <ModelSelectorRoot models={models} value="default" open onValueChange={onValueChange}>
        <ModelSelectorTrigger />
        <ModelSelectorContent />
      </ModelSelectorRoot>,
    );
    const items = Array.from(document.querySelectorAll('[data-slot="model-selector-item"]'));
    expect(items).toHaveLength(3);
    const title = screen.getByTitle("claude-opus-5.5[1m]");
    expect(title.className).toContain("truncate");
    const secondary = screen.getByTitle("Custom Opus model (1M context)");
    expect(secondary.className).toContain("text-muted-foreground");
    expect(secondary.className).toContain("truncate");
    // The trigger shows the selected model's display name.
    expect(document.querySelector('[data-slot="model-selector-value"]')?.textContent)
      .toContain("Default (recommended)");
    fireEvent.click(items[1]);
    expect(onValueChange).toHaveBeenCalledWith("opus");
  });
});
