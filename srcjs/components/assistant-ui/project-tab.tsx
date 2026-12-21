"use client";

// 0.5.8.9011: the inspector's Project tab. A lazily loaded file tree of the
// conversation's project; clicking a file previews it in the Files tab, the row's
// button opens it in RStudio. Only the rows in view are rendered.
import { memo, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore, type FC } from "react";
import {
  ChevronDownIcon, ChevronRightIcon, ExternalLinkIcon, LinkIcon, LoaderCircleIcon, LockIcon, RefreshCwIcon, SearchIcon, XIcon,
} from "lucide-react";
import { cn } from "@/lib/utils";
import { useShinyConfig } from "@/shiny-config-context";
import { useOpeningFile } from "@/hooks/use-opening-file";
import {
  flattenTree, joinProjectPath, visibleRange,
  type ProjectSearchEntry, type ProjectTreeScope, type ProjectTreeStore, type TreeRow,
} from "@/project-tree";
import { FileTypeTile } from "./file-preview-ui";
import { fileMenuRowHandlers, useFileMenu } from "./file-context-menu";
import { formatTreeTime, fullTime } from "@/file-list";

export const PROJECT_ROW_HEIGHT = 26;
/** Below this tree width the row dates are hidden (a width read by the viewport's observer,
 *  not a CSS container query: a size container on the 2000-row tree cost layout time). */
export const DATES_MIN_WIDTH = 360; // 0.5.8.9056: was 300; the default 320 px drawer shows names only.
const INDENT = 14;

const ERROR_TEXT: Record<string, string> = {
  no_project: "This conversation has no project folder.",
  not_found: "Folder not found.",
  outside_project: "This folder is outside the project.",
  invalid_path: "Invalid folder path.",
  timeout: "Listing the folder timed out.",
  unavailable: "File search is unavailable.",
};
const errorText = (code?: string) => ERROR_TEXT[code ?? ""] ?? `Could not list the folder${code ? ` (${code})` : ""}.`;

const OpenButton: FC<{ path: string; name: string }> = ({ path, name }) => {
  const { onOpenFile } = useShinyConfig();
  const { opening, failed, open } = useOpeningFile(onOpenFile);
  if (!onOpenFile) return null;
  return (
    <button type="button" data-slot="aui_project_open_rstudio" aria-label={`Open ${name} in RStudio`} title="Open in RStudio"
      onClick={(event) => { event.stopPropagation(); open(path); }}
      className={cn("text-muted-foreground hover:text-foreground hover:bg-muted invisible shrink-0 rounded p-0.5 group-hover:visible group-focus-within:visible",
        (opening || failed) && "visible", failed && "text-destructive")}>
      {opening ? <LoaderCircleIcon className="size-3.5 animate-spin" aria-hidden="true" /> : <ExternalLinkIcon className="size-3.5" aria-hidden="true" />}
    </button>
  );
};

// 0.5.8.9055: rows join their classes without tailwind-merge (`cn`): nothing in them
// conflicts, and twMerge per visible row was measurable when a 2000-entry folder opened.
const join = (...parts: Array<string | false | null | undefined>) => parts.filter(Boolean).join(" ");

const fileTitle = (entry: { path: string; sensitive?: boolean }, outside?: boolean, broken?: boolean) =>
  entry.sensitive ? `${entry.path}: may hold credentials, not previewed`
    : outside ? `${entry.path}: link to a location outside the project`
      : broken ? `${entry.path}: broken link` : entry.path;

