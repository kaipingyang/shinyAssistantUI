// 0.5.9.9014: document preview (RTF / DOCX / DOC / PDF) in the Files tab.
// Pure helpers: reply parsing, find-in-document over PDF.js text items, zoom and
// page-window maths, and the on-demand PDF.js loader (a module served by R from
// its own resource path; never part of this bundle).

export type DocumentView = "pdf" | "pages" | "html" | "source";
export const DOCUMENT_VIEWS: readonly DocumentView[] = ["pdf", "pages", "html", "source"];
export type DocumentInfo = { id: string; format: "rtf" | "docx" | "doc" | "pdf"; views: DocumentView[] };
export type DocumentViewResult =
  | { ok: true; view: Exclude<DocumentView, "source">; url?: string; content?: string; page?: number;
      pages?: number; expectedPages?: number }
  | { ok: false; error: string; detail?: string };
/** R config `document_preview`: protocol 1 and where PDF.js is served. */
export type PdfjsConfig = { module: string; worker: string };

/** PDF.js locations from R: relative resource paths ending in the vendored file names. */
export function parsePdfjsConfig(value: unknown): PdfjsConfig | undefined {
  if (!value || typeof value !== "object") return undefined;
  const { module, worker } = value as Record<string, unknown>;
  const ok = (path: unknown, file: string): path is string =>
    typeof path === "string" && path.length < 512 && /^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/.test(path) && path.endsWith(`/${file}`);
  return ok(module, "pdf.min.mjs") && ok(worker, "pdf.worker.min.mjs") ? { module, worker } : undefined;
}

const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);
const count = (value: unknown): number | undefined =>
  typeof value === "number" && Number.isSafeInteger(value) && value > 0 ? value : undefined;

/** The `document` field of a first read; null when it is missing or malformed. */
export function parseDocumentInfo(value: unknown): DocumentInfo | null {
  if (!record(value) || typeof value.id !== "string" || !/^[0-9a-f]{32}$/.test(value.id)) return null;
  const format = value.format;
  if (format !== "rtf" && format !== "docx" && format !== "doc" && format !== "pdf") return null;
  const raw = typeof value.views === "string" ? [value.views] : Array.isArray(value.views) ? value.views : [];
  const views = DOCUMENT_VIEWS.filter((view) => raw.includes(view));
  if (!views.length) return null;
  return { id: value.id, format, views };
}

/**
 * A cache link from R, accepted only in the shape Shiny data objects have
 * (`session/<token>/dataobj/<name>?...&token=<hex>&key=<hex>&file=document.pdf|page-N.png`).
 */
