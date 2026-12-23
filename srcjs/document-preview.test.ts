import { afterEach, describe, expect, it, vi } from "vitest";
import {
  findInItems, loadPdfjs, overflowMessage, pageAt, pageOffsets, pagesToRender, parseDocumentInfo, parseDocumentUrl,
  parseDocumentView, parsePdfjsConfig, pdfjsImport, splitForHighlight, zoomScale, PDF_OPTIONS, PDF_TO_CSS,
} from "./document-preview";

const KEY = "a".repeat(32);
const TOKEN = "f".repeat(32);
const url = (file = "document.pdf") => `session/abc/dataobj/chat-file-document?w=&nonce=1&token=${TOKEN}&key=${KEY}&file=${file}`;

describe("document replies", () => {
  it("accepts document info with known views only", () => {
    expect(parseDocumentInfo({ id: KEY, format: "rtf", views: ["pdf", "pages", "html", "source", "x"] }))
      .toEqual({ id: KEY, format: "rtf", views: ["pdf", "pages", "html", "source"] });
    expect(parseDocumentInfo({ id: KEY, format: "pdf", views: "pdf" })).toEqual({ id: KEY, format: "pdf", views: ["pdf"] });
    expect(parseDocumentInfo({ id: "x", format: "pdf", views: ["pdf"] })).toBeNull();
    expect(parseDocumentInfo({ id: KEY, format: "xlsx", views: ["pdf"] })).toBeNull();
    expect(parseDocumentInfo({ id: KEY, format: "pdf", views: [] })).toBeNull();
  });
  it("accepts cache links in the data-object shape only", () => {
    expect(parseDocumentUrl(url())).toBe(url());
    expect(parseDocumentUrl(url("page-12.png"))).toBe(url("page-12.png"));
    expect(parseDocumentUrl(url("meta.json"))).toBeUndefined();
    expect(parseDocumentUrl(`https://example.invalid/${url()}`)).toBeUndefined();
    expect(parseDocumentUrl(url().replace(KEY, "../x"))).toBeUndefined();
    expect(parseDocumentUrl(42)).toBeUndefined();
  });
  it("parses converted views and errors", () => {
    expect(parseDocumentView({ ok: true, kind: "document-view", view: "pdf", url: url(), pages: 3, expectedPages: 2 }))
      .toEqual({ ok: true, view: "pdf", url: url(), pages: 3, expectedPages: 2 });
    expect(parseDocumentView({ ok: true, kind: "document-view", view: "pages", url: url("page-2.png"), page: 2, pages: 3 }))
      .toEqual({ ok: true, view: "pages", url: url("page-2.png"), page: 2, pages: 3, expectedPages: undefined });
    expect(parseDocumentView({ ok: true, kind: "document-view", view: "html", content: "<table></table>" }))
      .toMatchObject({ ok: true, view: "html", content: "<table></table>" });
    expect(parseDocumentView({ ok: true, kind: "document-view", view: "pdf", url: "javascript:x" })).toEqual({ ok: false, error: "convert_failed" });
    expect(parseDocumentView({ ok: false, error: "timeout" })).toEqual({ ok: false, error: "timeout" });
  });
  it("accepts PDF.js locations as plain relative resource paths", () => {
    const config = { module: "aui-pdfjs-6.5.438/pdf.min.mjs", worker: "aui-pdfjs-6.5.438/pdf.worker.min.mjs" };
    expect(parsePdfjsConfig(config)).toEqual(config);
    expect(parsePdfjsConfig({ ...config, module: "https://cdn.invalid/pdf.min.mjs" })).toBeUndefined();
    expect(parsePdfjsConfig({ ...config, worker: "../x/pdf.worker.min.mjs" })).toBeUndefined();
    expect(parsePdfjsConfig(null)).toBeUndefined();
  });
  it("words the overflow banner only when there are more pages than expected", () => {
    expect(overflowMessage(3, 2)).toBe("Content overflows the page: LibreOffice produced 3 pages, the RTF expects 2.");
    expect(overflowMessage(2, 2)).toBeNull();
    expect(overflowMessage(3, undefined)).toBeNull();
  });
});

