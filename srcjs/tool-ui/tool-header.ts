// Plan 205: the tool card header in the Claude Code CLI style — `Tool(args)` with a
// line icon by tool kind, a short result summary, and runs of the same tool merged.
// Pure helpers; the components live in tool-fallback.tsx and tool-run.tsx.
import { isPlainObject, sendMessageResultSummary } from "../tool-views/fields";
import { parseBashResult } from "../tool-views/bash-result";

export type ToolKind =
  | "terminal" | "file" | "edit" | "search" | "web" | "code-search"
  | "agent" | "todo" | "mcp" | "other";

const KIND_BY_NAME: Record<string, ToolKind> = {
  Bash: "terminal", BashOutput: "terminal", KillShell: "terminal", KillBash: "terminal",
  Read: "file", NotebookRead: "file",
  Edit: "edit", MultiEdit: "edit", Write: "edit", NotebookEdit: "edit",
  WebSearch: "search",
  WebFetch: "web",
  Grep: "code-search", Glob: "code-search", LS: "code-search",
  Agent: "agent", Task: "agent",
  TodoWrite: "todo",
};

/** Internal lookup steps that join the neighbouring run instead of taking a row. */
export const INTERNAL_TOOLS = new Set(["ToolSearch"]);

export function toolKind(name: string | undefined): ToolKind {
  if (!name) return "other";
  if (name.startsWith("mcp__")) return "mcp";
  return KIND_BY_NAME[name] ?? "other";
}

/** `mcp__server__tool` → `server · tool`; everything else unchanged. */
export function toolHeaderName(name: string | undefined): string {
  if (!name) return "tool";
  const m = /^mcp__(.+?)__(.+)$/.exec(name);
  return m ? `${m[1]} · ${m[2]}` : name;
}

export type ToolSummary = { text: string; tone: "default" | "error" } | null;

const resultText = (result: unknown): string | null => {
  if (typeof result === "string") return result;
  if (Array.isArray(result)) {
    const texts = result
      .map((b) => (b && typeof b === "object" && typeof (b as { text?: unknown }).text === "string"
        ? (b as { text: string }).text : null))
      .filter((t): t is string => t !== null);
    return texts.length ? texts.join("\n") : null;
  }
  if (result && typeof result === "object" && typeof (result as { text?: unknown }).text === "string") {
    return (result as { text: string }).text;
  }
  return null;
};

const lines = (s: string): string[] => (s === "" ? [] : s.replace(/\n$/, "").split("\n"));

/** Lines added and removed, outside the common prefix and suffix. */
export function lineChange(oldText: string, newText: string): { added: number; removed: number } {
  const a = lines(oldText);
  const b = lines(newText);
  let start = 0;
  while (start < a.length && start < b.length && a[start] === b[start]) start++;
  let endA = a.length - 1;
  let endB = b.length - 1;
  while (endA >= start && endB >= start && a[endA] === b[endB]) { endA--; endB--; }
  return { removed: Math.max(0, endA - start + 1), added: Math.max(0, endB - start + 1) };
}

const str = (v: unknown): string | null => (typeof v === "string" ? v : null);

/** The host of a URL without "www.", or null when it is not an http(s) URL. */
export function urlHost(url: unknown): string | null {
  if (typeof url !== "string") return null;
  try {
    const u = new URL(url);
    if (u.protocol !== "http:" && u.protocol !== "https:") return null;
    return u.hostname.replace(/^www\./i, "") || null;
  } catch {
    return null;
  }
}

/** The JSON array that starts at `from` (string-aware bracket matching). */
const jsonArrayAt = (text: string, from: number): unknown[] | null => {
  if (text[from] !== "[") return null;
  let depth = 0; let inString = false; let escaped = false;
  for (let i = from; i < text.length; i++) {
    const c = text[i];
    if (inString) {
      if (escaped) escaped = false;
      else if (c === "\\") escaped = true;
      else if (c === "\"") inString = false;
      continue;
    }
    if (c === "\"") inString = true;
    else if (c === "[") depth++;
    else if (c === "]" && --depth === 0) {
      try {
        const parsed = JSON.parse(text.slice(from, i + 1));
        return Array.isArray(parsed) ? parsed : null;
      } catch {
        return null;
      }
    }
  }
  return null;
};

/**
 * Plan 207: the `Links: [...]` list of a WebSearch result, as a count and up to
 * three distinct domains (host only, never the query string). Null when the list
 * is missing or not valid JSON: the header never guesses.
 */
export function webSearchLinks(result: unknown): { count: number; domains: string[] } | null {
  const text = resultText(result);
  if (text === null) return null;
  const m = /(^|\n)Links:\s*/.exec(text);
  if (!m) return null;
  const links = jsonArrayAt(text, m.index + m[0].length);
  if (!links) return null;
  const domains: string[] = [];
  for (const link of links) {
    const host = urlHost((link as { url?: unknown } | null)?.url);
    if (host && !domains.includes(host)) domains.push(host);
    if (domains.length === 3) break;
  }
  return { count: links.length, domains };
}

/**
 * A short, reliable result summary for the header, or null when it cannot be
 * known (never guessed). `pending` = no result yet.
 */
