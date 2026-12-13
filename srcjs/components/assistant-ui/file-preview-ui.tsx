"use client";

// 0.5.8.9003 (LOCAL-016): preview a file in the inspector's Files tab.
// Clicking a file NAME still opens it in RStudio (unchanged); the eye button on a
// tool card and "Preview ↗" on the end-of-turn card open this tab instead.
import {
  createContext, memo, useCallback, useContext, useEffect, useMemo, useRef, useState, type FC,
} from "react";
import { EyeIcon, ExternalLinkIcon, LoaderCircleIcon } from "lucide-react";
import { PrismLight } from "react-syntax-highlighter";
import { oneLight } from "react-syntax-highlighter/dist/esm/styles/prism";
import "./syntax-highlighter"; // registers the Prism languages
import { cn } from "@/lib/utils";
import { useShinyConfig } from "@/shiny-config-context";
import { useResolvedFileReference } from "@/file-reference";
import { useOpeningFile } from "@/hooks/use-opening-file";
import {
  changedLineNumbers, fileBaseName, fileDirName, fileTile, isHtmlPath, previewLanguage,
  type FileChange, type FilePreviewResult, type FilePreviewScope,
} from "@/file-preview";

export type FilePreviewView = "full" | "diff" | "render";
export type FilePreviewOpenOptions = { view?: FilePreviewView; change?: FileChange; line?: number };
export type FilePreviewApi = { enabled: boolean; project?: string; open: (path: string, options?: FilePreviewOpenOptions) => void };
export const FilePreviewContext = createContext<FilePreviewApi | null>(null);
export const useFilePreview = () => useContext(FilePreviewContext);

export type FilePreviewCurrent = {
  path: string;
  view: FilePreviewView;
  change?: FileChange;
  line?: number;
  result?: FilePreviewResult | "loading";
};
export type FilePreviewState = { current: FilePreviewCurrent | null; recent: string[] };
type PreviewClientLike = { request: (scope: FilePreviewScope, path: string) => Promise<FilePreviewResult> };

const RECENT_MAX = 4;

/** Per-widget preview state; replies for a file that is no longer shown are dropped. */
export function useFilePreviewStore(client: PreviewClientLike | undefined, scope: FilePreviewScope | undefined) {
  const [state, setState] = useState<FilePreviewState>({ current: null, recent: [] });
  const sequence = useRef(0);
  const changes = useRef(new Map<string, FileChange>());
  const scopeRef = useRef(scope);
  scopeRef.current = scope;
  const open = useCallback((path: string, options: FilePreviewOpenOptions = {}) => {
    if (options.change) changes.current.set(path, options.change);
    const change = options.change ?? changes.current.get(path);
    const view: FilePreviewView = options.view === "diff" && !change ? "full" : options.view ?? "full";
    const ticket = ++sequence.current;
    setState((previous) => ({
      current: { path, view, change, line: options.line, result: "loading" },
      recent: [path, ...previous.recent.filter((item) => item !== path)].slice(0, RECENT_MAX),
    }));
    const target = scopeRef.current;
    if (!client || !target) {
      setState((previous) => previous.current?.path === path
        ? { ...previous, current: { ...previous.current, result: { ok: false, path, error: "unavailable" } } }
        : previous);
      return;
    }
    void client.request(target, path).then((result) => {
      if (ticket !== sequence.current) return;
      setState((previous) => previous.current?.path === path
        ? { ...previous, current: { ...previous.current, result } }
        : previous);
    });
  }, [client]);
  const setView = useCallback((view: FilePreviewView) => {
    setState((previous) => previous.current ? { ...previous, current: { ...previous.current, view } } : previous);
  }, []);
  const reset = useCallback(() => {
    sequence.current++;
    changes.current.clear();
    setState({ current: null, recent: [] });
  }, []);
  return { state, open, setView, reset };
}

// ── small parts ─────────────────────────────────────────────────────────────
export const FileTypeTile: FC<{ path: string; tone?: "edit" | "read" | "other"; className?: string }> = ({ path, tone = "other", className }) => {
  const tile = fileTile(path, tone);
  return (
    <span aria-hidden="true" data-slot="aui_file_tile" data-tone={tone}
      className={cn("aui-tool-tile inline-flex size-6 shrink-0 items-center justify-center rounded-md font-mono text-[9.5px] font-semibold", className)}>
      {tile.label}
    </span>
  );
};

const OpenInRStudio: FC<{ path: string; line?: number; label?: string; className?: string }> = ({ path, line, label, className }) => {
  const { onOpenFile } = useShinyConfig();
  const { opening, failed, open } = useOpeningFile(onOpenFile);
  if (!onOpenFile) return null;
  return (
    <button type="button" data-slot="aui_file_open_rstudio" aria-label={`Open ${path} in RStudio`}
      onClick={() => open(path, line)}
      className={cn("text-[12.5px] font-medium aui-web-link-color hover:underline inline-flex items-center gap-1", failed && "text-destructive", className)}>
      {opening ? <LoaderCircleIcon className="size-3 animate-spin" aria-hidden="true" /> : null}
      {label ?? "Open in RStudio"} <ExternalLinkIcon className="size-3" aria-hidden="true" />
    </button>
  );
};