describe("find in document", () => {
  it("matches case-insensitively within and across text items", () => {
    const items = ["Adverse ", "Events by", " SOC", "", "events"];
    expect(findInItems(items, "EVENTS")).toEqual([
      [{ item: 1, start: 0, end: 6 }],
      [{ item: 4, start: 0, end: 6 }],
    ]);
    expect(findInItems(items, "by soc")).toEqual([[{ item: 1, start: 7, end: 9 }, { item: 2, start: 0, end: 4 }]]);
    expect(findInItems(items, "  ")).toEqual([]);
    expect(findInItems(["aaaa"], "aa")).toHaveLength(2);
    expect(findInItems(["a".repeat(50)], "a", 5)).toHaveLength(5);
  });
  it("splits an item into marked pieces", () => {
    expect(splitForHighlight("Adverse Events", [{ start: 8, end: 14, current: true }, { start: 0, end: 2, current: false }])).toEqual([
      { text: "Ad", mark: true, current: false },
      { text: "verse ", mark: false, current: false },
      { text: "Events", mark: true, current: true },
    ]);
    expect(splitForHighlight("abc", [])).toEqual([{ text: "abc", mark: false, current: false }]);
  });
});

describe("layout", () => {
  it("fits the width or shows 100 %", () => {
    expect(zoomScale("actual", 500, 612)).toBe(PDF_TO_CSS);
    expect(zoomScale("fit", 636, 612)).toBeCloseTo(1, 5);
    expect(zoomScale("fit", 0, 612)).toBe(PDF_TO_CSS);
    expect(zoomScale("fit", 100000, 612)).toBe(3 * PDF_TO_CSS);
  });
  it("finds the current page and the pages to draw", () => {
    const heights = [100, 100, 100, 100, 100];
    const offsets = pageOffsets(heights, 10);
    expect(offsets).toEqual([10, 120, 230, 340, 450]);
    expect(pageAt(offsets, heights, 0, 90)).toBe(1);
    expect(pageAt(offsets, heights, 230, 90)).toBe(3);
    expect(pageAt(offsets, heights, 9999, 90)).toBe(5);
    expect(pagesToRender(offsets, heights, 230, 90, 1)).toEqual([2, 3, 4]);
    expect(pagesToRender(offsets, heights, 0, 50, 0)).toEqual([1]);
    expect(pagesToRender([], [], 0, 50)).toEqual([]);
  });
});

describe("PDF.js loader", () => {
  afterEach(() => vi.restoreAllMocks());
  it("imports the module once, sets the worker and retries after a failure", async () => {
    const lib = { getDocument: vi.fn(), GlobalWorkerOptions: { workerSrc: "" }, TextLayer: class {} };
    const load = vi.spyOn(pdfjsImport, "load").mockRejectedValueOnce(new Error("404")).mockResolvedValue(lib);
    const config = { module: "aui-pdfjs-1/pdf.min.mjs", worker: "aui-pdfjs-1/pdf.worker.min.mjs" };
    await expect(loadPdfjs(config, "http://host/p/app/")).rejects.toThrow("404");
    const first = await loadPdfjs(config, "http://host/p/app/");
    const again = await loadPdfjs(config, "http://host/p/app/");
    expect(first).toBe(lib);
    expect(again).toBe(lib);
    expect(load).toHaveBeenCalledTimes(2);
    expect(load).toHaveBeenLastCalledWith("http://host/p/app/aui-pdfjs-1/pdf.min.mjs");
    expect(lib.GlobalWorkerOptions.workerSrc).toBe("http://host/p/app/aui-pdfjs-1/pdf.worker.min.mjs");
  });
  it("opens documents without scripting or eval", () => {
    expect(PDF_OPTIONS).toMatchObject({ isEvalSupported: false, enableScripting: false, enableXfa: false });
  });
});
