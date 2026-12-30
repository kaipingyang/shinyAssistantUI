"use client";

// Files tab viewers (moved from file-preview-ui.tsx, 0.5.9.9029): source with
// highlighting, this turn's diff, the sandboxed HTML frame, Markdown, image, CSV grid.
import {
  memo, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type FC, type ReactNode,
} from "react";
import { TextMessagePartProvider } from "@assistant-ui/react";
import { LoaderCircleIcon, LockIcon, LockOpenIcon } from "lucide-react";
import { MarkdownText } from "./markdown-text";
import { FrontMatterBlock } from "./front-matter-block";
import { markdownBody } from "@/markdown-front-matter";
import { PrismLight } from "react-syntax-highlighter";
import { oneLight } from "react-syntax-highlighter/dist/esm/styles/prism";
import "./syntax-highlighter"; // registers the Prism languages
import { cn } from "@/lib/utils";
import {
  changedLineNumbers, fileBaseName, fileExtension, formatBytes, htmlSandbox, previewLanguage,
  type FileChange, type FilePreviewResult, type FilePreviewTable,
} from "@/file-preview";
import {
  CSV_FILTER_DEBOUNCE_MS, CSV_MAX_ROWS, CSV_ROW_HEIGHT, createCsvPager, csvNearBottom, csvRowsLabel, csvWindow, filterCsvRows,
  type CsvPagerState,
} from "@/csv-preview";
import {
  imageLayout, imageSizeLabel, svgSizeFromDataUri, toggleImageZoom, type ImageZoom, type Size,
} from "@/image-fit";
import type { FilePreviewCurrent, LoadCsvPage } from "./file-preview-store";
import { OpenInRStudio } from "./file-ui-common";

const HIGHLIGHT_MAX_LINES = 1500;
// 0.5.8.9030: a rendered type arrives whole (up to 2 MB), so Source caps what it lays out.
const HIGHLIGHT_MAX_CHARS = 200_000;
const SOURCE_MAX_LINES = 5000;

const CodeLines: FC<{ path: string; lines: string[]; changed: Set<number>; line?: number }> = memo(({ path, lines, changed, line }) => {
  const rootRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!line) return;
    rootRef.current?.querySelector(`[data-line="${line}"]`)?.scrollIntoView({ block: "center" });
  }, [line, lines]);
  const rowClass = (n: number) => cn("grid grid-cols-[38px_minmax(0,1fr)] pe-2.5",
    changed.has(n) && "bg-blue-50 shadow-[inset_3px_0_0_var(--aui-link-color)]",
    line === n && "bg-amber-50");
  const gutter = "text-muted-foreground/70 select-none pe-2 text-end";
  const highlightedRowClass = (n: number) => cn("relative block ps-[38px] pe-2.5 whitespace-pre-wrap break-all",
    changed.has(n) && "bg-blue-50 shadow-[inset_3px_0_0_var(--aui-link-color)]",
    line === n && "bg-amber-50");
  const chars = useMemo(() => lines.reduce((sum, text) => sum + text.length, 0), [lines]);
  if (lines.length > HIGHLIGHT_MAX_LINES || chars > HIGHLIGHT_MAX_CHARS) {
    return (
      <div ref={rootRef} className="font-mono text-[12.5px] leading-[1.6]">
        {lines.map((text, i) => (
          <div key={i} data-slot="aui_file_line" data-line={i + 1} data-changed={changed.has(i + 1) ? "true" : undefined} className={rowClass(i + 1)}>
            <span className={gutter}>{i + 1}</span><span className="whitespace-pre-wrap break-all">{text || " "}</span>
          </div>
        ))}
      </div>
    );
  }
  return (
    <div ref={rootRef} className="font-mono text-[12.5px] leading-[1.6]">
      <PrismLight
        language={previewLanguage(path)}
        style={oneLight}
        PreTag="div"
        CodeTag="div"
        wrapLines
        customStyle={{ margin: 0, padding: 0, background: "transparent", fontSize: "12.5px" }}
        // 0.5.8.9008: a highlighted line holds many token spans, so it must not be a
        // two-column grid (each token became a grid cell and the text broke apart).
        // The number is positioned in the left gutter; the tokens flow as one line.
        lineProps={(n: number) => ({
          "data-slot": "aui_file_line", "data-line": n,
          ...(changed.has(n) ? { "data-changed": "true" } : {}),
          className: highlightedRowClass(n),
        }) as never}
        showLineNumbers
        lineNumberStyle={{ position: "absolute", left: 0, width: "30px", paddingRight: 0, minWidth: 0,
          color: "#98a0b1", userSelect: "none", textAlign: "right" }}
      >
        {lines.join("\n")}
      </PrismLight>
    </div>
  );
});
CodeLines.displayName = "CodeLines";

