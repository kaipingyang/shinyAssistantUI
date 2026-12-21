// Edit / MultiEdit diff lines: one computation feeds both the card header
// ("+N −M") and the diff body, so the two counts can never disagree.
//
// Line numbers are shown only when they are real file positions:
// * `annotations.diffHunks` — Claude Code's `structuredPatch` (jsdiff hunks
//   with oldStart/newStart), sent live with the tool result and in history;
// * `annotations.diffStartLine` — the old_string's first line in the file.
// Without either, callers hide the number column instead of numbering the
// snippet from 1 (those numbers would look like file lines but are not).
import { diffLines } from "diff";
import { getEditDiff } from "@/helpers";

export type DiffLineType = "add" | "del" | "normal";

export interface DiffLine {
  type: DiffLineType;
  content: string;
  oldLineNumber?: number;
  newLineNumber?: number;
  /** Separator between two non-adjacent hunks (no content, no numbers). */
  gap?: boolean;
}

export interface DiffLines {
  lines: DiffLine[];
  additions: number;
  deletions: number;
}

export interface PatchHunk {
  oldStart: number;
  oldLines: number;
  newStart: number;
  newLines: number;
  lines: string[];
}

const isCount = (v: unknown): v is number =>
  typeof v === "number" && Number.isInteger(v) && v >= 0;

/** Validated hunks, or null when the value is not a usable structuredPatch. */
export function parsePatchHunks(value: unknown): PatchHunk[] | null {
  if (!Array.isArray(value) || value.length === 0) return null;
  const hunks: PatchHunk[] = [];
  for (const h of value) {
    if (!h || typeof h !== "object") return null;
    const r = h as Record<string, unknown>;
    if (!isCount(r.oldStart) || !isCount(r.newStart) || !isCount(r.oldLines) ||
        !isCount(r.newLines)) return null;
    // R sends a one-element character vector as a bare string.
    const raw = typeof r.lines === "string" ? [r.lines] : r.lines;
    if (!Array.isArray(raw) || !raw.every((l) => typeof l === "string")) return null;
    hunks.push({
      oldStart: r.oldStart, oldLines: r.oldLines,
      newStart: r.newStart, newLines: r.newLines, lines: raw as string[],
    });
  }
  return hunks;
}

/** Diff lines with the real file line numbers carried by the hunks. */
export function hunkDiffLines(hunks: readonly PatchHunk[]): DiffLines {
  const lines: DiffLine[] = [];
  let additions = 0;
  let deletions = 0;
  hunks.forEach((hunk, index) => {
    if (index > 0) lines.push({ type: "normal", content: "", gap: true });
    let oldLine = hunk.oldStart;
    let newLine = hunk.newStart;
    for (const raw of hunk.lines) {
      const marker = raw[0];
      const content = raw.slice(1);
      if (marker === "+") {
        additions++;
        lines.push({ type: "add", content, newLineNumber: newLine++ });
      } else if (marker === "-") {
        deletions++;
        lines.push({ type: "del", content, oldLineNumber: oldLine++ });
      } else if (marker === " ") {
        lines.push({ type: "normal", content, oldLineNumber: oldLine++, newLineNumber: newLine++ });
      }
      // "\ No newline at end of file" and anything else: not a file line.
    }
  });
  return { lines, additions, deletions };
}

// A missing final newline must not count as a changed line: jsdiff treats
// "b" and "b\n" as different, which turned "a\nb" -> "a\nb\nc" into -1 +2.
const withFinalNewline = (s: string): string =>
  s === "" || s.endsWith("\n") ? s : `${s}\n`;

const snippetCache = new Map<string, DiffLines>();
const SNIPPET_CACHE_MAX = 16;

/** Line diff of two snippets; numbers start at `startLine` (1 when unknown). */
export function snippetDiffLines(oldText: string, newText: string, startLine = 1): DiffLines {
  const key = `${startLine}\u0000${oldText}\u0000${newText}`;
  const cached = snippetCache.get(key);
  if (cached) return cached;
  const changes = diffLines(withFinalNewline(oldText), withFinalNewline(newText));
  const lines: DiffLine[] = [];
  let oldLine = startLine;
  let newLine = startLine;
  let additions = 0;
  let deletions = 0;
  for (const change of changes) {
    if (change.value === "") continue;
    for (const content of change.value.replace(/\n$/, "").split("\n")) {
      if (change.added) {
        additions++;
        lines.push({ type: "add", content, newLineNumber: newLine++ });
      } else if (change.removed) {
        deletions++;
        lines.push({ type: "del", content, oldLineNumber: oldLine++ });
      } else {
        lines.push({ type: "normal", content, oldLineNumber: oldLine++, newLineNumber: newLine++ });
      }
    }
  }
  const out = { lines, additions, deletions };
  if (snippetCache.size >= SNIPPET_CACHE_MAX) {
    snippetCache.delete(snippetCache.keys().next().value as string);
  }
  snippetCache.set(key, out);
  return out;
}

export interface EditDiffSource {
  oldContent: string;
  newContent: string;
  startLine?: number;
  hunks?: PatchHunk[];
}

/** The lines the card shows, and whether their numbers are file positions. */
export function editDiffLines(src: EditDiffSource): DiffLines & { numbered: boolean } {
  if (src.hunks?.length) return { ...hunkDiffLines(src.hunks), numbered: true };
  const known = src.startLine !== undefined;
  return { ...snippetDiffLines(src.oldContent, src.newContent, src.startLine ?? 1), numbered: known };
}

export function diffStartLineOf(annotations?: Record<string, unknown>): number | undefined {
  const v = annotations?.diffStartLine;
  return typeof v === "number" && Number.isInteger(v) && v > 0 ? v : undefined;
}

/** Header counts for a built-in Edit / MultiEdit call, or null. */
export function editDiffStats(
  toolName: string | undefined,
  args: unknown,
  annotations?: Record<string, unknown>,
): { additions: number; deletions: number } | null {
  const diff = getEditDiff(toolName, args);
  if (!diff) return null;
  const d = editDiffLines({
    ...diff,
    startLine: diffStartLineOf(annotations),
    hunks: parsePatchHunks(annotations?.diffHunks) ?? undefined,
  });
  return { additions: d.additions, deletions: d.deletions };
}
