"use client";

// 0.5.8.9003 (LOCAL-016): preview a file in the inspector's Files tab.
// Clicking a file NAME still opens it in RStudio (unchanged); the eye button on a
// tool card and "Preview ↗" on the end-of-turn card open this tab instead.
import {
  createContext, memo, useCallback, useContext, useEffect, useMemo, useRef, useState, useSyncExternalStore,
  type FC, type ReactNode,
} from "react";
import { createPortal } from "react-dom";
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
import {
  buildTurnRows, changedRowFor, isSensitivePath, layoutTurnFiles, mentionedNotChanged, turnTotals,
  type CommandCheck, type TurnFileRow, type TurnSection, type TurnSummary,
} from "@/turn-files";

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
export const FileTypeTile: FC<{ path: string; tone?: "edit" | "read" | "other" | "agent" | "shell"; className?: string; label?: string }> = ({ path, tone = "other", className, label }) => {
  const tile = fileTile(path, tone);
  return (
    <span aria-hidden="true" data-slot="aui_file_tile" data-tone={tone}
      className={cn("aui-tool-tile inline-flex size-6 shrink-0 items-center justify-center rounded-md font-mono text-[9.5px] font-semibold", className)}>
      {label ?? tile.label}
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
  if (!api?.enabled || !confirmed || !api.project || isSensitivePath(confirmed)) return null;
  return (
    <button type="button" data-slot="aui_file_preview_button" aria-label={`Preview ${path}`} title={`Preview ${path}`}
      onClick={() => api.open(path, { view: "full", change })}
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
  const rows = useMemo(
    () => (summary ? buildTurnRows(summary, agentFiles, check?.status === "ok" ? check.files : undefined, project) : []),
    [summary, agentFiles, check, project],
  );
  return { rows, check, project };
}

const Delta: FC<{ row: TurnFileRow }> = ({ row }) => (
  <span className="inline-flex items-center gap-1.5 text-xs whitespace-nowrap tabular-nums">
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
      onClick={() => api.open(row.path, row.change ? { view: "diff", change: row.change } : { view: "full" })}
      className={cn("aui-open-panel-chip rounded-full px-3 py-0.5 text-[12.5px] font-semibold whitespace-nowrap", className)}>
      Preview ↗
    </button>
  );
};

const RowName: FC<{ row: TurnFileRow; className?: string }> = ({ row, className }) => {
  const { onOpenFile } = useShinyConfig();
  const { open: openFile } = useOpeningFile(onOpenFile);
  const label = cn("text-foreground block max-w-full truncate text-start font-mono text-[13px] font-semibold", className);
  return onOpenFile ? (
    <button type="button" aria-label={`Open ${row.display} in RStudio`} data-open-file={row.path} title={row.path}
      onClick={() => openFile(row.path)} className={cn(label, "hover:text-[var(--aui-link-color)] hover:underline")}>
      {row.display}
    </button>
  ) : <span className={label} title={row.path}>{row.display}</span>;
};

const TurnFileLine: FC<{ row: TurnFileRow; tagged: boolean }> = ({ row, tagged }) => {
  const dir = fileDirName(row.display);
  return (
    <div data-slot="aui_turn_file" data-path={row.path} data-source={row.source}
      className="aui-turn-file border-border grid grid-cols-[30px_minmax(0,1fr)_auto_auto] items-center gap-2.5 px-3 py-2 [&+&]:border-t">
      <RowTile row={row} />
      <span className="flex min-w-0 items-center gap-2">
        <RowName row={row} className="min-w-0 shrink" />
        {tagged && row.source !== "edit" && (
          <span data-slot="aui_turn_file_tag" className="aui-turn-tag shrink-0">{row.source === "agent" ? row.agent ?? "agent" : "command"}</span>
        )}
        {!tagged && <span className="aui-turn-dir text-muted-foreground min-w-0 truncate font-mono text-xs">{dir ? `${dir}/` : "./"}</span>}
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
  const recheck = () => {
    if (currentThreadId && summary.bashKey) turnFiles?.store.recheck(currentThreadId, summary.bashKey);
  };
  return (
    <div data-slot="aui_turn_files_foot" data-check={check.status}
      className="text-muted-foreground bg-muted/30 border-border border-t px-3 py-2 text-xs">
      {check.status === "pending" ? <span className="inline-flex items-center gap-1.5"><LoaderCircleIcon className="size-3 animate-spin" aria-hidden="true" />Checking files changed by commands…</span>
        : check.status === "ok" ? <>Command changes found with git status at the end of the turn{secs(check.elapsedMs)}. Counts are against the last commit.</>
        : (
          <>
            {ran} Changes made by commands were not checked{check.status === "timeout"
              ? ": git status took longer than 3 s in this project." : " (git failed)."}{" "}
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
      className="border-border hover:border-[var(--aui-link-color)] rounded-full border px-2 font-mono text-xs">
      {fileBaseName(path)}
    </button>
  );
};

const MENTION_CHIPS_MAX = 8;

export const TurnFilesCard: FC<{ summary: TurnSummary | null | undefined }> = ({ summary }) => {
  const api = useFilePreview();
  const { rows, check, project } = useTurnFiles(summary);
  const [expanded, setExpanded] = useState(false);
  if (!api?.enabled || !summary) return null;
  const layout = layoutTurnFiles(rows);
  const totals = turnTotals(rows);
  const failedCheck = check?.status === "timeout" || check?.status === "error";
  if (layout.mode === "none" && !failedCheck) return null;
  const foot = <CommandFoot summary={summary} check={check} commandRows={totals.byCommands} />;
  const mentions = mentionedNotChanged(summary, rows, project).slice(0, MENTION_CHIPS_MAX);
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
        className="border-border bg-background flex flex-wrap items-center gap-2.5 rounded-xl border px-3 py-2">
        <RowTile row={row} />
        <span className="text-muted-foreground text-[13px]">Changed</span>
        <RowName row={row} className="inline-block w-auto min-w-0" />
        {row.source !== "edit" && <span className="aui-turn-tag">{row.source === "agent" ? row.agent ?? "agent" : "command"}</span>}
        <Delta row={row} />
        <RowPreview row={row} className="ms-auto" />
        {check?.status === "ok" && row.source === "command" && (
          <span className="text-muted-foreground basis-full text-xs">Found with git status{secs(check.elapsedMs)}; counts are against the last commit.</span>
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
            <button type="button" data-slot="aui_turn_files_more" aria-expanded={expanded} onClick={() => setExpanded((value) => !value)}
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
    <section data-slot="aui_turn_files" data-layout={layout.mode} aria-label="Files changed in this turn" className="my-3 grid gap-2">
      {body}
      {mentions.length > 0 && (
        <div data-slot="aui_turn_mentions" className="aui-turn-mentions text-muted-foreground flex flex-wrap items-center gap-1.5 text-xs">
          <span>Mentioned, not changed:</span>
          {mentions.map((path) => <MentionChip key={path} path={path} rows={rows} project={project} />)}
        </div>
      )}
    </section>
  );
};

// ── inline file reference: eye, changed dot, hover card ─────────────────────
const CARD_OPEN_DELAY = 400;
const CARD_CLOSE_DELAY = 200;

/**
 * Wraps a confirmed inline reference (the `<code>` keeps its click = open in
 * RStudio). The eye button shows on hover / keyboard focus and opens the Files
 * preview; the hover card names the file, says whether this turn changed it and
 * offers Preview / Open in RStudio.
 */
export const InlineFileRef: FC<{
  path: string; resolved: string; line?: number;
  render: (changed: TurnFileRow | undefined) => ReactNode;
}> = ({ path, resolved, line, render }) => {
  const api = useFilePreview();
  const refs = useContext(TurnRefsContext);
  const { onOpenFile } = useShinyConfig();
  const { open: openFile } = useOpeningFile(onOpenFile);
  const changed = refs ? changedRowFor(refs.rows, resolved, path, refs.project) : undefined;
  const canPreview = !!api?.enabled && !!api.project && !isSensitivePath(resolved);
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
  const preview = () => { setCard(null); api?.open(resolved, changed?.change ? { view: "diff", change: changed.change, line } : { view: "full", line }); };
  const status = !refs ? null : changed
    ? <>{changed.added != null && <span className="text-green-700">+{changed.added}</span>} {changed.removed != null && changed.removed > 0 && <span className="text-red-700">−{changed.removed}</span>} · changed this turn</>
    : "not changed this turn";
  return (
    <span ref={wrapRef} data-slot="aui_file_ref" data-turn-changed={changed ? "true" : undefined}
      className="aui-file-ref-wrap relative inline"
      onMouseEnter={() => show(CARD_OPEN_DELAY)} onMouseLeave={() => hide(CARD_CLOSE_DELAY)}
      onFocus={() => show(0)}
      onBlur={(event) => { if (!event.currentTarget.contains(event.relatedTarget as Node | null)) hide(CARD_CLOSE_DELAY); }}
      onKeyDown={(event) => { if (event.key === "Escape" && card) { event.stopPropagation(); clear(); setCard(null); } }}>
      {render(changed)}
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
            {onOpenFile && (
              <button type="button" data-slot="aui_file_ref_card_open" onClick={() => { setCard(null); openFile(resolved, line); }}
                className="aui-web-link-color text-[12.5px] font-medium hover:underline">Open in RStudio</button>
            )}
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
