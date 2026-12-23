"use client";

// 0.5.9.9014: RTF / DOCX / DOC / PDF in the Files tab. R converts on request (one view at
// a time) and serves the PDF / page PNGs from its cache; the PDF view uses PDF.js, loaded
// from R's resource path the first time a document is shown (not part of the bundle).
// Only pages in view (± 1) are drawn; leaving the view unmounts their canvases.
import { memo, useCallback, useEffect, useMemo, useRef, useState, type FC, type ReactNode } from "react";
import { ChevronDownIcon, ChevronLeftIcon, ChevronRightIcon, ChevronUpIcon, LoaderCircleIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import {
  appUrl, findInItems, loadPdfjs, overflowMessage, pageAt, pageOffsets, pagesToRender, splitForHighlight, zoomScale,
  DOCUMENT_ERROR_TEXT, PAGE_GAP, PDF_ANNOTATIONS_OFF, PDF_OPTIONS,
  type DocumentInfo, type DocumentViewResult, type PdfDocument, type PdfjsConfig, type PdfjsModule, type PdfZoom, type TextSegment,
} from "@/document-preview";

export type ConvertedView = "pdf" | "pages" | "html";
export type LoadDocument = (path: string, documentId: string, view: ConvertedView, page?: number) => Promise<DocumentViewResult>;

const toolButton = "border-border text-muted-foreground hover:text-foreground disabled:opacity-40 inline-flex h-6 items-center justify-center rounded-md border px-1.5 text-xs";

const Converting: FC<{ format: string }> = ({ format }) => (
  <p data-slot="aui_doc_converting" className="text-muted-foreground flex items-center gap-2 p-3 text-sm">
    <LoaderCircleIcon className="size-4 animate-spin" aria-hidden="true" />
    {format === "pdf" ? "Opening…" : "Converting with LibreOffice…"}
  </p>
);

const Failed: FC<{ result: { error: string; detail?: string } }> = ({ result }) => (
  <p role="alert" data-slot="aui_doc_error" className="text-destructive p-3 text-sm">
    {DOCUMENT_ERROR_TEXT[result.error] ?? `Could not show the document (${result.error}).`}
  </p>
);

type Loaded = DocumentViewResult | "loading";

export const DocumentPreview: FC<{
  path: string; document: DocumentInfo; view: ConvertedView; load?: LoadDocument; pdfjs?: PdfjsConfig;
  setView: (view: ConvertedView) => void; renderHtml: (content: string) => ReactNode;
}> = ({ path, document: doc, view, load, pdfjs, setView, renderHtml }) => {
  const [results, setResults] = useState<Record<string, Loaded>>({});
  const [pageNo, setPageNo] = useState(1);
  const [fallback, setFallback] = useState<string | null>(null);
  const asked = useRef(new Set<string>());
  const keyOf = (v: ConvertedView, page?: number) => (v === "pages" ? `pages:${page ?? 1}` : v);
  const ask = useCallback((v: ConvertedView, page?: number) => {
    const key = keyOf(v, page);
    if (asked.current.has(key)) return;
    asked.current.add(key);
    setResults((prev) => ({ ...prev, [key]: "loading" }));
    const reply = load ? load(path, doc.id, v, page) : Promise.resolve<DocumentViewResult>({ ok: false, error: "unavailable" });
    void reply.then((result) => {
      // A superseded request may be asked again later.
      if (!result.ok && result.error === "superseded") asked.current.delete(key);
      setResults((prev) => ({ ...prev, [key]: result }));
    });
  }, [load, path, doc.id]);
  const current = keyOf(view, pageNo);
  useEffect(() => { ask(view, view === "pages" ? pageNo : undefined); }, [ask, view, pageNo]);
  const result = results[current];
  // Retry a superseded view when it is shown again.
  useEffect(() => {
    if (result && result !== "loading" && !result.ok && result.error === "superseded") ask(view, view === "pages" ? pageNo : undefined);
  }, [result, ask, view, pageNo]);
  const known = Object.values(results).find((r): r is Extract<DocumentViewResult, { ok: true }> =>
    r !== "loading" && r.ok && r.view !== "html" && !!r.pages);
  const pages = known?.pages;
  const banner = doc.format === "rtf" ? overflowMessage(pages, known?.expectedPages) : null;
  const onPdfFailed = useCallback(() => {
    if (doc.views.includes("pages")) {
      setFallback("The PDF viewer could not load; showing page images.");
      setView("pages");
    } else setFallback("The PDF viewer could not load.");
  }, [doc.views, setView]);
  // No PDF.js on this page (config without it): page images instead.
  useEffect(() => {
    if (view === "pdf" && !pdfjs && !fallback && doc.views.includes("pages")) onPdfFailed();
  }, [view, pdfjs, fallback, doc.views, onPdfFailed]);
  let body: ReactNode;
  if (!result || result === "loading") body = <Converting format={doc.format} />;
  else if (!result.ok) body = <Failed result={result} />;
  else if (result.view === "html" && result.content !== undefined) body = renderHtml(result.content);
  else if (result.view === "pdf" && result.url) {
    body = pdfjs && !(fallback && doc.views.includes("pages"))
      ? <PdfViewer url={result.url} pdfjs={pdfjs} onFailed={onPdfFailed} />
      : <p className="text-muted-foreground p-3 text-sm">{fallback ?? "The PDF viewer is not available."}</p>;
  } else if (result.view === "pages" && result.url) {
    const total = result.pages ?? pages;
    body = (
      <div className="flex min-h-0 flex-1 flex-col">
        <div className="border-border flex items-center gap-2 border-b px-3 py-1 text-xs">
          <button type="button" className={toolButton} aria-label="Previous page" data-slot="aui_doc_page_prev"
            disabled={pageNo <= 1} onClick={() => setPageNo((n) => Math.max(1, n - 1))}><ChevronLeftIcon className="size-3.5" /></button>
          <span data-slot="aui_doc_page_label">Page {pageNo}{total ? ` of ${total}` : ""}</span>
          <button type="button" className={toolButton} aria-label="Next page" data-slot="aui_doc_page_next"
            disabled={!!total && pageNo >= total} onClick={() => setPageNo((n) => n + 1)}><ChevronRightIcon className="size-3.5" /></button>
        </div>
        <div className="min-h-0 flex-1 overflow-auto bg-[#eef0f3] p-3">
          <img data-slot="aui_doc_page_image" src={result.url} alt={`Page ${pageNo}`} className="mx-auto block max-w-full bg-white shadow" />
        </div>
      </div>
    );
  } else body = <Failed result={{ error: "convert_failed" }} />;
  return (
    <div data-slot="aui_doc_preview" data-view={view} className="absolute inset-0 flex flex-col">
      {banner && (
        <div role="status" data-slot="aui_doc_overflow" className="border-border border-b bg-amber-50 px-3 py-1.5 text-xs text-amber-900">{banner}</div>
      )}
      {fallback && view !== "pdf" && (
        <div data-slot="aui_doc_fallback" className="border-border text-muted-foreground border-b px-3 py-1 text-xs">{fallback}</div>
      )}
      <div className={cn("relative flex min-h-0 flex-1 flex-col", view !== "html" && "overflow-hidden")}>{body}</div>
    </div>
  );
};

// ── PDF view ────────────────────────────────────────────────────────────────
type Size = { w: number; h: number };
type PageMatch = { page: number; segments: TextSegment[] };

const PdfViewer: FC<{ url: string; pdfjs: PdfjsConfig; onFailed: () => void }> = ({ url, pdfjs, onFailed }) => {
  const [state, setState] = useState<{ lib: PdfjsModule; doc: PdfDocument; size: Size } | "loading" | "failed">("loading");
  const failedRef = useRef(onFailed);
  failedRef.current = onFailed;
  useEffect(() => {
    let alive = true;
    let task: { destroy: () => Promise<void> } | null = null;
    loadPdfjs(pdfjs).then(async (lib) => {
      if (!alive) return;
      const opened = lib.getDocument({ url: appUrl(url), ...PDF_OPTIONS });
      task = opened;
      const doc = await opened.promise;
      const first = await doc.getPage(1);
      const vp = first.getViewport({ scale: 1 });
      if (alive) setState({ lib, doc, size: { w: vp.width, h: vp.height } });
    }).catch(() => {
      if (!alive) return;
      setState("failed");
      failedRef.current();
    });
    return () => {
      alive = false;
      // The loading task owns the document (and its worker); destroying it frees both.
      try { void task?.destroy()?.catch?.(() => {}); } catch { /* already gone */ }
    };
  }, [url, pdfjs]);
  if (state === "loading") return <p data-slot="aui_doc_pdf_loading" className="text-muted-foreground flex items-center gap-2 p-3 text-sm"><LoaderCircleIcon className="size-4 animate-spin" aria-hidden="true" />Loading PDF viewer…</p>;
  if (state === "failed") return <p role="alert" className="text-destructive p-3 text-sm">The PDF viewer could not load.</p>;
  return <PdfPages lib={state.lib} doc={state.doc} size={state.size} />;
};

const PdfPages: FC<{ lib: PdfjsModule; doc: PdfDocument; size: Size }> = ({ lib, doc, size }) => {
  const scrollRef = useRef<HTMLDivElement>(null);
  const [width, setWidth] = useState(0);
  const [viewH, setViewH] = useState(0);
  const [scrollTop, setScrollTop] = useState(0);
  const [zoom, setZoom] = useState<PdfZoom>("fit");
  const [sizes, setSizes] = useState<Size[]>(() => Array.from({ length: doc.numPages }, () => size));
  const [query, setQuery] = useState("");
  const [matches, setMatches] = useState<PageMatch[] | null>(null);
  const [active, setActive] = useState(0);
  const [focusToken, setFocusToken] = useState(0);
  const texts = useRef(new Map<number, string[]>());
  useEffect(() => {
    const el = scrollRef.current;
    if (!el) return undefined;
    const observer = new ResizeObserver(() => { setWidth(el.clientWidth); setViewH(el.clientHeight); });
    observer.observe(el);
    setWidth(el.clientWidth); setViewH(el.clientHeight);
    return () => observer.disconnect();
  }, []);
  const scale = zoomScale(zoom, width, size.w);
  const heights = useMemo(() => sizes.map((s) => s.h * scale), [sizes, scale]);
  const offsets = useMemo(() => pageOffsets(heights), [heights]);
  const total = offsets.length ? offsets[offsets.length - 1] + heights[heights.length - 1] + PAGE_GAP : 0;
  const maxW = Math.max(...sizes.map((s) => s.w)) * scale;
  const visible = pagesToRender(offsets, heights, scrollTop, viewH || 600, 1);
  const current = pageAt(offsets, heights, scrollTop, viewH || 600);
  const frame = useRef(0);
  const onScroll = useCallback(() => {
    if (frame.current) return;
    frame.current = requestAnimationFrame(() => {
      frame.current = 0;
      if (scrollRef.current) setScrollTop(scrollRef.current.scrollTop);
    });
  }, []);
  useEffect(() => () => { if (frame.current) cancelAnimationFrame(frame.current); }, []);
  const goTo = useCallback((page: number) => {
    const el = scrollRef.current;
    if (!el || !offsets.length) return;
    const n = Math.min(Math.max(1, page), offsets.length);
    el.scrollTop = offsets[n - 1] - PAGE_GAP / 2;
    setScrollTop(el.scrollTop);
  }, [offsets]);
  // Keep the page in view when the zoom changes.
  const keep = useRef(current);
  keep.current = current;
  const lastScale = useRef(scale);
  useEffect(() => {
    if (lastScale.current !== scale) { lastScale.current = scale; goTo(keep.current); }
  }, [scale, goTo]);
  const noteSize = useCallback((page: number, s: Size) => {
    setSizes((prev) => (prev[page - 1] && prev[page - 1].w === s.w && prev[page - 1].h === s.h
      ? prev : prev.map((old, i) => (i === page - 1 ? s : old))));
  }, []);
  // Find: text of every page, read once per document and kept.
  useEffect(() => {
    let alive = true;
    if (!query.trim()) { setMatches(null); return undefined; }
    void (async () => {
      const found: PageMatch[] = [];
      for (let page = 1; page <= doc.numPages && alive; page++) {
        let items = texts.current.get(page);
        if (!items) {
          const p = await doc.getPage(page);
          const content = await p.getTextContent();
          items = content.items.map((item) => (typeof item.str === "string" ? item.str : ""));
          texts.current.set(page, items);
        }
        for (const segments of findInItems(items, query)) found.push({ page, segments });
      }
      if (!alive) return;
      setMatches(found);
      setActive(0);
      if (found.length) { goTo(found[0].page); setFocusToken((n) => n + 1); }
    })().catch(() => { if (alive) setMatches([]); });
    return () => { alive = false; };
  }, [query, doc]); // eslint-disable-line react-hooks/exhaustive-deps
  const step = (delta: number) => {
    if (!matches?.length) return;
    const next = (active + delta + matches.length) % matches.length;
    setActive(next);
    goTo(matches[next].page);
    setFocusToken((n) => n + 1);
  };
  const byPage = useMemo(() => {
    const map = new Map<number, Array<TextSegment & { current: boolean }>>();
    matches?.forEach((match, index) => {
      for (const seg of match.segments) {
        const list = map.get(match.page) ?? [];
        list.push({ ...seg, current: index === active });
        map.set(match.page, list);
      }
    });
    return map;
  }, [matches, active]);
  const [pageInput, setPageInput] = useState<string | null>(null);
  return (
    <div data-slot="aui_doc_pdf" data-pages={doc.numPages} className="flex min-h-0 flex-1 flex-col">
      <div className="border-border flex flex-wrap items-center gap-1.5 border-b px-3 py-1 text-xs">
        <button type="button" className={toolButton} aria-label="Previous page" disabled={current <= 1} onClick={() => goTo(current - 1)}>
          <ChevronLeftIcon className="size-3.5" />
        </button>
        <input data-slot="aui_doc_pdf_page" aria-label="Page" className="border-border h-6 w-10 rounded-md border px-1 text-center text-xs"
          value={pageInput ?? String(current)} onChange={(e) => setPageInput(e.target.value)}
          onBlur={() => setPageInput(null)}
          onKeyDown={(e) => { if (e.key === "Enter") { goTo(Number(pageInput ?? current) || current); setPageInput(null); } }} />
        <span data-slot="aui_doc_pdf_count">/ {doc.numPages}</span>
        <button type="button" className={toolButton} aria-label="Next page" disabled={current >= doc.numPages} onClick={() => goTo(current + 1)}>
          <ChevronRightIcon className="size-3.5" />
        </button>
        <span className="border-border mx-1 h-4 border-l" />
        <button type="button" data-slot="aui_doc_zoom" data-zoom="fit" aria-pressed={zoom === "fit"} className={cn(toolButton, zoom === "fit" && "text-foreground font-semibold")} onClick={() => setZoom("fit")}>Fit width</button>
        <button type="button" data-slot="aui_doc_zoom" data-zoom="actual" aria-pressed={zoom === "actual"} className={cn(toolButton, zoom === "actual" && "text-foreground font-semibold")} onClick={() => setZoom("actual")}>100%</button>
        <span className="ms-auto" />
        <input data-slot="aui_doc_find" type="search" placeholder="Find in document" aria-label="Find in document"
          className="border-border h-6 w-36 rounded-md border px-1.5 text-xs" value={query}
          onChange={(e) => setQuery(e.target.value)}
          onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); step(e.shiftKey ? -1 : 1); } }} />
        <span data-slot="aui_doc_find_count" className="text-muted-foreground min-w-[4.5rem] tabular-nums">
          {matches === null ? "" : matches.length ? `${active + 1} of ${matches.length}` : "No matches"}
        </span>
        <button type="button" className={toolButton} aria-label="Previous match" data-slot="aui_doc_find_prev" disabled={!matches?.length} onClick={() => step(-1)}>
          <ChevronUpIcon className="size-3.5" />
        </button>
        <button type="button" className={toolButton} aria-label="Next match" data-slot="aui_doc_find_next" disabled={!matches?.length} onClick={() => step(1)}>
          <ChevronDownIcon className="size-3.5" />
        </button>
      </div>
      <div ref={scrollRef} data-slot="aui_doc_pdf_scroll" onScroll={onScroll} className="relative min-h-0 flex-1 overflow-auto bg-[#eef0f3]">
        <div style={{ height: total, width: Math.max(maxW + 2 * PAGE_GAP, 1), position: "relative", margin: "0 auto" }}>
          {visible.map((page) => (
            <PdfPageView key={page} lib={lib} doc={doc} page={page} scale={scale}
              top={offsets[page - 1]} size={sizes[page - 1]} onSize={noteSize}
              ranges={byPage.get(page)} focusToken={matches?.[active]?.page === page ? focusToken : 0} />
          ))}
        </div>
      </div>
    </div>
  );
};

