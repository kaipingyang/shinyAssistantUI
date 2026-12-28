// 0.5.8.9003 (LOCAL-016): file preview in the inspector's Files tab.
// Pure helpers (diffs, per-turn file changes, file type tiles) plus the request
// client that talks to R (`<id>_file_preview` → `<id>:file-preview`).
import { parseHtmlMount, type HtmlMount } from "./html-preview";
import { turnSegments, type Turn } from "./turn-segments";
import type { CsvPageResult } from "./csv-preview";
import { parseDocumentInfo, parseDocumentView, type DocumentInfo, type DocumentViewResult } from "./document-preview";
import { DATASET_TIMEOUT_MS, parseDatasetInfo, parseDatasetView, type DatasetInfo, type DatasetViewResult } from "./dataset-preview";

export type FilePreviewScope = { threadId: string; project?: string };
export type FilePreviewRequest = FilePreviewScope & {
  version: 1; requestId: string; path: string;
  /** 0.5.8.9032: "page" asks for the CSV/TSV rows that start at byte offset `cursor`.
   *  0.5.8.9050: "list" asks for one level of a folder (R `.dir_list_read()`). */
  op?: "page" | "list" | "document" | "dataset"; cursor?: number;
  /** 0.5.9.9014: `op: "document"` asks for one converted view of a confirmed document. */
  documentId?: string; view?: "pdf" | "pages" | "html"; page?: number;
  /** 0.5.9.9021: `op: "dataset"` asks for the first rows of a confirmed SAS dataset. */
  datasetId?: string;
};
/** 0.5.8.9050: one entry of a folder listing (stat only; `sensitive` files are never previewed). */
export type DirListEntry = { name: string; dir: boolean; size?: number; mtime?: number; sensitive?: true };
export type DirListResult =
  | { ok: true; path: string; resolvedPath: string; entries: DirListEntry[]; total: number; truncated: boolean }
  | { ok: false; path: string; error: string; detail?: string };
export const DIR_LIST_MAX = 500;
export type FilePreviewKind = "text" | "image" | "binary" | "too_large" | "document" | "dataset";
/** 0.5.8.9030: how a text file can be rendered (R decides from the extension and size). */
export type FilePreviewRender = "html" | "markdown" | "csv";
/**
 * CSV/TSV grid read by R: header, the first rows, the total when it was cheap to count,
 * and the cursor of the next page (0.5.8.9032) when the file has more rows.
 */
export type FilePreviewTable = { columns: string[]; rows: string[][]; shown: number; totalRows?: number; nextCursor?: number };
export type FilePreviewResult =
  | { ok: true; path: string; resolvedPath: string; kind: FilePreviewKind; content?: string;
      lines?: number; totalLines?: number; truncated?: boolean; dataUri?: string; bytes?: number;
      render?: FilePreviewRender; large?: boolean; table?: FilePreviewTable;
      /** 0.5.8.9035: session-only link from R (`session$registerDataObj`) that streams the file. */
      downloadUrl?: string;
      /** 0.5.9.9014: RTF / DOCX / DOC / PDF (`kind: "document"`), and a one-line note from R. */
      document?: DocumentInfo; note?: string;
      /** 0.5.9.9021: a SAS dataset (`kind: "dataset"`), read on request (R/dataset-preview.R). */
      dataset?: DatasetInfo;
      /** 0.5.9.9022: text that is not UTF-8, decoded by R from this encoding (R/file-sniff.R). */
      encoding?: string;
      /** 0.5.9.9016: R's static mount of a rendered HTML file's folder (R/html-preview.R). */
      html?: HtmlMount | null }
  | { ok: false; path: string; error: string; detail?: string };

export type DiffLine = { kind: "ctx" | "add" | "del"; text: string };
export type FileChange = {
  path: string;
  added: number;
  removed: number;
  created: boolean;
  /** One hunk per successful Edit/Write, in order. */
  hunks: DiffLine[][];
  /** Lines (text) the turn wrote, used to highlight them in the full view. */
  writtenLines: string[];
};