export function parseDocumentUrl(value: unknown): string | undefined {
  if (typeof value !== "string" || value.length > 2048) return undefined;
  return /^session\/[^/?#\\]+\/dataobj\/[^/?#\\]+\?[^#\s]*&token=[0-9a-f]{32}&key=[0-9a-f]{32}&file=(document\.pdf|page-[0-9]{1,5}\.png)$/.test(value)
    ? value : undefined;
}

export function parseDocumentView(data: unknown): DocumentViewResult {
  if (!record(data)) return { ok: false, error: "read_failed" };
  if (data.ok !== true) {
    return { ok: false, error: typeof data.error === "string" ? data.error : "convert_failed",
             ...(typeof data.detail === "string" ? { detail: data.detail } : {}) };
  }
  const view = data.view;
  if (data.kind !== "document-view" || (view !== "pdf" && view !== "pages" && view !== "html")) {
    return { ok: false, error: "convert_failed" };
  }
  const base = { pages: count(data.pages), expectedPages: count(data.expectedPages) };
  if (view === "html") {
    return typeof data.content === "string" ? { ok: true, view, content: data.content, ...base } : { ok: false, error: "convert_failed" };
  }
  const url = parseDocumentUrl(data.url);
  if (!url) return { ok: false, error: "convert_failed" };
  return { ok: true, view, url, ...base, ...(view === "pages" ? { page: count(data.page) ?? 1 } : {}) };
}

/** The banner when LibreOffice produced more pages than the RTF asks for. */
export function overflowMessage(pages: number | undefined, expected: number | undefined): string | null {
  if (!pages || !expected || pages <= expected) return null;
  return `Content overflows the page: LibreOffice produced ${pages} pages, the RTF expects ${expected}.`;
}

export const DOCUMENT_ERROR_TEXT: Record<string, string> = {
  timeout: "The conversion took too long and was stopped.",
  no_libreoffice: "LibreOffice is not installed, so this document cannot be converted.",
  no_pdftools: "The R package pdftools is not installed, so pages cannot be drawn.",
  convert_failed: "LibreOffice could not convert this document.",
  html_too_large: "The HTML version is too large to show here.",
  busy: "Too many documents are waiting to convert; try again.",
  superseded: "Another preview was requested.",
  worker_failed: "The conversion process failed.",
  unavailable: "Document preview is not available here.",
  not_found: "The file is no longer there.",
  bad_page: "That page does not exist.",
};

// ── find in document ────────────────────────────────────────────────────────
export type TextSegment = { item: number; start: number; end: number };
/** One match: the text item pieces it covers (a match may cross items). */
export type TextMatch = TextSegment[];

const lower = (text: string): string => {
  const out = text.toLowerCase();
  return out.length === text.length ? out : text; // keep offsets when lowering changes length
};

/**
 * Case-insensitive matches of `query` in the page text, where the page text is the
 * items joined without separators (PDF.js items carry their own spaces).
 */
export function findInItems(items: readonly string[], query: string, max = 10_000): TextMatch[] {
  const needle = lower(query);
  if (!needle.trim()) return [];
  const starts: number[] = [];
  let text = "";
  for (const item of items) { starts.push(text.length); text += lower(item); }
  const out: TextMatch[] = [];
  let from = 0;
  let index = 0;
  while (out.length < max) {
    const at = text.indexOf(needle, from);
    if (at < 0) break;
    const end = at + needle.length;
    while (index + 1 < starts.length && starts[index + 1] <= at) index++;
    const segments: TextSegment[] = [];
    for (let i = index; i < items.length && starts[i] < end; i++) {
      const s = Math.max(at, starts[i]) - starts[i];
      const e = Math.min(end, starts[i] + items[i].length) - starts[i];
      if (e > s) segments.push({ item: i, start: s, end: e });
    }
    out.push(segments);
    from = end;
  }
  return out;
}

/** Pieces of `text` with the highlighted ranges marked (`current` = the selected match). */
export function splitForHighlight(text: string, ranges: ReadonlyArray<{ start: number; end: number; current: boolean }>):
  Array<{ text: string; mark: boolean; current: boolean }> {
  const sorted = [...ranges].sort((a, b) => a.start - b.start);
  const out: Array<{ text: string; mark: boolean; current: boolean }> = [];
  let at = 0;
  for (const range of sorted) {
    const start = Math.max(at, range.start);
    if (range.end <= start) continue;
    if (start > at) out.push({ text: text.slice(at, start), mark: false, current: false });
    out.push({ text: text.slice(start, range.end), mark: true, current: range.current });
    at = range.end;
  }
  if (at < text.length) out.push({ text: text.slice(at), mark: false, current: false });
  return out;
}

// ── layout ─────────────────────────────────────────────────────────────────
/** CSS pixels per PDF point at 100 % (PDF.js PixelsPerInch.PDF_TO_CSS_UNITS). */
export const PDF_TO_CSS = 96 / 72;
export type PdfZoom = "fit" | "actual";
export const PAGE_GAP = 12;

/** Scale for a page `widthPt` wide: fit = the container width less padding (never above 3×). */
export function zoomScale(zoom: PdfZoom, containerWidth: number, widthPt: number, padding = 24): number {
  if (zoom === "actual" || !(containerWidth > 0) || !(widthPt > 0)) return PDF_TO_CSS;
  return Math.min(3 * PDF_TO_CSS, Math.max(0.25, (containerWidth - padding) / widthPt));
}

/** Top offsets of pages laid out in a column with `gap` between them. */
export function pageOffsets(heights: readonly number[], gap = PAGE_GAP): number[] {
  const out: number[] = [];
  let y = gap;
  for (const h of heights) { out.push(y); y += h + gap; }
  return out;
}

/** The 1-based page at the top part of the view (the one covering 1/3 down). */
export function pageAt(offsets: readonly number[], heights: readonly number[], scrollTop: number, viewport: number): number {
  const probe = scrollTop + viewport / 3;
  for (let i = 0; i < offsets.length; i++) if (probe < offsets[i] + heights[i]) return i + 1;
  return Math.max(1, offsets.length);
}

/** Pages (1-based) to draw: those in view plus `overscan` pages on each side. */
export function pagesToRender(offsets: readonly number[], heights: readonly number[], scrollTop: number, viewport: number, overscan = 1): number[] {
  const out: number[] = [];
  let first = -1;
  let last = -1;
  for (let i = 0; i < offsets.length; i++) {
    if (offsets[i] + heights[i] >= scrollTop && offsets[i] <= scrollTop + viewport) {
      if (first < 0) first = i;
      last = i;
    }
  }
  if (first < 0) return out;
  for (let i = Math.max(0, first - overscan); i <= Math.min(offsets.length - 1, last + overscan); i++) out.push(i + 1);
  return out;
}

// ── PDF.js loader ───────────────────────────────────────────────────────────
// Typed loosely: only the calls below are used.
export type PdfjsModule = {
  getDocument: (options: Record<string, unknown>) => { promise: Promise<PdfDocument>; destroy: () => Promise<void> };
  GlobalWorkerOptions: { workerSrc: string };
  TextLayer: new (options: { textContentSource: unknown; container: HTMLElement; viewport: unknown }) => {
    render: () => Promise<void>; cancel: () => void; textDivs: HTMLElement[]; textContentItemsStr: string[];
  };
  version?: string;
};
export type PdfViewport = { width: number; height: number };
export type PdfPage = {
  getViewport: (options: { scale: number }) => PdfViewport;
  render: (options: Record<string, unknown>) => { promise: Promise<void>; cancel: () => void };
  getTextContent: () => Promise<{ items: Array<{ str?: string }> }>;
  cleanup: () => void;
};
export type PdfDocument = { numPages: number; getPage: (n: number) => Promise<PdfPage> };

let pdfjsPromise: Promise<PdfjsModule> | null = null;
let pdfjsKey = "";
/** Test seam: replaces the dynamic import. */
export const pdfjsImport = { load: (url: string): Promise<unknown> => import(/* @vite-ignore */ url) };

/** Absolute URL of a path R gave relative to the app (the Workbench proxy prefix kept). */
export const appUrl = (path: string, base: string = document.baseURI): string => new URL(path, base).href;

/** Loads PDF.js once per page (same module URL); a failed load can be retried. */
export function loadPdfjs(config: PdfjsConfig, base?: string): Promise<PdfjsModule> {
  const moduleUrl = appUrl(config.module, base);
  if (pdfjsPromise && pdfjsKey === moduleUrl) return pdfjsPromise;
  pdfjsKey = moduleUrl;
  pdfjsPromise = pdfjsImport.load(moduleUrl).then((mod) => {
    const lib = mod as PdfjsModule;
    if (!lib || typeof lib.getDocument !== "function" || !lib.GlobalWorkerOptions) throw new Error("PDF.js did not load");
    lib.GlobalWorkerOptions.workerSrc = appUrl(config.worker, base);
    return lib;
  });
  pdfjsPromise.catch(() => { pdfjsPromise = null; pdfjsKey = ""; });
  return pdfjsPromise;
}

/** getDocument options: no scripting, no eval, no annotations/forms, one plain fetch. */
export const PDF_OPTIONS = Object.freeze({
  isEvalSupported: false, enableScripting: false, enableXfa: false,
  disableRange: true, disableStream: true, disableAutoFetch: true, withCredentials: true,
});
/** AnnotationMode.DISABLE: links and form widgets are not drawn or active. */
export const PDF_ANNOTATIONS_OFF = 0;
