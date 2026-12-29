// Plan 205: runs of the same tool across messages. While streaming, and in most
// transcripts, every tool call is its own assistant message, so "WebSearch ×4"
// spans four messages. The run map is computed once per messages array and read
// by each message through a string selector (re-render only on change).
import { useSyncExternalStore } from "react";
import { INTERNAL_TOOLS, runToolName, toolRunKeys, webSearchLinks } from "./tool-header";
import { hasCliNotice } from "../cli-notice";

type PartLike = {
  type?: string;
  toolName?: string;
  toolCallId?: string;
  result?: unknown;
  isError?: boolean;
  status?: { type?: string; reason?: string };
  artifact?: unknown;
  timing?: { startedAt?: number; completedAt?: number };
};
type MessageLike = { id: string; role: string; content?: readonly PartLike[]; metadata?: unknown };

export type RunHead = {
  role: "head"; run: string; name: string; count: number;
  running: boolean; failed: number; duration?: number; depth: number;
  /** Plan 207: total WebSearch results of the members that report them. */
  results?: number;
};

/** Sum of the WebSearch result counts, or undefined when no member reports one. */
export function runSearchResults(name: string, parts: readonly { result?: unknown }[]): number | undefined {
  if (name !== "WebSearch") return undefined;
  let total = 0; let seen = false;
  for (const p of parts) {
    const links = p.result === undefined ? null : webSearchLinks(p.result);
    if (links) { total += links.count; seen = true; }
  }
  return seen ? total : undefined;
}
export type RunMember = { role: "member"; run: string };
export type RunInfo = RunHead | RunMember;

const isRunning = (p: PartLike) => p.result === undefined &&
  (p.status?.type === undefined || p.status.type === "running" || p.status.type === "complete");
const isFailed = (p: PartLike) =>
  (p.status?.type === "incomplete" && p.status.reason !== "cancelled") ||
  (p.artifact as { isError?: unknown } | undefined)?.isError === true || p.isError === true;

const singleTool = (m: MessageLike): PartLike | null => {
  if (m.role !== "assistant" || !m.content || m.content.length !== 1) return null;
  const part = m.content[0]!;
  return part.type === "tool-call" ? part : null;
};

/** Message id → run role, for runs of two or more single-tool messages. */
export function computeMessageRuns(messages: readonly MessageLike[]): Map<string, RunInfo> {
  const out = new Map<string, RunInfo>();
  const parentOf = new Map<string, string>();
  for (const m of messages) for (const p of m.content ?? []) {
    const parent = (p.artifact as { parentToolCallId?: unknown } | undefined)?.parentToolCallId;
    if (p.type === "tool-call" && p.toolCallId && typeof parent === "string") parentOf.set(p.toolCallId, parent);
  }
  const depthOf = (id: string | undefined) => {
    let d = 0; let cur = id ? parentOf.get(id) : undefined; const seen = new Set<string>();
    while (cur && !seen.has(cur) && d < 8) { seen.add(cur); d++; cur = parentOf.get(cur); }
    return d;
  };
  let seq: { id: string; part: PartLike }[] = [];
  const flush = () => {
    if (seq.length < 2) { seq = []; return; }
    const keys = toolRunKeys(seq.map((s) => ({ type: "tool-call", toolName: s.part.toolName, artifact: s.part.artifact })));
    let i = 0;
    while (i < seq.length) {
      let j = i + 1;
      // A null key (a result shown open, 9056) never joins a run.
      while (j < seq.length && keys[i] !== null && keys[j] === keys[i]) j++;
      if (keys[i] !== null && j - i >= 2) {
        const members = seq.slice(i, j);
        const parts = members.map((m) => m.part);
        const { name, count } = runToolName(parts.map((p) => p.toolName));
        const running = parts.some(isRunning);
        const starts = parts.map((p) => p.timing?.startedAt).filter((t): t is number => typeof t === "number");
        const ends = parts.map((p) => p.timing?.completedAt).filter((t): t is number => typeof t === "number");
        const duration = !running && starts.length && ends.length === parts.length
          ? Math.max(0, Math.max(...ends) - Math.min(...starts)) : undefined;
        const run = members[0]!.part.toolCallId ?? members[0]!.id;
        const results = runSearchResults(name, parts);
        out.set(members[0]!.id, {
          role: "head", run, name, count, running, failed: parts.filter(isFailed).length,
          depth: depthOf(members[0]!.part.toolCallId),
          ...(duration !== undefined ? { duration } : {}),
          ...(results !== undefined ? { results } : {}),
        });
        for (const m of members.slice(1)) out.set(m.id, { role: "member", run });
      }
      i = j;
    }
    seq = [];
  };
  for (const m of messages) {
    const part = singleTool(m);
    // 0.5.9.9024: a CLI-started turn's first message (divider) opens a new run.
    if (part && hasCliNotice(m)) flush();
    if (part) seq.push({ id: m.id, part });
    else flush();
  }
  flush();
  return out;
}