const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);
const str = (value: unknown): string | null => (typeof value === "string" ? value : null);
const splitLines = (text: string): string[] => (text === "" ? [] : text.replace(/\n$/, "").split("\n"));

/** Calls of `lineDiff` so far (tests check that unchanged tool calls are not diffed again). */
export const diffStats = { calls: 0 };

/** Line diff (LCS); large inputs fall back to "all removed, all added" around a common prefix/suffix. */
export function lineDiff(oldText: string, newText: string): DiffLine[] {
  diffStats.calls++;
  const a = splitLines(oldText);
  const b = splitLines(newText);
  let start = 0;
  while (start < a.length && start < b.length && a[start] === b[start]) start++;
  let endA = a.length;
  let endB = b.length;
  while (endA > start && endB > start && a[endA - 1] === b[endB - 1]) { endA--; endB--; }
  const head = a.slice(0, start).map((text): DiffLine => ({ kind: "ctx", text }));
  const tail = a.slice(endA).map((text): DiffLine => ({ kind: "ctx", text }));
  const ma = a.slice(start, endA);
  const mb = b.slice(start, endB);
  let middle: DiffLine[];
  if (ma.length * mb.length > 250_000) {
    middle = [...ma.map((text): DiffLine => ({ kind: "del", text })), ...mb.map((text): DiffLine => ({ kind: "add", text }))];
  } else {
    const n = ma.length; const m = mb.length;
    const dp: number[][] = Array.from({ length: n + 1 }, () => new Array<number>(m + 1).fill(0));
    for (let i = n - 1; i >= 0; i--) {
      for (let j = m - 1; j >= 0; j--) {
        dp[i][j] = ma[i] === mb[j] ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
    middle = [];
    let i = 0; let j = 0;
    while (i < n || j < m) {
      if (i < n && j < m && ma[i] === mb[j]) { middle.push({ kind: "ctx", text: ma[i] }); i++; j++; }
      // On a tie remove first, so a changed block reads "− old" then "+ new".
      else if (i < n && (j >= m || dp[i + 1][j] >= dp[i][j + 1])) { middle.push({ kind: "del", text: ma[i] }); i++; }
      else { middle.push({ kind: "add", text: mb[j] }); j++; }
    }
  }
  return [...head, ...middle, ...tail];
}

const EDIT_TOOLS = new Set(["Edit", "MultiEdit", "Write", "NotebookEdit"]);
export const PREVIEW_TOOLS = new Set(["Read", "NotebookRead", ...EDIT_TOOLS]);

/** The file a tool call works on, or null. */
export function toolFilePath(args: unknown): string | null {
  if (!record(args)) return null;
  for (const key of ["file_path", "notebook_path", "path"]) {
    const value = args[key];
    if (typeof value === "string" && value) return value;
  }
  return null;
}

const resultText = (result: unknown): string => {
  if (typeof result === "string") return result;
  if (Array.isArray(result)) {
    return result.map((block) => (record(block) && typeof block.text === "string" ? block.text : "")).join("\n");
  }
  if (record(result) && typeof result.text === "string") return result.text;
  return "";
};

type ToolPart = { type?: unknown; toolName?: unknown; args?: unknown; result?: unknown; isError?: unknown; artifact?: unknown };

/** True when a finished tool call succeeded. */
export function toolSucceeded(part: ToolPart): boolean {
  if (part.result === undefined || part.isError === true) return false;
  if (record(part.artifact) && part.artifact.isError === true) return false;
  const text = resultText(part.result);
  return !/<tool_use_error>|^(Error|Interrupted|Session ended)\b/.test(text.trim());
}

type Hunk = { lines: DiffLine[]; added: number; removed: number; written: string[] };
// 0.5.8.9024: the diffs of one tool call, keyed by its args object (kept as is from one
// store update to the next), so Files tab, turn card and tool card share one diff.
const hunkCache = new WeakMap<object, { tool: string; hunks: Hunk[] }>();

function toolHunks(tool: string, args: Record<string, unknown>): Hunk[] {
  const hit = hunkCache.get(args);
  if (hit && hit.tool === tool) return hit.hunks;
  const pairs: Array<[string, string]> = [];
  if (tool === "Edit") {
    const o = str(args.old_string); const n = str(args.new_string);
    if (o !== null && n !== null) pairs.push([o, n]);
  } else if (tool === "MultiEdit" && Array.isArray(args.edits)) {
    for (const edit of args.edits) {
      if (!record(edit)) continue;
      const o = str(edit.old_string); const n = str(edit.new_string);
      if (o !== null && n !== null) pairs.push([o, n]);
    }
  } else if (tool === "Write") {
    const content = str(args.content);
    if (content !== null) pairs.push(["", content]);
  } else if (tool === "NotebookEdit") {
    const source = str(args.new_source);
    if (source !== null) pairs.push(["", source]);
  }
  const hunks = pairs.map(([o, n]): Hunk => {
    const lines = lineDiff(o, n);
    const hunk: Hunk = { lines, added: 0, removed: 0, written: [] };
    for (const line of lines) {
      if (line.kind === "add") { hunk.added++; hunk.written.push(line.text); }
      else if (line.kind === "del") hunk.removed++;
    }
    return hunk;
  });
  hunkCache.set(args, { tool, hunks });
  return hunks;
}

/** Aggregate the successful Edit/Write calls of one turn by file, in first-touch order. */
export function fileChangesFromParts(parts: readonly ToolPart[]): FileChange[] {
  const byPath = new Map<string, FileChange>();
  for (const part of parts) {
    const tool = str(part.toolName);
    if (part.type !== "tool-call" || !tool || !EDIT_TOOLS.has(tool) || !toolSucceeded(part)) continue;
    const path = toolFilePath(part.args);
    if (!path || !record(part.args)) continue;
    let change = byPath.get(path);
    if (!change) {
      change = { path, added: 0, removed: 0, created: false, hunks: [], writtenLines: [] };
      byPath.set(path, change);
    }
    if (tool === "Write" && /created/i.test(resultText(part.result)) && change.hunks.length === 0) change.created = true;
    for (const hunk of toolHunks(tool, part.args)) {
      change.hunks.push(hunk.lines);
      change.added += hunk.added;
      change.removed += hunk.removed;
      for (const line of hunk.written) change.writtenLines.push(line);
    }
  }
  return [...byPath.values()];
}

// 0.5.8.9024: cached per turn content (see turn-segments.ts), not per messages array.
const turnChangesCache = new WeakMap<Turn, FileChange[]>();

/**
 * Changes of the turn that ends at `messageId` (the last assistant row before the next
 * user message or the end). Null when that row does not end a turn, the turn is still
 * running, or nothing was changed.
 */
export function turnFileChanges(messages: readonly unknown[], messageId: string, running: boolean): FileChange[] | null {
  const segments = turnSegments(messages);
  const turn = segments.byId.get(messageId);
  if (!turn || turn.endId !== messageId) return null;
  let changes = turnChangesCache.get(turn);
  if (!changes) {
    changes = fileChangesFromParts(turn.parts);
    turnChangesCache.set(turn, changes);
  }
  if (!changes.length) return null;
  if (running && segments.lastAssistantId === messageId) return null;
  return changes;
}

// 0.5.8.9055: one tile for every file list (Changed card, Project tab, Files tab). With an
// action tone (edit / read / agent / shell) the tile keeps that colour; without one the
// colour follows the file type (`kind`, CSS `data-kind`). Folders and credential files
// draw a glyph instead of a label. Lookups return shared frozen objects, so rows can
// call them on every render without allocating.
export type FileTileTone = "edit" | "read" | "other" | "agent" | "shell";
export type FileTileKind =
  | "r" | "rmd" | "py" | "md" | "csv" | "json" | "yml" | "js" | "html" | "css" | "sql" | "sh" | "txt"
  | "img" | "pdf" | "rds" | "zip" | "pkg" | "file" | "dir" | "key";
export type FileTile = { label: string; tone: FileTileTone; kind: FileTileKind };
export type EntryTile = { kind: FileTileKind; label: string | null; icon: "folder" | "folder-open" | "lock" | null };
const TILE_BY_EXT: Record<string, [string, FileTileKind]> = {
  r: ["R", "r"], rmd: ["RMD", "rmd"], qmd: ["QMD", "rmd"], py: ["PY", "py"], md: ["MD", "md"],
  csv: ["CSV", "csv"], tsv: ["CSV", "csv"], json: ["{}", "json"], yml: ["YML", "yml"], yaml: ["YML", "yml"],
  js: ["JS", "js"], jsx: ["JS", "js"], mjs: ["JS", "js"], ts: ["TS", "js"], tsx: ["TS", "js"], mts: ["TS", "js"],
  html: ["HTML", "html"], htm: ["HTML", "html"], css: ["CSS", "css"], sql: ["SQL", "sql"], sh: ["SH", "sh"],
  txt: ["TXT", "txt"], log: ["LOG", "txt"],
  png: ["IMG", "img"], jpg: ["IMG", "img"], jpeg: ["IMG", "img"], gif: ["IMG", "img"], svg: ["IMG", "img"], webp: ["IMG", "img"],
  pdf: ["PDF", "pdf"], rds: ["RDS", "rds"], rdata: ["RDS", "rds"], rda: ["RDS", "rds"],
  zip: ["ZIP", "zip"], gz: ["ZIP", "zip"], tgz: ["ZIP", "zip"], tar: ["ZIP", "zip"],
};
/** R package metadata files, matched by exact base name. */
const PKG_FILES = new Set(["DESCRIPTION", "NAMESPACE"]);
/**
 * Type colours (light tint, deep label; each pair >= 4.5:1). Mirrors the `--aui-kind-*`
 * variables in globals.css, which are the ones the page uses; kept here for the test.
 */
export const TILE_KIND_COLORS: Record<FileTileKind, { bg: string; fg: string }> = {
  r: { bg: "#E6EFFC", fg: "#1D4ED8" }, rmd: { bg: "#DDEDF0", fg: "#2B6A78" }, py: { bg: "#ECF5DD", fg: "#3F6212" },
  md: { bg: "#ECEEFE", fg: "#4338CA" }, csv: { bg: "#DEF5EE", fg: "#0F7A5C" }, json: { bg: "#F4E8FD", fg: "#8E35C9" },
  yml: { bg: "#E1F4FB", fg: "#0B6B8F" }, js: { bg: "#FEF9C3", fg: "#854D0E" }, html: { bg: "#FFEDD5", fg: "#9A3412" },
  css: { bg: "#E0F2FE", fg: "#075985" }, sql: { bg: "#FFE4E6", fg: "#9F1239" }, sh: { bg: "#ECEFF3", fg: "#3D4656" },
  txt: { bg: "#EEF0F3", fg: "#5B6474" }, img: { bg: "#FCE7F3", fg: "#BE185D" }, pdf: { bg: "#FEE2E2", fg: "#B91C1C" },
  rds: { bg: "#DBEAFE", fg: "#1D4ED8" }, zip: { bg: "#F3EADF", fg: "#7C4A1E" }, pkg: { bg: "#E6EFFC", fg: "#1D4ED8" },
  file: { bg: "#EEF0F3", fg: "#5B6474" }, dir: { bg: "#FEF3C7", fg: "#92400E" }, key: { bg: "#FEE2E2", fg: "#B91C1C" },
};
export const fileExtension = (path: string): string => {
  const base = path.split(/[\\/]/).pop() ?? "";
  const dot = base.lastIndexOf(".");
  return dot > 0 ? base.slice(dot + 1).toLowerCase() : "";
};
const typeOf = (path: string): [string, FileTileKind] => {
  const base = path.replace(/[\\/]+$/, "").split(/[\\/]/).pop() ?? "";
  if (PKG_FILES.has(base)) return ["PKG", "pkg"];
  return TILE_BY_EXT[fileExtension(base)] ?? ["FILE", "file"];
};
const fileTiles = new Map<string, FileTile>();
export function fileTile(path: string, tone: FileTileTone = "other"): FileTile {
  const [label, kind] = typeOf(path);
  const key = `${tone}:${label}:${kind}`;
  let tile = fileTiles.get(key);
  if (!tile) { tile = Object.freeze({ label, tone, kind }); fileTiles.set(key, tile); }
  return tile;
}
const entryTiles = new Map<string, EntryTile>();
const sharedEntryTile = (key: string, make: () => EntryTile): EntryTile => {
  let tile = entryTiles.get(key);
  if (!tile) { tile = Object.freeze(make()); entryTiles.set(key, tile); }
  return tile;
};
/** The tile of a row in the Project / Files tab (no action tone: coloured by type). */
export function entryTile(name: string, options: { dir?: boolean; open?: boolean; sensitive?: boolean } = {}): EntryTile {
  if (options.dir) {
    const icon = options.open ? "folder-open" : "folder";
    return sharedEntryTile(icon, () => ({ kind: "dir", label: null, icon }));
  }
  if (options.sensitive) return sharedEntryTile("key", () => ({ kind: "key", label: null, icon: "lock" }));
  const [label, kind] = typeOf(name);
  return sharedEntryTile(`${label}:${kind}`, () => ({ kind, label, icon: null }));
}
export const isHtmlPath = (path: string) => ["html", "htm"].includes(fileExtension(path));
const LANGUAGE: Record<string, string> = {
  r: "r", rmd: "markdown", qmd: "markdown", py: "python", md: "markdown", json: "json", yml: "yaml", yaml: "yaml",
  js: "javascript", jsx: "jsx", ts: "typescript", tsx: "tsx", css: "css", sql: "sql", sh: "bash", html: "markdown",
};
export const previewLanguage = (path: string): string => LANGUAGE[fileExtension(path)] ?? "markdown";
export const fileBaseName = (path: string) => path.replace(/[\\/]+$/, "").split(/[\\/]/).pop() ?? path;
export const fileDirName = (path: string) => {
  const parts = path.replace(/[\\/]+$/, "").split(/[\\/]/);
  parts.pop();
  return parts.join("/");
};

/** Line numbers (1-based) of `content` whose text the turn wrote. */
export function changedLineNumbers(content: string, written: readonly string[]): Set<number> {
  const wanted = new Set(written.filter((line) => line.trim() !== ""));
  const out = new Set<number>();
  if (!wanted.size) return out;
  splitLines(content).forEach((line, index) => { if (wanted.has(line)) out.add(index + 1); });
  return out;
}

// ── 0.5.8.9030: views by file type ──────────────────────────────────────────
/** The Files tab's views; "changes" only exists for a file this turn wrote. */
export type FilePreviewView = "rendered" | "source" | "changes" | "pdf" | "pages" | "html";
const RENDER_KINDS = new Set<FilePreviewRender>(["html", "markdown", "csv"]);

const stringList = (value: unknown): string[] | null => {
  // R unboxes a one-element vector to a plain string.
  if (typeof value === "string") return [value];
  return Array.isArray(value) && value.every((item) => typeof item === "string") ? value as string[] : null;
};

const cursorOf = (value: unknown): number | undefined =>
  typeof value === "number" && Number.isSafeInteger(value) && value > 0 ? value : undefined;

function parseRows(value: unknown): string[][] | undefined {
  // R sends an empty matrix as an empty list (or nothing).
  if (value === undefined || value === null) return [];
  if (!Array.isArray(value)) return undefined;
  const rows: string[][] = [];
  for (const row of value) {
    const cells = stringList(row);
    if (!cells) return undefined;
    rows.push(cells);
  }
  return rows;
}

function parseTable(value: unknown): FilePreviewTable | undefined {
  if (!record(value)) return undefined;
  const columns = stringList(value.columns);
  const rows = parseRows(value.rows);
  if (!columns || !rows) return undefined;
  return {
    columns, rows,
    shown: typeof value.shown === "number" ? value.shown : rows.length,
    totalRows: typeof value.totalRows === "number" ? value.totalRows : undefined,
    nextCursor: cursorOf(value.nextCursor),
  };
}

/** A later CSV page (`kind: "page"`), or an error. */
export function parseCsvPage(data: unknown): CsvPageResult {
  if (!record(data)) return { ok: false, error: "read_failed" };
  if (data.ok !== true) return { ok: false, error: str(data.error) ?? "read_failed" };
  const table = record(data.table) ? data.table : null;
  const rows = table ? parseRows(table.rows) : undefined;
  if (data.kind !== "page" || !table || !rows) return { ok: false, error: "read_failed" };
  return {
    ok: true,
    bytes: typeof data.bytes === "number" ? data.bytes : undefined,
    page: { rows, nextCursor: cursorOf(table.nextCursor), ...(table.tooLong === true ? { tooLong: true } : {}) },
  };
}

/**
 * 0.5.8.9035: a download link from R, accepted only in the shape Shiny's data objects
 * have (a relative `session/<token>/dataobj/<name>?...` URL ending in our token).
 */
export function parseDownloadUrl(value: unknown): string | undefined {
  if (typeof value !== "string" || value.length > 2048) return undefined;
  return /^session\/[^/?#\\]+\/dataobj\/[^/?#\\]+\?[^#\s]*&token=[0-9a-f]{32}$/.test(value) ? value : undefined;
}

/** Views the result offers, default first: rendered types and images open rendered. */
export function previewViews(result: FilePreviewResult | "loading" | undefined, hasChange: boolean): FilePreviewView[] {
  const views: FilePreviewView[] = [];
  const ok = result && result !== "loading" && result.ok ? result : null;
  if (ok?.kind === "image" && ok.dataUri) views.push("rendered");
  // 0.5.9.9014: a document offers the views R listed (PDF first).
  if (ok?.kind === "document" && ok.document) {
    for (const view of ok.document.views) if (view !== "source" || ok.content !== undefined) views.push(view);
  }
  if (ok?.kind === "dataset" && ok.dataset) views.push("rendered");
  if (ok?.kind === "text") {
    if (ok.render && !ok.large) views.push("rendered");
    views.push("source");
  }
  if (hasChange) views.push("changes");
  return views;
}

/** The requested view when the file offers it, otherwise the type's default. */
export function resolvePreviewView(requested: FilePreviewView | null | undefined, views: readonly FilePreviewView[]): FilePreviewView | null {
  if (requested && views.includes(requested)) return requested;
  return views[0] ?? null;
}

/** iframe sandbox tokens: nothing by default; scripts only on request; never same-origin. */
export const htmlSandbox = (allowScripts: boolean): string => (allowScripts ? "allow-scripts" : "");

/**
 * Shorten a path in the middle to fit `maxWidth` (as measured by `measure`): keep the
 * root (first two folders of an absolute path, first folder of a relative one) and
 * the file name, then add back the last folders that still fit.
 * 0.5.8.9033: when the two-folder root leaves no folder before the file name, an
 * absolute path tries a one-folder root instead (`/home/…/memory/notes.md`).
 */
export function middleEllipsis(path: string, maxWidth: number, measure: (text: string) => number): string {
  if (measure(path) <= maxWidth) return path;
  const parts = path.split("/");
  const file = parts[parts.length - 1];
  if (parts.length < 2) return path;
  const lead = parts[0] === "" ? 1 : 0;
  const fallback = `…/${file}`;
  const fit = (headEnd: number): { out: string; folders: number } | null => {
    if (parts.length - 1 <= headEnd) return null;
    const head = parts.slice(0, headEnd).join("/");
    let tail = file;
    let folders = 0;
    for (let i = parts.length - 2; i >= headEnd; i--) {
      const next = `${parts[i]}/${tail}`;
      if (measure(`${head}/…/${next}`) > maxWidth) break;
      tail = next;
      folders++;
    }
    const out = `${head}/…/${tail}`;
    return measure(out) <= maxWidth ? { out, folders } : null;
  };
  const wide = fit(lead + (lead ? 2 : 1));
  if (wide && wide.folders > 0) return wide.out;
  const narrow = lead ? fit(lead + 1) : null;
  if (narrow && (!wide || narrow.folders > 0)) return narrow.out;
  return wide ? wide.out : fallback;
}

export function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

const count = (n: number) => n.toLocaleString("en-US");
export function tableRowsLabel(shown: number, total: number | undefined): string {
  if (total !== undefined && total <= shown) return `${count(total)} ${total === 1 ? "row" : "rows"}`;
  return total !== undefined ? `Showing first ${count(shown)} of ${count(total)} rows` : `Showing first ${count(shown)} rows`;
}

/** 0.5.8.9050: a folder listing from R; entries with a bad name are dropped, at most 500 kept. */
export function parseDirList(path: string, data: Record<string, unknown>): DirListResult {
  const text = (value: unknown) => (typeof value === "string" ? value : undefined);
  if (data.ok !== true) return { ok: false, path, error: text(data.error) ?? "list_failed", ...(text(data.detail) ? { detail: text(data.detail) } : {}) };
  if (data.kind !== "dir" || typeof data.resolvedPath !== "string" || !Array.isArray(data.entries)) {
    return { ok: false, path, error: "list_failed" };
  }
  const number = (value: unknown) => typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : undefined;
  const entries: DirListEntry[] = [];
  for (const raw of data.entries) {
    if (entries.length >= DIR_LIST_MAX) break;
    if (!raw || typeof raw !== "object") continue;
    const item = raw as Record<string, unknown>;
    const name = item.name;
    if (typeof name !== "string" || !name || name === "." || name === ".." || /[\\/\0\r\n]/.test(name) || typeof item.dir !== "boolean") continue;
    const entry: DirListEntry = { name, dir: item.dir };
    const size = item.dir ? undefined : number(item.size);
    if (size !== undefined) entry.size = size;
    const mtime = number(item.mtime);
    if (mtime !== undefined) entry.mtime = mtime;
    if (item.sensitive === true) entry.sensitive = true;
    entries.push(entry);
  }
  const total = number(data.total);
  return {
    ok: true, path, resolvedPath: data.resolvedPath, entries,
    total: total !== undefined ? Math.max(Math.floor(total), entries.length) : entries.length,
    truncated: data.truncated === true,
  };
}

// ── request client ──────────────────────────────────────────────────────────
let clientSequence = 0;
/** One document view may wait for a queued conversion (each up to 90 s in R). */
export const DOCUMENT_TIMEOUT_MS = 240_000;
export type FilePreviewClient = ReturnType<typeof createFilePreviewClient>;

export function createFilePreviewClient(send: (request: FilePreviewRequest) => void, timeoutMs = 15_000) {
  const clientId = ++clientSequence;
  let sequence = 0;
  // Each entry settles its own promise from the reply data (null = failed with `error`).
  const pending = new Map<string, { finish: (data: Record<string, unknown> | null, error?: string) => void; timer: ReturnType<typeof setTimeout> }>();
  const ask = (request: Omit<FilePreviewRequest, "version" | "requestId">, finish: (data: Record<string, unknown> | null, error?: string) => void, waitMs = timeoutMs) => {
    const requestId = `file-preview-${clientId}-${++sequence}`;
    const timer = setTimeout(() => { pending.delete(requestId); finish(null, "timeout"); }, waitMs);
    pending.set(requestId, { finish, timer });
    try {
      send({ version: 1, requestId, ...request });
    } catch {
      clearTimeout(timer);
      pending.delete(requestId);
      finish(null, "send_failed");
    }
  };
  const scoped = (scope: FilePreviewScope) => ({ threadId: scope.threadId, ...(scope.project ? { project: scope.project } : {}) });
  return {
    request(scope: FilePreviewScope, path: string): Promise<FilePreviewResult> {
      return new Promise((resolve) => ask({ ...scoped(scope), path }, (data, error) => {
        if (!data) { resolve({ ok: false, path, error: error ?? "read_failed" }); return; }
        if (data.ok === true && typeof data.resolvedPath === "string" && typeof data.kind === "string") {
          resolve({
            ok: true, path, resolvedPath: data.resolvedPath, kind: data.kind as FilePreviewKind,
            content: str(data.content) ?? undefined,
            lines: typeof data.lines === "number" ? data.lines : undefined,
            totalLines: typeof data.totalLines === "number" ? data.totalLines : undefined,
            truncated: data.truncated === true,
            dataUri: typeof data.dataUri === "string" && data.dataUri.startsWith("data:image/") ? data.dataUri : undefined,
            bytes: typeof data.bytes === "number" ? data.bytes : undefined,
            render: RENDER_KINDS.has(data.render as FilePreviewRender) ? data.render as FilePreviewRender : undefined,
            large: data.large === true ? true : undefined,
            table: parseTable(data.table),
            downloadUrl: parseDownloadUrl(data.downloadUrl),
            ...(data.kind === "document" ? { document: parseDocumentInfo(data.document) ?? undefined } : {}),
            ...(data.kind === "dataset" ? { dataset: parseDatasetInfo(data.dataset) ?? undefined } : {}),
            ...(typeof data.note === "string" ? { note: data.note } : {}),
            ...(typeof data.encoding === "string" && /^[A-Za-z0-9._:-]{1,40}$/.test(data.encoding) ? { encoding: data.encoding } : {}),
            ...(data.html !== undefined ? { html: parseHtmlMount(data.html) } : {}),
          });
        } else {
          resolve({ ok: false, path, error: str(data.error) ?? "read_failed", detail: str(data.detail) ?? undefined });
        }
      }));
    },
    /** 0.5.8.9032: the CSV/TSV rows that start at `cursor` (a `nextCursor` from R). */
    requestPage(scope: FilePreviewScope, path: string, cursor: number): Promise<CsvPageResult> {
      return new Promise((resolve) => ask({ ...scoped(scope), path, op: "page", cursor }, (data, error) => {
        resolve(data ? parseCsvPage(data) : { ok: false, error: error ?? "read_failed" });
      }));
    },
    /** 0.5.8.9050: one level of a folder. */
    requestList(scope: FilePreviewScope, path: string): Promise<DirListResult> {
      return new Promise((resolve) => ask({ ...scoped(scope), path, op: "list" }, (data, error) => {
        resolve(data ? parseDirList(path, data) : { ok: false, path, error: error ?? "list_failed" });
      }));
    },
    /** 0.5.9.9014: a converted view; R answers when the conversion is done (queue + 90 s). */
    requestDocument(scope: FilePreviewScope, path: string, documentId: string, view: "pdf" | "pages" | "html", page?: number): Promise<DocumentViewResult> {
      return new Promise((resolve) => ask({ ...scoped(scope), path, op: "document", documentId, view, ...(page ? { page } : {}) }, (data, error) => {
        resolve(data ? parseDocumentView(data) : { ok: false, error: error ?? "convert_failed" });
      }, DOCUMENT_TIMEOUT_MS));
    },
    /** 0.5.9.9021: the first rows of a SAS dataset; R answers when the worker has read them. */
    requestDataset(scope: FilePreviewScope, path: string, datasetId: string): Promise<DatasetViewResult> {
      return new Promise((resolve) => ask({ ...scoped(scope), path, op: "dataset", datasetId }, (data, error) => {
        resolve(data ? parseDatasetView(data) : { ok: false, error: error ?? "read_failed" });
      }, DATASET_TIMEOUT_MS));
    },
    accept(data: unknown) {
      if (!record(data) || typeof data.requestId !== "string") return;
      const entry = pending.get(data.requestId);
      if (!entry) return;
      pending.delete(data.requestId);
      clearTimeout(entry.timer);
      entry.finish(data);
    },
    clear() {
      for (const [id, entry] of pending) {
        clearTimeout(entry.timer);
        pending.delete(id);
        entry.finish(null, "closed");
      }
    },
  };
}

/** The Files tab previews project files only: `resolved` (a normalised path) under `project`. */
export function insideProject(resolved: string | null | undefined, project: string | null | undefined): boolean {
  if (!resolved || !project) return false;
  const root = project.replace(/\\/g, "/").replace(/\/+$/, "");
  return !!root && resolved.replace(/\\/g, "/").startsWith(`${root}/`);
}
