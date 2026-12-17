// 0.5.8.9059: what an answered AskUserQuestion card shows instead of its raw result.
// The card itself shows the questions, the chosen answers, free text ("Other"), notes
// and the selected preview. A one-line note is added only when the card cannot say it:
// the call was declined or failed, or the recorded answers differ from the shown ones.
// A result in a shape we do not know keeps the ordinary result block.
import { splitMultiSelectAnswer } from "@/tool-views/ask-user-question-args";

export type AskAnswer = string | string[];
export type AskAnnotation = { notes?: string; preview?: string };
export type AskResult = {
  answers: Record<string, AskAnswer>;
  annotations: Record<string, AskAnnotation>;
};

const isRecord = (value: unknown): value is Record<string, unknown> =>
  Boolean(value) && typeof value === "object" && !Array.isArray(value);

const isAnswer = (value: unknown): value is AskAnswer =>
  typeof value === "string" ||
  (Array.isArray(value) && value.every((item) => typeof item === "string"));

function readAnnotations(value: unknown): Record<string, AskAnnotation> {
  const out: Record<string, AskAnnotation> = {};
  if (!isRecord(value)) return out;
  for (const [question, raw] of Object.entries(value)) {
    if (!isRecord(raw)) continue;
    const entry: AskAnnotation = {};
    if (typeof raw.notes === "string" && raw.notes.trim()) entry.notes = raw.notes;
    if (typeof raw.preview === "string" && raw.preview.trim()) entry.preview = raw.preview;
    if (entry.notes || entry.preview) out[question] = entry;
  }
  return out;
}

// Texts the CLI has used for a successful answer (2.1.x), and its closing sentences.
const TEXT_PREFIXES = [
  "Your questions have been answered: ",
  "The user answered: ",
  "User has answered your questions: ",
];
const TEXT_TAILS = [
  ". You can now continue",
  ". Read the answers carefully",
];
const PREVIEW_MARK = " selected preview:\n";
const NOTES_MARK = " user notes: ";

function parseSegment(seg: string): { answer: string; annotation: AskAnnotation } | null {
  const marks = [`"${PREVIEW_MARK}`, `"${NOTES_MARK}`]
    .map((mark) => seg.indexOf(mark))
    .filter((at) => at >= 0);
  if (!marks.length) {
    if (!seg.endsWith('"')) return null;
    return { answer: seg.slice(0, -1), annotation: {} };
  }
  const end = Math.min(...marks);
  const answer = seg.slice(0, end);
  let rest = seg.slice(end + 1);
  const annotation: AskAnnotation = {};
  if (rest.startsWith(PREVIEW_MARK)) {
    rest = rest.slice(PREVIEW_MARK.length);
    const at = rest.lastIndexOf(NOTES_MARK);
    const preview = at >= 0 ? rest.slice(0, at) : rest;
    if (preview.trim()) annotation.preview = preview;
    if (at >= 0) rest = rest.slice(at);
    else rest = "";
  }
  if (rest.startsWith(NOTES_MARK)) {
    const notes = rest.slice(NOTES_MARK.length);
    if (notes.trim()) annotation.notes = notes;
  } else if (rest) {
    return null;
  }
  return { answer, annotation };
}

function parseText(text: string, questions: readonly string[]): AskResult | null {
  const trimmed = text.trim();
  const prefix = TEXT_PREFIXES.find((p) => trimmed.startsWith(p));
  if (!prefix) return null;
  let body = trimmed.slice(prefix.length);
  const tailAt = Math.max(...TEXT_TAILS.map((tail) => body.lastIndexOf(tail)));
  if (tailAt < 0) return null;
  body = body.slice(0, tailAt);
  // Anchor on the known question texts: an answer may contain quotes or ", ".
  const anchors = questions
    .map((question) => ({ question, key: `"${question}"="` }))
    .map((a) => {
      let at = body.indexOf(a.key);
      while (at > 0 && body.slice(at - 2, at) !== ", ") at = body.indexOf(a.key, at + 1);
      return { ...a, at };
    })
    .filter((a) => a.at >= 0)
    .sort((a, b) => a.at - b.at);
  if (!anchors.length || anchors[0]!.at !== 0) return null;
  const out: AskResult = { answers: {}, annotations: {} };
  for (let i = 0; i < anchors.length; i++) {
    const a = anchors[i]!;
    const start = a.at + a.key.length;
    const next = anchors[i + 1];
    const seg = next ? body.slice(start, next.at - 2) : body.slice(start);
    const parsed = parseSegment(seg);
    if (!parsed) return null;
    out.answers[a.question] = parsed.answer;
    if (parsed.annotation.notes || parsed.annotation.preview) out.annotations[a.question] = parsed.annotation;
  }
  return out;
}

