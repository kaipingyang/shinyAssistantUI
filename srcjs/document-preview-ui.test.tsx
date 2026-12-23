// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, render, screen, waitFor } from "@testing-library/react";
import { DocumentPreview } from "./components/assistant-ui/document-preview-ui";
import { pdfjsImport, type DocumentInfo, type DocumentViewResult } from "./document-preview";

const KEY = "c".repeat(32);
const url = (file: string) => `session/s/dataobj/chat-file-document?w=&token=${"f".repeat(32)}&key=${KEY}&file=${file}`;
const rtf: DocumentInfo = { id: KEY, format: "rtf", views: ["pdf", "pages", "html", "source"] };

afterEach(() => { cleanup(); vi.restoreAllMocks(); });

describe("DocumentPreview", () => {
  it("asks R once per view and shows page images with the overflow banner", async () => {
    const load = vi.fn(async (_path: string, _id: string, view: string, page?: number): Promise<DocumentViewResult> =>
      view === "pages" ? { ok: true, view: "pages", url: url(`page-${page}.png`), page, pages: 3, expectedPages: 2 }
        : { ok: false, error: "timeout" });
    const view = render(<DocumentPreview path="t.rtf" document={rtf} view="pages" load={load} setView={() => {}} renderHtml={() => null} />);
    await waitFor(() => expect(view.container.querySelector("[data-slot=aui_doc_page_image]")).not.toBeNull());
    expect(load).toHaveBeenCalledTimes(1);
    expect(load).toHaveBeenCalledWith("t.rtf", KEY, "pages", 1);
    expect(screen.getByRole("status").textContent).toBe("Content overflows the page: LibreOffice produced 3 pages, the RTF expects 2.");
    expect(view.container.querySelector("[data-slot=aui_doc_page_label]")?.textContent).toBe("Page 1 of 3");
    view.rerender(<DocumentPreview path="t.rtf" document={rtf} view="html" load={load} setView={() => {}} renderHtml={() => null} />);
    await waitFor(() => expect(view.container.querySelector("[data-slot=aui_doc_error]")?.textContent).toBe("The conversion took too long and was stopped."));
    view.rerender(<DocumentPreview path="t.rtf" document={rtf} view="pages" load={load} setView={() => {}} renderHtml={() => null} />);
    expect(load).toHaveBeenCalledTimes(2); // the page image is not asked for again
  });

  it("falls back to page images when PDF.js cannot load", async () => {
    vi.spyOn(pdfjsImport, "load").mockRejectedValue(new Error("blocked"));
    const setView = vi.fn();
    const load = vi.fn(async (): Promise<DocumentViewResult> => ({ ok: true, view: "pdf", url: url("document.pdf"), pages: 2 }));
    render(<DocumentPreview path="t.rtf" document={rtf} view="pdf" load={load} setView={setView}
      pdfjs={{ module: "aui-pdfjs-x/pdf.min.mjs", worker: "aui-pdfjs-x/pdf.worker.min.mjs" }} renderHtml={() => null} />);
    await waitFor(() => expect(setView).toHaveBeenCalledWith("pages"));
  });

  it("opens the PDF without scripting and frees it on unmount", async () => {
    const destroy = vi.fn(async () => {});
    const getDocument = vi.fn(() => ({
      promise: Promise.resolve({ numPages: 2, getPage: async () => ({
        getViewport: ({ scale }: { scale: number }) => ({ width: 612 * scale, height: 792 * scale }),
        render: () => ({ promise: new Promise<void>(() => {}), cancel: () => {} }),
        getTextContent: async () => ({ items: [] }), cleanup: () => {},
      }) }),
      destroy,
    }));
    vi.spyOn(pdfjsImport, "load").mockResolvedValue({ getDocument, GlobalWorkerOptions: { workerSrc: "" }, TextLayer: class {} });
    globalThis.ResizeObserver ??= class { observe() {} disconnect() {} unobserve() {} } as unknown as typeof ResizeObserver;
    const load = vi.fn(async (): Promise<DocumentViewResult> => ({ ok: true, view: "pdf", url: url("document.pdf"), pages: 2 }));
    const view = render(<DocumentPreview path="t.pdf" document={{ id: KEY, format: "pdf", views: ["pdf"] }} view="pdf" load={load}
      setView={() => {}} pdfjs={{ module: "aui-pdfjs-y/pdf.min.mjs", worker: "aui-pdfjs-y/pdf.worker.min.mjs" }} renderHtml={() => null} />);
    await waitFor(() => expect(view.container.querySelector("[data-slot=aui_doc_pdf]")?.getAttribute("data-pages")).toBe("2"));
    expect(getDocument).toHaveBeenCalledWith(expect.objectContaining({ isEvalSupported: false, enableScripting: false }));
    act(() => view.unmount());
    expect(destroy).toHaveBeenCalled();
  });
});