export const DiffLines: FC<{ change: FileChange }> = ({ change }) => (
  <div className="font-mono text-[12.5px] leading-[1.6]">
    <div data-slot="aui_files_diff_summary" className="text-muted-foreground px-3 pb-1 font-sans text-xs">
      Changed this turn: <b className="text-green-700">+{change.added}</b> <span className="text-red-700">−{change.removed}</span>
    </div>
    {change.hunks.map((hunk, h) => (
      <div key={h} className={cn(h > 0 && "border-border mt-1 border-t pt-1")}>
        {hunk.map((line, i) => (
          <div key={i} data-diff={line.kind}
            className={cn("grid grid-cols-[22px_minmax(0,1fr)] pe-2.5",
              line.kind === "add" && "bg-green-50", line.kind === "del" && "bg-red-50")}>
            <span className="text-muted-foreground/70 select-none text-center">{line.kind === "add" ? "+" : line.kind === "del" ? "−" : ""}</span>
            <span className="whitespace-pre-wrap break-all">{line.text || " "}</span>
          </div>
        ))}
      </div>
    ))}
  </div>
);

// ── 0.5.8.9030: rendered views ─────────────────────────────────────────────
/**
 * HTML only ever goes into a sandboxed iframe (srcdoc), never into this document.
 * Scripts stay off until "Allow scripts", which adds `allow-scripts` for this file
 * only (the parent keys this component by path); `allow-same-origin` is never set,
 * so even with scripts the page cannot reach the addin. Relative resources (images,
 * CSS next to the file) are not resolved.
 */
export const HtmlFrame: FC<{ path: string; content: string; hidden: boolean }> = ({ path, content, hidden }) => {
  const [scripts, setScripts] = useState(false);
  return (
    <div data-slot="aui_files_html" hidden={hidden} className="absolute inset-0 flex flex-col">
      <div className="border-border text-muted-foreground flex items-center gap-2 border-b px-3 py-1 text-xs">
        <span data-slot="aui_files_scripts" data-scripts={scripts ? "on" : "off"}
          className={cn("inline-flex items-center gap-1 font-medium", scripts && "text-amber-700")}>
          {scripts ? <LockOpenIcon className="size-3" aria-hidden="true" /> : <LockIcon className="size-3" aria-hidden="true" />}
          {scripts ? "Scripts on for this file" : "Scripts off"}
        </span>
        <button type="button" data-slot="aui_files_scripts_toggle" onClick={() => setScripts((value) => !value)}
          className="border-border hover:border-[var(--aui-link-color)] rounded-md border px-1.5 py-px text-xs">
          {scripts ? "Turn scripts off" : "Allow scripts"}
        </button>
        <span className="ms-auto" title="Sandboxed iframe; the page keeps its own styles">Sandboxed · own styles</span>
      </div>
      <iframe key={scripts ? "scripts" : "static"} data-slot="aui_files_html_frame" title={`${fileBaseName(path)} preview`}
        sandbox={htmlSandbox(scripts)} srcDoc={content} className="min-h-0 w-full flex-1 border-0 bg-white" />
    </div>
  );
};

