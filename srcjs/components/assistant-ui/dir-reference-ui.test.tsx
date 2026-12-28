// @vitest-environment jsdom
// 0.5.8.9046: confirmed inline folder references render and route their clicks.
import React from "react";
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { createFileReferenceClient, type FileReferenceRequest, type FileReferenceView } from "@/file-reference";
import { MarkdownText } from "./markdown-text";
import { FilePreviewContext, type FilePreviewApi } from "./file-preview-ui";

const fixture = vi.hoisted(() => ({
  text: "R/", block: false, dirs: true, open: vi.fn(), reveal: vi.fn(), showProject: vi.fn(),
  projectTab: true, references: undefined as FileReferenceView | undefined,
}));
vi.mock("@/shiny-config-context", async (importOriginal) => ({
  ...await importOriginal<typeof import("@/shiny-config-context")>(),
  useShinyConfig: () => ({
    onOpenFile: fixture.open, fileReferences: fixture.references, dirReferences: fixture.dirs,
    onRevealFile: fixture.reveal, onShowProjectDir: fixture.projectTab ? fixture.showProject : undefined,
  }),
}));
vi.mock("@assistant-ui/react-markdown", async (importOriginal) => {
  const original = await importOriginal<typeof import("@assistant-ui/react-markdown")>();
  return {
    ...original,
    unstable_memoizeMarkdownComponents: (components: unknown) => components,
    useIsMarkdownCodeBlock: () => fixture.block,
    MarkdownTextPrimitive: ({ components }: {
      components: { code: React.ComponentType<{ children: string }> };
    }) => <components.code>{fixture.text}</components.code>,
  };
});
afterEach(() => {
  cleanup();
  fixture.references?.client.clear();
  fixture.references = undefined;
  Object.assign(fixture, { text: "R/", block: false, dirs: true, projectTab: true });
  fixture.open.mockReset(); fixture.reveal.mockReset(); fixture.showProject.mockReset();
  vi.useRealTimers();
});

function mount(reply: Record<string, unknown>, api?: Partial<FilePreviewApi>) {
  vi.useFakeTimers();
  const requests: FileReferenceRequest[] = [];
  const client = createFileReferenceClient((request) => requests.push(request));
  fixture.references = { client, threadId: "t", project: "/project", candidate: (path) => path };
  const ui = () => api
    ? <FilePreviewContext.Provider value={{ enabled: true, project: "/project", open: () => {}, ...api } as FilePreviewApi}><MarkdownText /></FilePreviewContext.Provider>
    : <MarkdownText />;
  const view = render(ui());
  const code = () => view.container.querySelector("code")!;
  expect(code().getAttribute("role")).toBeNull();
  expect(code().className).toContain("bg-muted");
  act(() => vi.advanceTimersByTime(30));
  expect(requests[0]?.paths).toEqual([fixture.text]);
  act(() => client.accept({ version: 1, requestId: requests[0].requestId, threadId: "t",
    files: [{ path: fixture.text, ...reply }] }));
  return { view, code, requests, ui };
}

describe("inline folder references", () => {
  it("a project folder turns into a link with a folder icon that opens the Project tab", () => {
    const { view, code } = mount({ resolvedPath: "/project/R", kind: "dir", projectPath: "R" });
    expect(code().getAttribute("role")).toBe("button");
    expect(code().getAttribute("data-dir-ref-action")).toBe("project");
    expect(code().className).toContain("bg-blue-500/10");
    expect(view.container.querySelector("[data-slot=aui_dir_ref_icon]")).not.toBeNull();
    expect(code().getAttribute("aria-label")).toBe("Show in Project tab: /project/R");
    fireEvent.click(code());
    expect(fixture.showProject).toHaveBeenCalledExactlyOnceWith("R");
    expect(fixture.reveal).not.toHaveBeenCalled();
    expect(fixture.open).not.toHaveBeenCalled();
  });

  it("a folder outside the project shows in the Files pane, and the hover card says so", () => {
    fixture.text = "~/pwb_runs/home_swap/old_20261215T104442Z/";
    const { view, code } = mount({ resolvedPath: "/home/u/pwb_runs/home_swap/old_20261215T104442Z", kind: "dir" });
    expect(code().getAttribute("data-dir-ref-action")).toBe("files-pane");
    const root = document.createElement("div");
    root.className = "aui-root";
    document.body.appendChild(root);
    root.appendChild(view.container);
    fireEvent.focus(code());
    act(() => vi.advanceTimersByTime(10));
    // The card portals once the wrapper sees its .aui-root; a rerender picks it up.
    view.rerender(<MarkdownText />);
    act(() => { fireEvent.focus(code()); vi.advanceTimersByTime(10); });
    const card = document.querySelector("[data-slot=aui_dir_ref_card]");
    expect(card?.textContent).toContain("Show in Files pane");
    fireEvent.keyDown(code(), { key: "Enter" });
    expect(fixture.reveal).toHaveBeenCalledExactlyOnceWith("/home/u/pwb_runs/home_swap/old_20261215T104442Z");
    expect(fixture.showProject).not.toHaveBeenCalled();
    root.remove();
  });

  it("a project folder goes to the Files pane when there is no Project tab", () => {
    fixture.projectTab = false;
    const { code } = mount({ resolvedPath: "/project/R", kind: "dir", projectPath: "R" });
    fireEvent.click(code());
    expect(fixture.reveal).toHaveBeenCalledExactlyOnceWith("/project/R");
  });

  it("a missing folder stays gray and an extensionless file opens in the editor", () => {
    const missing = mount({ resolvedPath: null });
    expect(missing.code().getAttribute("role")).toBeNull();
    expect(missing.code().getAttribute("data-dir-ref-candidate")).toBe("R/");
    cleanup();
    fixture.references?.client.clear();
    fixture.text = "~/bin/run";
    const file = mount({ resolvedPath: "/home/u/bin/run" });
    expect(file.code().getAttribute("data-file-ref")).toBe("~/bin/run");
    fireEvent.click(file.code());
    expect(fixture.open).toHaveBeenCalledExactlyOnceWith("/home/u/bin/run");
  });

  it("prose stays plain inline code, and nothing is sent without folder support", () => {
    vi.useFakeTimers();
    const requests: FileReferenceRequest[] = [];
    const client = createFileReferenceClient((request) => requests.push(request));
    fixture.references = { client, threadId: "t", project: "/project", candidate: (path) => path };
    fixture.text = "and/or";
    const prose = render(<MarkdownText />);
    act(() => vi.advanceTimersByTime(30));
    expect(prose.container.querySelector("code")!.hasAttribute("data-dir-ref-candidate")).toBe(false);
    // 0.5.9.9021: `and/or` is a file candidate of any format: R is asked, and until it
    // confirms a file the code stays plain.
    expect(prose.container.querySelector("code")!.hasAttribute("data-file-ref")).toBe(false);
    const asked = requests.length;
    cleanup();
    fixture.dirs = false;
    fixture.text = "R/";
    render(<MarkdownText />);
    act(() => vi.advanceTimersByTime(30));
    expect(requests).toHaveLength(asked);
  });
});