const EntryRow: FC<{
  row: Extract<TreeRow, { kind: "entry" }>; root: string; revealed?: boolean;
  onToggle: (path: string) => void; onPreview: (path: string) => void;
}> = memo(({ row, root, revealed, onToggle, onPreview }) => {
  const { entry, depth, expanded } = row;
  const dir = entry.type === "dir";
  const absolute = joinProjectPath(root, entry.path);
  const previewable = !dir && !entry.sensitive && !entry.outside && !entry.broken;
  const activate = () => { if (dir) onToggle(entry.path); else if (previewable) onPreview(absolute); };
  // 0.5.8.9055: right click / Shift+F10 / ContextMenu key open the shared file menu.
  const menu = fileMenuRowHandlers(useFileMenu(), () => ({
    kind: dir ? "dir" : "file", path: absolute, projectPath: entry.path, sensitive: entry.sensitive,
  }), "project");
  return (
    <div role="treeitem" aria-level={depth + 1} aria-expanded={dir ? expanded : undefined}
      aria-disabled={!dir && !previewable ? true : undefined}
      data-slot="aui_project_row" data-path={entry.path} data-type={entry.type}
      data-sensitive={entry.sensitive ? "true" : undefined} data-outside={entry.outside ? "true" : undefined}
      data-ignored={entry.ignored ? "true" : undefined} data-hidden={entry.hidden ? "true" : undefined}
      data-revealed={revealed ? "true" : undefined}
      tabIndex={0} title={fileTitle(entry, entry.outside, entry.broken)}
      onClick={activate} onContextMenu={menu.onContextMenu}
      onKeyDown={(event) => {
        if (menu.onMenuKey(event)) return;
        if (event.key === "Enter" || event.key === " ") { event.preventDefault(); activate(); }
      }}
      style={{ height: PROJECT_ROW_HEIGHT, paddingInlineStart: 4 + depth * INDENT }}
      className={join("group hover:bg-muted/70 focus-visible:bg-muted mx-1 flex cursor-pointer items-center gap-1.5 rounded-md pe-1.5 text-[12.5px] outline-none",
        !dir && !previewable && "cursor-default",
        revealed && "bg-blue-500/10 shadow-[inset_3px_0_0_var(--aui-link-color)]")}>
      <span className="text-muted-foreground flex size-3.5 shrink-0 items-center justify-center">
        {dir ? (expanded ? <ChevronDownIcon className="size-3.5" /> : <ChevronRightIcon className="size-3.5" />) : null}
      </span>
      <FileTypeTile path={entry.name} size={20} dir={dir} open={dir && expanded} sensitive={!dir && entry.sensitive}
        dim={entry.hidden || entry.ignored} />
      <span data-slot="aui_project_name" className={join("min-w-0 flex-1 truncate", dir && "font-medium",
        entry.hidden && !entry.ignored && "text-muted-foreground", entry.ignored && "opacity-50")}>
        {entry.name}{dir ? "/" : ""}
      </span>
      {entry.link && <LinkIcon className="text-muted-foreground size-3 shrink-0" aria-label={entry.outside ? "Link outside the project" : "Link"} />}
      {entry.sensitive && dir && <LockIcon data-slot="aui_project_sensitive" className="size-3 shrink-0 text-amber-600" aria-label="May hold credentials" />}
      {!dir && !entry.outside && !entry.broken && <OpenButton path={absolute} name={entry.name} />}
      {entry.mtime !== undefined && (
        <time data-slot="aui_project_mtime" dateTime={new Date(entry.mtime).toISOString()} title={fullTime(entry.mtime)}
          className={join("aui-project-mtime text-muted-foreground shrink-0 text-[11px] whitespace-nowrap tabular-nums", entry.ignored && "opacity-50")}>
          {formatTreeTime(entry.mtime)}
        </time>
      )}
    </div>
  );
});
EntryRow.displayName = "EntryRow";

const StatusRow: FC<{ row: Exclude<TreeRow, { kind: "entry" }>; onMore: (dir: string) => void; onShowHidden: () => void }> = ({ row, onMore, onShowHidden }) => {
  const style = { height: PROJECT_ROW_HEIGHT, paddingInlineStart: 6 + row.depth * INDENT + 20 };
  const base = "text-muted-foreground flex items-center gap-1.5 pe-2 text-xs";
  if (row.kind === "loading") {
    return <div data-slot="aui_project_loading" style={style} className={base}><LoaderCircleIcon className="size-3 animate-spin" aria-hidden="true" />Loading…</div>;
  }
  if (row.kind === "error") return <div role="alert" style={style} className={cn(base, "text-destructive")}>{errorText(row.error)}</div>;
  if (row.kind === "more") {
    return (
      <div style={style} className={base}>
        <button type="button" data-slot="aui_project_more" disabled={row.loading} onClick={() => onMore(row.dir)}
          className="aui-web-link-color hover:underline">
          {row.loading ? "Loading…" : `Show more (${row.remaining.toLocaleString()} left)`}
        </button>
      </div>
    );
  }
  return (
    <div style={style} className={base}>
      <button type="button" data-slot="aui_project_hidden_note" onClick={onShowHidden} className="hover:underline">
        {row.count.toLocaleString()} hidden {row.count === 1 ? "item" : "items"}
      </button>
    </div>
  );
};

