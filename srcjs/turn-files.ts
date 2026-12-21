// 0.5.8.9020: files touched in a turn (end-of-turn card, inline reference marks).
// Pure logic: which files a turn changed and by whom (the reply's own Edit/Write,
// a sub-agent, or a command found with git), the card layout, and the request
// store for the command check (`<id>_turn_files` → `<id>:turn-files`).
import { fileChangesFromParts, type FileChange } from "./file-preview";
import { parseFileRef } from "./helpers";
import { turnSegments, type Turn } from "./turn-segments";

export type TurnFileSource = "edit" | "agent" | "command";
export type TurnFileRow = {
  /** The path as the tool call or git gave it (absolute, or project-relative for git). */
  path: string;
  /** Shown name: project-relative when inside the project. */
  display: string;
  added: number | null;
  removed: number | null;
  created: boolean;
  binary?: boolean;
  source: TurnFileSource;
  /** Agent rows: the agent's label. */
  agent?: string;
  /** Edit/agent rows built from message parts: hunks for the Changes view. */
  change?: FileChange;
};
export type TurnAgent = { id: string; label: string };
export type TurnSummary = {
  /** The turn's last assistant row (where the card renders). */
  endId: string;
  /** Changes by the reply itself, then by each agent (agentId set). */
  changes: Array<FileChange & { agentId?: string }>;
  agents: TurnAgent[];
  /** Tool call ids of the turn (to drop agent log entries already in the parts). */
  toolCallIds: Set<string>;
  bashCount: number;
  /** First Bash tool call id: names the turn for the command check. */
  bashKey: string | null;
  /** Inline code spans of the reply that look like file references. */
  mentions: string[];
  /** 0.5.8.9041: paths the turn named (tool arguments, file names in Bash commands,
   *  mentions), at most `CANDIDATES_MAX`: R finds the ones changed by mtime. */
  candidates: string[];
};
export type AgentLogFile = { id: string; path: string; added: number; removed: number; created: boolean };

const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);
const str = (value: unknown): string | null => (typeof value === "string" && value ? value : null);

type Part = { type?: unknown; toolName?: unknown; toolCallId?: unknown; args?: unknown; artifact?: unknown; result?: unknown; isError?: unknown; text?: unknown };

const AGENT_TOOLS = new Set(["Agent", "Task"]);
const MENTIONS_MAX = 24;
export const CANDIDATES_MAX = 200;
const PATH_ARG_KEYS = ["file_path", "path", "notebook_path", "filePath", "filename", "output", "out"];