// 0.5.8.9050: folders get the same eye as files (and "Preview" in the hover card).
describe("folder reference eye", () => {
  const withRoot = (view: ReturnType<typeof render>) => {
    const root = document.createElement("div");
    root.className = "aui-root";
    document.body.appendChild(root);
    root.appendChild(view.container);
    return root;
  };
  it("a project folder's eye opens the Project tab at it, like its name", () => {
    const { view } = mount({ resolvedPath: "/project/R", kind: "dir", projectPath: "R" }, { openDir: vi.fn() });
    const eye = view.container.querySelector("[data-slot=aui_dir_ref_eye]")!;
    expect(eye.getAttribute("aria-label")).toBe("Preview /project/R");
    expect(eye.querySelector("svg")?.getAttribute("class")).toContain("lucide-eye");
    fireEvent.click(eye);
    expect(fixture.showProject).toHaveBeenCalledExactlyOnceWith("R");
  });
  it("an outside folder's eye and the card's Preview list it in the Files tab", () => {
    fixture.text = "/data/outside/";
    const openDir = vi.fn();
    const { view, code, ui } = mount({ resolvedPath: "/data/outside", kind: "dir" }, { openDir });
    fireEvent.click(view.container.querySelector("[data-slot=aui_dir_ref_eye]")!);
    expect(openDir).toHaveBeenCalledExactlyOnceWith("/data/outside");
    expect(fixture.reveal).not.toHaveBeenCalled();
    const root = withRoot(view);
    view.rerender(ui());
    act(() => { fireEvent.focus(code()); vi.advanceTimersByTime(10); });
    const preview = document.querySelector("[data-slot=aui_dir_ref_card_preview]")!;
    expect(preview.textContent).toContain("Preview");
    fireEvent.click(preview);
    expect(openDir).toHaveBeenCalledTimes(2);
    root.remove();
  });
  it("an outside folder's name lists it in the Files tab; only the card moves the Files pane", () => {
    fixture.text = "/data/outside/";
    const openDir = vi.fn();
    const { view, code, ui } = mount({ resolvedPath: "/data/outside", kind: "dir" }, { openDir });
    expect(code().getAttribute("data-dir-ref-action")).toBe("files-tab");
    expect(code().getAttribute("aria-label")).toBe("Preview in Files tab: /data/outside");
    fireEvent.click(code());
    expect(openDir).toHaveBeenCalledExactlyOnceWith("/data/outside");
    fireEvent.keyDown(code(), { key: "Enter" });
    expect(openDir).toHaveBeenCalledTimes(2);
    expect(fixture.reveal).not.toHaveBeenCalled();
    const root = withRoot(view);
    view.rerender(ui());
    act(() => { fireEvent.focus(code()); vi.advanceTimersByTime(10); });
    const go = document.querySelector("[data-slot=aui_dir_ref_card_go]")!;
    expect(go.textContent).toBe("Show in Files pane");
    fireEvent.click(go);
    expect(fixture.reveal).toHaveBeenCalledExactlyOnceWith("/data/outside");
    expect(openDir).toHaveBeenCalledTimes(2);
    root.remove();
  });
  it("a credential folder outside the project still goes to the Files pane", () => {
    fixture.text = "/data/u/.aws/";
    const openDir = vi.fn();
    const { view, code } = mount({ resolvedPath: "/data/u/.aws", kind: "dir" }, { openDir });
    expect(view.container.querySelector("[data-slot=aui_dir_ref_eye]")).toBeNull();
    expect(code().getAttribute("data-dir-ref-action")).toBe("files-pane");
    fireEvent.click(code());
    expect(fixture.reveal).toHaveBeenCalledExactlyOnceWith("/data/u/.aws");
    expect(openDir).not.toHaveBeenCalled();
  });
  it("no eye for an outside folder when the Files tab cannot list folders", () => {
    fixture.text = "/data/outside/";
    const { view } = mount({ resolvedPath: "/data/outside", kind: "dir" }, {});
    expect(view.container.querySelector("[data-slot=aui_dir_ref_eye]")).toBeNull();
  });
});
