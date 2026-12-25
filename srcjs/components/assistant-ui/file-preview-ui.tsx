"use client";

// 0.5.8.9003 (LOCAL-016): preview a file in the inspector's Files tab.
// Clicking a file NAME still opens it in RStudio (unchanged); the eye button on a
// tool card and "Preview ↗" on the end-of-turn card open this tab instead.
import {
  createContext, memo, useCallback, useContext, useEffect, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore,
  type FC, type ReactNode, type RefObject,
} from "react";
import { createPortal } from "react-dom";
import { TextMessagePartProvider } from "@assistant-ui/react";
import {
  ArrowLeftIcon, CheckIcon, ChevronDownIcon, ChevronUpIcon, CopyIcon, DownloadIcon, EyeIcon, ExternalLinkIcon, FolderIcon, FolderOpenIcon, LoaderCircleIcon, LockIcon, LockOpenIcon, Maximize2Icon, RefreshCwIcon, XIcon,
} from "lucide-react";
import { MarkdownText } from "./markdown-text";
import { FrontMatterBlock } from "./front-matter-block";
import { markdownBody } from "@/markdown-front-matter";
import { PrismLight } from "react-syntax-highlighter";
import { oneLight } from "react-syntax-highlighter/dist/esm/styles/prism";
import "./syntax-highlighter"; // registers the Prism languages
import { cn } from "@/lib/utils";
import { useShinyConfig } from "@/shiny-config-context";
import { useResolvedFileReference, type DirReference } from "@/file-reference";
import type { DirReferenceAction } from "@/dir-reference";
import { useOpeningFile } from "@/hooks/use-opening-file";
import { isPreviewImagePath } from "@/helpers";
import {
  changedLineNumbers, entryTile, fileBaseName, fileDirName, fileExtension, fileTile, formatBytes, htmlSandbox, middleEllipsis,
  previewLanguage, previewViews, resolvePreviewView,
  type DirListEntry, type DirListResult, type FileChange, type FileTileTone, type FilePreviewResult, type FilePreviewScope, type FilePreviewTable, type FilePreviewView,
} from "@/file-preview";
import {
  buildTurnRows, changedRowFor, isSensitivePath, layoutTurnFiles, mentionedNotChanged, turnTotals,
  type CommandCheck, type TurnFileRow, type TurnSection, type TurnSummary,
} from "@/turn-files";
import {
  CSV_FILTER_DEBOUNCE_MS, CSV_MAX_ROWS, CSV_ROW_HEIGHT, createCsvPager, csvNearBottom, csvRowsLabel, csvWindow, filterCsvRows,
  type CsvPageResult, type CsvPagerState,
} from "@/csv-preview";
import { stopViewportFollowing } from "@/viewport-bottom";
import { inferHome, popHistory, pushHistory, breadcrumbCrumbs, displayPath, type Crumb } from "@/files-tab-history";
import { DEFAULT_LIST_SORT, formatListDate, fullTime, nextListSort, sortListEntries, type ListSort, type ListSortKey } from "@/file-list";
import { projectRelative } from "@/file-menu";
import { fileMenuRowHandlers, useFileMenu } from "./file-context-menu";
import { DocumentPreview, type ConvertedView, type LoadDocument } from "./document-preview-ui";
import { HtmlPreview } from "./html-preview-ui";
import type { DocumentViewResult, PdfjsConfig } from "@/document-preview";
import { imageLayout, imageSizeLabel, svgSizeFromDataUri, toggleImageZoom, type ImageZoom, type Size } from "@/image-fit";

export type { FilePreviewView } from "@/file-preview";
export type FilePreviewOpenOptions = { view?: FilePreviewView; change?: FileChange; line?: number };
export type FilePreviewApi = {
  enabled: boolean; project?: string; open: (path: string, options?: FilePreviewOpenOptions) => void;
  /** 0.5.8.9050: list one level of a folder in the Files tab (R config dir_list_protocol). */
  openDir?: (path: string) => void;
};
export const FilePreviewContext = createContext<FilePreviewApi | null>(null);
export const useFilePreview = () => useContext(FilePreviewContext);

export type FilePreviewCurrent = {
  path: string;
  /** Requested view; null = the file type's default (0.5.8.9030). */
  view: FilePreviewView | null;
  change?: FileChange;
  line?: number;
  result?: FilePreviewResult | "loading";
  /** 0.5.8.9050: set when the Files tab shows a folder (path ends with "/"). */
  dir?: DirListResult | "loading";
  /** 0.5.8.9057: listing scroll position and sort header, restored on Back. */
  scrollTop?: number;
  sort?: ListSort;
  /** 0.5.8.9057: changes on every navigation (new or Back), so the listing starts afresh. */
  visit?: number;
};
export type FilePreviewState = {
  current: FilePreviewCurrent | null; recent: string[];
  /** 0.5.8.9057: views behind the current one (newest last), in memory only. */
  history?: FilePreviewCurrent[];
  /** 0.5.8.9057: the home folder, learned from a `~/` reply; the breadcrumb writes it `~`. */
  home?: string;
};
/** 0.5.8.9057: Back, Refresh, and what the listing reports so Back can restore it. */
export type FilesTabNav = {
  back: () => void;
  refresh: () => void;
  noteScroll: (top: number) => void;
  noteSort: (sort: ListSort) => void;
  /** The Files tab was closed: the next new folder starts with the default sort. */
  noteClosed: () => void;
};
type PreviewClientLike = {
  request: (scope: FilePreviewScope, path: string) => Promise<FilePreviewResult>;
  requestPage?: (scope: FilePreviewScope, path: string, cursor: number) => Promise<CsvPageResult>;
  requestList?: (scope: FilePreviewScope, path: string) => Promise<DirListResult>;
  requestDocument?: (scope: FilePreviewScope, path: string, documentId: string, view: ConvertedView, page?: number) => Promise<DocumentViewResult>;
};
export type LoadCsvPage = (path: string, cursor: number) => Promise<CsvPageResult>;

const RECENT_MAX = 4;

// History entries past the newest FILES_HISTORY_CACHED drop their reply (re-read on Back).
const stripEntry = (entry: FilePreviewCurrent): FilePreviewCurrent => ({
  ...entry,
  ...(entry.dir !== undefined ? { dir: "loading" as const } : {}),
  ...(entry.result !== undefined ? { result: "loading" as const } : {}),
});
const learnHome = (previous: FilePreviewState, requested: string, reply: { ok: boolean; resolvedPath?: string }) => {
  if (!reply.ok || !reply.resolvedPath) return previous.home;
  return inferHome(requested, reply.resolvedPath) ?? previous.home;
};