const SearchRow: FC<{ entry: ProjectSearchEntry; absolute: string; onPreview: (path: string) => void }> = ({ entry, absolute, onPreview }) => {
  const menu = fileMenuRowHandlers(useFileMenu(), () => ({
    kind: "file", path: absolute, projectPath: entry.path, sensitive: entry.sensitive,
  }), "project");
  return (
    <div role="listitem" tabIndex={0} data-slot="aui_project_search_row" data-path={entry.path}
      data-sensitive={entry.sensitive ? "true" : undefined} title={fileTitle(entry)}
      onClick={() => { if (!entry.sensitive) onPreview(absolute); }} onContextMenu={menu.onContextMenu}
      onKeyDown={(event) => { if (menu.onMenuKey(event)) return; if (event.key === "Enter" && !entry.sensitive) onPreview(absolute); }}
      className={cn("group hover:bg-muted/70 mx-1 flex cursor-pointer items-center gap-2 rounded-md px-2 py-1 text-[12.5px]", entry.sensitive && "cursor-default")}>
      <FileTypeTile path={entry.name} size={20} sensitive={entry.sensitive} />
      <span className="min-w-0 flex-1">
        <span className="block truncate">{entry.name}</span>
        {entry.dir && <span className="text-muted-foreground block truncate font-mono text-[11px]">{entry.dir}</span>}
      </span>
      <OpenButton path={absolute} name={entry.name} />
    </div>
  );
};

const SearchResults: FC<{ root: string | null; state: NonNullable<ReturnType<ProjectTreeStore["get"]>["search"]>; onPreview: (path: string) => void }> = ({ root, state, onPreview }) => (
  <div data-slot="aui_project_search_results" role="list" className="py-1">
    {state.status === "loading" && state.entries.length === 0 && (
      <p className="text-muted-foreground flex items-center gap-2 px-3 py-2 text-xs"><LoaderCircleIcon className="size-3 animate-spin" aria-hidden="true" />Searching…</p>
    )}
    {state.status === "error" && <p role="alert" className="text-destructive px-3 py-2 text-xs">{errorText(state.error)}</p>}
    {state.status === "ready" && state.entries.length === 0 && <p className="text-muted-foreground px-3 py-2 text-xs">No matching files.</p>}
    {root && state.entries.map((entry: ProjectSearchEntry) => {
      const absolute = joinProjectPath(root, entry.path);
      return (
        <SearchRow key={entry.path} entry={entry} absolute={absolute} onPreview={onPreview} />
      );
    })}
    {state.status === "ready" && (state.truncated || state.incomplete) && (
      <p data-slot="aui_project_search_note" className="text-muted-foreground border-border mx-3 mt-1 border-t pt-1.5 text-xs">
        {state.incomplete ? "Results incomplete: the file index stopped at its size or time limit." : "Showing the first matches. Type more to narrow."}
      </p>
    )}
  </div>
);

function useViewport() {
  const ref = useRef<HTMLDivElement>(null);
  // 0.5.8.9055: `width` (the same observer) hides the row dates below DATES_MIN_WIDTH.
  const [view, setView] = useState({ top: 0, height: 600, width: 1000 });
  useLayoutEffect(() => {
    const element = ref.current;
    if (!element) return undefined;
    const update = () => setView({ top: element.scrollTop, height: element.clientHeight || 600, width: element.clientWidth || 1000 });
    update();
    if (typeof ResizeObserver === "undefined") return undefined;
    const observer = new ResizeObserver(update);
    observer.observe(element);
    return () => observer.disconnect();
  }, []);
  const onScroll = useCallback(() => {
    const element = ref.current;
    if (element) setView((previous) => ({ ...previous, top: element.scrollTop, height: element.clientHeight || 600 }));
  }, []);
  return { ref, view, onScroll };
}