/** File names in a shell command: tokens with a known file extension (never run). */
export function commandFileTokens(command: string): string[] {
  const out: string[] = [];
  for (const raw of command.split(/[\s;|&<>()'"`,=\[\]{}]+/)) {
    const token = raw.replace(/^[-+]+(?=[^-+])/, "").replace(/[:.]+$/, "");
    if (!token || token.length > 300 || /^[a-z][a-z0-9+.-]*:\/\//i.test(token)) continue;
    const ref = parseFileRef(token);
    if (ref && !out.includes(ref.path)) out.push(ref.path);
  }
  return out;
}

/** Paths a tool call names: its path arguments, and for Bash the command's file names. */
export function toolCallPaths(toolName: unknown, args: unknown): string[] {
  if (!record(args)) return [];
  const out: string[] = [];
  for (const key of PATH_ARG_KEYS) {
    const value = str(args[key]);
    if (value && value.length <= 4096 && !/[\r\n]/.test(value)) out.push(value);
  }
  if (toolName === "Bash") {
    const command = str(args.command);
    if (command) out.push(...commandFileTokens(command));
  }
  return out;
}
/** The label of an Agent/Task call: its subagent type, else its description. */
export function agentLabel(args: unknown): string {
  if (!record(args)) return "agent";
  const type = str(args.subagent_type);
  if (type && type !== "general-purpose") return type;
  return str(args.description) ?? type ?? "agent";
}

const parentOf = (part: Part): string | null => {
  const ann = part.artifact;
  return record(ann) ? str(ann.parentToolCallId) : null;
};

/** Inline code spans (`…`) of a Markdown text that parse as file references. */
export function inlineFileMentions(text: string): string[] {
  const out: string[] = [];
  const prose = text.replace(/```[\s\S]*?(```|$)/g, "");
  for (const match of prose.matchAll(/(?<!`)`([^`\n]{1,300})`(?!`)/g)) {
    const ref = parseFileRef(match[1]);
    if (ref && !out.includes(ref.path)) out.push(ref.path);
  }
  return out;
}

function summarize(endId: string, parts: Part[], texts: string[]): TurnSummary {
  const agents: TurnAgent[] = [];
  const parents = new Map<string, string | null>();
  const toolCallIds = new Set<string>();
  let bashCount = 0;
  let bashKey: string | null = null;
  for (const part of parts) {
    if (part.type !== "tool-call") continue;
    const id = str(part.toolCallId);
    if (id) { toolCallIds.add(id); parents.set(id, parentOf(part)); }
    const tool = str(part.toolName);
    if (tool && AGENT_TOOLS.has(tool) && id) agents.push({ id, label: agentLabel(part.args) });
    if (tool === "Bash") { bashCount++; if (!bashKey && id) bashKey = id; }
  }
  const candidates: string[] = [];
  const addCandidate = (path: string) => {
    if (candidates.length < CANDIDATES_MAX && !candidates.includes(path)) candidates.push(path);
  };
  for (const part of parts) {
    if (part.type === "tool-call") for (const path of toolCallPaths(part.toolName, part.args)) addCandidate(path);
  }
  const agentIds = new Set(agents.map((agent) => agent.id));
  // Nearest Agent call above a parented tool call (bounded walk, cycle-safe).
  const agentFor = (part: Part): string | undefined => {
    let parent = parentOf(part);
    for (let hops = 0; parent && hops < 16; hops++) {
      if (agentIds.has(parent)) return parent;
      parent = parents.get(parent) ?? null;
    }
    return undefined;
  };
  const groups = new Map<string, Part[]>([["", []]]);
  for (const part of parts) {
    if (part.type !== "tool-call") continue;
    const key = agentFor(part) ?? "";
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key)!.push(part);
  }
  const changes: TurnSummary["changes"] = [];
  const seen = new Set<string>();
  for (const [key, group] of groups) {
    for (const change of fileChangesFromParts(group)) {
      if (seen.has(change.path)) {
        const first = changes.find((item) => item.path === change.path)!;
        first.added += change.added; first.removed += change.removed;
        first.hunks.push(...change.hunks); first.writtenLines.push(...change.writtenLines);
        continue;
      }
      seen.add(change.path);
      changes.push(key ? { ...change, agentId: key } : change);
    }
  }
  const mentions: string[] = [];
  for (const text of texts) {
    for (const path of inlineFileMentions(text)) {
      if (!mentions.includes(path) && mentions.length < MENTIONS_MAX) mentions.push(path);
    }
  }
  for (const path of mentions) addCandidate(path);
  return { endId, changes, agents, toolCallIds, bashCount, bashKey, mentions, candidates };
}

// 0.5.8.9024: a summary per turn content (turn-segments.ts), so a new messages array
// rebuilds only the turns that changed; the Map per array saves rebuilding it per row.
const turnSummaryCache = new WeakMap<Turn, TurnSummary>();
const summaryCache = new WeakMap<readonly unknown[], Map<string, TurnSummary>>();

/** Every assistant row id → the summary of its turn. */
export function turnSummaries(messages: readonly unknown[]): Map<string, TurnSummary> {
  const cached = summaryCache.get(messages);
  if (cached) return cached;
  const byMessage = new Map<string, TurnSummary>();
  for (const turn of turnSegments(messages).turns) {
    let summary = turnSummaryCache.get(turn);
    if (!summary) {
      summary = summarize(turn.endId, turn.parts, turn.texts);
      turnSummaryCache.set(turn, summary);
    }
    for (const id of turn.ids) byMessage.set(id, summary);
  }
  summaryCache.set(messages, byMessage);
  return byMessage;
}

/** The finished turn of `messageId`, or null while the thread's last turn runs. */
export function turnSummaryFor(messages: readonly unknown[], messageId: string, running: boolean): TurnSummary | null {
  const summaries = turnSummaries(messages);
  const summary = summaries.get(messageId);
  if (!summary) return null;
  if (running) {
    const last = turnSegments(messages).lastAssistantId;
    if (typeof last === "string" && summaries.get(last) === summary) return null;
  }
  return summary;
}

// ── paths ───────────────────────────────────────────────────────────────────
const slash = (path: string) => path.replace(/\\/g, "/");
const trimRoot = (project?: string) => (project ? slash(project).replace(/\/+$/, "") : "");

/** Absolute form of a path (relative ones are joined to the project). */
export function absolutePath(path: string, project?: string): string {
  const p = slash(path).replace(/^\.\//, "");
  if (p.startsWith("/") || /^[A-Za-z]:\//.test(p) || p.startsWith("~")) return p;
  const root = trimRoot(project);
  return root ? `${root}/${p}` : p;
}

/** Project-relative path when inside the project, else the path itself. */
export function displayPath(path: string, project?: string): string {
  const abs = absolutePath(path, project);
  const root = trimRoot(project);
  return root && abs.startsWith(`${root}/`) ? abs.slice(root.length + 1) : abs;
}

export function samePath(a: string, b: string, project?: string): boolean {
  const x = absolutePath(a, project);
  const y = absolutePath(b, project);
  if (x === y) return true;
  // A relative reference left unresolved: match on whole trailing components.
  const rel = !x.startsWith("/") ? x : !y.startsWith("/") ? y : null;
  const abs = rel === x ? y : x;
  return !!rel && abs.startsWith("/") && abs.endsWith(`/${rel}`);
}

/** Files that commonly hold credentials (same rules as R `.file_preview_sensitive`). */
export function isSensitivePath(path: string): boolean {
  const p = slash(path);
  const name = (p.split("/").pop() ?? "").toLowerCase();
  if ([".renviron", ".bashrc", ".bash_profile", ".profile", ".zshrc", ".zprofile", ".netrc",
    ".git-credentials", ".pgpass", ".npmrc", ".pypirc", "credentials", "credentials.json", "secrets.json",
    "secrets.yaml", "secrets.yml", "authorized_keys", "known_hosts"].includes(name)) return true;
  if (/^\.env($|\.)/.test(name) || /^id_(rsa|dsa|ecdsa|ed25519)/.test(name)) return true;
  if (/\.(pem|key|p12|pfx|keystore|jks)$/.test(name)) return true;
  return /\/\.(ssh|gnupg|aws|kube|docker)\//.test(p);
}

// ── rows ────────────────────────────────────────────────────────────────────
export type CommandFile = {
  path: string; added?: number | null; removed?: number | null; created?: boolean; binary?: boolean;
  /** 0.5.8.9041: "mtime" when found from a named path's modification time, not git. */
  via?: string;
};

/** All files of a turn: the reply's edits, then each agent's, then command changes. */
export function buildTurnRows(
  summary: TurnSummary | null | undefined,
  agentLogs: Record<string, AgentLogFile[] | undefined> | undefined,
  commandFiles: readonly CommandFile[] | undefined,
  project?: string,
): TurnFileRow[] {
  const rows: TurnFileRow[] = [];
  const find = (path: string) => rows.find((row) => samePath(row.path, path, project));
  const labels = new Map(summary?.agents.map((agent) => [agent.id, agent.label]) ?? []);
  for (const change of summary?.changes ?? []) {
    rows.push({
      path: change.path, display: displayPath(change.path, project), added: change.added, removed: change.removed,
      created: change.created, source: change.agentId ? "agent" : "edit",
      agent: change.agentId ? labels.get(change.agentId) : undefined, change,
    });
  }
  // Background agents: Edit/Write calls from their task log, when not already in the parts.
  for (const agent of summary?.agents ?? []) {
    for (const file of agentLogs?.[agent.id] ?? []) {
      if (summary?.toolCallIds.has(file.id)) continue;
      const existing = find(file.path);
      if (existing) {
        if (existing.source === "agent" && !existing.change) {
          existing.added = (existing.added ?? 0) + file.added;
          existing.removed = (existing.removed ?? 0) + file.removed;
          existing.created ||= file.created;
        }
        continue;
      }
      rows.push({ path: file.path, display: displayPath(file.path, project), added: file.added, removed: file.removed,
        created: file.created, source: "agent", agent: agent.label });
    }
  }
  for (const file of commandFiles ?? []) {
    if (!file || typeof file.path !== "string" || find(file.path)) continue;
    const num = (value: unknown) => (typeof value === "number" && Number.isFinite(value) ? value : null);
    rows.push({ path: absolutePath(file.path, project), display: displayPath(file.path, project),
      added: num(file.added), removed: num(file.removed), created: file.created === true,
      binary: file.binary === true, source: "command" });
  }
  return rows;
}

/** Successful Edit/Write log entries of each agent task, keyed by its Agent call id. */
export function agentLogFiles(tasks: ReadonlyArray<{ toolUseId?: string; log?: ReadonlyArray<{
  id: string; type: string; ok?: boolean; filePath?: string; added?: number; removed?: number; created?: boolean }> }>,
): Record<string, AgentLogFile[]> {
  const out: Record<string, AgentLogFile[]> = {};
  for (const task of tasks) {
    if (!task.toolUseId || !task.log) continue;
    const files = task.log
      .filter((entry) => entry.type === "tool" && entry.ok === true && !!entry.filePath)
      .map((entry) => ({ id: entry.id, path: entry.filePath!, added: entry.added ?? 0, removed: entry.removed ?? 0, created: entry.created === true }));
    if (files.length) out[task.toolUseId] = files;
  }
  return out;
}

// ── layout ──────────────────────────────────────────────────────────────────
/** From this many files the card folds: top `VISIBLE_WHEN_FOLDED` by lines changed. */
export const FOLD_AT = 4;
export const VISIBLE_WHEN_FOLDED = 3;

export type TurnSection = { kind: TurnFileSource; label?: string; rows: TurnFileRow[] };
export type TurnLayout =
  | { mode: "none" }
  | { mode: "single"; row: TurnFileRow }
  | { mode: "rows"; sections: TurnSection[] }
  | { mode: "folded"; visible: TurnFileRow[]; hidden: TurnFileRow[] };

export const rowSize = (row: TurnFileRow) => (row.added ?? 0) + (row.removed ?? 0);

export function layoutTurnFiles(rows: readonly TurnFileRow[]): TurnLayout {
  if (!rows.length) return { mode: "none" };
  if (rows.length === 1) return { mode: "single", row: rows[0] };
  if (rows.length < FOLD_AT) {
    const sections: TurnSection[] = [];
    const own = rows.filter((row) => row.source === "edit");
    if (own.length) sections.push({ kind: "edit", rows: own });
    const agents: string[] = [];
    for (const row of rows) if (row.source === "agent" && !agents.includes(row.agent ?? "agent")) agents.push(row.agent ?? "agent");
    for (const label of agents) {
      sections.push({ kind: "agent", label, rows: rows.filter((row) => row.source === "agent" && (row.agent ?? "agent") === label) });
    }
    const commands = rows.filter((row) => row.source === "command");
    if (commands.length) sections.push({ kind: "command", rows: commands });
    return { mode: "rows", sections };
  }
  const sorted = rows.map((row, index) => ({ row, index }))
    .sort((a, b) => rowSize(b.row) - rowSize(a.row) || a.index - b.index)
    .map((item) => item.row);
  return { mode: "folded", visible: sorted.slice(0, VISIBLE_WHEN_FOLDED), hidden: sorted.slice(VISIBLE_WHEN_FOLDED) };
}

export function turnTotals(rows: readonly TurnFileRow[]) {
  return {
    files: rows.length,
    added: rows.reduce((sum, row) => sum + (row.added ?? 0), 0),
    removed: rows.reduce((sum, row) => sum + (row.removed ?? 0), 0),
    byAgents: rows.filter((row) => row.source === "agent").length,
    byCommands: rows.filter((row) => row.source === "command").length,
  };
}

/** The changed row an inline reference points to, if any. */
export function changedRowFor(rows: readonly TurnFileRow[], resolvedPath: string | null | undefined,
  referencePath: string | undefined, project?: string): TurnFileRow | undefined {
  // The confirmed path decides when there is one; the written text only otherwise.
  const target = resolvedPath || referencePath;
  return target ? rows.find((row) => samePath(row.path, target, project)) : undefined;
}

/** Mentions of the reply that are not among the changed rows. */
export function mentionedNotChanged(summary: TurnSummary | null | undefined, rows: readonly TurnFileRow[], project?: string): string[] {
  return (summary?.mentions ?? []).filter((path) => !rows.some((row) => samePath(row.path, path, project)));
}

// ── command check store ─────────────────────────────────────────────────────
/** 0.5.8.9041: "retrying" = git timed out once and runs again; files found by mtime so far are listed. */
export type CommandCheckStatus = "pending" | "retrying" | "ok" | "timeout" | "error" | "not_git";
export type CommandCheck = {
  status: CommandCheckStatus;
  files: CommandFile[];
  elapsedMs?: number;
  bashCount: number;
};
export type TurnFilesRequest = {
  version: 1; requestId: string; threadId: string; project?: string; elapsedMs: number; exclude: string[];
  candidates: string[];
};
type CheckEntry = CommandCheck & { threadId: string; project?: string; startedAt: number; exclude: string[]; candidates: string[]; requestId?: string; timer?: ReturnType<typeof setTimeout> };
export type TurnFilesStore = ReturnType<typeof createTurnFilesStore>;

const CHECKS_MAX = 64;
const EXCLUDE_MAX = 200;
let storeSequence = 0;

export function createTurnFilesStore(send: (request: TurnFilesRequest) => void, options: { now?: () => number; timeoutMs?: number } = {}) {
  const now = options.now ?? (() => Date.now());
  // 0.5.8.9041: R gives git 10 s, then one more try 2 s later.
  const timeoutMs = options.timeoutMs ?? 45_000;
  const storeId = ++storeSequence;
  let sequence = 0;
  const checks = new Map<string, CheckEntry>();
  const byRequest = new Map<string, string>();
  const listeners = new Set<() => void>();
  const keyOf = (threadId: string, bashKey: string) => `${threadId}\u0000${bashKey}`;
  const notify = () => { for (const listener of [...listeners]) listener(); };
  const snapshots = new Map<string, CommandCheck>();
  const publish = (key: string, entry: CheckEntry) => {
    snapshots.set(key, { status: entry.status, files: entry.files, elapsedMs: entry.elapsedMs, bashCount: entry.bashCount });
    notify();
  };
  const ask = (key: string, entry: CheckEntry) => {
    if (entry.requestId) byRequest.delete(entry.requestId);
    if (entry.timer) clearTimeout(entry.timer);
    const requestId = `turn-files-${storeId}-${++sequence}`;
    entry.requestId = requestId;
    entry.status = "pending";
    byRequest.set(requestId, key);
    entry.timer = setTimeout(() => {
      if (entry.requestId !== requestId) return;
      byRequest.delete(requestId);
      entry.status = "timeout";
      publish(key, entry);
    }, timeoutMs);
    publish(key, entry);
    try {
      send({ version: 1, requestId, threadId: entry.threadId, ...(entry.project ? { project: entry.project } : {}),
        elapsedMs: Math.max(0, now() - entry.startedAt), exclude: entry.exclude, candidates: entry.candidates });
    } catch {
      clearTimeout(entry.timer);
      byRequest.delete(requestId);
      entry.status = "error";
      publish(key, entry);
    }
  };
  return {
    subscribe(listener: () => void) {
      listeners.add(listener);
      return () => { listeners.delete(listener); };
    },
    get(threadId: string | undefined, bashKey: string | null | undefined): CommandCheck | undefined {
      return threadId && bashKey ? snapshots.get(keyOf(threadId, bashKey)) : undefined;
    },
    /** Once per turn: a second call for the same turn is ignored. */
    start(input: { threadId: string; bashKey: string; project?: string; startedAt: number; exclude: string[]; bashCount: number; candidates?: string[] }) {
      const key = keyOf(input.threadId, input.bashKey);
      if (checks.has(key)) return false;
      const entry: CheckEntry = { status: "pending", files: [], bashCount: input.bashCount, threadId: input.threadId,
        project: input.project, startedAt: input.startedAt, exclude: [...new Set(input.exclude)].slice(0, EXCLUDE_MAX),
        candidates: [...new Set(input.candidates ?? [])].slice(0, CANDIDATES_MAX) };
      checks.set(key, entry);
      if (checks.size > CHECKS_MAX) {
        const oldest = checks.keys().next().value as string;
        const old = checks.get(oldest);
        if (old?.timer) clearTimeout(old.timer);
        if (old?.requestId) byRequest.delete(old.requestId);
        checks.delete(oldest); snapshots.delete(oldest);
      }
      ask(key, entry);
      return true;
    },
    /** "Check now": the same bounded check again. */
    recheck(threadId: string, bashKey: string) {
      const key = keyOf(threadId, bashKey);
      const entry = checks.get(key);
      if (!entry || entry.status === "pending" || entry.status === "retrying") return false;
      ask(key, entry);
      return true;
    },
    accept(data: unknown) {
      if (!record(data) || typeof data.requestId !== "string") return;
      const key = byRequest.get(data.requestId);
      if (!key) return;
      const entry = checks.get(key);
      if (!entry || entry.requestId !== data.requestId) return;
      const status = data.status;
      // A partial answer (git's second try still runs) keeps the request open.
      const partial = data.partial === true;
      if (!partial) {
        byRequest.delete(data.requestId);
        if (entry.timer) clearTimeout(entry.timer);
      }
      entry.status = partial ? "retrying" : data.ok === true ? "ok"
        : status === "timeout" || status === "not_git" ? status : "error";
      entry.elapsedMs = typeof data.elapsedMs === "number" ? data.elapsedMs : undefined;
      // On a git timeout the files found by mtime still count.
      entry.files = (data.ok === true || entry.status === "timeout" || partial) && Array.isArray(data.files)
        ? data.files.filter((file): file is CommandFile => record(file) && typeof file.path === "string" && !!file.path)
          .slice(0, 500)
        : [];
      publish(key, entry);
    },
    clear() {
      for (const entry of checks.values()) if (entry.timer) clearTimeout(entry.timer);
      checks.clear(); snapshots.clear(); byRequest.clear();
      notify();
    },
  };
}

/** Successful Edit/Write file paths of a turn (sent so git does not list them twice). */
export function turnEditPaths(summary: TurnSummary | null | undefined, agentLogs?: Record<string, AgentLogFile[] | undefined>): string[] {
  const out = (summary?.changes ?? []).map((change) => change.path);
  for (const agent of summary?.agents ?? []) for (const file of agentLogs?.[agent.id] ?? []) out.push(file.path);
  return [...new Set(out)];
}

