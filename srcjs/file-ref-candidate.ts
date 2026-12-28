// 0.5.9.9021: inline code that may name a file of any format.
//
// `parseFileRef()` (helpers.ts) keeps its known-extension whitelist, which is what a
// bare name needs (`df.head`, `shiny.ui` stay plain). A path with a folder part, or
// starting with `~/`, may have any extension or none (`out/t_ae.lst`, `/a/b/run.log`,
// `~/x/README`). URLs, globs, variables, `..`, `//` and folder paths ending in "/"
// are refused, as for folder references. Only R confirms the file exists; until then
// the code stays grey.
import { parseFileRef } from "./helpers";

export type InlineFileCandidate = { path: string; line?: number };

/** A path-shaped candidate with any extension (or none); null for anything else. */
export function parsePathFileRef(raw: string): InlineFileCandidate | null {
  if (!raw) return null;
  const text = raw.trim();
  if (text.length < 3 || text.length > 200) return null;
  const m = text.match(/^([^\s`'"()<>]+?)(?::(\d+))?$/);
  if (!m) return null;
  const path = m[1]!;
  if (/[*?[\]{}$|;&,=:\\]/.test(path) || path.includes("//")) return null;
  if (!path.includes("/") || path.endsWith("/")) return null;
  if (path.startsWith("~") && !path.startsWith("~/")) return null;
  const parts = path.split("/");
  if (parts.some((part) => part === "..")) return null;
  const base = parts[parts.length - 1]!;
  if (!base || base === "." || base === "~") return null;
  const line = m[2] ? Number(m[2]) : undefined;
  return line !== undefined ? { path, line } : { path };
}

/** Inline code as a file candidate: a known extension, or a path of any format. */
export function parseInlineFileRef(raw: string): InlineFileCandidate | null {
  return parseFileRef(raw) ?? parsePathFileRef(raw);
}

/** SAS datasets the Files tab shows as a table (R `.dataset_formats`). */
const DATASET_EXT = /\.(sas7bdat|xpt)$/i;
export const isDatasetPath = (path: string): boolean => DATASET_EXT.test(path);
