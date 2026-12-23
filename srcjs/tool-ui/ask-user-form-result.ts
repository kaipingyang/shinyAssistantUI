// 0.5.9.9005/9006: reading a finished AskUserForm call. A submitted form, or one
// cancelled by the user / Stop / timeout, is shown by the card itself (questions and
// answers, or one "Cancelled" line), live and from history, like AskUserQuestion.
// "unavailable" (the form was never shown) and any other shape keep the ordinary
// argument and Result blocks.
const SHOWN_CANCEL_REASONS = new Set(["user", "stopped", "timeout", "cancelled"]);
export const ASK_USER_FORM_TOOL = "mcp__ui__AskUserForm";

const isRecord = (value: unknown): value is Record<string, unknown> =>
  Boolean(value) && typeof value === "object" && !Array.isArray(value);

function resultBody(result: unknown): unknown {
  let value = result;
  if (Array.isArray(value)) {
    if (value.length !== 1 || !isRecord(value[0]) || value[0].type !== "text") return undefined;
    value = value[0].text;
  }
  if (typeof value === "string") {
    const text = value.trim();
    if (!text.startsWith("{")) return undefined;
    try {
      return JSON.parse(text);
    } catch {
      return undefined;
    }
  }
  return value;
}

export type AskUserFormOutcome =
  | { kind: "submitted"; values: Record<string, unknown> }
  | { kind: "cancelled"; reason: string };

export function parseAskUserFormResult(result: unknown): AskUserFormOutcome | null {
  const body = resultBody(result);
  if (!isRecord(body) || !isRecord(body.values)) return null;
  if (body.submitted === true) return { kind: "submitted", values: body.values };
  if (body.submitted === false && typeof body.reason === "string" &&
      SHOWN_CANCEL_REASONS.has(body.reason)) return { kind: "cancelled", reason: body.reason };
  return null;
}

export function askUserFormSettled(result: unknown): boolean {
  return parseAskUserFormResult(result) !== null;
}

export function askUserFormCancelledText(reason: string): string {
  if (reason === "timeout") return "Cancelled (timed out)";
  if (reason === "stopped") return "Cancelled (stopped)";
  return "Cancelled";
}

export type AskUserFormAnswer =
  | { kind: "options"; items: string[] }
  | { kind: "text"; text: string }
  | { kind: "none" };
export type AskUserFormRow = { name: string; label: string; answer: AskUserFormAnswer };

type FieldSpec = { name: string; label: string; type: string; choices: string[] };

function fieldSpecs(args: unknown): FieldSpec[] {
  const fields = isRecord(args) && Array.isArray(args.fields) ? args.fields : [];
  const out: FieldSpec[] = [];
  for (const field of fields) {
    if (!isRecord(field) || typeof field.name !== "string" || !field.name) continue;
    out.push({
      name: field.name,
      label: typeof field.label === "string" && field.label.trim() ? field.label : field.name,
      type: typeof field.type === "string" ? field.type : "text",
      choices: Array.isArray(field.choices)
        ? field.choices.filter((c): c is string => typeof c === "string")
        : [],
    });
  }
  return out;
}

const scalarText = (value: unknown): string =>
  typeof value === "string" ? value : typeof value === "number" || typeof value === "boolean"
    ? String(value) : JSON.stringify(value);

function splitChoices(text: string, choices: string[]): string[] {
  if (choices.includes(text)) return [text];
  return text.split(",").map((item) => item.trim()).filter(Boolean);
}

function answerFor(field: FieldSpec, value: unknown): AskUserFormAnswer {
  if (value === undefined || value === null) return { kind: "none" };
  if (field.type === "checkbox") {
    return { kind: "text", text: value === true || value === "true" || value === "TRUE" ? "Yes" : "No" };
  }
  if (field.type === "select" || field.type === "multiselect") {
    const items = Array.isArray(value)
      ? value.map(scalarText).filter((item) => item.trim())
      : field.type === "multiselect" && typeof value === "string"
        ? splitChoices(value, field.choices)
        : [scalarText(value)].filter((item) => item.trim());
    return items.length ? { kind: "options", items } : { kind: "none" };
  }
  const text = Array.isArray(value) ? value.map(scalarText).join(", ") : scalarText(value);
  return text.trim() ? { kind: "text", text } : { kind: "none" };
}

/** One row per field in the arguments, then any answered name the arguments do not list. */
export function askUserFormRows(args: unknown, values: Record<string, unknown>): AskUserFormRow[] {
  const specs = fieldSpecs(args);
  const known = new Set(specs.map((s) => s.name));
  for (const name of Object.keys(values)) {
    if (!known.has(name)) specs.push({ name, label: name, type: "text", choices: [] });
  }
  return specs.map((spec) => ({ name: spec.name, label: spec.label, answer: answerFor(spec, values[spec.name]) }));
}

export const askUserFormTitle = (args: unknown): string | null =>
  isRecord(args) && typeof args.title === "string" && args.title.trim() ? args.title : null;

// --- The A2UI read-only summary the addin puts below the card (R .ask_form_summary_ops).
export type AskFormSummaryInfo = { title: string | null; names: string[] };

/** Title and field names of a settled AskUserForm summary surface, or null. */
export function askFormSummaryInfo(surfaceId: string, snapshot: readonly unknown[]): AskFormSummaryInfo | null {
  if (!surfaceId.startsWith("ask-form-")) return null;
  const components = new Map<string, Record<string, unknown>>();
  for (const op of snapshot) {
    const update = isRecord(op) && isRecord(op.updateComponents) ? op.updateComponents : null;
    if (!update || !Array.isArray(update.components)) continue;
    for (const c of update.components) if (isRecord(c) && typeof c.id === "string") components.set(c.id, c);
  }
  const children = components.get("root")?.children;
  if (!Array.isArray(children) || !children.includes("status") || children.includes("actions")) return null;
  const names = children
    .filter((id): id is string => typeof id === "string" && id.startsWith("summary-"))
    .map((id) => id.slice("summary-".length));
  const title = components.get("title")?.text;
  return { title: typeof title === "string" && title.trim() ? title : null, names };
}

/** Whether a settled AskUserForm card in these messages already shows this summary. */
export function askFormSummaryShownByCard(info: AskFormSummaryInfo, messages: readonly unknown[]): boolean {
  const wanted = [...info.names].sort().join("\u0000");
  for (const message of messages) {
    const content = isRecord(message) && Array.isArray(message.content) ? message.content : [];
    for (const part of content) {
      if (!isRecord(part) || part.type !== "tool-call" || part.toolName !== ASK_USER_FORM_TOOL) continue;
      const ann = isRecord(part.artifact) ? part.artifact : {};
      if (part.isError === true || ann.isError === true || ann.approvalResult === "denied") continue;
      const outcome = parseAskUserFormResult(part.result);
      if (!outcome) continue;
      const title = askUserFormTitle(part.args);
      if (title !== null && info.title !== null && title !== info.title) continue;
      const names = outcome.kind === "submitted" ? Object.keys(outcome.values).sort().join("\u0000") : "";
      if (names === wanted) return true;
    }
  }
  return false;
}
