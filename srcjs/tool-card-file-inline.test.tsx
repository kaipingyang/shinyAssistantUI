// @vitest-environment jsdom
// 0.5.8.9043: a file tool's "open + eye" sit in the card's title row; no separate path row.
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render } from "@testing-library/react";
import { ShinyToolFallback } from "./shiny-tool-fallback";
import { _clearToolCardStateForTests } from "./tool-ui/tool-card-frame";
import { FilePreviewContext, type FilePreviewApi } from "./components/assistant-ui/file-preview-ui";
import { ShinyConfigContext } from "./shiny-config-context";
import { _clearApprovalHandlers } from "./approval-registry";

afterEach(() => { cleanup(); _clearToolCardStateForTests(); _clearApprovalHandlers(); });

const baseConfig = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {}, readingHistory: false, historyIndexing: false, historyHasMore: false,
};

type Setup = { resolved?: string | null; project?: string | null; onOpenFile?: (p: string, l?: number) => unknown; open?: FilePreviewApi["open"] };

function renderCard(props: Record<string, unknown>, setup: Setup = {}) {
  const onOpenFile = setup.onOpenFile ?? vi.fn();
  const open = setup.open ?? vi.fn();
  const resolved = setup.resolved === undefined ? "/p/rewrite.R" : setup.resolved;
  const config = {
    ...baseConfig,
    onOpenFile,
    fileReferences: {
      threadId: "t1", candidate: (p: string) => p,
      client: { subscribe: () => () => {}, getSnapshot: () => resolved },
    },
  };
  const api = { enabled: true, open, ...(setup.project === null ? {} : { project: setup.project ?? "/p" }) } as FilePreviewApi;
  const view = render(
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    <ShinyConfigContext.Provider value={config as any}>
      <FilePreviewContext.Provider value={api}>
        {/* eslint-disable-next-line @typescript-eslint/no-explicit-any */}
        <ShinyToolFallback {...(props as any)} />
      </FilePreviewContext.Provider>
    </ShinyConfigContext.Provider>,
  );
  return { view, onOpenFile, open };
}

const write = (extra: Record<string, unknown> = {}) => ({
  toolName: "Write", toolCallId: "w1",
  args: { file_path: "/p/rewrite.R", content: "x <- 1\n".repeat(150) },
  argsText: "{}", result: "ok", status: { type: "complete" },
  timing: { startedAt: 1000, completedAt: 20000 }, artifact: {},
  ...extra,
});

const headerRow = (c: HTMLElement) => c.querySelector<HTMLElement>("[data-slot=tool-fallback-header-row]");
const trigger = (c: HTMLElement) => c.querySelector<HTMLElement>("[data-slot=tool-fallback-trigger]")!;
const isOpen = (c: HTMLElement) => trigger(c).getAttribute("aria-expanded");