export const ProjectTab: FC<{
  store: ProjectTreeStore;
  scope: ProjectTreeScope;
  onPreview: (absolutePath: string) => void;
}> = ({ store, scope, onPreview }) => {
  const project = scope.project;
  const state = useSyncExternalStore(store.subscribe, () => store.get(project), () => store.get(project));
  const scopeRef = useRef(scope);
  scopeRef.current = scope;
  useEffect(() => { if (project) store.ensure(scopeRef.current); }, [store, project]);
  const [query, setQuery] = useState(state.search?.query ?? "");
  useEffect(() => {
    if (!project) return undefined;
    const timer = setTimeout(() => store.search(scopeRef.current, query), query.trim() ? 200 : 0);
    return () => clearTimeout(timer);
  }, [store, project, query, state.showHidden]);
  const rows = useMemo(() => flattenTree(state), [state]);
  const { ref, view, onScroll } = useViewport();
  const range = visibleRange(rows.length, PROJECT_ROW_HEIGHT, view.top, view.height);
  const onToggle = useCallback((path: string) => store.toggle(scopeRef.current, path), [store]);
  const onMore = useCallback((dir: string) => store.loadMore(scopeRef.current, dir), [store]);
  const showHidden = useCallback(() => store.setShowHidden(scopeRef.current, true), [store]);
  // 0.5.8.9046: a folder reference asked for `state.focus`: leave the filter, then scroll
  // to its row once the listings reach it (each request scrolls once).
  const focus = state.focus;
  const scrolledSeq = useRef(0);
  const [revealed, setRevealed] = useState<string | null>(null);
  useEffect(() => { if (focus) { setQuery(""); setRevealed(focus.path); } }, [focus]);
  useEffect(() => {
    const element = ref.current;
    if (!focus || !element || scrolledSeq.current === focus.seq) return;
    const index = focus.path === "" ? 0 : rows.findIndex((row) => row.kind === "entry" && row.entry.path === focus.path);
    if (index < 0) {
      // Not in a fully listed parent: it is git-ignored, so show hidden & ignored items once.
      const parent = state.dirs.get(focus.path.split("/").slice(0, -1).join("/"));
      if (!state.showHidden && parent?.status === "ready" && parent.nextCursor === null) {
        store.setShowHidden(scopeRef.current, true);
      }
      return;
    }
    scrolledSeq.current = focus.seq;
    element.scrollTop = Math.max(0, index * PROJECT_ROW_HEIGHT - Math.floor((element.clientHeight || 600) / 3));
    onScroll();
  }, [focus, rows, ref, onScroll, state, store]);
  if (!project) {
    return <p data-slot="aui_project_empty" className="text-muted-foreground p-3 text-sm">This conversation has no project folder.</p>;
  }
  const root = state.root;
  const searching = query.trim() !== "" && state.search !== null;
  return (
    <div data-slot="aui_project_tab" className="flex h-full min-h-0 flex-col">
      <div className="border-border flex flex-col gap-1.5 border-b px-3 py-2">
        <div className="flex items-center gap-2">
          <b className="min-w-0 flex-1 truncate font-mono text-[13px]" title={root ?? project}>{(root ?? project).split("/").filter(Boolean).pop() ?? project}</b>
          <button type="button" data-slot="aui_project_refresh" aria-label="Refresh" title="Refresh"
            onClick={() => { store.refresh(scopeRef.current); if (query.trim()) store.search(scopeRef.current, query); }}
            className="text-muted-foreground hover:text-foreground hover:bg-muted rounded-md p-1">
            <RefreshCwIcon className="size-3.5" aria-hidden="true" />
          </button>
        </div>
        <div className="border-border bg-background flex items-center gap-1.5 rounded-md border px-2">
          <SearchIcon className="text-muted-foreground size-3.5 shrink-0" aria-hidden="true" />
          <input type="text" data-slot="aui_project_filter" aria-label="Filter files by name" placeholder="Filter files by name"
            value={query} onChange={(event) => setQuery(event.target.value)}
            onKeyDown={(event) => { if (event.key === "Escape" && query) { event.preventDefault(); setQuery(""); } }}
            className="min-w-0 flex-1 bg-transparent py-1 text-[13px] outline-none" />
          {query && (
            <button type="button" aria-label="Clear filter" onClick={() => setQuery("")} className="text-muted-foreground hover:text-foreground">
              <XIcon className="size-3.5" aria-hidden="true" />
            </button>
          )}
        </div>
        <label className="text-muted-foreground flex items-center gap-1.5 text-xs">
          <input type="checkbox" data-slot="aui_project_show_hidden" checked={state.showHidden}
            onChange={(event) => store.setShowHidden(scopeRef.current, event.target.checked)} />
          Show hidden &amp; ignored
        </label>
      </div>
      <div ref={ref} onScroll={onScroll} data-slot="aui_project_body" className="min-h-0 flex-1 overflow-auto">
        {searching ? (
          <SearchResults root={root} state={state.search!} onPreview={onPreview} />
        ) : (
          <div role="tree" aria-label="Project files" data-slot="aui_project_tree" data-rows={rows.length}
            data-narrow={view.width < DATES_MIN_WIDTH ? "true" : undefined}
            style={{ height: rows.length * PROJECT_ROW_HEIGHT, position: "relative" }}>
            <div style={{ position: "absolute", insetInline: 0, top: range.start * PROJECT_ROW_HEIGHT }}>
              {rows.slice(range.start, range.end).map((row) => row.kind === "entry"
                ? <EntryRow key={row.key} row={row} root={root ?? project} revealed={revealed === row.entry.path}
                    onToggle={onToggle} onPreview={onPreview} />
                : <StatusRow key={row.key} row={row} onMore={onMore} onShowHidden={showHidden} />)}
            </div>
          </div>
        )}
      </div>
    </div>
  );
};