export function toolResultSummary(
  name: string | undefined,
  args: unknown,
  result: unknown,
  isError: boolean,
  pending: boolean,
): ToolSummary {
  if (pending) return null;
  const a = (args && typeof args === "object" && !Array.isArray(args) ? args : {}) as Record<string, unknown>;
  const text = resultText(result);
  switch (name) {
    case "Bash": {
      // 0.5.8.9034: the live structured result ({stdout, stderr, interrupted, ...}).
      if (text === null && isPlainObject(result)) {
        const bash = parseBashResult(result, isError);
        if (bash) {
          if (bash.interrupted) return null;
          if (bash.backgroundTaskId) return { text: "background", tone: "default" };
          if (bash.exitCode !== undefined) {
            return { text: `exit ${bash.exitCode}`, tone: bash.exitCode === 0 ? "default" : "error" };
          }
        }
      }
      if (text !== null) {
        const code = /^Exit code (\d+)/m.exec(text);
        if (code) return { text: `exit ${code[1]}`, tone: code[1] === "0" ? "default" : "error" };
        if (/^Command running in background/m.test(text)) return { text: "background", tone: "default" };
        if (/^(Interrupted|Session ended)/.test(text.trim())) return null;
      }
      if (isError) return null;
      return text !== null || a.run_in_background !== true ? { text: "exit 0", tone: "default" } : null;
    }
    case "Read": {
      if (isError || text === null) return null;
      const numbered = text.split("\n").filter((l) => /^\s*\d+(\t|→)/.test(l)).length;
      return numbered > 0 ? { text: `${numbered} ${numbered === 1 ? "line" : "lines"}`, tone: "default" } : null;
    }
    case "Edit": {
      if (isError) return null;
      const o = str(a.old_string); const n = str(a.new_string);
      if (o === null || n === null) return null;
      const { added, removed } = lineChange(o, n);
      return { text: `+${added} −${removed}`, tone: "default" };
    }
    case "MultiEdit": {
      if (isError || !Array.isArray(a.edits)) return null;
      let added = 0; let removed = 0;
      for (const e of a.edits) {
        const o = str((e as Record<string, unknown>)?.old_string);
        const n = str((e as Record<string, unknown>)?.new_string);
        if (o === null || n === null) return null;
        const d = lineChange(o, n); added += d.added; removed += d.removed;
      }
      return { text: `+${added} −${removed}`, tone: "default" };
    }
    case "Write": {
      if (isError) return null;
      const c = str(a.content);
      return c === null ? null : { text: `+${lines(c).length}`, tone: "default" };
    }
    case "WebSearch": {
      if (isError) return null;
      const links = webSearchLinks(result);
      if (!links) return null;
      const label = `${links.count} ${links.count === 1 ? "result" : "results"}`;
      return { text: links.domains.length ? `${label} · ${links.domains.join(", ")}` : label, tone: "default" };
    }
    case "SendMessage": {
      if (isError) return null;
      const line = sendMessageResultSummary(result);
      return line ? { text: line, tone: "default" } : null;
    }
    case "WebFetch": {
      const host = urlHost(a.url);
      if (!host) return null;
      if (isError) {
        const status = text !== null ? /status(?: code)?:?\s*(\d{3})\b/i.exec(text) : null;
        return { text: status ? `${host} · ${status[1]}` : host, tone: "error" };
      }
      return { text: host, tone: "default" };
    }
    default:
      return null;
  }
}

type PartLike = {
  type: string;
  toolName?: string;
  artifact?: unknown;
};

const parentOf = (p: PartLike): string => {
  const ann = p.artifact as { parentToolCallId?: unknown } | undefined;
  return typeof ann?.parentToolCallId === "string" ? ann.parentToolCallId : "";
};

/**
 * One run key per part (null for non tool-call parts). Consecutive tool calls of
 * the same tool under the same parent share a key; an internal step (ToolSearch)
 * takes the key of the next real tool in the sequence, else the previous one.
 */
// 0.5.8.9059: AskUserQuestion cards stay open (questions + answers), so they are
// never merged into a collapsed "×N" run either.
const ALWAYS_OPEN_TOOLS = new Set(["AskUserQuestion"]);
const showsOpen = (p: PartLike): boolean =>
  ALWAYS_OPEN_TOOLS.has(p.toolName ?? "") ||
  (p.artifact as { defaultOpen?: unknown } | undefined)?.defaultOpen === true;

export function toolRunKeys(parts: readonly PartLike[]): (string | null)[] {
  const keys: (string | null)[] = parts.map(() => null);
  let i = 0;
  while (i < parts.length) {
    if (parts[i]!.type !== "tool-call") { i++; continue; }
    let j = i;
    while (j < parts.length && parts[j]!.type === "tool-call") j++;
    const own = (k: number) => `group-run:${parts[k]!.toolName ?? "tool"}::${parentOf(parts[k]!)}`;
    for (let k = i; k < j; k++) {
      const p = parts[k]!;
      // 9056: a result shown open on purpose (artifact.defaultOpen, e.g. HTML
      // reports) stays a card of its own instead of hiding in a collapsed run.
      if (showsOpen(p)) { keys[k] = null; continue; }
      if (!INTERNAL_TOOLS.has(p.toolName ?? "")) { keys[k] = own(k); continue; }
      let found: string | null = null;
      for (let n = k + 1; n < j && !found; n++) {
        if (!INTERNAL_TOOLS.has(parts[n]!.toolName ?? "") && parentOf(parts[n]!) === parentOf(p)) found = own(n);
      }
      for (let n = k - 1; n >= i && !found; n--) {
        if (!INTERNAL_TOOLS.has(parts[n]!.toolName ?? "") && parentOf(parts[n]!) === parentOf(p)) found = own(n);
      }
      keys[k] = found ?? own(k);
    }
    i = j;
  }
  return keys;
}

/** The tool a run is named after: its first real (non-internal) member. */
export function runToolName(names: readonly (string | undefined)[]): { name: string; count: number } {
  const real = names.filter((n) => !INTERNAL_TOOLS.has(n ?? ""));
  if (!real.length) return { name: names[0] ?? "tool", count: names.length };
  return { name: real[0] ?? "tool", count: real.length };
}