export const MarkdownView: FC<{ content: string }> = memo(({ content }) => (
  // The chat's Markdown renderer: raw HTML in the file is shown as text, never run.
  <div data-slot="aui_files_markdown" className="aui-md px-4 py-2">
    <FrontMatterBlock text={content} />
    <TextMessagePartProvider text={markdownBody(content)} isRunning={false}>
      <MarkdownText />
    </TextMessagePartProvider>
  </div>
));
MarkdownView.displayName = "MarkdownView";

const CHECKER = "repeating-conic-gradient(#eef0f3 0% 25%, #fff 0% 50%) 0 0 / 16px 16px";

// 0.5.8.9054: the image is sized in pixels from the room in the panel (see
// image-fit.ts) instead of `max-w-full` on an img inside flex and grid items, so a
// wide image can never push past the panel. Fit scales down only (width and visible
// height); a click on the image or the toolbar button switches to 100%, where the
// frame scrolls and the panel keeps its width.
export const ImageView: FC<{ path: string; uri: string; bytes?: number }> = ({ path, uri, bytes }) => {
  const rootRef = useRef<HTMLDivElement>(null);
  const frameRef = useRef<HTMLDivElement>(null);
  const metaRef = useRef<HTMLDivElement>(null);
  const [natural, setNatural] = useState<Size | null>(null);
  const [box, setBox] = useState<Size | null>(null);
  const [zoom, setZoom] = useState<ImageZoom>("fit");
  const svg = useMemo(() => svgSizeFromDataUri(uri), [uri]);
  useLayoutEffect(() => {
    const root = rootRef.current;
    const frame = frameRef.current;
    if (!root || !frame) return undefined;
    const measure = () => {
      const rs = getComputedStyle(root);
      const fs = getComputedStyle(frame);
      const px = (value: string) => parseFloat(value) || 0;
      const framePadX = px(fs.paddingLeft) + px(fs.paddingRight);
      const frameChromeY = px(fs.paddingTop) + px(fs.paddingBottom) + px(fs.borderTopWidth) + px(fs.borderBottomWidth);
      // The frame stretches to the panel's width; its clientWidth leaves out the border
      // (and a scrollbar, which only the 100% view has).
      const width = frame.clientWidth - framePadX;
      const height = root.clientHeight - px(rs.paddingTop) - px(rs.paddingBottom) - px(rs.rowGap)
        - (metaRef.current?.offsetHeight ?? 0) - frameChromeY;
      if (width <= 0 || height <= 0) return; // hidden (another tab or view)
      setBox((prev) => (prev && prev.width === width && prev.height === height ? prev : { width, height }));
    };
    measure();
    if (typeof ResizeObserver === "undefined") return undefined;
    const observer = new ResizeObserver(measure);
    observer.observe(root);
    return () => observer.disconnect();
  }, []);
  const layout = natural && box ? imageLayout(natural, box, zoom, svg) : null;
  const canToggle = !!layout?.canToggle;
  const toggle = () => setZoom((value) => toggleImageZoom(value, canToggle));
  const shown = layout?.zoom ?? "fit";
  return (
    <div ref={rootRef} data-slot="aui_files_image" data-zoom={shown}
      data-scale={layout?.scale != null ? String(layout.scale) : undefined}
      className="flex h-full min-h-0 min-w-0 flex-col gap-2 p-3">
      <div ref={frameRef} data-slot="aui_files_image_frame"
        className="border-border min-h-0 min-w-0 shrink overflow-auto rounded-md border p-2" style={{ background: CHECKER }}>
        {/* SVG too is shown only through img, so its scripts never run. */}
        <img src={uri} alt={fileBaseName(path)} draggable={false}
          className={cn("mx-auto block max-w-none", canToggle && (shown === "fit" ? "cursor-zoom-in" : "cursor-zoom-out"))}
          // Until the size is known, the CSS limit keeps a first frame inside the panel.
          style={layout ? { width: layout.width, height: layout.height } : { maxWidth: "100%", height: "auto" }}
          onClick={canToggle ? toggle : undefined}
          onLoad={(event) => setNatural({ width: event.currentTarget.naturalWidth, height: event.currentTarget.naturalHeight })} />
      </div>
      <div ref={metaRef} className="text-muted-foreground flex shrink-0 flex-wrap items-center gap-3 text-xs tabular-nums">
        {natural && <span data-slot="aui_files_image_size">{imageSizeLabel(natural, layout, svg)}</span>}
        <span>{fileExtension(path).toUpperCase() || "Image"}</span>
        {bytes != null && <span>{formatBytes(bytes)}</span>}
        {canToggle && (
          <button type="button" data-slot="aui_files_image_zoom" data-zoom={shown} onClick={toggle}
            title={shown === "fit" ? "Show at original size" : "Fit to the panel"}
            className="border-border hover:border-[var(--aui-link-color)] ms-auto rounded-md border px-1.5 py-px text-xs">
            {shown === "fit" ? "100%" : "Fit"}
          </button>
        )}
      </div>
    </div>
  );
};