const PdfPageView: FC<{
  lib: PdfjsModule; doc: PdfDocument; page: number; scale: number; top: number; size: Size;
  onSize: (page: number, size: Size) => void; ranges?: Array<TextSegment & { current: boolean }>; focusToken: number;
}> = memo(({ lib, doc, page, scale, top, size, onSize, ranges, focusToken }) => {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const textRef = useRef<HTMLDivElement>(null);
  const layer = useRef<{ divs: HTMLElement[]; items: string[] } | null>(null);
  const [textReady, setTextReady] = useState(0);
  useEffect(() => {
    let alive = true;
    let render: { cancel: () => void } | null = null;
    let text: { cancel: () => void } | null = null;
    let pdfPage: { cleanup: () => void } | null = null;
    layer.current = null;
    void (async () => {
      const p = await doc.getPage(page);
      if (!alive) return;
      pdfPage = p;
      const base = p.getViewport({ scale: 1 });
      onSize(page, { w: base.width, h: base.height });
      const viewport = p.getViewport({ scale });
      const canvas = canvasRef.current;
      const container = textRef.current;
      if (!canvas || !container) return;
      const ratio = window.devicePixelRatio || 1;
      canvas.width = Math.floor(viewport.width * ratio);
      canvas.height = Math.floor(viewport.height * ratio);
      const task = p.render({ canvasContext: canvas.getContext("2d"), canvas, viewport,
        transform: ratio !== 1 ? [ratio, 0, 0, ratio, 0, 0] : null, annotationMode: PDF_ANNOTATIONS_OFF });
      render = task;
      await task.promise;
      if (!alive) return;
      container.replaceChildren();
      const layerTask = new lib.TextLayer({ textContentSource: await p.getTextContent(), container, viewport });
      text = layerTask;
      await layerTask.render();
      if (!alive) return;
      layer.current = { divs: layerTask.textDivs, items: layerTask.textContentItemsStr };
      setTextReady((n) => n + 1);
    })().catch(() => {});
    return () => {
      alive = false;
      try { render?.cancel(); } catch { /* already done */ }
      try { text?.cancel(); } catch { /* already done */ }
      try { pdfPage?.cleanup(); } catch { /* ignore */ }
    };
  }, [lib, doc, page, scale, onSize]);
  // Highlights: matched items get <mark> pieces; others keep their plain text.
  useEffect(() => {
    const current = layer.current;
    if (!current) return;
    const byItem = new Map<number, Array<{ start: number; end: number; current: boolean }>>();
    for (const range of ranges ?? []) {
      const list = byItem.get(range.item) ?? [];
      list.push(range);
      byItem.set(range.item, list);
    }
    current.divs.forEach((div, index) => {
      const item = current.items[index] ?? "";
      const own = byItem.get(index);
      if (!own) {
        if (div.dataset.auiMarked) { div.textContent = item; delete div.dataset.auiMarked; }
        return;
      }
      const fragment = document.createDocumentFragment();
      for (const piece of splitForHighlight(item, own)) {
        if (!piece.mark) { fragment.append(piece.text); continue; }
        const mark = document.createElement("mark");
        mark.className = piece.current ? "aui-pdf-hl aui-pdf-hl-current" : "aui-pdf-hl";
        mark.textContent = piece.text;
        fragment.append(mark);
      }
      div.replaceChildren(fragment);
      div.dataset.auiMarked = "1";
    });
  }, [ranges, textReady]);
  useEffect(() => {
    if (!focusToken || !textReady) return;
    textRef.current?.querySelector(".aui-pdf-hl-current")?.scrollIntoView({ block: "center", inline: "nearest" });
  }, [focusToken, textReady]);
  return (
    <div data-slot="aui_doc_pdf_page_view" data-page={page} className="aui-pdf-page"
      style={{ position: "absolute", top, left: PAGE_GAP, width: size.w * scale, height: size.h * scale,
               ["--total-scale-factor" as string]: scale, ["--scale-round-x" as string]: "1px", ["--scale-round-y" as string]: "1px" }}>
      <canvas ref={canvasRef} style={{ width: "100%", height: "100%", display: "block" }} />
      <div ref={textRef} className="textLayer" data-slot="aui_doc_text_layer" />
    </div>
  );
});
PdfPageView.displayName = "PdfPageView";
