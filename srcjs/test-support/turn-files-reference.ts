// Test oracle: the 0.5.8.9021 (uncached) turn-files / file-preview logic, copied verbatim so
// the cached versions can be checked item by item against it. Not imported by the bundle.
import { parseFileRef } from "../helpers";

export type DiffLine = { kind: "ctx" | "add" | "del"; text: string };
const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);
const str = (value: unknown): string | null => (typeof value === "string" ? value : null);
const splitLines = (text: string): string[] => (text === "" ? [] : text.replace(/\n$/, "").split("\n"));
/** Line diff (LCS); large inputs fall back to "all removed, all added" around a common prefix/suffix. */
function lineDiff(oldText: string, newText: string): DiffLine[] {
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
/** The file a tool call works on, or null. */
function toolFilePath(args: unknown): string | null {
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
function toolSucceeded(part: ToolPart): boolean {
  if (part.result === undefined || part.isError === true) return false;
  if (record(part.artifact) && part.artifact.isError === true) return false;
  const text = resultText(part.result);
  return !/<tool_use_error>|^(Error|Interrupted|Session ended)\b/.test(text.trim());
}

/** Aggregate the successful Edit/Write calls of one turn by file, in first-touch order. */
export function fileChangesFromParts(parts: readonly ToolPart[]): FileChange[] {
  const byPath = new Map<string, FileChange>();
  for (const part of parts) {
    const tool = str(part.toolName);
    if (part.type !== "tool-call" || !tool || !EDIT_TOOLS.has(tool) || !toolSucceeded(part)) continue;
    const path = toolFilePath(part.args);
    if (!path || !record(part.args)) continue;
    const args = part.args;
    let change = byPath.get(path);
    if (!change) {
      change = { path, added: 0, removed: 0, created: false, hunks: [], writtenLines: [] };
      byPath.set(path, change);
    }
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
      if (/created/i.test(resultText(part.result)) && change.hunks.length === 0) change.created = true;
    } else if (tool === "NotebookEdit") {
      const source = str(args.new_source);
      if (source !== null) pairs.push(["", source]);
    }
    for (const [o, n] of pairs) {
      const hunk = lineDiff(o, n);
      change.hunks.push(hunk);
      for (const line of hunk) {
        if (line.kind === "add") { change.added++; change.writtenLines.push(line.text); }
        else if (line.kind === "del") change.removed++;
      }
    }
  }
  return [...byPath.values()];
}
type FileChange = { path: string; added: number; removed: number; created: boolean; hunks: DiffLine[][]; writtenLines: string[] };
type PreviewMessageLike = { id?: unknown; role?: unknown; content?: unknown };
const turnCache = new WeakMap<readonly unknown[], Map<string, FileChange[]>>();

/**
 * Changes of the turn that ends at `messageId` (the last assistant row before the next
 * user message or the end). Null when that row does not end a turn, the turn is still
 * running, or nothing was changed. Cached per messages array.
 */
export function turnFileChanges(messages: readonly unknown[], messageId: string, running: boolean): FileChange[] | null {
  let ends = turnCache.get(messages);
  if (!ends) {
    ends = new Map();
    let parts: ToolPart[] = [];
    let lastAssistant: string | null = null;
    const close = () => {
      if (lastAssistant) {
        const changes = fileChangesFromParts(parts);
        if (changes.length) ends!.set(lastAssistant, changes);
      }
      parts = []; lastAssistant = null;
    };
    for (const item of messages) {
      const message = item as PreviewMessageLike;
      if (message?.role === "user") { close(); continue; }
      if (message?.role !== "assistant" || typeof message.id !== "string") continue;
      lastAssistant = message.id;
      if (Array.isArray(message.content)) for (const part of message.content) if (record(part)) parts.push(part as ToolPart);
    }
    close();
    turnCache.set(messages, ends);
  }
  const changes = ends.get(messageId);
  if (!changes) return null;
  if (running) {
    const last = [...messages].reverse().find((m) => (m as PreviewMessageLike)?.role === "assistant") as PreviewMessageLike | undefined;
    if (last?.id === messageId) return null;
  }
  return changes;
}

type TurnAgent = { id: string; label: string };
type TurnSummary = {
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
};
const strNonEmpty = (value: unknown): string | null => (typeof value === "string" && value ? value : null);
type Part = { type?: unknown; toolName?: unknown; toolCallId?: unknown; args?: unknown; artifact?: unknown; result?: unknown; isError?: unknown; text?: unknown };
type MessageLike = { id?: unknown; role?: unknown; content?: unknown };

const AGENT_TOOLS = new Set(["Agent", "Task"]);
const MENTIONS_MAX = 24;

/** The label of an Agent/Task call: its subagent type, else its description. */
function agentLabel(args: unknown): string {
  if (!record(args)) return "agent";
  const type = strNonEmpty(args.subagent_type);
  if (type && type !== "general-purpose") return type;
  return strNonEmpty(args.description) ?? type ?? "agent";
}

const parentOf = (part: Part): string | null => {
  const ann = part.artifact;
  return record(ann) ? strNonEmpty(ann.parentToolCallId) : null;
};

/** Inline code spans (`…`) of a Markdown text that parse as file references. */
function inlineFileMentions(text: string): string[] {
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
    const id = strNonEmpty(part.toolCallId);
    if (id) { toolCallIds.add(id); parents.set(id, parentOf(part)); }
    const tool = strNonEmpty(part.toolName);
    if (tool && AGENT_TOOLS.has(tool) && id) agents.push({ id, label: agentLabel(part.args) });
    if (tool === "Bash") { bashCount++; if (!bashKey && id) bashKey = id; }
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
  return { endId, changes, agents, toolCallIds, bashCount, bashKey, mentions };
}

const summaryCache = new WeakMap<readonly unknown[], Map<string, TurnSummary>>();

/** Every assistant row id → the summary of its turn. Cached per messages array. */
export function turnSummaries(messages: readonly unknown[]): Map<string, TurnSummary> {
  const cached = summaryCache.get(messages);
  if (cached) return cached;
  const byMessage = new Map<string, TurnSummary>();
  let ids: string[] = [];
  let parts: Part[] = [];
  let texts: string[] = [];
  const close = () => {
    if (ids.length) {
      const summary = summarize(ids[ids.length - 1], parts, texts);
      for (const id of ids) byMessage.set(id, summary);
    }
    ids = []; parts = []; texts = [];
  };
  for (const item of messages) {
    const message = item as MessageLike;
    if (message?.role === "user") { close(); continue; }
    if (message?.role !== "assistant" || typeof message.id !== "string") continue;
    ids.push(message.id);
    if (!Array.isArray(message.content)) continue;
    for (const part of message.content) {
      if (!record(part)) continue;
      parts.push(part as Part);
      if (part.type === "text" && typeof part.text === "string") texts.push(part.text);
    }
  }
  close();
  summaryCache.set(messages, byMessage);
  return byMessage;
}

/** The finished turn of `messageId`, or null while the thread's last turn runs. */
export function turnSummaryFor(messages: readonly unknown[], messageId: string, running: boolean): TurnSummary | null {
  const summary = turnSummaries(messages).get(messageId);
  if (!summary) return null;
  if (running) {
    const last = [...messages].reverse().find((m) => (m as MessageLike)?.role === "assistant") as MessageLike | undefined;
    if (typeof last?.id === "string" && turnSummaries(messages).get(last.id) === summary) return null;
  }
  return summary;
}