/**
 * The answers recorded in an AskUserQuestion result: the CLI's structured
 * `tool_use_result` (live) or the tool_result text (history). NULL when the
 * shape is not recognised.
 */
export function parseAskUserQuestionResult(
  result: unknown,
  questions: readonly string[],
): AskResult | null {
  if (isRecord(result)) {
    if (!isRecord(result.answers)) return null;
    const answers: Record<string, AskAnswer> = {};
    for (const [question, answer] of Object.entries(result.answers)) {
      if (isAnswer(answer)) answers[question] = answer;
    }
    return { answers, annotations: readAnnotations(result.annotations) };
  }
  if (typeof result === "string") return parseText(result, questions);
  return null;
}

const firstLine = (text: string) => {
  const line = text.trim().split(/\r?\n/, 1)[0] ?? "";
  return line.length > 160 ? `${line.slice(0, 159)}\u2026` : line;
};

function answerKey(answer: AskAnswer, multiSelect: boolean): string {
  const list = Array.isArray(answer) ? answer : multiSelect ? splitMultiSelectAnswer(answer) : [answer];
  return JSON.stringify(list.map((item) => item.trim()));
}

const REJECTED = "The user doesn't want to proceed with this tool use";

export type AskCardResult = {
  /** Answers to show in the card (shown answers win; the result fills the gaps). */
  answers: Record<string, AskAnswer>;
  annotations: Record<string, AskAnnotation>;
  /** One-line note under the questions, or null. */
  note: string | null;
  noteKind: "declined" | "error" | "differs" | null;
  /** True when the result shape is unknown: keep the ordinary result block. */
  fallback: boolean;
};

export function askUserQuestionCardResult(input: {
  questions: readonly { question: string; header?: string; multiSelect: boolean }[];
  shownAnswers: Record<string, AskAnswer> | undefined;
  shownAnnotations?: Record<string, AskAnnotation>;
  result: unknown;
  isError: boolean;
  denied: boolean;
}): AskCardResult {
  const shown = input.shownAnswers ?? {};
  const base = {
    answers: { ...shown },
    annotations: { ...(input.shownAnnotations ?? {}) },
  };
  const text = typeof input.result === "string" ? input.result : "";
  if (input.denied || text.trim().startsWith(REJECTED)) {
    return { ...base, note: "Declined", noteKind: "declined", fallback: false };
  }
  if (input.isError || text.trim() === "Session ended") {
    return { ...base, note: firstLine(text) || "Error", noteKind: "error", fallback: false };
  }
  const parsed = parseAskUserQuestionResult(input.result, input.questions.map((q) => q.question));
  if (!parsed) return { ...base, note: null, noteKind: null, fallback: true };

  const known = new Set(input.questions.map((q) => q.question));
  const answers: Record<string, AskAnswer> = {};
  for (const [question, answer] of Object.entries({ ...parsed.answers, ...shown })) {
    if (known.has(question)) answers[question] = answer;
  }
  const annotations = { ...parsed.annotations, ...base.annotations };
  const differs: string[] = [];
  input.questions.forEach((q, i) => {
    const mine = shown[q.question];
    const recorded = parsed.answers[q.question];
    if (mine === undefined || recorded === undefined) return;
    if (answerKey(mine, q.multiSelect) === answerKey(recorded, q.multiSelect)) return;
    const value = Array.isArray(recorded) ? recorded.join(", ") : recorded;
    differs.push(`${q.header || `Question ${i + 1}`}: ${value}`);
  });
  if (differs.length) {
    return {
      answers, annotations,
      note: `Recorded answer differs \u2014 ${differs.join("; ")}`,
      noteKind: "differs",
      fallback: false,
    };
  }
  return { answers, annotations, note: null, noteKind: null, fallback: false };
}