const CSV_ERROR_TEXT: Record<string, string> = {
  changed: "The file changed on disk; open it again to see current rows.",
  too_long: "A row is longer than 1 MB, so the rest is not shown.",
};

/** Debounced copy of `value` (the filter input). */
function useDebounced<T>(value: T, ms: number): T {
  const [out, setOut] = useState(value);
  useEffect(() => {
    if (Object.is(value, out)) return undefined;
    const timer = setTimeout(() => setOut(value), ms);
    return () => clearTimeout(timer);
  }, [value, out, ms]);
  return out;
}

// 0.5.8.9032: windowed grid (only rows in view are in the DOM), fixed header, a
// filter over the loaded rows, and the next 100 rows asked for near the bottom.
export const CsvGrid: FC<{ path: string; table: FilePreviewTable; bytes?: number; loadPage?: LoadCsvPage }> = ({ path, table, bytes, loadPage }) => {
  const loadRef = useRef(loadPage);
  loadRef.current = loadPage;
  const [, setTick] = useState(0);
  const pager = useMemo(() => createCsvPager(
    table,
    (cursor) => loadRef.current ? loadRef.current(path, cursor) : Promise.resolve({ ok: false, error: "unavailable" }),
    () => setTick((n) => n + 1),
    { bytes },
  ), [table, path, bytes]);
  useEffect(() => () => pager.dispose(), [pager]);
  const state: CsvPagerState = pager.state;
  const scrollRef = useRef<HTMLDivElement>(null);
  const [scrollTop, setScrollTop] = useState(0);
  const [viewport, setViewport] = useState(0);
  const [query, setQuery] = useState("");
  const [column, setColumn] = useState<number | null>(null);
  const debounced = useDebounced(query, CSV_FILTER_DEBOUNCE_MS);
  const matches = useMemo(() => filterCsvRows(state.rows, debounced, column), [state.rows, debounced, column]);
  const count = matches ? matches.length : state.rows.length;
  // While a filter is on, a short match list sits "near the bottom" at every scroll
  // (the scroll reset included), so pages are loaded only with the footer button.
  const filteringRef = useRef(false);
  filteringRef.current = matches !== null;
  useLayoutEffect(() => {
    const el = scrollRef.current;
    if (!el) return undefined;
    setViewport(el.clientHeight);
    if (typeof ResizeObserver === "undefined") return undefined;
    const observer = new ResizeObserver(() => setViewport(el.clientHeight));
    observer.observe(el);
    return () => observer.disconnect();
  }, []);
  useEffect(() => {
    // A new filter starts at the top.
    if (scrollRef.current) scrollRef.current.scrollTop = 0;
    setScrollTop(0);
  }, [debounced, column]);
  const frame = useRef(0);
  useEffect(() => () => cancelAnimationFrame(frame.current), []);
  const onScroll = useCallback(() => {
    const el = scrollRef.current;
    if (!el) return;
    if (!filteringRef.current && csvNearBottom(el.scrollTop, el.clientHeight, el.scrollHeight) && pager.canLoad()) void pager.loadMore();
    cancelAnimationFrame(frame.current);
    frame.current = requestAnimationFrame(() => setScrollTop(el.scrollTop));
  }, [pager]);
  const { start, end } = csvWindow(scrollTop, viewport, count);
  // Column widths from the header and the first page, so they do not jump while scrolling.
  const widths = useMemo(() => {
    const out: number[] = [];
    for (let c = 0; c < state.width; c++) {
      let w = (table.columns[c] ?? "").length;
      for (let r = 0; r < Math.min(table.rows.length, 100); r++) w = Math.max(w, (table.rows[r][c] ?? "").length);
      out.push(Math.min(40, Math.max(4, w)) + 2);
    }
    return out;
  }, [table, state.width]);
  const numberWidth = String(state.rows.length).length + 2;
  const columns = useMemo(() => Array.from({ length: state.width }, (_, c) => table.columns[c] ?? ""), [table.columns, state.width]);
  const body: ReactNode[] = [];
  for (let i = start; i < end; i++) {
    const index = matches ? matches[i] : i;
    const row = state.rows[index];
    body.push(
      <tr key={index} data-row={index + 1} style={{ height: CSV_ROW_HEIGHT }} className={index % 2 ? "bg-muted/30" : undefined}>
        <td className="text-muted-foreground/70 px-2 text-end tabular-nums">{index + 1}</td>
        {columns.map((_, c) => {
          const cell = row[c] ?? "";
          return <td key={c} title={cell.length > 40 ? cell : undefined}
            className="border-border overflow-hidden border-s px-2 text-ellipsis whitespace-nowrap">{cell}</td>;
        })}
      </tr>,
    );
  }
  const canLoad = pager.canLoad();
  return (
    <div data-slot="aui_files_csv" className="absolute inset-0 flex flex-col text-[12.5px]">
      <div className="text-muted-foreground flex flex-wrap gap-3 px-3 pt-1.5 text-xs tabular-nums">
        <b data-slot="aui_files_csv_rows" className="text-foreground font-semibold">{csvRowsLabel(state, table.totalRows)}</b>
        <span>{columns.length} {columns.length === 1 ? "column" : "columns"}</span>
        {bytes != null && <span>{formatBytes(bytes)}</span>}
      </div>
      <div className="flex items-center gap-2 px-3 py-1.5">
        <input type="search" data-slot="aui_files_csv_filter" aria-label="Filter loaded rows" placeholder="Filter loaded rows"
          value={query} onChange={(event) => setQuery(event.target.value)}
          className="border-border bg-background min-w-0 flex-1 rounded-md border px-2 py-0.5 text-xs" />
        <select data-slot="aui_files_csv_column" aria-label="Filter column" value={column === null ? "" : String(column)}
          onChange={(event) => setColumn(event.target.value === "" ? null : Number(event.target.value))}
          className="border-border bg-background max-w-[40%] rounded-md border px-1 py-0.5 text-xs">
          <option value="">All columns</option>
          {columns.map((name, c) => <option key={c} value={c}>{name || `Column ${c + 1}`}</option>)}
        </select>
      </div>
      {matches && (
        <p data-slot="aui_files_csv_filtering" className="text-muted-foreground px-3 pb-1 text-xs tabular-nums">
          Filtering {state.rows.length.toLocaleString("en-US")} loaded rows: {matches.length.toLocaleString("en-US")} {matches.length === 1 ? "match" : "matches"}.
          {state.done ? "" : " Rows not loaded yet are not searched."}
        </p>
      )}
      <div ref={scrollRef} data-slot="aui_files_csv_scroll" onScroll={onScroll} className="min-h-0 flex-1 overflow-auto">
        <table className="border-separate border-spacing-0 font-mono text-xs" style={{ tableLayout: "fixed", width: `${numberWidth + widths.reduce((a, b) => a + b, 0)}ch`, minWidth: "100%" }}>
          <colgroup>
            <col style={{ width: `${numberWidth}ch` }} />
            {widths.map((w, c) => <col key={c} style={{ width: `${w}ch` }} />)}
          </colgroup>
          <thead className="bg-muted sticky top-0 z-10">
            <tr>
              <th className="border-border text-muted-foreground border-b px-2 py-1 text-end font-normal">#</th>
              {columns.map((name, i) => (
                <th key={i} title={name} className="border-border overflow-hidden border-b border-s px-2 py-1 text-start font-semibold text-ellipsis whitespace-nowrap">{name}</th>
              ))}
            </tr>
          </thead>
          <tbody>
            {start > 0 && <tr aria-hidden="true" data-slot="aui_files_csv_spacer" style={{ height: start * CSV_ROW_HEIGHT }} />}
            {body}
            {end < count && <tr aria-hidden="true" data-slot="aui_files_csv_spacer" style={{ height: (count - end) * CSV_ROW_HEIGHT }} />}
          </tbody>
        </table>
        <div data-slot="aui_files_csv_footer" className="text-muted-foreground flex flex-wrap items-center gap-2 px-3 py-1.5 text-xs">
          {state.loading && <><LoaderCircleIcon className="size-3 animate-spin" aria-hidden="true" />Loading rows…</>}
          {!state.loading && canLoad && (
            <button type="button" data-slot="aui_files_csv_more" onClick={() => void pager.loadMore()} className="aui-web-link-color hover:underline">
              Load next 100 rows
            </button>
          )}
          {state.capped && (
            <span data-slot="aui_files_csv_capped" className="inline-flex flex-wrap items-center gap-1">
              Showing the first {CSV_MAX_ROWS.toLocaleString("en-US")} rows.
              <OpenInRStudio path={path} label="Open in RStudio for the full file" />
            </span>
          )}
          {state.error && (
            <span role="alert" data-slot="aui_files_csv_error" className="text-destructive inline-flex flex-wrap items-center gap-1">
              {CSV_ERROR_TEXT[state.error] ?? `Could not load more rows (${state.error}).`}
              {CSV_ERROR_TEXT[state.error] ? <OpenInRStudio path={path} />
                : <button type="button" onClick={() => { pager.retry(); void pager.loadMore(); }} className="aui-web-link-color hover:underline">Retry</button>}
            </span>
          )}
        </div>
      </div>
    </div>
  );
};
CsvGrid.displayName = "CsvGrid";

