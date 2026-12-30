"use client";

// Files tab folder listing and Back button (moved from file-preview-ui.tsx, 0.5.9.9029).
import {
  memo, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type FC, type ReactNode, type RefObject,
} from "react";
import {
  ArrowLeftIcon, ChevronDownIcon, ChevronUpIcon, FolderOpenIcon, LoaderCircleIcon, RefreshCwIcon,
} from "lucide-react";
import { cn } from "@/lib/utils";
import { useShinyConfig } from "@/shiny-config-context";
import { fileBaseName, formatBytes, type DirListEntry, type DirListResult } from "@/file-preview";
import {
  DEFAULT_LIST_SORT, formatListDate, fullTime, nextListSort, sortListEntries, type ListSort, type ListSortKey,
} from "@/file-list";
import { projectRelative } from "@/file-menu";
import { fileMenuRowHandlers, useFileMenu } from "./file-context-menu";
import type { FilesTabNav } from "./file-preview-store";
import { FileTypeTile, iconButton, useFilePreview } from "./file-ui-common";
import { PathLine } from "./path-line";

/** 0.5.8.9057: back to the previous folder or file of the Files tab (Alt+Left in the drawer). */
export const BackButton: FC<{ nav?: FilesTabNav; canBack: boolean }> = ({ nav, canBack }) => nav ? (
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

export const DirListView: FC<{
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