describe("tool card: file actions in the title row", () => {
  it("puts Open and Preview in the title row and drops the separate path row", () => {
    const { view } = renderCard(write());
    const c = view.container;
    const row = headerRow(c)!;
    expect(row).toBeTruthy();
    const openBtn = view.getByRole("button", { name: "Open /p/rewrite.R in RStudio" });
    const eye = view.getByRole("button", { name: "Preview /p/rewrite.R" });
    expect(row.contains(openBtn)).toBe(true);
    expect(row.contains(eye)).toBe(true);
    // Not inside the toggle button (no nested buttons).
    expect(trigger(c).contains(openBtn)).toBe(false);
    expect(c.querySelector(".aui-tool-file-path")).toBeNull();
    expect(c.querySelectorAll("[data-open-file]")).toHaveLength(1);
    // Order: summary / duration, then the buttons, then the chevron.
    const order = [...row.querySelectorAll("[data-slot=tool-fallback-duration], [data-open-file], [data-slot=aui_file_preview_button], [data-slot=tool-fallback-trigger-chevron]")]
      .map((e) => e.getAttribute("data-slot") ?? "open");
    expect(order).toEqual(["tool-fallback-duration", "open", "aui_file_preview_button", "tool-fallback-trigger-chevron"]);
    // The file name carries the full path as its tooltip.
    const name = c.querySelector<HTMLElement>("[data-slot=tool-fallback-args]")!;
    expect(name.textContent).toBe("(rewrite.R)");
    expect(name.getAttribute("title")).toBe("/p/rewrite.R");
  });

  it("buttons and the file name never toggle the card", () => {
    const { view, onOpenFile, open } = renderCard(write());
    const c = view.container;
    const before = isOpen(c);
    fireEvent.click(view.getByRole("button", { name: "Open /p/rewrite.R in RStudio" }));
    expect(onOpenFile).toHaveBeenCalledWith("/p/rewrite.R");
    expect(isOpen(c)).toBe(before);
    fireEvent.click(view.getByRole("button", { name: "Preview /p/rewrite.R" }));
    expect(open).toHaveBeenCalledWith("/p/rewrite.R", expect.anything());
    expect(isOpen(c)).toBe(before);
    fireEvent.click(c.querySelector("[data-slot=tool-fallback-args]")!);
    expect(isOpen(c)).toBe(before);
    // The trigger itself still toggles.
    fireEvent.click(trigger(c));
    expect(isOpen(c)).not.toBe(before);
  });

  it("clicking the file name opens the file like the old link", () => {
    const onOpenFile = vi.fn();
    const { view } = renderCard(write(), { onOpenFile });
    fireEvent.click(view.container.querySelector("[data-slot=tool-fallback-args]")!);
    expect(onOpenFile).toHaveBeenCalledWith("/p/rewrite.R");
  });

  it("keeps the buttons on the title row at narrow widths (no wrap, shrink-0; the name truncates)", () => {
    const { view } = renderCard(write());
    const c = view.container;
    const row = headerRow(c)!;
    expect(row.className).toMatch(/\bflex-nowrap\b/);
    const actions = c.querySelector<HTMLElement>("[data-slot=tool-file-actions]")!;
    expect(row.contains(actions)).toBe(true);
    expect(actions.className).toMatch(/\bshrink-0\b/);
    expect(trigger(c).className).toMatch(/\bmin-w-0\b/);
    expect(c.querySelector("[data-slot=tool-fallback-args]")!.className).toMatch(/\btruncate\b/);
    expect(c.querySelector("[data-slot=tool-fallback-summary]")!.className).toMatch(/\bshrink-0\b/);
    expect(c.querySelector("[data-slot=tool-fallback-duration]")!.className).toMatch(/\bshrink-0\b/);
  });

  it("hides the eye when the file is not confirmed or there is no project", () => {
    const unconfirmed = renderCard(write(), { resolved: null }).view;
    expect(unconfirmed.queryByRole("button", { name: /^Preview/ })).toBeNull();
    expect(unconfirmed.getByRole("button", { name: "Open /p/rewrite.R in RStudio" })).toBeTruthy();
    cleanup();
    const noProject = renderCard(write(), { project: null }).view;
    expect(noProject.queryByRole("button", { name: /^Preview/ })).toBeNull();
  });

  it("an approval card keeps its approval body and gets the same title row", () => {
    const { view } = renderCard(write({
      toolCallId: "w2", result: undefined, status: { type: "requires-action" },
      artifact: { requiresApproval: true, inputId: "chatA" },
    }));
    const c = view.container;
    const row = headerRow(c)!;
    expect(row.contains(view.getByRole("button", { name: "Open /p/rewrite.R in RStudio" }))).toBe(true);
    const approval = c.querySelector(".aui-shiny-approval")!;
    expect(approval).toBeTruthy();
    expect(row.contains(approval)).toBe(false);
    expect(approval.querySelectorAll("button").length).toBeGreaterThan(0);
  });

  it("a failed card keeps the buttons in its title row", () => {
    const { view } = renderCard(write({
      toolCallId: "w3", result: "Error: permission denied", status: { type: "incomplete", reason: "error" },
      artifact: { isError: true },
    }));
    const row = headerRow(view.container)!;
    expect(row.contains(view.getByRole("button", { name: "Open /p/rewrite.R in RStudio" }))).toBe(true);
  });

  it("an image previews instead of opening RStudio when the preview is available (0.5.8.9040 rule)", () => {
    const onOpenFile = vi.fn();
    const open = vi.fn();
    const { view } = renderCard({
      toolName: "Read", toolCallId: "r1", args: { file_path: "/p/plot.png" },
      argsText: "{}", result: "ok", status: { type: "complete" }, artifact: {},
    }, { resolved: "/p/plot.png", onOpenFile, open });
    expect(view.queryByRole("button", { name: /in RStudio$/ })).toBeNull();
    expect(view.getByRole("button", { name: "Preview /p/plot.png" })).toBeTruthy();
    fireEvent.click(view.container.querySelector("[data-slot=tool-fallback-args]")!);
    expect(open).toHaveBeenCalledWith("/p/plot.png", expect.anything());
    expect(onOpenFile).not.toHaveBeenCalled();
  });

  it("NotebookEdit's notebook_path gets the same buttons", () => {
    const { view } = renderCard({
      toolName: "NotebookEdit", toolCallId: "n1", args: { notebook_path: "/p/a.ipynb", new_source: "x" },
      argsText: "{}", result: "ok", status: { type: "complete" }, artifact: {},
    }, { resolved: "/p/a.ipynb" });
    expect(headerRow(view.container)!.contains(view.getByRole("button", { name: "Open /p/a.ipynb in RStudio" }))).toBe(true);
    expect(view.container.querySelector("[data-slot=tool-fallback-args]")!.textContent).toBe("(a.ipynb)");
  });

  it("tools without a file keep the plain trigger", () => {
    const { view } = renderCard({
      toolName: "Bash", toolCallId: "b1", args: { command: "ls" }, argsText: "{}",
      result: "a", status: { type: "complete" }, artifact: {},
    });
    expect(headerRow(view.container)).toBeNull();
    expect(view.container.querySelector("[data-open-file]")).toBeNull();
  });
});
