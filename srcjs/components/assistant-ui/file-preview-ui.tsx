"use client";

// 0.5.8.9003 (LOCAL-016): preview a file in the inspector's Files tab.
// Clicking a file NAME still opens it in RStudio (unchanged); the eye button on a
// tool card and "Preview ↗" on the end-of-turn card open this tab instead.
import {
  useEffect, useLayoutEffect, useRef, useState, type FC, type ReactNode,
} from "react";
import { LoaderCircleIcon, Maximize2Icon, XIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import {
  fileBaseName, previewViews, resolvePreviewView, type FilePreviewView,
} from "@/file-preview";
import { DocumentPreview, type LoadDocument } from "./document-preview-ui";
import { DatasetPreview } from "./dataset-preview-ui";
import { BinaryFileView, EncodingLine } from "./binary-file-view";
import { HtmlPreview } from "./html-preview-ui";
import type { PdfjsConfig } from "@/document-preview";
import type { FilePreviewState, FilesTabNav, LoadCsvPage, LoadDataset } from "./file-preview-store";
import { CsvGrid, DiffLines, HtmlFrame, ImageView, MarkdownView, SourceView } from "./file-viewers";
import { PathLine } from "./path-line";
import { BackButton, DirListView } from "./dir-list-view";

export type { FilePreviewView } from "@/file-preview";
export {
  FilePreviewContext, FileTypeTile, PreviewFileButton, useFilePreview, usePreviewableFile,
  type FilePreviewApi, type FilePreviewOpenOptions,
} from "./file-ui-common";
import { DownloadFileButton, FileTypeTile, OpenInRStudio, iconButton } from "./file-ui-common";

// 0.5.9.9018: moved to their own modules; re-exported so importers do not change.
export {
  useFilePreviewStore,
  type FilePreviewCurrent, type FilePreviewState, type FilesTabNav, type LoadCsvPage,
} from "./file-preview-store";
export { TurnFilesCard, TurnRefsContext, useTurnFiles, type TurnRefs } from "./turn-files-card";
export { InlineDirRef, InlineFileRef } from "./inline-file-ref";

// ── Files tab ───────────────────────────────────────────────────────────────
const ERROR_TEXT: Record<string, string> = {
  outside_project: "This file is outside the project and cannot be previewed.",
  sensitive: "This file may hold credentials, so it is not previewed. Open it in RStudio instead.",
  not_found: "File not found. It may have been moved or deleted.",
  not_readable: "No permission to read this file.",
  no_project: "This conversation has no project folder, so files cannot be previewed.",
  invalid_path: "Invalid file path.",
  timeout: "Reading the file timed out. Try again.",
  unavailable: "Preview unavailable.",
};

const VIEW_LABEL: Record<FilePreviewView, string> = {
  rendered: "Rendered", source: "Source", changes: "Changes", pdf: "PDF", pages: "Pages", html: "HTML",
};

export const FilesTab: FC<{
  state: FilePreviewState;
  setView: (view: FilePreviewView) => void;
  openRecent: (path: string) => void;
  /** False when the drawer already fills the addin (narrow): no expand button. */
  canExpand?: boolean;
  /** 0.5.8.9032: later rows of a CSV/TSV grid. */
  loadCsvPage?: LoadCsvPage;
  /** 0.5.9.9014: converted document views, and where PDF.js is served (R config). */
  loadDocument?: LoadDocument;
  pdfjs?: PdfjsConfig;
  /** 0.5.9.9021: the first rows of a SAS dataset. */
  loadDataset?: LoadDataset;
  /** 0.5.8.9050: a file / folder clicked in a folder listing. */
  openFile?: (path: string) => void;
  openDir?: (path: string) => void;
  /** 0.5.8.9057: Back / Refresh, and where the listing reports its scroll and sort. */
  nav?: FilesTabNav;
}> = ({ state, setView, openRecent, canExpand = false, loadCsvPage, loadDocument, loadDataset, pdfjs, openFile, openDir, nav }) => {
  const rootRef = useRef<HTMLDivElement>(null);
  const expandRef = useRef<HTMLButtonElement>(null);
  const closeRef = useRef<HTMLButtonElement>(null);
  const [expanded, setExpanded] = useState(false);
  const wasExpanded = useRef(false);
  useEffect(() => { if (!canExpand) setExpanded(false); }, [canExpand]);
  // The panel stays where it is in the DOM (an iframe moved in the DOM reloads); the
  // drawer gives up its positioning so `absolute inset-0` covers the addin root.
  useLayoutEffect(() => {
    const drawer = rootRef.current?.closest("[data-slot=aui_inspector]");
    if (!drawer) return undefined;
    if (expanded) drawer.setAttribute("data-files-expanded", "true");
    else drawer.removeAttribute("data-files-expanded");
    return () => drawer.removeAttribute("data-files-expanded");
  }, [expanded]);
  useEffect(() => {
    if (expanded) closeRef.current?.focus();
    else if (wasExpanded.current) expandRef.current?.focus();
    wasExpanded.current = expanded;
  }, [expanded]);
  useEffect(() => {
    if (!expanded) return undefined;
    // Capture phase on window: runs before the drawer's own Esc (which closes the drawer).
    const onKey = (event: KeyboardEvent) => {
      if (event.key !== "Escape") return;
      // 0.5.8.9055: Esc closes an open file menu first.
      if (document.querySelector("[data-slot=aui_file_menu]")) return;
      event.preventDefault();
      event.stopPropagation();
      setExpanded(false);
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, [expanded]);
  // 0.5.8.9057: a folder opened while the tab is closed starts with the default sort (as
  // before, when the sort lived only in the mounted listing); Back still restores its own.
  useEffect(() => () => nav?.noteClosed(), [nav]);
  const current = state.current;
  const canBack = !!nav && (state.history?.length ?? 0) > 0;
  // 0.5.8.9057: Alt+Left anywhere in the drawer goes back (not while typing in a field).
  const isDirView = current?.dir !== undefined;
  const hasCurrent = !!current;
  useEffect(() => {
    const drawer = rootRef.current?.closest("[data-slot=aui_inspector]");
    if (!drawer || !nav || !canBack) return undefined;
    const onKey = (event: Event) => {
      const key = event as KeyboardEvent;
      if (key.key !== "ArrowLeft" || !key.altKey || key.ctrlKey || key.metaKey || key.shiftKey) return;
      const target = key.target as HTMLElement | null;
      if (target && (target.closest("input, textarea, select") || target.isContentEditable)) return;
      key.preventDefault();
      nav.back();
    };
    drawer.addEventListener("keydown", onKey);
    return () => drawer.removeEventListener("keydown", onKey);
  }, [nav, canBack, isDirView, hasCurrent]);
  if (!current) {
    return <p className="text-muted-foreground p-3 text-sm">Click the eye icon on a tool card, or "Preview ↗" under a reply, to view a file here.</p>;
  }
  if (current.dir !== undefined) {
    return <DirListView key={current.visit} rootRef={rootRef} path={current.path} dir={current.dir} recent={state.recent}
      openRecent={openRecent} openFile={openFile} openDir={openDir}
      initialSort={current.sort} initialScrollTop={current.scrollTop} nav={nav} canBack={canBack} home={state.home} />;
  }
  const result = current.result;
  const ok = result && result !== "loading" && result.ok ? result : null;
  const views = previewViews(result, !!current.change);
  const view = resolvePreviewView(current.view, views);
  const htmlContent = ok?.kind === "text" && ok.render === "html" && !ok.large ? ok.content ?? "" : null;
  const docView = ok?.kind === "document" && ok.document && (view === "pdf" || view === "pages" || view === "html") ? view : null;
  let content: ReactNode = null;
  if (result === "loading" || result === undefined) {
    content = <p className="text-muted-foreground flex items-center gap-2 p-3 text-sm"><LoaderCircleIcon className="size-4 animate-spin" aria-hidden="true" />Reading…</p>;
  } else if (!result.ok) {
    content = <p role="alert" className="text-destructive p-3 text-sm">{ERROR_TEXT[result.error] ?? `Could not read the file: ${result.detail ?? result.error}`}</p>;
  } else if (view === "changes" && current.change) {
    content = <DiffLines change={current.change} />;
  } else if (view === "rendered" && result.kind === "image" && result.dataUri) {
    content = <ImageView key={current.path} path={current.path} uri={result.dataUri} bytes={result.bytes} />;
  } else if (view === "rendered" && result.kind === "text" && result.render === "markdown") {
    content = <><EncodingLine encoding={result.encoding} /><MarkdownView content={result.content ?? ""} /></>;
  } else if (view === "rendered" && result.kind === "text" && result.render === "csv" && result.table) {
    content = <CsvGrid key={result.resolvedPath} path={current.path} table={result.table} bytes={result.bytes} loadPage={loadCsvPage} />;
  } else if (view === "rendered" && result.kind === "dataset" && result.dataset) {
    content = <DatasetPreview key={result.dataset.id} path={current.path} dataset={result.dataset} load={loadDataset} />;
  } else if (view === "rendered" && htmlContent !== null) {
    content = null;
  } else if (docView && result.document) {
    content = <DocumentPreview key={result.document.id} path={current.path} document={result.document} view={docView}
      load={loadDocument} pdfjs={pdfjs} setView={setView}
      renderHtml={(html) => <HtmlFrame path={current.path} content={html} hidden={false} />} />;
  } else if (result.kind === "text" || (result.kind === "document" && result.content !== undefined)) {
    content = (
      <>
        {result.note && <p data-slot="aui_files_note" className="text-muted-foreground px-3 pb-1.5 text-xs">{result.note}</p>}
        <EncodingLine encoding={result.encoding} />
        <SourceView current={current} result={result} />
      </>
    );
  } else {
    // 0.5.9.9021: binary-file-view.tsx (Open in RStudio, Show in Files pane, R's note).
    content = <BinaryFileView path={current.path} tooLarge={result.kind === "too_large"} note={result.note} />;
  }
  const fullPath = ok?.resolvedPath ?? current.path;
  const showHtml = view === "rendered" && htmlContent !== null;
  const isCsv = view === "rendered" && ok?.kind === "text" && ok.render === "csv" && !!ok.table;
  const isDataset = view === "rendered" && ok?.kind === "dataset" && !!ok.dataset;
  return (
    <div ref={rootRef} data-slot="aui_files_tab" data-expanded={expanded ? "true" : undefined}
      className={cn("bg-background flex min-h-0 flex-col", expanded ? "absolute inset-0 z-50" : "h-full")}>
      {/* flex-col, not `grid`: Bootstrap's unlayered `.grid { gap: 1.5rem }` spread these rows (0.5.8.9056). */}
      <div className="border-border flex flex-col gap-1.5 border-b px-3 py-2.5">
        <div className="flex min-w-0 items-center gap-2">
          <BackButton nav={nav} canBack={canBack} />
          <FileTypeTile path={current.path} tone={current.change ? "edit" : "read"} />
          <b className="min-w-0 truncate font-mono text-[13.5px]" title={fileBaseName(current.path)}>{fileBaseName(current.path)}</b>
          {current.change && <span className="aui-turn-tag shrink-0">edited</span>}
          <span className="ms-auto" />
          {expanded ? (
            <>
              <span className="text-muted-foreground shrink-0 text-xs"><kbd className="font-sans">Esc</kbd> to close</span>
              <button ref={closeRef} type="button" data-slot="aui_files_close" aria-label="Close expanded preview"
                title="Close expanded preview" onClick={() => setExpanded(false)} className={iconButton}>
                <XIcon className="size-4" aria-hidden="true" />
              </button>
            </>
          ) : canExpand ? (
            <button ref={expandRef} type="button" data-slot="aui_files_expand" aria-label="Expand preview"
              title="Expand preview" onClick={() => setExpanded(true)} className={iconButton}>
              <Maximize2Icon className="size-3.5" aria-hidden="true" />
            </button>
          ) : null}
        </div>
        <PathLine path={fullPath} home={state.home} openDir={openDir} />
        <div className="flex flex-nowrap items-center gap-2">
          {views.length > 0 && (
            <div role="group" aria-label="View" className="border-border inline-flex shrink-0 overflow-hidden rounded-lg border">
              {views.map((v) => (
                <button key={v} type="button" data-slot="aui_files_view" data-view={v} aria-pressed={view === v} onClick={() => setView(v)}
                  className={cn("px-2.5 py-0.5 text-[12.5px]", view === v ? "bg-[var(--aui-tile-read-bg)] text-[var(--aui-tile-read-fg)] font-semibold" : "text-muted-foreground")}>
                  {VIEW_LABEL[v]}
                </button>
              ))}
            </div>
          )}
          <span className="ms-auto" />
          {ok?.downloadUrl && <DownloadFileButton url={ok.downloadUrl} path={fullPath} />}
          <OpenInRStudio path={current.path} line={current.line} label="Open in RStudio" className="shrink-0 whitespace-nowrap" />
        </div>
      </div>
      <div data-slot="aui_files_body" className="relative min-h-0 flex-1">
        {/* Kept while Source / Changes of the same file are shown (scroll position stays);
            keyed by path, so another file releases it and resets "Allow scripts". */}
        {/* 0.5.9.9016: served from its folder when R mounted it (html-preview-ui.tsx). */}
        {htmlContent !== null && <HtmlPreview key={fullPath} path={current.path} mount={ok?.html} hidden={!showHtml}
          fallback={<HtmlFrame path={current.path} content={htmlContent} hidden={!showHtml} />} />}
        {/* 0.5.8.9032: the CSV grid scrolls itself (windowed rows, filter above). */}
        {!showHtml && (isCsv || docView || isDataset) && content}
        {!showHtml && !isCsv && !docView && !isDataset && (
          <div data-slot="aui_files_scroll" className="absolute inset-0 overflow-auto py-1.5">{content}</div>
        )}
      </div>
      {state.recent.length > 0 && (
        <div className="border-border text-muted-foreground flex flex-wrap items-center gap-2 border-t px-3 py-2 text-[12.5px]">
          Recent:
          {state.recent.map((path) => (
            <button key={path} type="button" data-slot="aui_file_recent" onClick={() => openRecent(path)} title={path}
              aria-current={path === current.path ? "true" : undefined}
              className={cn("bg-muted/40 border-border rounded-full border px-2 font-mono text-xs", path === current.path && "border-[var(--aui-link-color)] text-foreground")}>
              {fileBaseName(path)}{path.endsWith("/") ? "/" : ""}
            </button>
          ))}
        </div>
      )}
    </div>
  );
};
