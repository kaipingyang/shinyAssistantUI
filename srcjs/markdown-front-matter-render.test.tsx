// @vitest-environment jsdom
// Front matter in Markdown file previews: the Write tool card Preview and the Files tab
// Rendered view show it as a muted YAML block, then the body; Source stays unchanged.
import { afterEach, describe, expect, it } from "vitest";
import { cleanup, fireEvent, render, waitFor } from "@testing-library/react";
import { FilesTab, type FilePreviewState } from "./components/assistant-ui/file-preview-ui";
import { ToolArgsView } from "./tool-views/ToolArgsView";
import { ShinyConfigContext } from "./shiny-config-context";

afterEach(() => cleanup());

const config = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {}, readingHistory: false, historyIndexing: false, historyHasMore: false,
  onOpenFile: () => {},
};
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const withConfig = (ui: React.ReactNode) => <ShinyConfigContext.Provider value={config as any}>{ui}</ShinyConfigContext.Provider>;

const DOC = "---\nname: x\nmetadata:\n  type: project\n---\n# Body\n\ntext\n";

const expectFrontMatter = (root: HTMLElement, scope: string) => {
  const area = root.querySelector(scope)!;
  const block = area.querySelector("[data-slot=aui_front_matter]")!;
  expect(block).toBeTruthy();
  expect(block.textContent).toContain("type: project");
  expect(area.querySelector("h1")?.textContent).toBe("Body");
  expect(area.querySelector("h2")).toBeNull();
  expect(area.querySelector("hr")).toBeNull();
};

describe("front matter in file previews", () => {
  it("Write tool card Preview shows the block and the body; Source keeps the raw text", async () => {
    const view = render(withConfig(<ToolArgsView view={{ kind: "markdown", text: DOC, defaultMode: "preview", sourceControl: "prominent", sourceLanguage: "markdown", fileName: "m.md" }} />));
    await waitFor(() => expect(view.container.querySelector("[data-markdown-preview] h1")).toBeTruthy());
    expectFrontMatter(view.container, "[data-markdown-preview]");
    fireEvent.click(view.getByRole("button", { name: "Source" }));
    const source = view.container.querySelector("[data-markdown-source]")!;
    expect(source.textContent).toContain("---");
    expect(source.querySelector("[data-slot=aui_front_matter]")).toBeNull();
  });

  it("Files tab Rendered view shows the block and the body", async () => {
    const state: FilePreviewState = {
      current: { path: "/p/m.md", view: null, result: { ok: true, path: "/p/m.md", resolvedPath: "/p/m.md", kind: "text", render: "markdown", content: DOC } },
      recent: ["/p/m.md"],
    };
    const view = render(withConfig(<div data-slot="aui_inspector" data-mode="push"><FilesTab state={state} setView={() => {}} openRecent={() => {}} canExpand /></div>));
    await waitFor(() => expect(view.container.querySelector("[data-slot=aui_files_markdown] h1")).toBeTruthy());
    expectFrontMatter(view.container, "[data-slot=aui_files_markdown]");
  });

  it("documents without front matter render as before", async () => {
    const view = render(withConfig(<ToolArgsView view={{ kind: "markdown", text: "# A\n\nb\n", defaultMode: "preview", sourceControl: "prominent", fileName: "a.md" }} />));
    await waitFor(() => expect(view.container.querySelector("[data-markdown-preview] h1")?.textContent).toBe("A"));
    expect(view.container.querySelector("[data-slot=aui_front_matter]")).toBeNull();
  });
});
