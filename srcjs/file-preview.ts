// 0.5.8.9003 (LOCAL-016): file preview in the inspector's Files tab.
// Pure helpers (diffs, per-turn file changes, file type tiles) plus the request
// client that talks to R (`<id>_file_preview` → `<id>:file-preview`).
import { turnSegments, type Turn } from "./turn-segments";

export type FilePreviewScope = { threadId: string; project?: string };
export type FilePreviewRequest = FilePreviewScope & { version: 1; requestId: string; path: string };
export type FilePreviewKind = "text" | "image" | "binary" | "too_large";
/** 0.5.8.9030: how a text file can be rendered (R decides from the extension and size). */
export type FilePreviewRender = "html" | "markdown" | "csv";
/** CSV/TSV grid read by R: header, the first rows, and the total when it was cheap to count. */
export type FilePreviewTable = { columns: string[]; rows: string[][]; shown: number; totalRows?: number };
export type FilePreviewResult =
  | { ok: true; path: string; resolvedPath: string; kind: FilePreviewKind; content?: string;
      lines?: number; totalLines?: number; truncated?: boolean; dataUri?: string; bytes?: number;
      render?: FilePreviewRender; large?: boolean; table?: FilePreviewTable }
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

export type FileTile = { label: string; tone: "edit" | "read" | "other" | "agent" | "shell" };
const TILE_LABELS: Record<string, string> = {
  r: "R", rmd: "R", qmd: "R", py: "PY", md: "MD", csv: "CSV", tsv: "CSV", json: "{}",
  yml: "YML", yaml: "YML", js: "JS", ts: "TS", tsx: "TS", jsx: "JS", html: "HTML", htm: "HTML",
  css: "CSS", sql: "SQL", sh: "SH", txt: "TXT", png: "IMG", jpg: "IMG", jpeg: "IMG", gif: "IMG", svg: "IMG", webp: "IMG",
};
export const fileExtension = (path: string): string => {
  const base = path.split(/[\\/]/).pop() ?? "";
  const dot = base.lastIndexOf(".");
  return dot > 0 ? base.slice(dot + 1).toLowerCase() : "";
};
export function fileTile(path: string, tone: FileTile["tone"] = "other"): FileTile {
  return { label: TILE_LABELS[fileExtension(path)] ?? "FILE", tone };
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
export type FilePreviewView = "rendered" | "source" | "changes";
const RENDER_KINDS = new Set<FilePreviewRender>(["html", "markdown", "csv"]);

const stringList = (value: unknown): string[] | null => {
  // R unboxes a one-element vector to a plain string.
  if (typeof value === "string") return [value];
  return Array.isArray(value) && value.every((item) => typeof item === "string") ? value as string[] : null;
};

function parseTable(value: unknown): FilePreviewTable | undefined {
  if (!record(value)) return undefined;
  const columns = stringList(value.columns);
  if (!columns || !Array.isArray(value.rows)) return undefined;
  const rows: string[][] = [];
  for (const row of value.rows) {
    const cells = stringList(row);
    if (!cells) return undefined;
    rows.push(cells);
  }
  return {
    columns, rows,
    shown: typeof value.shown === "number" ? value.shown : rows.length,
    totalRows: typeof value.totalRows === "number" ? value.totalRows : undefined,
  };
}

/** Views the result offers, default first: rendered types and images open rendered. */
export function previewViews(result: FilePreviewResult | "loading" | undefined, hasChange: boolean): FilePreviewView[] {
  const views: FilePreviewView[] = [];
  const ok = result && result !== "loading" && result.ok ? result : null;
  if (ok?.kind === "image" && ok.dataUri) views.push("rendered");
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
 */
export function middleEllipsis(path: string, maxWidth: number, measure: (text: string) => number): string {
  if (measure(path) <= maxWidth) return path;
  const parts = path.split("/");
  const file = parts[parts.length - 1];
  if (parts.length < 2) return path;
  const headEnd = (parts[0] === "" ? 1 : 0) + (parts[0] === "" ? 2 : 1);
  const fallback = `…/${file}`;
  if (parts.length - 1 <= headEnd) return fallback;
  const head = parts.slice(0, headEnd).join("/");
  let tail = file;
  for (let i = parts.length - 2; i >= headEnd; i--) {
    const next = `${parts[i]}/${tail}`;
    if (measure(`${head}/…/${next}`) > maxWidth) break;
    tail = next;
  }
  const out = `${head}/…/${tail}`;
  return measure(out) <= maxWidth ? out : fallback;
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

// ── request client ──────────────────────────────────────────────────────────
let clientSequence = 0;
export type FilePreviewClient = ReturnType<typeof createFilePreviewClient>;

export function createFilePreviewClient(send: (request: FilePreviewRequest) => void, timeoutMs = 15_000) {
  const clientId = ++clientSequence;
  let sequence = 0;
  const pending = new Map<string, { resolve: (result: FilePreviewResult) => void; path: string; timer: ReturnType<typeof setTimeout> }>();
  return {
    request(scope: FilePreviewScope, path: string): Promise<FilePreviewResult> {
      const requestId = `file-preview-${clientId}-${++sequence}`;
      return new Promise((resolve) => {
        const timer = setTimeout(() => {
          pending.delete(requestId);
          resolve({ ok: false, path, error: "timeout" });
        }, timeoutMs);
        pending.set(requestId, { resolve, path, timer });
        try {
          send({ version: 1, requestId, threadId: scope.threadId, ...(scope.project ? { project: scope.project } : {}), path });
        } catch {
          clearTimeout(timer);
          pending.delete(requestId);
          resolve({ ok: false, path, error: "send_failed" });
        }
      });
    },
    accept(data: unknown) {
      if (!record(data) || typeof data.requestId !== "string") return;
      const entry = pending.get(data.requestId);
      if (!entry) return;
      pending.delete(data.requestId);
      clearTimeout(entry.timer);
      if (data.ok === true && typeof data.resolvedPath === "string" && typeof data.kind === "string") {
        entry.resolve({
          ok: true, path: entry.path, resolvedPath: data.resolvedPath, kind: data.kind as FilePreviewKind,
          content: str(data.content) ?? undefined,
          lines: typeof data.lines === "number" ? data.lines : undefined,
          totalLines: typeof data.totalLines === "number" ? data.totalLines : undefined,
          truncated: data.truncated === true,
          dataUri: typeof data.dataUri === "string" && data.dataUri.startsWith("data:image/") ? data.dataUri : undefined,
          bytes: typeof data.bytes === "number" ? data.bytes : undefined,
          render: RENDER_KINDS.has(data.render as FilePreviewRender) ? data.render as FilePreviewRender : undefined,
          large: data.large === true ? true : undefined,
          table: parseTable(data.table),
        });
      } else {
        entry.resolve({ ok: false, path: entry.path, error: str(data.error) ?? "read_failed", detail: str(data.detail) ?? undefined });
      }
    },
    clear() {
      for (const [id, entry] of pending) {
        clearTimeout(entry.timer);
        entry.resolve({ ok: false, path: entry.path, error: "closed" });
        pending.delete(id);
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
