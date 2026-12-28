"use client";

// End-of-turn files card and the turn's file rows, moved out of
// file-preview-ui.tsx unchanged (0.5.9.9018).
import {
  createContext, useCallback, useMemo, useState, useSyncExternalStore, type FC, type ReactNode, type RefObject,
} from "react";
import { LoaderCircleIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { useShinyConfig } from "@/shiny-config-context";
import { useResolvedFileReference } from "@/file-reference";
import { useOpeningFile } from "@/hooks/use-opening-file";
import { fileBaseName, fileDirName } from "@/file-preview";
import {
  buildTurnRows, changedRowFor, isSensitivePath, layoutTurnFiles, mentionedNotChanged, turnTotals,
  type CommandCheck, type TurnFileRow, type TurnSection, type TurnSummary,
} from "@/turn-files";
import { stopViewportFollowing } from "@/viewport-bottom";
import { FileTypeTile, useFilePreview } from "./file-ui-common";
import { WidthWatchContext, useMiddleEllipsis, useWidthWatch } from "./middle-ellipsis";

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
