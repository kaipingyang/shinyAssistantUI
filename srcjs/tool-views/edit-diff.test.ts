import { describe, expect, it } from "vitest";
import {
  editDiffLines, editDiffStats, hunkDiffLines, parsePatchHunks, snippetDiffLines,
} from "./edit-diff";
import { toolResultSummary } from "@/tool-ui/tool-header";

// Shape of Claude Code's Edit tool_use_result.structuredPatch (synthetic content).
const HUNKS = [
  { oldStart: 40, oldLines: 4, newStart: 40, newLines: 5,
    lines: [" ctx a", " ctx b", "-old line", "+new line", "+added line", " ctx c"] },
  { oldStart: 90, oldLines: 1, newStart: 91, newLines: 1, lines: ["-x <- 1", "+x <- 2"] },
];

describe("parsePatchHunks", () => {
  it("accepts structuredPatch hunks and R's bare-string single line", () => {
    expect(parsePatchHunks(HUNKS)).toHaveLength(2);
    expect(parsePatchHunks([{ oldStart: 3, oldLines: 1, newStart: 3, newLines: 1, lines: "+a" }])![0]!.lines)
      .toEqual(["+a"]);
  });
  it("rejects malformed or empty patches", () => {
    expect(parsePatchHunks(undefined)).toBeNull();
    expect(parsePatchHunks([])).toBeNull();
    expect(parsePatchHunks([{ oldStart: "1", oldLines: 1, newStart: 1, newLines: 1, lines: [] }])).toBeNull();
    expect(parsePatchHunks([{ oldStart: 1.5, oldLines: 1, newStart: 1, newLines: 1, lines: [] }])).toBeNull();
    expect(parsePatchHunks([{ oldStart: 1, oldLines: 1, newStart: 1, newLines: 1, lines: [1] }])).toBeNull();
  });
});

describe("hunkDiffLines", () => {
  it("numbers lines from the hunk starts and separates hunks with a gap", () => {
    const d = hunkDiffLines(parsePatchHunks(HUNKS)!);
    expect(d.additions).toBe(3);
    expect(d.deletions).toBe(2);
    expect(d.lines.map((l) => [l.type, l.oldLineNumber, l.newLineNumber, !!l.gap])).toEqual([
      ["normal", 40, 40, false], ["normal", 41, 41, false],
      ["del", 42, undefined, false], ["add", undefined, 42, false], ["add", undefined, 43, false],
      ["normal", 43, 44, false],
      ["normal", undefined, undefined, true],
      ["del", 90, undefined, false], ["add", undefined, 91, false],
    ]);
  });
  it("skips the 'No newline at end of file' marker", () => {
    const d = hunkDiffLines([{ oldStart: 1, oldLines: 1, newStart: 1, newLines: 1,
      lines: ["-a", "\\ No newline at end of file", "+b"] }]);
    expect(d.lines.map((l) => l.type)).toEqual(["del", "add"]);
  });
});

describe("snippetDiffLines", () => {
  it("does not count a missing final newline as a changed line", () => {
    // Before 9059 this was -1 +3 in the body while the header said +2 −0.
    const d = snippetDiffLines("a\nb", "a\nb\nc\nd");
    expect([d.additions, d.deletions]).toEqual([2, 0]);
    expect(d.lines.map((l) => l.type)).toEqual(["normal", "normal", "add", "add"]);
  });
  it("starts numbering at startLine", () => {
    const d = snippetDiffLines("x", "y", 7);
    expect(d.lines.map((l) => l.oldLineNumber ?? l.newLineNumber)).toEqual([7, 7]);
  });
  it("handles empty sides", () => {
    expect(snippetDiffLines("", "a\nb")).toMatchObject({ additions: 2, deletions: 0 });
    expect(snippetDiffLines("a", "")).toMatchObject({ additions: 0, deletions: 1 });
  });
});

describe("editDiffLines", () => {
  it("prefers hunks; numbered only when positions are known", () => {
    expect(editDiffLines({ oldContent: "a", newContent: "b", hunks: parsePatchHunks(HUNKS)! }).numbered).toBe(true);
    expect(editDiffLines({ oldContent: "a", newContent: "b", startLine: 3 }).numbered).toBe(true);
    expect(editDiffLines({ oldContent: "a", newContent: "b" }).numbered).toBe(false);
  });
});

describe("header and body share one count", () => {
  const args = { file_path: "f.R", old_string: "a\nb", new_string: "a\nb\nc\nd" };
  it("header equals body for snippet diffs", () => {
    const body = editDiffLines({ oldContent: args.old_string, newContent: args.new_string });
    expect(toolResultSummary("Edit", args, "ok", false, false))
      .toEqual({ text: `+${body.additions} −${body.deletions}`, tone: "default" });
  });
  it("header uses the patch counts when hunks are known", () => {
    const ann = { diffHunks: HUNKS };
    expect(editDiffStats("Edit", args, ann)).toEqual({ additions: 3, deletions: 2 });
    expect(toolResultSummary("Edit", args, "ok", false, false, ann))
      .toEqual({ text: "+3 −2", tone: "default" });
  });
  it("header counts a scattered change the way the body shows it", () => {
    // Prefix/suffix trimming used to report the whole middle as changed (+5 −5).
    const o = "1\n2\n3\n4\n5"; const n = "one\n2\n3\n4\nfive";
    expect(toolResultSummary("Edit", { old_string: o, new_string: n }, "ok", false, false))
      .toEqual({ text: "+2 −2", tone: "default" });
  });
});