/** Per-widget preview state; replies for a file that is no longer shown are dropped. */
export function useFilePreviewStore(client: PreviewClientLike | undefined, scope: FilePreviewScope | undefined) {
  const [state, setState] = useState<FilePreviewState>({ current: null, recent: [] });
  const sequence = useRef(0);
  const changes = useRef(new Map<string, FileChange>());
  const scopeRef = useRef(scope);
  scopeRef.current = scope;
  const stateRef = useRef(state);
  stateRef.current = state;
  // 0.5.8.9057: the shown listing's scroll and sort (written on scroll, read on navigation).
  const live = useRef<{ scrollTop: number; sort: ListSort }>({ scrollTop: 0, sort: DEFAULT_LIST_SORT });
  /** History with the shown view pushed, unless `next` shows the same thing. */
  // `seen` is read before the update is queued: the updater may run after `live` moved on.
  const pushed = (previous: FilePreviewState, nextPath: string, nextDir: boolean, seen: { scrollTop: number; sort: ListSort }) => {
    const shown = previous.current;
    const history = previous.history ?? [];
    if (!shown || (shown.path === nextPath && (shown.dir !== undefined) === nextDir)) return history;
    const entry = shown.dir !== undefined ? { ...shown, scrollTop: seen.scrollTop } : shown;
    return pushHistory(history, entry, { strip: stripEntry });
  };
  const readFile = useCallback((path: string, ticket: number) => {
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
        ? { ...previous, current: { ...previous.current, result }, home: learnHome(previous, path, result) }
        : previous);
    });
  }, [client]);
  const readDir = useCallback((key: string, ticket: number) => {
    const target = scopeRef.current;
    const done = (dir: DirListResult) => {
      if (ticket !== sequence.current) return;
      setState((previous) => previous.current?.path === key
        ? { ...previous, current: { ...previous.current, dir }, home: learnHome(previous, key, dir) }
        : previous);
    };
    if (!client?.requestList || !target) { done({ ok: false, path: key, error: "unavailable" }); return; }
    void client.requestList(target, key).then(done);
  }, [client]);
  const open = useCallback((path: string, options: FilePreviewOpenOptions = {}) => {
    if (options.change) changes.current.set(path, options.change);
    const change = options.change ?? changes.current.get(path);
    // 0.5.8.9030: no view = the type's default once the file arrives; a line opens Source.
    const view: FilePreviewView | null = options.view === "changes" && !change ? null
      : options.view ?? (options.line ? "source" : null);
    const ticket = ++sequence.current;
    const seen = { ...live.current };
    setState((previous) => ({
      ...previous,
      history: pushed(previous, path, false, seen),
      current: { path, view, change, line: options.line, result: "loading", visit: ticket },
      recent: [path, ...previous.recent.filter((item) => item !== path)].slice(0, RECENT_MAX),
    }));
    live.current.scrollTop = 0;
    readFile(path, ticket);
  }, [readFile]);
  const setView = useCallback((view: FilePreviewView) => {
    setState((previous) => previous.current ? { ...previous, current: { ...previous.current, view } } : previous);
  }, []);
  const reset = useCallback(() => {
    sequence.current++;
    changes.current.clear();
    live.current.scrollTop = 0;
    setState((previous) => ({ current: null, recent: [], ...(previous.home ? { home: previous.home } : {}) }));
  }, []);
  // 0.5.8.9032: later CSV/TSV rows, asked for by the grid as the reader scrolls.
  const loadCsvPage = useCallback<LoadCsvPage>((path, cursor) => {
    const target = scopeRef.current;
    if (!client?.requestPage || !target) return Promise.resolve({ ok: false, error: "unavailable" });
    return client.requestPage(target, path, cursor);
  }, [client]);
  // 0.5.9.9014: one converted view of a document (RTF / DOCX / DOC / PDF).
  const loadDocument = useCallback<LoadDocument>((path, documentId, view, page) => {
    const target = scopeRef.current;
    if (!client?.requestDocument || !target) return Promise.resolve({ ok: false, error: "unavailable" });
    return client.requestDocument(target, path, documentId, view, page);
  }, [client]);
  // 0.5.8.9050: one level of a folder; Recent keeps it as "<path>/".
  const listDir = useCallback((path: string, keepScroll: boolean) => {
    const key = path.endsWith("/") ? path : `${path}/`;
    const ticket = ++sequence.current;
    const seen = { ...live.current };
    const scrollTop = keepScroll ? seen.scrollTop : 0;
    setState((previous) => ({
      ...previous,
      history: pushed(previous, key, true, seen),
      current: { path: key, view: null, dir: "loading", sort: seen.sort, scrollTop, visit: ticket },
      recent: [key, ...previous.recent.filter((item) => item !== key)].slice(0, RECENT_MAX),
    }));
    live.current.scrollTop = scrollTop;
    readDir(key, ticket);
  }, [readDir]);
  const openDir = useCallback((path: string) => listDir(path, false), [listDir]);
  // 0.5.8.9057: Back shows the previous view from memory; only an entry whose reply never
  // arrived (or was dropped as old) is read again.
  const nav = useMemo<FilesTabNav>(() => ({
    back: () => {
      const { stack, entry } = popHistory(stateRef.current.history ?? []);
      if (!entry) return;
      const ticket = ++sequence.current;
      const restored: FilePreviewCurrent = { ...entry, visit: ticket };
      live.current = { scrollTop: entry.scrollTop ?? 0, sort: entry.sort ?? live.current.sort };
      const next = { ...stateRef.current, current: restored, history: stack };
      stateRef.current = next;
      setState((previous) => ({ ...previous, current: restored, history: stack }));
      if (entry.dir === "loading") readDir(entry.path, ticket);
      else if (entry.dir === undefined && (entry.result === "loading" || entry.result === undefined)) readFile(entry.path, ticket);
    },
    refresh: () => {
      const shown = stateRef.current.current;
      if (shown?.dir !== undefined) listDir(shown.path, true);
    },
    noteScroll: (top: number) => { live.current.scrollTop = top; },
    noteSort: (sort: ListSort) => {
      live.current.sort = sort;
      setState((previous) => {
        const shown = previous.current;
        if (!shown || shown.dir === undefined) return previous;
        if (shown.sort && shown.sort.key === sort.key && shown.sort.desc === sort.desc) return previous;
        return { ...previous, current: { ...shown, sort } };
      });
    },
    noteClosed: () => { live.current.sort = DEFAULT_LIST_SORT; },
  }), [listDir, readDir, readFile]);
  // 0.5.8.9055: "Download" in the file menu. The link comes with a preview reply (R adds
  // `downloadUrl` when downloads are on); the shown file's link is reused, any other
  // file is asked for once, on click.
  const download = useCallback(async (path: string): Promise<boolean> => {
    const shown = stateRef.current.current;
    let url = shown && shown.path === path && shown.result && shown.result !== "loading" && shown.result.ok
      ? shown.result.downloadUrl : undefined;
    const target = scopeRef.current;
    if (!url && client && target) {
      const result = await client.request(target, path);
      url = result.ok ? result.downloadUrl : undefined;
    }
    if (!url || typeof document === "undefined") return false;
    const link = document.createElement("a");
    link.href = url;
    link.download = fileBaseName(path);
    link.style.display = "none";
    document.body.appendChild(link);
    link.click();
    link.remove();
    return true;
  }, [client]);
  return { state, open, openDir, setView, reset, loadCsvPage, loadDocument, download, nav };
}

// ── small parts ─────────────────────────────────────────────────────────────
/**
 * 0.5.8.9055: the shared file tile. With `tone` (Changed card, Files tab header) it keeps
 * the action colour; without, it is coloured by the file type. `dir` / `sensitive` draw a
 * folder (open when `open`) or lock glyph; `dim` (hidden, git-ignored) draws it at 50 %.
 * `size={20}` is the drawer row size.
 */
// Plain string (no tailwind-merge per tile): callers only add `!`-important overrides.
const TILE_CLASS = "aui-tool-tile inline-flex size-6 shrink-0 items-center justify-center rounded-md font-mono text-[9.5px] font-semibold whitespace-nowrap";
export const FileTypeTile: FC<{
  path: string; tone?: FileTileTone; className?: string; label?: string;
  size?: 20 | 24; dir?: boolean; open?: boolean; sensitive?: boolean; dim?: boolean;
}> = memo(({ path, tone, className, label, size = 24, dir, open, sensitive, dim }) => {
  const entry = tone ? null : entryTile(path, { dir, open, sensitive });
  const text = label ?? (entry ? entry.label : fileTile(path, tone).label);
  const Icon = entry?.icon === "folder" ? FolderIcon : entry?.icon === "folder-open" ? FolderOpenIcon : entry?.icon === "lock" ? LockIcon : null;
  return (
    <span aria-hidden="true" data-slot="aui_file_tile" data-tone={tone} data-kind={entry?.kind}
      data-dim={dim ? "true" : undefined}
      className={TILE_CLASS + (size === 20 ? " aui-tile-20" : "") + (className ? ` ${className}` : "")}>
      {Icon && !label ? <Icon className="aui-tool-tile-icon" strokeWidth={2} aria-hidden="true" /> : text}
    </span>
  );
});
FileTypeTile.displayName = "FileTypeTile";

/** 0.5.8.9041: images go to the Files pane (the RStudio editor refuses binary files). */
const ShowInFilesPane: FC<{ path: string; className?: string }> = ({ path, className }) => {
  const { onRevealFile } = useShinyConfig();
  if (!onRevealFile) return null;
  return (
    <button type="button" data-slot="aui_file_reveal" aria-label={`Show ${path} in the Files pane`}
      title="Shows the file's folder in RStudio's Files pane"
      onClick={() => onRevealFile(path)}
      className={cn("text-[12.5px] font-medium aui-web-link-color hover:underline inline-flex items-center gap-1", className)}>
      Show in Files pane <FolderOpenIcon className="size-3" aria-hidden="true" />
    </button>
  );
};