type RunCache = { keys: Map<string, string>; members: string };
const cache = new WeakMap<object, RunCache>();
// One computeMessageRuns per messages array, shared by messageRunKey (each row) and
// runMemberSignature (the message list).
const runsFor = (messages: readonly MessageLike[]): RunCache => {
  let entry = cache.get(messages);
  if (!entry) {
    const keys = new Map<string, string>();
    const lines: string[] = [];
    for (const [k, v] of computeMessageRuns(messages)) {
      keys.set(k, JSON.stringify(v));
      if (v.role === "member") lines.push(`${k}\t${v.run}`);
    }
    entry = { keys, members: lines.join("\n") };
    cache.set(messages, entry);
  }
  return entry;
};
/** Selector helper: a stable string per message (cached per messages array). */
export function messageRunKey(messages: readonly MessageLike[], id: string): string {
  return runsFor(messages).keys.get(id) ?? "";
}

// 0.5.9.9000: the message list needs every member row up front, before it mounts,
// to give the rows of a closed run no space (they are `display: none`). One string
// per messages array (same cache life as messageRunKey), so the list re-renders
// only when the membership changes, not on every streamed token.
/** "id\trun" lines of every run member, in message order. */
export function runMemberSignature(messages: readonly MessageLike[]): string {
  return runsFor(messages).members;
}
/** Member id → run id, from runMemberSignature. */
export function parseRunMembers(signature: string): Map<string, string> {
  const members = new Map<string, string>();
  if (!signature) return members;
  for (const line of signature.split("\n")) {
    const tab = line.indexOf("\t");
    members.set(line.slice(0, tab), line.slice(tab + 1));
  }
  return members;
}
/** Members whose run is closed (hidden by CSS unless a card needs attention). */
export function closedRunMembers(members: ReadonlyMap<string, string>): Set<string> {
  const closed = new Set<string>();
  for (const [id, run] of members) if (!(openRuns.get(run) ?? false)) closed.add(id);
  return closed;
}

export const isInternalTool = (name: string | undefined) => INTERNAL_TOOLS.has(name ?? "");

// Open/closed state per run, shared by its head and members.
const openRuns = new Map<string, boolean>();
const listeners = new Set<() => void>();
export function setRunOpen(run: string, open: boolean) {
  if ((openRuns.get(run) ?? false) !== open) openVersion += 1;
  openRuns.set(run, open);
  for (const l of listeners) l();
}
let openVersion = 0;
/** Changes whenever any run opens or closes. */
export function useRunOpenVersion(): number {
  return useSyncExternalStore(
    (cb) => { listeners.add(cb); return () => { listeners.delete(cb); }; },
    () => openVersion,
    () => 0,
  );
}
export function useRunOpen(run: string | undefined): boolean {
  return useSyncExternalStore(
    (cb) => { listeners.add(cb); return () => { listeners.delete(cb); }; },
    () => (run ? openRuns.get(run) ?? false : false),
    () => false,
  );
}
export const _clearRunStateForTests = () => { openRuns.clear(); };