/** Eye button beside a tool card's file path; only for file references the backend confirmed. */
export const PreviewFileButton: FC<{ path: string; change?: FileChange }> = ({ path, change }) => {
  const api = useFilePreview();
  const { onOpenFile, fileReferences } = useShinyConfig();
  const confirmed = useResolvedFileReference(api?.enabled && onOpenFile ? fileReferences : undefined, path);
  if (!api?.enabled || !confirmed || !api.project) return null;
  return (
    <button type="button" data-slot="aui_file_preview_button" aria-label={`Preview ${path}`} title={`Preview ${path}`}
      onClick={() => api.open(path, { view: "full", change })}
      className="border-border bg-background text-muted-foreground hover:text-foreground hover:border-[var(--aui-link-color)] inline-flex h-[22px] w-6 shrink-0 items-center justify-center rounded-md border transition-colors">
      <EyeIcon className="size-3.5" aria-hidden="true" />
    </button>
  );
};

// ── end-of-turn card ────────────────────────────────────────────────────────
const VISIBLE_FILES = 5;

export const TurnFilesCard: FC<{ changes: FileChange[] | null | undefined }> = ({ changes }) => {
  const api = useFilePreview();
  const { onOpenFile } = useShinyConfig();
  const { open: openFile } = useOpeningFile(onOpenFile);
  const [expanded, setExpanded] = useState(false);
  if (!api?.enabled || !changes?.length) return null;
  const shown = expanded ? changes : changes.slice(0, VISIBLE_FILES);
  const hidden = changes.length - shown.length;
  return (
    <section data-slot="aui_turn_files" aria-label="Files changed in this turn" className="my-3">
      <h4 className="text-muted-foreground mb-1.5 text-[12.5px] font-semibold">Files changed in this turn</h4>
      <div className="border-border bg-background overflow-hidden rounded-xl border">
        {shown.map((change) => {
          const dir = fileDirName(change.path);
          return (
            <div key={change.path} data-slot="aui_turn_file" data-path={change.path}
              className="border-border grid grid-cols-[30px_minmax(0,1fr)_auto_auto] items-center gap-2.5 px-3 py-2.5 [&+&]:border-t">
              <FileTypeTile path={change.path} tone="edit" />
              <span className="min-w-0">
                {onOpenFile ? (
                  <button type="button" aria-label={`Open ${change.path} in RStudio`} data-open-file={change.path}
                    onClick={() => openFile(change.path)}
                    className="text-foreground hover:text-[var(--aui-link-color)] block max-w-full truncate text-start font-mono text-[13px] font-semibold hover:underline">
                    {fileBaseName(change.path)}
                  </button>
                ) : <span className="block truncate font-mono text-[13px] font-semibold">{fileBaseName(change.path)}</span>}
                {dir && <span className="text-muted-foreground block truncate font-mono text-xs">{dir}</span>}
              </span>
              <span className="text-xs whitespace-nowrap">
                {change.created ? <>new <span className="text-green-700">+{change.added}</span></>
                  : <><span className="text-green-700">+{change.added}</span> <span className="text-red-700">−{change.removed}</span></>}
              </span>
              <button type="button" data-slot="aui_turn_file_preview" aria-label={`Preview changes in ${change.path}`}
                onClick={() => api.open(change.path, { view: "diff", change })}
                className="aui-open-panel-chip rounded-full px-3 py-0.5 text-[12.5px] font-semibold whitespace-nowrap">
                Preview ↗
              </button>
            </div>
          );
        })}
        {hidden > 0 && (
          <button type="button" onClick={() => setExpanded(true)}
            className="text-muted-foreground hover:bg-muted/60 border-border w-full border-t px-3 py-2 text-start text-xs">
            {hidden} more {hidden === 1 ? "file" : "files"}
          </button>
        )}
      </div>
    </section>
  );
};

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

const HIGHLIGHT_MAX_LINES = 1500;

