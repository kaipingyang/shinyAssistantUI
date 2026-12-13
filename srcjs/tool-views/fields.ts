// 0.5.8.9012: generic field view for tools without a dedicated view (MCP tools
// and the rest). Pure helpers; FieldsView.tsx renders them.
import type { FieldEntry } from "./types";

/** A string up to this length without a line break shows in the key/value table. */
export const SCALAR_MAX_CHARS = 120;
/** Long text collapses beyond this many lines (or TEXT_COLLAPSE_CHARS characters). */
export const TEXT_COLLAPSE_LINES = 6;
export const TEXT_COLLAPSE_CHARS = 480;

export const isPlainObject = (v: unknown): v is Record<string, unknown> =>
  v !== null && typeof v === "object" && !Array.isArray(v);

export function prettyJson(value: unknown): string {
  try {
    return JSON.stringify(value, null, 2) ?? String(value);
  } catch {
    return String(value);
  }
}

const sizeLabel = (value: object): string => {
  if (Array.isArray(value)) return `${value.length} ${value.length === 1 ? "item" : "items"}`;
  const n = Object.keys(value).length;
  return `${n} ${n === 1 ? "key" : "keys"}`;
};

export function fieldEntry(key: string, value: unknown): FieldEntry {
  if (typeof value === "string") {
    return value.length <= SCALAR_MAX_CHARS && !/[\r\n]/.test(value)
      ? { key, type: "scalar", value }
      : { key, type: "text", value };
  }
  if (value === null || value === undefined) return { key, type: "scalar", value: String(value) };
  if (typeof value !== "object") return { key, type: "scalar", value: String(value) };
  const empty = Array.isArray(value) ? value.length === 0 : Object.keys(value).length === 0;
  if (empty) return { key, type: "scalar", value: Array.isArray(value) ? "[]" : "{}" };
  return { key, type: "json", value: prettyJson(value), size: sizeLabel(value) };
}

/** Entries of an object in key order, skipping `skip`. */
export function fieldsFromObject(
  obj: Record<string, unknown>,
  skip: ReadonlySet<string> = new Set(),
): FieldEntry[] {
  return Object.entries(obj)
    .filter(([k]) => !skip.has(k))
    .map(([k, v]) => fieldEntry(k, v));
}

/** Whether a long text field starts collapsed (decided from the text, never measured). */
export function textNeedsCollapse(text: string): boolean {
  if (text.length > TEXT_COLLAPSE_CHARS) return true;
  let lines = 1;
  for (let i = 0; i < text.length; i++) {
    if (text.charCodeAt(i) === 10 && ++lines > TEXT_COLLAPSE_LINES) return true;
  }
  return false;
}

/** A tool result that is (or parses as) a plain JSON object, else null. */
export function resultObject(result: unknown): Record<string, unknown> | null {
  if (isPlainObject(result)) return result;
  if (typeof result !== "string") return null;
  const t = result.trim();
  if (!(t.startsWith("{") && t.endsWith("}"))) return null;
  try {
    const parsed: unknown = JSON.parse(t);
    return isPlainObject(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

const resultText = (result: unknown): string | null => {
  if (typeof result === "string") return result;
  if (Array.isArray(result)) {
    const texts = result
      .map((b) => (isPlainObject(b) && typeof b.text === "string" ? b.text : null))
      .filter((t): t is string => t !== null);
    return texts.length ? texts.join("\n") : null;
  }
  if (isPlainObject(result) && typeof result.text === "string") return result.text;
  return null;
};

/**
 * SendMessage result in one line: "resumed agent", "delivered", or the tool's
 * own short message. Null when nothing reliable can be said.
 */
export function sendMessageResultSummary(result: unknown): string | null {
  const obj = resultObject(result);
  const text = obj ? null : resultText(result);
  if (obj) {
    if (obj.success === false) return null;
    const msg = typeof obj.message === "string" ? obj.message : "";
    if (/resum/i.test(msg) || obj.resumed === true) return "resumed agent";
    if (obj.success === true || /deliver|sent|queued|inbox/i.test(msg)) return "delivered";
    return null;
  }
  if (text === null) return null;
  if (/resum/i.test(text)) return "resumed agent";
  if (/deliver|sent|queued|inbox/i.test(text)) return "delivered";
  return null;
}

const TASK_ID_KEYS = ["task_id", "taskId", "shell_id", "bash_id", "agent_id", "id"];
export const TASK_TOOLS = new Set(["TaskStop", "TaskOutput", "BashOutput", "KillShell", "KillBash", "Monitor"]);

export function taskIdFromArgs(a: Record<string, unknown>): string | undefined {
  for (const k of TASK_ID_KEYS) {
    const v = a[k];
    if (typeof v === "string" && v.trim()) return v.trim();
  }
  return undefined;
}

/** A task id named in a tool result (Monitor reports the id it started). */
export function taskIdFromResult(result: unknown): string | undefined {
  const obj = resultObject(result);
  if (obj) {
    const id = taskIdFromArgs(obj);
    if (id) return id;
  }
  const text = resultText(result);
  if (!text) return undefined;
  const m = /\b(?:task|shell|bash)[ _-]?id["']?\s*[:=]\s*["']?([A-Za-z0-9_-]{3,})/i.exec(text) ??
    /\btask\s+([A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)\b/i.exec(text);
  return m?.[1];
}

export const TASK_ID_KEY_SET = new Set(TASK_ID_KEYS);