type OkResult = Extract<FilePreviewResult, { ok: true }>;

export const SourceView: FC<{ current: FilePreviewCurrent; result: OkResult }> = ({ current, result }) => {
  const all = useMemo(() => (result.content ?? "").replace(/\n$/, "").split("\n"), [result.content]);
  const lines = useMemo(() => (all.length > SOURCE_MAX_LINES ? all.slice(0, SOURCE_MAX_LINES) : all), [all]);
  const changed = useMemo(() => current.change
    ? changedLineNumbers(result.content ?? "", current.change.writtenLines) : new Set<number>(),
  [current.change, result.content]);
  const total = result.totalLines;
  return (
    <>
      {result.large && (
        <div data-slot="aui_files_large" className="bg-amber-50 border-border mx-3 mb-1.5 flex flex-wrap items-center gap-2 rounded-md border px-3 py-2 text-xs">
          <span>
            <b className="font-semibold">{result.bytes != null ? `File is ${formatBytes(result.bytes)}; showing source preview` : "Large file; showing source preview"}</b>{" "}
            (first {lines.length.toLocaleString("en-US")}{total ? ` of ${total.toLocaleString("en-US")}` : ""} lines)
          </span>
          <OpenInRStudio path={current.path} line={current.line} className="ms-auto" />
        </div>
      )}
      <CodeLines path={current.path} lines={lines} changed={changed} line={current.line} />
      {!result.large && (result.truncated || all.length > lines.length) && (
        <p className="text-muted-foreground border-border mx-3 mt-2 border-t pt-2 text-xs">
          Large file: showing the first {lines.length} lines{total ? ` of ${total}` : ""}. Open it in RStudio for the rest.
        </p>
      )}
    </>
  );
};