const CodeLines: FC<{ path: string; content: string; changed: Set<number>; line?: number }> = memo(({ path, content, changed, line }) => {
  const rootRef = useRef<HTMLDivElement>(null);
  const lines = useMemo(() => content.replace(/\n$/, "").split("\n"), [content]);
  useEffect(() => {
    if (!line) return;
    rootRef.current?.querySelector(`[data-line="${line}"]`)?.scrollIntoView({ block: "center" });
  }, [line, content]);
  const rowClass = (n: number) => cn("grid grid-cols-[38px_minmax(0,1fr)] pe-2.5",
    changed.has(n) && "bg-blue-50 shadow-[inset_3px_0_0_var(--aui-link-color)]",
    line === n && "bg-amber-50");
  const gutter = "text-muted-foreground/70 select-none pe-2 text-end";
  const highlightedRowClass = (n: number) => cn("relative block ps-[38px] pe-2.5 whitespace-pre-wrap break-all",
    changed.has(n) && "bg-blue-50 shadow-[inset_3px_0_0_var(--aui-link-color)]",
    line === n && "bg-amber-50");
  if (lines.length > HIGHLIGHT_MAX_LINES) {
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

const DiffLines: FC<{ change: FileChange }> = ({ change }) => (
  <div className="font-mono text-[12.5px] leading-[1.6]">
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

export const FilesTab: FC<{
  state: FilePreviewState;
  setView: (view: FilePreviewView) => void;
  openRecent: (path: string) => void;
}> = ({ state, setView, openRecent }) => {
  const current = state.current;
  if (!current) {
    return <p className="text-muted-foreground p-3 text-sm">Click the eye icon on a tool card, or "Preview ↗" under a reply, to view a file here.</p>;
  }
  const result = current.result;
  const ok = result && result !== "loading" && result.ok ? result : null;
  const html = isHtmlPath(current.path) && ok?.kind === "text";
  const views: Array<[FilePreviewView, string]> = [["full", "Full file"]];
  if (current.change) views.push(["diff", "Changes"]);
  if (html) views.push(["render", "Rendered"]);
  const view = views.some(([v]) => v === current.view) ? current.view : "full";
  const changed = ok?.kind === "text" && current.change
    ? changedLineNumbers(ok.content ?? "", current.change.writtenLines) : new Set<number>();
  return (
    <div data-slot="aui_files_tab" className="flex h-full min-h-0 flex-col">
      <div className="border-border grid gap-1.5 border-b px-3 py-2.5">
        <div className="flex items-center gap-2">
          <FileTypeTile path={current.path} tone={current.change ? "edit" : "read"} />
          <b className="truncate font-mono text-[13.5px]">{fileBaseName(current.path)}</b>
        </div>
        <div className="text-muted-foreground truncate font-mono text-xs" title={ok?.resolvedPath ?? current.path}>
          {ok?.resolvedPath ?? current.path}
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <div role="group" aria-label="View" className="border-border inline-flex overflow-hidden rounded-lg border">
            {views.map(([v, label]) => (
              <button key={v} type="button" aria-pressed={view === v} onClick={() => setView(v)}
                className={cn("px-2.5 py-0.5 text-[12.5px]", view === v ? "bg-[var(--aui-tile-read-bg)] text-[var(--aui-tile-read-fg)] font-semibold" : "text-muted-foreground")}>
                {label}
              </button>
            ))}
          </div>
          <OpenInRStudio path={current.path} line={current.line} label="Open in RStudio" className="ms-auto" />
        </div>
      </div>
      <div data-slot="aui_files_body" className="min-h-0 flex-1 overflow-auto py-1.5">
        {result === "loading" || result === undefined ? (
          <p className="text-muted-foreground flex items-center gap-2 p-3 text-sm"><LoaderCircleIcon className="size-4 animate-spin" aria-hidden="true" />Reading…</p>
        ) : !result.ok ? (
          <p role="alert" className="text-destructive p-3 text-sm">{ERROR_TEXT[result.error] ?? `Could not read the file: ${result.detail ?? result.error}`}</p>
        ) : view === "diff" && current.change ? (
          <DiffLines change={current.change} />
        ) : view === "render" && html ? (
          <iframe title={`${fileBaseName(current.path)} preview`} sandbox="" srcDoc={result.content ?? ""}
            className="h-full min-h-[360px] w-full border-0 bg-white" />
        ) : result.kind === "image" && result.dataUri ? (
          <img src={result.dataUri} alt={fileBaseName(current.path)} className="mx-auto max-w-full p-2" />
        ) : result.kind === "text" ? (
          <>
            <CodeLines path={current.path} content={result.content ?? ""} changed={changed} line={current.line} />
            {result.truncated && (
              <p className="text-muted-foreground border-border mx-3 mt-2 border-t pt-2 text-xs">
                Large file: showing the first {result.lines} lines{result.totalLines ? ` of ${result.totalLines}` : ""}. Open it in RStudio for the rest.
              </p>
            )}
          </>
        ) : (
          <div className="text-muted-foreground grid gap-2 p-3 text-sm">
            <p>{result.kind === "too_large" ? "This file is too large to preview." : "This is a binary file and cannot be previewed."}</p>
            <OpenInRStudio path={current.path} />
          </div>
        )}
      </div>
      {state.recent.length > 0 && (
        <div className="border-border text-muted-foreground flex flex-wrap items-center gap-2 border-t px-3 py-2 text-[12.5px]">
          Recent:
          {state.recent.map((path) => (
            <button key={path} type="button" data-slot="aui_file_recent" onClick={() => openRecent(path)} title={path}
              aria-current={path === current.path ? "true" : undefined}
              className={cn("bg-muted/40 border-border rounded-full border px-2 font-mono text-xs", path === current.path && "border-[var(--aui-link-color)] text-foreground")}>
              {fileBaseName(path)}
            </button>
          ))}
        </div>
      )}
    </div>
  );
};
