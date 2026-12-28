// Per-widget Files tab state (`useFilePreviewStore`) and its types, moved out of
// file-preview-ui.tsx unchanged (0.5.9.9018).
import { useCallback, useMemo, useRef, useState } from "react";
import {
  fileBaseName,
  type DirListResult, type FileChange, type FilePreviewResult, type FilePreviewScope, type FilePreviewView,
} from "@/file-preview";
import type { CsvPageResult } from "@/csv-preview";
import { inferHome, popHistory, pushHistory } from "@/files-tab-history";
import { DEFAULT_LIST_SORT, type ListSort } from "@/file-list";
import type { ConvertedView, LoadDocument } from "./document-preview-ui";
import type { DocumentViewResult } from "@/document-preview";
import type { DatasetViewResult } from "@/dataset-preview";
import type { FilePreviewOpenOptions } from "./file-ui-common";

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
  requestDataset?: (scope: FilePreviewScope, path: string, datasetId: string) => Promise<DatasetViewResult>;
};
export type LoadDataset = (path: string, datasetId: string) => Promise<DatasetViewResult>;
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
  // 0.5.9.9021: the first rows of a SAS dataset.
  const loadDataset = useCallback<LoadDataset>((path, datasetId) => {
    const target = scopeRef.current;
    if (!client?.requestDataset || !target) return Promise.resolve({ ok: false, error: "unavailable" });
    return client.requestDataset(target, path, datasetId);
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
  return { state, open, openDir, setView, reset, loadCsvPage, loadDocument, loadDataset, download, nav };
}