const OpenInRStudio: FC<{ path: string; line?: number; label?: string; className?: string }> = ({ path, line, label, className }) => {
  const { onOpenFile } = useShinyConfig();
  const { opening, failed, open } = useOpeningFile(onOpenFile);
  if (isPreviewImagePath(path)) return <ShowInFilesPane path={path} className={className} />;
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

/** Whether the Files tab can preview `path`: the backend confirmed it (the eye's condition). */
export function usePreviewableFile(path: string): boolean {
  const api = useFilePreview();
  const { onOpenFile, fileReferences } = useShinyConfig();
  const confirmed = useResolvedFileReference(api?.enabled && onOpenFile ? fileReferences : undefined, path);
  return !!(api?.enabled && confirmed && api.project && !isSensitivePath(confirmed));
}

/** Eye button beside a tool card's file path; only for file references the backend confirmed. */
export const PreviewFileButton: FC<{ path: string; change?: FileChange }> = ({ path, change }) => {
  const api = useFilePreview();
  const previewable = usePreviewableFile(path);
  if (!api || !previewable) return null;
  return (
    <button type="button" data-slot="aui_file_preview_button" aria-label={`Preview ${path}`} title={`Preview ${path}`}
      onClick={() => api.open(path, { change })}
      className="border-border bg-background text-muted-foreground hover:text-foreground hover:border-[var(--aui-link-color)] inline-flex h-[22px] w-6 shrink-0 items-center justify-center rounded-md border transition-colors">
      <EyeIcon className="size-3.5" aria-hidden="true" />
    </button>
  );
};

// ── end-of-turn card ────────────────────────────────────────────────────────
// 0.5.8.9020: one card per finished turn. 1 file → a single line; 2–3 files → one
// row each, agent and command files under section headers; 4+ files → header
// totals, the top 3 by lines changed and "Show N more" (agent / command tags).

/** The turn's changed rows, for the inline references inside that turn. */
export type TurnRefs = { rows: TurnFileRow[]; project?: string };
export const TurnRefsContext = createContext<TurnRefs | null>(null);

/** Rows of a finished turn: its edits, background agents' edits and command changes. */
export function useTurnFiles(summary: TurnSummary | null | undefined) {
  const api = useFilePreview();
  const { turnFiles, currentThreadId } = useShinyConfig();
  const store = turnFiles?.store;
  const bashKey = summary?.bashKey;
  const subscribe = useCallback((listener: () => void) => (store ? store.subscribe(listener) : () => {}), [store]);
  const snapshot = useCallback(() => store?.get(currentThreadId, bashKey), [store, currentThreadId, bashKey]);
  const check = useSyncExternalStore(subscribe, snapshot, snapshot);
  const agentFiles = turnFiles?.agentFiles;
  const project = api?.project;
  // 0.5.8.9041: on a git timeout (or while git runs again) the files found by mtime count.
  const commandFiles = check && (check.status === "ok" || check.status === "timeout" || check.status === "retrying")
    ? check.files : undefined;
  const rows = useMemo(
    () => (summary ? buildTurnRows(summary, agentFiles, commandFiles, project) : []),
    [summary, agentFiles, commandFiles, project],
  );
  return { rows, check, project };
}

const Delta: FC<{ row: TurnFileRow }> = ({ row }) => (
  <span data-slot="aui_turn_file_delta" className="inline-flex shrink-0 items-center gap-1.5 text-xs whitespace-nowrap tabular-nums">
    {row.created && <span className="aui-turn-tag">new</span>}
    {row.binary && <span className="aui-turn-tag">binary</span>}
    {row.added != null && (row.added > 0 || row.created) && <span className="text-green-700">+{row.added}</span>}
    {row.removed != null && row.removed > 0 && <span className="text-red-700">−{row.removed}</span>}
  </span>
);

const rowTone = (row: TurnFileRow) => (row.source === "agent" ? "agent" : row.source === "command" ? "shell" : "edit");
const RowTile: FC<{ row: TurnFileRow }> = ({ row }) => (
  <FileTypeTile path={row.path} tone={rowTone(row)} label={row.source === "command" ? ">_" : undefined} />
);

const RowPreview: FC<{ row: TurnFileRow; className?: string }> = ({ row, className }) => {
  const api = useFilePreview();
  if (!api?.enabled || isSensitivePath(row.path)) return null;
  return (
    <button type="button" data-slot="aui_turn_file_preview" aria-label={`Preview changes in ${row.display}`}
      onClick={() => api.open(row.path, row.change ? { view: "changes", change: row.change } : {})}
      className={cn("aui-open-panel-chip shrink-0 rounded-full px-3 py-0.5 text-[12.5px] font-semibold whitespace-nowrap", className)}>
      Preview ↗
    </button>
  );
};

// 0.5.8.9033: the name fills the rest of its line (flex-1, min-w-0) and a long path is
// shortened in the middle to the measured width, keeping the file name; hover shows
// the full path. Counts and Preview ↗ next to it never shrink or wrap.
const RowName: FC<{ row: TurnFileRow; className?: string }> = ({ row, className }) => {
  const { onOpenFile } = useShinyConfig();
  const { open: openFile } = useOpeningFile(onOpenFile);
  const { boxRef, textRef, shown } = useMiddleEllipsis<HTMLElement, HTMLSpanElement>(row.display);
  const label = cn("text-foreground block min-w-0 flex-1 overflow-hidden text-start font-mono text-[13px] font-semibold", className);
  const text = <span ref={textRef} data-slot="aui_turn_file_name" className="block truncate whitespace-nowrap">{shown}</span>;
  return onOpenFile ? (
    <button type="button" ref={boxRef as RefObject<HTMLButtonElement>} aria-label={`Open ${row.display} in RStudio`}
      data-open-file={row.path} title={row.path}
      onClick={() => openFile(row.path)} className={cn(label, "hover:text-[var(--aui-link-color)] hover:underline")}>
      {text}
    </button>
  ) : <span ref={boxRef as RefObject<HTMLSpanElement>} className={label} title={row.path}>{text}</span>;
};

const TurnFileLine: FC<{ row: TurnFileRow; tagged: boolean }> = ({ row, tagged }) => {
  const dir = fileDirName(row.display);
  // A path outside the project is shown whole in the name; repeating its folder here
  // would only take the space the name needs.
  const outside = /^(\/|~|[A-Za-z]:\/)/.test(row.display);
  return (
    <div data-slot="aui_turn_file" data-path={row.path} data-source={row.source}
      className="aui-turn-file border-border grid grid-cols-[30px_minmax(0,1fr)_auto_auto] items-center gap-2.5 px-3 py-2 [&+&]:border-t">
      <RowTile row={row} />
      <span className="flex min-w-0 items-center gap-2">
        <RowName row={row} />
        {tagged && row.source !== "edit" && (
          <span data-slot="aui_turn_file_tag" className="aui-turn-tag shrink-0">{row.source === "agent" ? row.agent ?? "agent" : "command"}</span>
        )}
        {!tagged && !outside && <span className="aui-turn-dir text-muted-foreground min-w-0 max-w-[40%] truncate font-mono text-xs">{dir ? `${dir}/` : "./"}</span>}
      </span>
      <Delta row={row} />
      <RowPreview row={row} />
    </div>
  );
};

const SectionHeader: FC<{ section: TurnSection }> = ({ section }) => section.kind === "edit" ? null : (
  <div data-slot="aui_turn_files_group" data-kind={section.kind}
    className="text-muted-foreground border-border border-t px-3 pt-2 pb-0.5 text-[11px] font-semibold tracking-wide uppercase">
    {section.kind === "agent"
      ? <>Agent <span className="text-[var(--aui-tile-agent-fg)] normal-case tracking-normal">{section.label}</span></>
      : "Changed by commands"}
  </div>
);

const secs = (ms: number | undefined) => (ms == null ? "" : ` (${(ms / 1000).toFixed(2)} s)`);

const CommandFoot: FC<{ summary: TurnSummary; check: CommandCheck | undefined; commandRows: number }> = ({ summary, check, commandRows }) => {
  const { turnFiles, currentThreadId } = useShinyConfig();
  if (!check || check.status === "not_git") return null;
  if (check.status === "ok" && !commandRows) return null;
  const ran = `Bash ran ${check.bashCount} ${check.bashCount === 1 ? "command" : "commands"}.`;
  const byMtime = check.files.some((file) => file.via === "mtime");
  const named = commandRows > 0 ? " Files listed above were found from the paths the turn named, by modification time." : "";
  const recheck = () => {
    if (currentThreadId && summary.bashKey) turnFiles?.store.recheck(currentThreadId, summary.bashKey);
  };
  return (
    <div data-slot="aui_turn_files_foot" data-check={check.status}
      className="text-muted-foreground bg-muted/30 border-border border-t px-3 py-2 text-xs">
      {check.status === "pending" ? <span className="inline-flex items-center gap-1.5"><LoaderCircleIcon className="size-3 animate-spin" aria-hidden="true" />Checking files changed by commands…</span>
        : check.status === "retrying" ? <span className="inline-flex items-center gap-1.5"><LoaderCircleIcon className="size-3 animate-spin" aria-hidden="true" />git status is still running (trying again).{named}</span>
        : check.status === "ok" ? <>Command changes found with git status at the end of the turn{secs(check.elapsedMs)}. Counts are against the last commit.{byMtime && " Files git ignores were found by modification time."}</>
        : (
          <>
            {ran} {check.status === "timeout"
              ? <>git status timed out twice{secs(check.elapsedMs)}, so other changes made by commands were not checked.{named}</>
              : "Changes made by commands were not checked (git failed)."}{" "}
            <button type="button" data-slot="aui_turn_files_check_now" onClick={recheck}
              className="aui-web-link-color font-medium hover:underline">Check now</button>
          </>
        )}
    </div>
  );
};

const MentionChip: FC<{ path: string; rows: TurnFileRow[]; project?: string }> = ({ path, rows, project }) => {
  const { onOpenFile, fileReferences } = useShinyConfig();
  const { open } = useOpeningFile(onOpenFile);
  const confirmed = useResolvedFileReference(onOpenFile ? fileReferences : undefined, path);
  if (!confirmed || !onOpenFile || changedRowFor(rows, confirmed, path, project)) return null;
  return (
    <button type="button" data-slot="aui_turn_mention" data-path={confirmed} title={`Open ${confirmed} in RStudio`}
      onClick={() => open(confirmed)}
      className="border-border hover:border-[var(--aui-link-color)] max-w-full min-w-0 truncate rounded-full border px-2 font-mono text-xs whitespace-nowrap">
      {fileBaseName(path)}
    </button>
  );
};

const MENTION_CHIPS_MAX = 8;

export const TurnFilesCard: FC<{ summary: TurnSummary | null | undefined }> = ({ summary }) => {
  const api = useFilePreview();
  const { rows, check, project } = useTurnFiles(summary);
  const [expanded, setExpanded] = useState(false);
  const watchWidth = useWidthWatch();
  if (!api?.enabled || !summary) return null;
  const layout = layoutTurnFiles(rows);
  const totals = turnTotals(rows);
  const failedCheck = check?.status === "timeout" || check?.status === "error" || check?.status === "retrying";
  if (layout.mode === "none" && !failedCheck) return null;
  const foot = <CommandFoot summary={summary} check={check} commandRows={totals.byCommands} />;
  // 0.5.8.9041: not while the command check runs (a mention may still turn out changed).
  const checking = check?.status === "pending" || check?.status === "retrying";
  const mentions = checking ? [] : mentionedNotChanged(summary, rows, project).slice(0, MENTION_CHIPS_MAX);
  const header = layout.mode === "none" ? null : (
    <div className="border-border flex flex-wrap items-center gap-2.5 border-b px-3 py-2">
      <span className="text-[13px] font-semibold">{totals.files} {totals.files === 1 ? "file" : "files"} changed</span>
      <span className="text-muted-foreground text-xs tabular-nums">
        <span className="text-green-700">+{totals.added}</span> <span className="text-red-700">−{totals.removed}</span>
        {layout.mode === "folded" && totals.byAgents > 0 && ` · ${totals.byAgents} by ${totals.byAgents === 1 ? "agent" : "agents"}`}
        {layout.mode === "folded" && totals.byCommands > 0 && ` · ${totals.byCommands} by commands`}
      </span>
    </div>
  );
  let body: ReactNode = null;
  if (layout.mode === "single" && !failedCheck && check?.status !== "pending") {
    const row = layout.row;
    body = (
      <div data-slot="aui_turn_file" data-path={row.path} data-source={row.source} data-layout="single"
        className="border-border bg-background grid gap-1 rounded-xl border px-3 py-2">
        <div data-slot="aui_turn_file_line" className="flex min-w-0 flex-nowrap items-center gap-2.5">
          <RowTile row={row} />
          <span className="text-muted-foreground shrink-0 text-[13px]">Changed</span>
          <RowName row={row} />
          {row.source !== "edit" && <span className="aui-turn-tag shrink-0">{row.source === "agent" ? row.agent ?? "agent" : "command"}</span>}
          <Delta row={row} />
          <RowPreview row={row} />
        </div>
        {check?.status === "ok" && row.source === "command" && (
          <span className="text-muted-foreground text-xs">Found with git status{secs(check.elapsedMs)}; counts are against the last commit.</span>
        )}
      </div>
    );
  } else {
    let list: ReactNode = null;
    if (layout.mode === "single") list = <TurnFileLine row={layout.row} tagged={false} />;
    else if (layout.mode === "rows") {
      list = layout.sections.map((section) => (
        <div key={`${section.kind}:${section.label ?? ""}`} data-slot="aui_turn_files_section" data-kind={section.kind}>
          <SectionHeader section={section} />
          {section.rows.map((row) => <TurnFileLine key={row.path} row={row} tagged={false} />)}
        </div>
      ));
    } else if (layout.mode === "folded") {
      const shown = expanded ? [...layout.visible, ...layout.hidden] : layout.visible;
      list = (
        <>
          {shown.map((row) => <TurnFileLine key={row.path} row={row} tagged />)}
          <div className="border-border flex flex-wrap items-center gap-x-3 gap-y-1 border-t px-3 py-2 text-xs">
            <button type="button" data-slot="aui_turn_files_more" aria-expanded={expanded} onClick={(event) => {
              // 0.5.8.9038: opening the rows keeps the card where it is (no follow to the new bottom).
              const viewport = event.currentTarget.closest<HTMLElement>("[data-slot=aui_thread-viewport]");
              if (!expanded && viewport) stopViewportFollowing(viewport);
              setExpanded((value) => !value);
            }}
              className="aui-web-link-color font-medium hover:underline">
              {expanded ? "Show fewer" : `Show ${layout.hidden.length} more`}
            </button>
            <span className="text-muted-foreground">Sorted by lines changed.</span>
          </div>
        </>
      );
    }
    body = (
      <div className="aui-turn-card border-border bg-background overflow-hidden rounded-xl border">
        {header}
        {list}
        {foot}
      </div>
    );
  }
  return (
    <WidthWatchContext.Provider value={watchWidth}>
    <section data-slot="aui_turn_files" data-layout={layout.mode} aria-label="Files changed in this turn" className="my-3 grid gap-2">
      {body}
      {mentions.length > 0 && (
        <div data-slot="aui_turn_mentions" className="aui-turn-mentions text-muted-foreground flex flex-wrap items-center gap-1.5 text-xs">
          <span className="shrink-0">Mentioned, not changed:</span>
          {mentions.map((path) => <MentionChip key={path} path={path} rows={rows} project={project} />)}
        </div>
      )}
    </section>
    </WidthWatchContext.Provider>
  );
};

// ── inline file reference: eye, changed dot, hover card ─────────────────────
const CARD_OPEN_DELAY = 400;
const CARD_CLOSE_DELAY = 200;

/** Hover / focus card anchored under (or above) an inline reference; portals into `.aui-root`. */
function useRefHoverCard() {
  const wrapRef = useRef<HTMLSpanElement>(null);
  const [card, setCard] = useState<{ top: number; left: number; above: boolean } | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const clear = () => { if (timer.current) clearTimeout(timer.current); timer.current = null; };
  useEffect(() => clear, []);
  const show = (delay: number) => {
    clear();
    timer.current = setTimeout(() => {
      const rect = wrapRef.current?.getBoundingClientRect();
      if (!rect) return;
      const above = rect.bottom + 150 > window.innerHeight && rect.top > 160;
      setCard({ top: above ? rect.top - 6 : rect.bottom + 6, left: Math.max(8, Math.min(rect.left, window.innerWidth - 316)), above });
    }, delay);
  };
  const hide = (delay: number) => { clear(); timer.current = setTimeout(() => setCard(null), delay); };
  const portalRoot = wrapRef.current?.closest(".aui-root") ?? null;
  return { wrapRef, card, setCard, clear, show, hide, portalRoot };
}

/**
 * Wraps a confirmed inline reference (the `<code>` keeps its click = open in
 * RStudio). The eye button shows on hover / keyboard focus and opens the Files
 * preview; the hover card names the file, says whether this turn changed it and
 * offers Preview / Open in RStudio.
 */
export const InlineFileRef: FC<{
  path: string; resolved: string; line?: number;
  /** `previewImage` is set for an image the Files tab can show (0.5.8.9040): the
   *  name's click should call it instead of opening RStudio, which refuses binary files. */
  render: (changed: TurnFileRow | undefined, previewImage: (() => void) | undefined) => ReactNode;
}> = ({ path, resolved, line, render }) => {
  const api = useFilePreview();
  const refs = useContext(TurnRefsContext);
  const { onOpenFile, onRevealFile } = useShinyConfig();
  const { open: openFile } = useOpeningFile(onOpenFile);
  const changed = refs ? changedRowFor(refs.rows, resolved, path, refs.project) : undefined;
  const canPreview = !!api?.enabled && !!api.project && !isSensitivePath(resolved);
  const { wrapRef, card, setCard, clear, show, hide, portalRoot } = useRefHoverCard();
  const preview = () => { setCard(null); api?.open(resolved, changed?.change ? { view: "changes", change: changed.change, line } : { line }); };
  const imagePreview = canPreview && isPreviewImagePath(resolved) ? preview : undefined;
  // 0.5.8.9055: the shared file menu on right click / Shift+F10.
  const menu = fileMenuRowHandlers(useFileMenu(), () => {
    const project = api?.project;
    const path = resolved.startsWith("/") || !project ? resolved : `${project.replace(/\/+$/, "")}/${resolved}`;
    const rel = projectRelative(path, project);
    return { kind: "file", path, ...(rel !== null ? { projectPath: rel } : {}), ...(isSensitivePath(path) ? { sensitive: true } : {}) };
  }, "inline");
  const status = !refs ? null : changed
    ? <>{changed.added != null && <span className="text-green-700">+{changed.added}</span>} {changed.removed != null && changed.removed > 0 && <span className="text-red-700">−{changed.removed}</span>} · changed this turn</>
    : "not changed this turn";
  return (
    <span ref={wrapRef} data-slot="aui_file_ref" data-turn-changed={changed ? "true" : undefined}
      className="aui-file-ref-wrap relative inline"
      onMouseEnter={() => show(CARD_OPEN_DELAY)} onMouseLeave={() => hide(CARD_CLOSE_DELAY)}
      onFocus={() => show(0)}
      onBlur={(event) => { if (!event.currentTarget.contains(event.relatedTarget as Node | null)) hide(CARD_CLOSE_DELAY); }}
      onContextMenu={(event) => { setCard(null); menu.onContextMenu(event); }}
      onKeyDown={(event) => {
        if (menu.onMenuKey(event)) { setCard(null); return; }
        if (event.key === "Escape" && card) { event.stopPropagation(); clear(); setCard(null); }
      }}>
      {render(changed, imagePreview)}
      {canPreview && (
        <button type="button" data-slot="aui_file_ref_eye" aria-label={`Preview ${resolved}`} title={`Preview ${resolved}`}
          onClick={preview}
          className="aui-file-ref-eye border-border bg-background text-muted-foreground hover:text-[var(--aui-link-color)] hover:border-[var(--aui-link-color)]">
          <EyeIcon className="size-3" aria-hidden="true" />
        </button>
      )}
      {card && portalRoot && createPortal(
        <span role="dialog" aria-label="File reference" data-slot="aui_file_ref_card"
          onMouseEnter={clear} onMouseLeave={() => hide(CARD_CLOSE_DELAY)}
          style={{ position: "fixed", top: card.top, left: card.left, transform: card.above ? "translateY(-100%)" : undefined }}
          className="bg-background border-border z-50 grid w-[min(300px,78vw)] gap-1.5 rounded-[10px] border px-3 py-2.5 text-[12.5px] shadow-lg">
          <b className="font-semibold">{fileBaseName(resolved)}</b>
          <span className="text-muted-foreground font-mono text-xs [overflow-wrap:anywhere]">
            {resolved}{status && <> · {status}</>}
          </span>
          <span className="flex flex-wrap items-center gap-2">
            {canPreview && (
              <button type="button" data-slot="aui_file_ref_card_preview" onClick={preview}
                className="aui-open-panel-chip rounded-full px-3 py-0.5 text-[12.5px] font-semibold">Preview ↗</button>
            )}
            {onOpenFile && !isPreviewImagePath(resolved) && (
              <button type="button" data-slot="aui_file_ref_card_open" onClick={() => { setCard(null); openFile(resolved, line); }}
                className="aui-web-link-color text-[12.5px] font-medium hover:underline">Open in RStudio</button>
            )}
            {isPreviewImagePath(resolved) && onRevealFile && (
              <button type="button" data-slot="aui_file_ref_card_reveal" onClick={() => { setCard(null); onRevealFile(resolved); }}
                className="aui-web-link-color text-[12.5px] font-medium hover:underline">Show in Files pane</button>
            )}
          </span>
        </span>,
        portalRoot,
      )}
    </span>
  );
};

/**
 * 0.5.8.9046: a confirmed inline folder reference. Inside the project the click
 * opens the Project tab unfolded at the folder; elsewhere (0.5.8.9050) it lists the
 * folder in the Files tab, and the hover card's "Show in Files pane" moves RStudio's
 * Files pane to it. The hover card names the folder and says where it is.
 */
export const InlineDirRef: FC<{
  path: string; dir: DirReference; action: DirReferenceAction; className?: string; children: ReactNode;
}> = ({ path, dir, action, className, children }) => {
  const { onShowProjectDir, onRevealFile } = useShinyConfig();
  const api = useFilePreview();
  const { wrapRef, card, setCard, clear, show, hide, portalRoot } = useRefHoverCard();
  const label = action.kind === "project" ? "Show in Project tab" : "Show in Files pane";
  const go = () => {
    setCard(null);
    if (action.kind === "project") onShowProjectDir?.(action.projectPath);
    else onRevealFile?.(action.path);
  };
  // 0.5.8.9050: the eye. In the project it opens the Project tab at the folder (as the
  // name does); elsewhere the Files tab lists the folder (one level, read-only).
  const projectPath = dir.projectPath !== undefined && onShowProjectDir ? dir.projectPath : undefined;
  const canPreview = projectPath !== undefined || (!!api?.enabled && !!api.openDir && !isSensitivePath(`${dir.path.replace(/\/+$/, "")}/`));
  const preview = () => {
    setCard(null);
    if (projectPath !== undefined) onShowProjectDir?.(projectPath);
    // 0.5.8.9057: a `~/` reference is listed as written, so the Files tab learns the home
    // folder from R's resolved path and the breadcrumb can start with `~`.
    else api?.openDir?.(path === "~/" || path.startsWith("~/") ? path : dir.path);
  };
  // 0.5.8.9050: a folder the Files tab can list opens there when its name is clicked, so
  // the addin stays in front. Moving RStudio's Files pane (which hides the addin behind
  // the Files tab) is only the hover card's "Show in Files pane". A folder the Files tab
  // cannot list (credential folders, no folder listing) still goes to the Files pane.
  const nameInFilesTab = action.kind === "files-pane" && canPreview;
  const nameAction = nameInFilesTab ? "files-tab" : action.kind;
  const nameLabel = nameInFilesTab ? "Preview in Files tab" : label;
  const onName = nameInFilesTab ? preview : go;
  const name = fileBaseName(dir.path.replace(/\/+$/, "")) || dir.path;
  const menu = fileMenuRowHandlers(useFileMenu(), () => {
    const folder = `${dir.path.replace(/\/+$/, "")}/`;
    return {
      kind: "dir", path: dir.path.replace(/\/+$/, "") || dir.path,
      ...(dir.projectPath !== undefined ? { projectPath: dir.projectPath } : {}),
      ...(isSensitivePath(folder) ? { sensitive: true } : {}),
    };
  }, "inline");
  return (
    <span ref={wrapRef} data-slot="aui_dir_ref" className="aui-file-ref-wrap relative inline"
      onMouseEnter={() => show(CARD_OPEN_DELAY)} onMouseLeave={() => hide(CARD_CLOSE_DELAY)}
      onFocus={() => show(0)}
      onBlur={(event) => { if (!event.currentTarget.contains(event.relatedTarget as Node | null)) hide(CARD_CLOSE_DELAY); }}
      onContextMenu={(event) => { setCard(null); menu.onContextMenu(event); }}
      onKeyDown={(event) => {
        if (menu.onMenuKey(event)) { setCard(null); return; }
        if (event.key === "Escape" && card) { event.stopPropagation(); clear(); setCard(null); }
      }}>
      <code role="button" tabIndex={0} data-dir-ref={path} data-dir-ref-action={nameAction} data-resolved-dir={dir.path}
        aria-label={`${nameLabel}: ${dir.path}`} title={`${nameLabel}: ${dir.path}`}
        onClick={onName}
        onKeyDown={(event) => { if (event.key === "Enter" || event.key === " ") { event.preventDefault(); onName(); } }}
        className={cn(
          "aui-md-inline-code aui-file-ref aui-dir-ref bg-blue-500/10 text-blue-700 dark:text-blue-300 hover:bg-blue-500/20 cursor-pointer rounded-md px-1.5 py-0.5 font-mono text-[0.85em] underline decoration-dotted underline-offset-2",
          className,
        )}>
        <FolderIcon data-slot="aui_dir_ref_icon" aria-hidden="true" className="me-1 inline size-3 align-[-2px]" />
        {children}
      </code>
      {/* A zero-width anchor after the name: a long folder path wraps, and the eye then
          sits after the last line instead of past the right edge of the reply. */}
      {canPreview && (
        <span className="aui-ref-eye-anchor">
          <button type="button" data-slot="aui_dir_ref_eye" aria-label={`Preview ${dir.path}`} title={`Preview ${dir.path}`}
            onClick={preview}
            className="aui-file-ref-eye border-border bg-background text-muted-foreground hover:text-[var(--aui-link-color)] hover:border-[var(--aui-link-color)]">
            <EyeIcon className="size-3" aria-hidden="true" />
          </button>
        </span>
      )}
      {card && portalRoot && createPortal(
        <span role="dialog" aria-label="Folder reference" data-slot="aui_dir_ref_card"
          onMouseEnter={clear} onMouseLeave={() => hide(CARD_CLOSE_DELAY)}
          style={{ position: "fixed", top: card.top, left: card.left, transform: card.above ? "translateY(-100%)" : undefined }}
          className="bg-background border-border z-50 grid w-[min(300px,78vw)] gap-1.5 rounded-[10px] border px-3 py-2.5 text-[12.5px] shadow-lg">
          <b className="font-semibold">{name}/</b>
          <span className="text-muted-foreground font-mono text-xs [overflow-wrap:anywhere]">
            {dir.path}{action.kind === "files-pane" && dir.projectPath === undefined && <> · outside the project</>}
          </span>
          <span className="flex flex-wrap items-center gap-2">
            {canPreview && (
              <button type="button" data-slot="aui_dir_ref_card_preview" onClick={preview}
                className="aui-open-panel-chip rounded-full px-3 py-0.5 text-[12.5px] font-semibold">Preview ↗</button>
            )}
            <button type="button" data-slot="aui_dir_ref_card_go" onClick={go}
              className="aui-web-link-color text-[12.5px] font-medium hover:underline">{label}</button>
          </span>
        </span>,
        portalRoot,
      )}
    </span>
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

const DiffLines: FC<{ change: FileChange }> = ({ change }) => (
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
const HtmlFrame: FC<{ path: string; content: string; hidden: boolean }> = ({ path, content, hidden }) => {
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

const MarkdownView: FC<{ content: string }> = memo(({ content }) => (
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
const ImageView: FC<{ path: string; uri: string; bytes?: number }> = ({ path, uri, bytes }) => {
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
const CsvGrid: FC<{ path: string; table: FilePreviewTable; bytes?: number; loadPage?: LoadCsvPage }> = ({ path, table, bytes, loadPage }) => {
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

const SourceView: FC<{ current: FilePreviewCurrent; result: OkResult }> = ({ current, result }) => {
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

// Shared canvas for measuring the path (one per page; measured only on resize).
let measureContext: CanvasRenderingContext2D | null | undefined;
function measurer(font: string): (text: string) => number {
  if (measureContext === undefined) {
    try { measureContext = document.createElement("canvas").getContext("2d"); } catch { measureContext = null; }
  }
  const context = measureContext;
  if (!context) return (text) => text.length * 7;
  return (text) => { context.font = font; return context.measureText(text).width; };
}

/** Calls `onWidth` with an element's content-box width (px, floored) when it changes. */
type WidthWatch = (element: Element, onWidth: (width: number) => void) => () => void;
// 0.5.8.9038: one ResizeObserver per end-of-turn card for all its rows (not one per row).
const WidthWatchContext = createContext<WidthWatch | null>(null);

/** A WidthWatch backed by one ResizeObserver, created on first use, disconnected on unmount. */
function useWidthWatch(): WidthWatch {
  const state = useRef<{ observer: ResizeObserver; callbacks: Map<Element, (width: number) => void> } | null>(null);
  useLayoutEffect(() => () => {
    state.current?.observer.disconnect();
    state.current = null;
  }, []);
  return useCallback((element, onWidth) => {
    if (typeof ResizeObserver === "undefined") return () => {};
    if (!state.current) {
      const callbacks = new Map<Element, (width: number) => void>();
      const observer = new ResizeObserver((entries) => {
        for (const entry of entries) callbacks.get(entry.target)?.(Math.floor(entry.contentRect.width));
      });
      state.current = { observer, callbacks };
    }
    const current = state.current;
    current.callbacks.set(element, onWidth);
    current.observer.observe(element);
    return () => {
      if (current.callbacks.get(element) === onWidth) current.callbacks.delete(element);
      current.observer.unobserve(element);
    };
  }, []);
}

/** Content-box width, as ResizeObserver's contentRect reports it (floored the same way). */
function contentWidth(element: HTMLElement): number {
  const style = getComputedStyle(element);
  const px = (value: string) => Number.parseFloat(value) || 0;
  return Math.floor(element.getBoundingClientRect().width - px(style.paddingLeft) - px(style.paddingRight)
    - px(style.borderLeftWidth) - px(style.borderRightWidth));
}

/**
 * `path` shortened in the middle to the width of the box (`boxRef`), measured with
 * the font of `textRef`. It is measured once before the first paint, then only when
 * the width changes (a ResizeObserver, shared by the rows of an end-of-turn card),
 * never on each render. The box must get its width from its container (flex-1 / grid
 * cell), not from the text, or each shortening would shrink it again.
 * 0.5.8.9038: a row shown by "Show N more" painted the end-truncated path for one
 * frame (the observer's first callback renders after the paint), then the shortened one.
 */
function useMiddleEllipsis<B extends HTMLElement, T extends HTMLElement>(path: string, enabled = true) {
  const boxRef = useRef<B>(null);
  const textRef = useRef<T>(null);
  const [fit, setFit] = useState<{ width: number; font: string } | null>(null);
  const shared = useContext(WidthWatchContext);
  const own = useWidthWatch();
  const watch = shared ?? own;
  useLayoutEffect(() => {
    const box = boxRef.current;
    if (!box) return undefined;
    const measure = (width: number) => {
      const font = getComputedStyle(textRef.current ?? box).font;
      setFit((previous) => (previous && previous.width === width && previous.font === font ? previous : { width, font }));
    };
    // Before paint: a state update in a layout effect renders again synchronously.
    const width = contentWidth(box);
    if (width > 0) measure(width);
    return watch(box, measure);
  }, [watch]);
  const shown = useMemo(() => (enabled && fit && fit.width > 0
    ? middleEllipsis(path, fit.width, measurer(fit.font)) : path), [path, fit, enabled]);
  return { boxRef, textRef, shown };
}

/**
 * Full path, shortened in the middle to the measured width; hover shows it whole; copy button.
 * 0.5.8.9057: a breadcrumb. `~` stands for the home folder once known; every folder before
 * the last segment lists in the Files tab (when `openDir` is given); the folders the middle
 * ellipsis leaves out become one "…" button that shows them all.
 */
const PathLine: FC<{ path: string; dir?: boolean; home?: string; openDir?: (path: string) => void }> = ({ path, dir = false, home, openDir }) => {
  const [copy, setCopy] = useState<"idle" | "copied" | "selected">("idle");
  const [allCrumbs, setAllCrumbs] = useState(false);
  const display = displayPath(path, home);
  const measured = display.length > 1 ? display.replace(/\/+$/, "") : display;
  const { boxRef, textRef, shown } = useMiddleEllipsis<HTMLSpanElement, HTMLSpanElement>(measured, copy !== "selected" && !allCrumbs);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  useEffect(() => { setCopy("idle"); setAllCrumbs(false); }, [path]);
  useEffect(() => () => { if (timer.current) clearTimeout(timer.current); }, []);
  useEffect(() => {
    if (copy !== "selected" || !textRef.current) return;
    const range = document.createRange();
    range.selectNodeContents(textRef.current);
    const selection = window.getSelection();
    selection?.removeAllRanges();
    selection?.addRange(range);
  }, [copy]);
  const onCopy = () => {
    const done = () => {
      setCopy("copied");
      if (timer.current) clearTimeout(timer.current);
      timer.current = setTimeout(() => setCopy("idle"), 1400);
    };
    // RStudio's Viewer may refuse the clipboard: then select the text for Ctrl+C.
    const fallback = () => setCopy("selected");
    try {
      const write = navigator.clipboard?.writeText(path);
      if (write) write.then(done, fallback); else fallback();
    } catch { fallback(); }
  };
  const crumbs = useMemo(() => breadcrumbCrumbs(measured, { dir, shown: allCrumbs ? undefined : shown }), [measured, dir, shown, allCrumbs]);
  const target = (crumb: Crumb) => {
    const folder = crumb.path ?? "";
    return home && (folder === "~/" || folder.startsWith("~/")) ? `${home}${folder.slice(1)}` : folder;
  };
  const crumbNodes: ReactNode[] = [];
  crumbs.forEach((crumb, i) => {
    if (i > 0 && crumbs[i - 1].label !== "/") crumbNodes.push(<span key={`s${i}`} aria-hidden="true">/</span>);
    if (crumb.ellipsis) {
      crumbNodes.push(
        <button key={`c${i}`} type="button" data-slot="aui_files_crumb_more" aria-label="Show the whole path"
          title={(crumb.hidden ?? []).map((item) => item.label).join("/")} onClick={() => setAllCrumbs(true)}
          className="hover:text-foreground shrink-0 hover:underline">…</button>,
      );
    } else if (crumb.current) {
      crumbNodes.push(
        <span key={`c${i}`} data-slot="aui_files_crumb" aria-current="location" className="text-foreground min-w-0 truncate">
          {crumb.label}
        </span>,
      );
    } else if (openDir) {
      const folder = target(crumb);
      crumbNodes.push(
        <button key={`c${i}`} type="button" data-slot="aui_files_crumb" title={`List ${folder}`} onClick={() => openDir(folder)}
          className="hover:text-foreground min-w-0 shrink truncate hover:underline">{crumb.label}</button>,
      );
    } else {
      crumbNodes.push(<span key={`c${i}`} data-slot="aui_files_crumb" className="min-w-0 shrink truncate">{crumb.label}</span>);
    }
  });
  if (dir && crumbs.length && crumbs[crumbs.length - 1].label !== "/") crumbNodes.push(<span key="end" aria-hidden="true" className="shrink-0">/</span>);
  return (
    <div className="flex min-w-0 items-center gap-1">
      <span ref={boxRef} className="min-w-0 flex-1 overflow-hidden">
        <span ref={textRef} data-slot="aui_files_path" title={path} role={copy === "selected" ? undefined : "navigation"}
          aria-label={copy === "selected" ? undefined : "Path"}
          className={cn("text-muted-foreground font-mono text-xs whitespace-nowrap",
            copy === "selected" ? "block overflow-x-auto" : allCrumbs ? "flex flex-wrap items-center" : "flex min-w-0 items-center overflow-hidden")}>
          {copy === "selected" ? path : crumbNodes}
        </span>
      </span>
      <button type="button" data-slot="aui_files_copy" aria-label="Copy path" title={copy === "copied" ? "Copied" : "Copy full path"} onClick={onCopy}
        className={cn("text-muted-foreground hover:text-foreground hover:bg-muted inline-flex size-6 shrink-0 items-center justify-center rounded-md", copy === "copied" && "text-green-700")}>
        {copy === "copied" ? <CheckIcon className="size-3.5" aria-hidden="true" /> : <CopyIcon className="size-3.5" aria-hidden="true" />}
      </button>
      <span aria-live="polite" className="sr-only">
        {copy === "copied" ? "Path copied" : copy === "selected" ? "Path selected; press Ctrl+C" : ""}
      </span>
    </div>
  );
};

/**
 * 0.5.8.9035: download the previewed file. A plain link with `download`: R answers with
 * `Content-Disposition: attachment`, so the browser saves it and the page stays.
 */
export const DownloadFileButton: FC<{ url: string; path: string }> = ({ url, path }) => (
  <a href={url} download={fileBaseName(path)} data-slot="aui_files_download" aria-label="Download file"
    title={`Download ${fileBaseName(path)}`} className={iconButton}>
    <DownloadIcon className="size-3.5" aria-hidden="true" />
  </a>
);

const VIEW_LABEL: Record<FilePreviewView, string> = {
  rendered: "Rendered", source: "Source", changes: "Changes", pdf: "PDF", pages: "Pages", html: "HTML",
};
const iconButton = "text-muted-foreground hover:text-foreground hover:bg-muted inline-flex size-6 shrink-0 items-center justify-center rounded-md";

/** 0.5.8.9057: back to the previous folder or file of the Files tab (Alt+Left in the drawer). */
const BackButton: FC<{ nav?: FilesTabNav; canBack: boolean }> = ({ nav, canBack }) => nav ? (
  <button type="button" data-slot="aui_files_back" aria-label="Back" disabled={!canBack}
    title={canBack ? "Back (Alt+Left)" : "Nothing to go back to"} onClick={() => nav.back()}
    className={cn(iconButton, "disabled:pointer-events-none disabled:opacity-40")}>
    <ArrowLeftIcon className="size-3.5" aria-hidden="true" />
  </button>
) : null;

// ── 0.5.8.9050: folder listing (eye on a folder reference outside the project) ──
const DIR_ERROR_TEXT: Record<string, string> = {
  sensitive: "This folder may hold credentials, so it is not listed.",
  not_found: "Folder not found. It may have been moved or deleted.",
  not_a_folder: "This is not a folder.",
  not_readable: "No permission to read this folder.",
  outside_project: "This folder is outside the project.",
  invalid_path: "Invalid folder path.",
  no_project: "This conversation has no project folder.",
  timeout: "Reading the folder timed out. Try again.",
  unavailable: "Folder listing unavailable.",
};
// 0.5.8.9055: "YYYY-MM-DD HH:MM" (fits the 118 px column; no Intl call per row), full time in the title.
const formatListTime = formatListDate;

const SORT_LABEL: Record<ListSortKey, string> = { name: "Name", size: "Size", mtime: "Modified" };
const ARIA_SORT = (sort: ListSort, key: ListSortKey) => sort.key !== key ? "none" : sort.desc ? "descending" : "ascending";

// Inline: Bootstrap's unlayered `.grid { gap: var(--bs-gap, 1.5rem) }` beats Tailwind's gap-2.
const LIST_ROW_GAP = { gap: 8 } as const;
/** 0.5.8.9055: one row of a folder listing (tile, name, size, time; right-click menu). */
const DirListRow: FC<{
  entry: DirListEntry; target: string; can: boolean; project?: string;
  onOpen: (entry: DirListEntry, target: string) => void;
}> = memo(({ entry, target, can, project, onOpen }) => {
  const menu = fileMenuRowHandlers(useFileMenu(), () => {
    const path = target.replace(/\/+$/, "");
    const rel = projectRelative(path, project);
    return { kind: entry.dir ? "dir" : "file", path, ...(rel !== null ? { projectPath: rel } : {}), ...(entry.sensitive ? { sensitive: true } : {}) };
  }, "files");
  return (
    <li role="row" data-slot="aui_dir_list_row" data-name={entry.name} data-kind={entry.dir ? "dir" : "file"}>
      {/* aria-disabled, not disabled: a disabled button gets no contextmenu event. */}
      <button type="button" aria-disabled={!can || undefined} data-disabled={!can ? "true" : undefined}
        title={entry.sensitive ? "May hold credentials; not previewed" : target}
        onClick={() => { if (can) onOpen(entry, target); }}
        onContextMenu={menu.onContextMenu}
        onKeyDown={(event) => { menu.onMenuKey(event); }}
        style={LIST_ROW_GAP}
        className="hover:bg-muted aria-disabled:hover:bg-transparent aria-disabled:cursor-default grid h-7 w-full grid-cols-[minmax(0,1fr)_76px_118px] items-center gap-2 rounded-md px-1.5 text-left text-[12.5px]">
        <span className={can ? "flex min-w-0 items-center gap-2" : "flex min-w-0 items-center gap-2 opacity-60"}>
          <FileTypeTile path={entry.name} size={20} dir={entry.dir} sensitive={!entry.dir && entry.sensitive} />
          <span className={entry.dir ? "truncate font-medium" : "truncate"}>{entry.name}{entry.dir ? "/" : ""}</span>
        </span>
        <span className="text-muted-foreground text-end text-[11.5px] tabular-nums">{entry.size !== undefined ? formatBytes(entry.size) : entry.dir ? "—" : ""}</span>
        <span className="text-muted-foreground truncate text-end text-[11.5px] tabular-nums">
          {entry.mtime !== undefined && <time dateTime={new Date(entry.mtime).toISOString()} title={fullTime(entry.mtime)}>{formatListTime(entry.mtime)}</time>}
        </span>
      </button>
    </li>
  );
});
DirListRow.displayName = "DirListRow";

const DirListView: FC<{
  rootRef: RefObject<HTMLDivElement | null>; path: string; dir: DirListResult | "loading"; recent: string[];
  openRecent: (path: string) => void; openFile?: (path: string) => void; openDir?: (path: string) => void;
  /** 0.5.8.9057: restored by Back. */
  initialSort?: ListSort; initialScrollTop?: number; nav?: FilesTabNav; canBack?: boolean; home?: string;
}> = ({ rootRef, path, dir, recent, openRecent, openFile, openDir, initialSort, initialScrollTop = 0, nav, canBack = false, home }) => {
  const { onRevealFile } = useShinyConfig();
  const project = useFilePreview()?.project;
  const full = dir !== "loading" && dir.ok ? dir.resolvedPath : path.replace(/\/+$/, "") || path;
  const join = (name: string) => `${full.replace(/\/+$/, "")}/${name}`;
  // 0.5.8.9055: folders first, then files; the header sorts (in the page, <= 500 items).
  const [sort, setSortState] = useState<ListSort>(initialSort ?? DEFAULT_LIST_SORT);
  const setSort = (update: (current: ListSort) => ListSort) => {
    const next = update(sort);
    setSortState(next);
    nav?.noteSort(next);
  };
  // The store copies the shown sort into the history entry when the reader moves on.
  useEffect(() => { nav?.noteSort(sort); }, [nav]); // eslint-disable-line react-hooks/exhaustive-deps
  // 0.5.8.9057: back at the scroll position the listing had (once its rows are there).
  const scrollRef = useRef<HTMLDivElement>(null);
  const loaded = dir !== "loading";
  useLayoutEffect(() => {
    if (loaded && scrollRef.current && initialScrollTop > 0) scrollRef.current.scrollTop = initialScrollTop;
  }, [loaded, initialScrollTop]);
  const entries = useMemo(() => (dir !== "loading" && dir.ok ? sortListEntries(dir.entries, sort) : []), [dir, sort]);
  const onOpen = useCallback((entry: DirListEntry, target: string) => {
    if (entry.dir) openDir?.(target); else openFile?.(target);
  }, [openDir, openFile]);
  let body: ReactNode;
  if (dir === "loading") {
    body = <p className="text-muted-foreground flex items-center gap-2 p-3 text-sm"><LoaderCircleIcon className="size-4 animate-spin" aria-hidden="true" />Reading…</p>;
  } else if (!dir.ok) {
    body = <p role="alert" className="text-destructive p-3 text-sm">{DIR_ERROR_TEXT[dir.error] ?? `Could not list the folder: ${dir.detail ?? dir.error}`}</p>;
  } else if (!dir.entries.length) {
    body = <p className="text-muted-foreground p-3 text-sm">This folder is empty.</p>;
  } else {
    body = (
      // flex, not `grid`: a bslib page with Bootstrap's CSS grid on gives `.grid` a 1.5rem gap
      // (the rows were 52 px apart; 0.5.8.9055).
      <div role="table" aria-label={`Contents of ${full}`} className="flex flex-col px-1.5">
        <div role="row" data-slot="aui_dir_list_header" style={LIST_ROW_GAP}
          className="border-border bg-background sticky top-0 z-10 grid grid-cols-[minmax(0,1fr)_76px_118px] gap-2 border-b px-1.5 pb-1">
          {(["name", "size", "mtime"] as const).map((key) => (
            <button key={key} type="button" role="columnheader" data-slot="aui_dir_list_sort" data-key={key}
              aria-sort={ARIA_SORT(sort, key)} onClick={() => setSort((current) => nextListSort(current, key))}
              className={cn("hover:text-foreground flex items-center gap-1 text-[11px] font-semibold", key !== "name" && "justify-end",
                sort.key === key ? "text-foreground" : "text-muted-foreground")}>
              {SORT_LABEL[key]}
              {sort.key === key && (sort.desc ? <ChevronDownIcon className="size-3" aria-hidden="true" /> : <ChevronUpIcon className="size-3" aria-hidden="true" />)}
            </button>
          ))}
        </div>
        <ul data-slot="aui_dir_list" role="rowgroup" className="m-0 flex list-none flex-col p-0">
          {entries.map((entry) => {
            const target = entry.dir ? `${join(entry.name)}/` : join(entry.name);
            const can = !entry.sensitive && (entry.dir ? !!openDir : !!openFile);
            return <DirListRow key={entry.name} entry={entry} target={target} can={can} project={project} onOpen={onOpen} />;
          })}
        </ul>
      </div>
    );
  }
  const count = dir !== "loading" && dir.ok ? dir.entries.length : 0;
  return (
    <div ref={rootRef} data-slot="aui_files_tab" data-kind="dir" className="bg-background flex h-full min-h-0 flex-col">
      {/* flex-col, not `grid`: Bootstrap's unlayered `.grid { gap: 1.5rem }` spread these rows (0.5.8.9056). */}
      <div className="border-border flex flex-col gap-1.5 border-b px-3 py-2.5">
        <div className="flex min-w-0 items-center gap-2">
          <BackButton nav={nav} canBack={canBack} />
          <FolderOpenIcon className="text-muted-foreground size-4 shrink-0" aria-hidden="true" />
          <b className="min-w-0 truncate font-mono text-[13.5px]" title={full}>{fileBaseName(full) || full}{full === "/" ? "" : "/"}</b>
          <span className="ms-auto" />
          {nav && (
            <button type="button" data-slot="aui_dir_list_refresh" aria-label="Refresh folder" title="List the folder again"
              onClick={() => nav.refresh()} className={iconButton}>
              <RefreshCwIcon className="size-3.5" aria-hidden="true" />
            </button>
          )}
          {onRevealFile && (
            <button type="button" data-slot="aui_dir_list_reveal" onClick={() => onRevealFile(full)}
              className="aui-web-link-color shrink-0 text-[12.5px] font-medium hover:underline inline-flex items-center gap-1">
              Show in Files pane <FolderOpenIcon className="size-3" aria-hidden="true" />
            </button>
          )}
        </div>
        <PathLine path={full} dir home={home} openDir={openDir} />
        <span data-slot="aui_dir_list_note" className="text-muted-foreground text-xs">
          Read-only{dir !== "loading" && dir.ok && <> · {dir.truncated && dir.total > count
            ? `Showing the first ${count.toLocaleString("en-US")} of ${dir.total.toLocaleString("en-US")} items`
            : `${count.toLocaleString("en-US")} ${count === 1 ? "item" : "items"}`}</>}
        </span>
      </div>
      <div data-slot="aui_files_body" className="relative min-h-0 flex-1">
        <div ref={scrollRef} data-slot="aui_files_scroll" className="absolute inset-0 overflow-auto py-1.5"
          onScroll={nav ? (event) => nav.noteScroll(event.currentTarget.scrollTop) : undefined}>{body}</div>
      </div>
      {recent.length > 0 && (
        <div className="border-border text-muted-foreground flex flex-wrap items-center gap-2 border-t px-3 py-2 text-[12.5px]">
          Recent:
          {recent.map((item) => (
            <button key={item} type="button" data-slot="aui_file_recent" onClick={() => openRecent(item)} title={item}
              aria-current={item === path ? "true" : undefined}
              className={cn("bg-muted/40 border-border rounded-full border px-2 font-mono text-xs", item === path && "border-[var(--aui-link-color)] text-foreground")}>
              {fileBaseName(item)}{item.endsWith("/") ? "/" : ""}
            </button>
          ))}
        </div>
      )}
    </div>
  );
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
  /** 0.5.8.9050: a file / folder clicked in a folder listing. */
  openFile?: (path: string) => void;
  openDir?: (path: string) => void;
  /** 0.5.8.9057: Back / Refresh, and where the listing reports its scroll and sort. */
  nav?: FilesTabNav;
}> = ({ state, setView, openRecent, canExpand = false, loadCsvPage, loadDocument, pdfjs, openFile, openDir, nav }) => {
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
    content = <MarkdownView content={result.content ?? ""} />;
  } else if (view === "rendered" && result.kind === "text" && result.render === "csv" && result.table) {
    content = <CsvGrid key={result.resolvedPath} path={current.path} table={result.table} bytes={result.bytes} loadPage={loadCsvPage} />;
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
        <SourceView current={current} result={result} />
      </>
    );
  } else {
    content = (
      <div className="text-muted-foreground flex flex-col gap-2 p-3 text-sm">
        <p>{result.note ?? (result.kind === "too_large" ? "This file is too large to preview." : "This is a binary file and cannot be previewed.")}</p>
        <OpenInRStudio path={current.path} />
      </div>
    );
  }
  const fullPath = ok?.resolvedPath ?? current.path;
  const showHtml = view === "rendered" && htmlContent !== null;
  const isCsv = view === "rendered" && ok?.kind === "text" && ok.render === "csv" && !!ok.table;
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
        {!showHtml && (isCsv || docView) && content}
        {!showHtml && !isCsv && !docView && (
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
