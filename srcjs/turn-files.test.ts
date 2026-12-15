import { describe, expect, it, vi } from "vitest";
import {
  agentLogFiles, buildTurnRows, changedRowFor, commandFileTokens, createTurnFilesStore, inlineFileMentions, isSensitivePath,
  layoutTurnFiles, mentionedNotChanged, samePath, turnEditPaths, turnSummaryFor, turnTotals, type TurnFileRow,
} from "./turn-files";

const P = "/proj";
const ok = (id: string) => `The file ${id} has been updated.`;
const edit = (id: string, path: string, oldText: string, newText: string, parent?: string) => ({
  type: "tool-call", toolCallId: id, toolName: "Edit", args: { file_path: path, old_string: oldText, new_string: newText },
  result: ok(path), ...(parent ? { artifact: { parentToolCallId: parent } } : {}),
});
const write = (id: string, path: string, content: string, parent?: string) => ({
  type: "tool-call", toolCallId: id, toolName: "Write", args: { file_path: path, content },
  result: `File created successfully at: ${path}`, ...(parent ? { artifact: { parentToolCallId: parent } } : {}),
});
const tool = (id: string, toolName: string, args: Record<string, unknown>, parent?: string) => ({
  type: "tool-call", toolCallId: id, toolName, args, result: "ok", ...(parent ? { artifact: { parentToolCallId: parent } } : {}),
});
const row = (path: string, size: number, source: TurnFileRow["source"] = "edit", agent?: string): TurnFileRow =>
  ({ path, display: path, added: size, removed: 0, created: false, source, agent });

const turn = [
  { id: "u1", role: "user", content: [{ type: "text", text: "go" }] },
  { id: "a1", role: "assistant", content: [
    edit("e1", `${P}/R/summary.R`, "a", "a\nb\nc"),
    tool("ag1", "Agent", { subagent_type: "test-writer", description: "Write tests", run_in_background: true }),
    write("w1", `${P}/tests/test-summary.R`, "x\ny\n", "ag1"),
    tool("b1", "Bash", { command: "styler" }),
    tool("b2", "Bash", { command: "ls" }),
  ] },
  { id: "a2", role: "assistant", content: [{ type: "text", text: "Changed `R/summary.R`; labels come from `data/spec.csv` and `DESCRIPTION.md`.\n```r\nx <- `not/a.R`\n```" }] },
];

describe("turnSummaryFor", () => {
  it("groups parented edits under their agent and records Bash use", () => {
    const summary = turnSummaryFor(turn, "a1", false)!;
    expect(summary.endId).toBe("a2");
    expect(turnSummaryFor(turn, "a2", false)).toBe(summary);
    expect(summary.changes.map((c) => [c.path, c.agentId])).toEqual([
      [`${P}/R/summary.R`, undefined], [`${P}/tests/test-summary.R`, "ag1"]]);
    expect(summary.agents).toEqual([{ id: "ag1", label: "test-writer" }]);
    expect(summary.bashCount).toBe(2);
    expect(summary.bashKey).toBe("b1");
    expect(summary.mentions).toEqual(["R/summary.R", "data/spec.csv", "DESCRIPTION.md"]);
    // 0.5.8.9041: tool path arguments, then mentions.
    expect(summary.candidates).toEqual([`${P}/R/summary.R`, `${P}/tests/test-summary.R`,
      "R/summary.R", "data/spec.csv", "DESCRIPTION.md"]);
  });
  it("collects file names from Bash commands without running them (0.5.8.9041)", () => {
    expect(commandFileTokens(`Rscript -e 'ggsave("docs/x.png", p)' && cp a.R "out dir/b.R"; ls -la docs/`))
      .toEqual(["docs/x.png", "a.R", "dir/b.R"]);
    expect(commandFileTokens("curl https://example.com/a.json -o data/a.json --out=log.txt."))
      .toEqual(["data/a.json", "log.txt"]);
    expect(commandFileTokens("make all")).toEqual([]);
    const bash = [{ id: "u", role: "user", content: [{ type: "text", text: "go" }] },
      { id: "a", role: "assistant", content: [tool("b", "Bash", { command: "python plot.py > docs/x.png" }),
        tool("r", "Read", { file_path: `${P}/R/a.R` })] }];
    const many = [{ id: "u", role: "user", content: [{ type: "text", text: "go" }] },
      { id: "a", role: "assistant", content: [tool("b", "Bash", {
        command: Array.from({ length: 250 }, (_, i) => `f${i}.R`).join(" ") })] }];
    expect(turnSummaryFor(bash, "a", false)!.candidates).toEqual(["plot.py", "docs/x.png", `${P}/R/a.R`]);
    expect(turnSummaryFor(many, "a", false)!.candidates).toHaveLength(200);
  });
  it("is null for the running last turn", () => {
    expect(turnSummaryFor(turn, "a2", true)).toBeNull();
  });
});

describe("buildTurnRows", () => {
  it("adds background agent log edits once and command files not listed already", () => {
    const summary = turnSummaryFor(turn, "a2", false)!;
    const logs = agentLogFiles([{ toolUseId: "ag1", log: [
      { id: "w1", type: "tool", ok: true, filePath: `${P}/tests/test-summary.R`, added: 2, removed: 0, created: true },
      { id: "w2", type: "tool", ok: true, filePath: `${P}/tests/helper.R`, added: 5, removed: 0, created: true },
      { id: "w3", type: "tool", ok: false, filePath: `${P}/tests/failed.R`, added: 9, removed: 0 },
      { id: "r1", type: "tool", ok: true },
    ] }]);
    const rows = buildTurnRows(summary, logs, [
      { path: "R/summary.R", added: 9, removed: 9 }, { path: "R/utils.R", added: 3, removed: 5 },
    ], P);
    expect(rows.map((r) => [r.display, r.source, r.agent ?? null])).toEqual([
      ["R/summary.R", "edit", null],
      ["tests/test-summary.R", "agent", "test-writer"],
      ["tests/helper.R", "agent", "test-writer"],
      ["R/utils.R", "command", null],
    ]);
    expect(rows[3].path).toBe(`${P}/R/utils.R`);
    expect(turnEditPaths(summary, logs)).toEqual([`${P}/R/summary.R`, `${P}/tests/test-summary.R`, `${P}/tests/helper.R`]);
    expect(turnTotals(rows)).toMatchObject({ files: 4, byAgents: 2, byCommands: 1 });
  });
});

describe("layoutTurnFiles", () => {
  it("1 file is a single line", () => {
    expect(layoutTurnFiles([row("a", 1)]).mode).toBe("single");
    expect(layoutTurnFiles([]).mode).toBe("none");
  });
  it("2–3 files are rows with agent and command sections", () => {
    const layout = layoutTurnFiles([row("c", 1, "command"), row("a", 1), row("t", 1, "agent", "test-writer")]);
    expect(layout.mode).toBe("rows");
    if (layout.mode !== "rows") return;
    expect(layout.sections.map((s) => [s.kind, s.label ?? null, s.rows.map((r) => r.path)])).toEqual([
      ["edit", null, ["a"]], ["agent", "test-writer", ["t"]], ["command", null, ["c"]]]);
  });
  it("4+ files fold to the top 3 by lines changed", () => {
    const layout = layoutTurnFiles([row("s", 1), row("big", 90, "command"), row("mid", 20, "agent", "x"), row("m2", 20), row("z", 0)]);
    expect(layout.mode).toBe("folded");
    if (layout.mode !== "folded") return;
    expect(layout.visible.map((r) => r.path)).toEqual(["big", "mid", "m2"]);
    expect(layout.hidden.map((r) => r.path)).toEqual(["s", "z"]);
    expect(layoutTurnFiles([row("a", 1), row("b", 2), row("c", 3)]).mode).toBe("rows");
    expect(layoutTurnFiles([row("a", 1), row("b", 2), row("c", 3), row("d", 4)]).mode).toBe("folded");
  });
});

describe("inline reference marks", () => {
  const rows = [row(`${P}/R/summary.R`, 3), row(`${P}/R/utils.R`, 1, "command")];
  it("marks references to changed files (resolved or relative)", () => {
    expect(changedRowFor(rows, `${P}/R/summary.R`, "summary.R", P)?.path).toBe(`${P}/R/summary.R`);
    expect(changedRowFor(rows, null, "R/utils.R", P)?.path).toBe(`${P}/R/utils.R`);
    expect(changedRowFor(rows, `${P}/data/spec.csv`, "data/spec.csv", P)).toBeUndefined();
    expect(samePath("utils.R", `${P}/R/utils.R`)).toBe(true);
    expect(samePath("tils.R", `${P}/R/utils.R`)).toBe(false);
  });
  it("lists mentioned files that were not changed", () => {
    const summary = turnSummaryFor(turn, "a2", false)!;
    expect(mentionedNotChanged(summary, rows, P)).toEqual(["data/spec.csv", "DESCRIPTION.md"]);
    expect(inlineFileMentions("`a.R` and ``b.R`` and `x y`")).toEqual(["a.R"]);
  });
  it("never previews credentials files", () => {
    for (const path of ["/p/.Renviron", "/p/.env.local", "/h/.ssh/config", "/p/key.pem", "/p/id_rsa"]) expect(isSensitivePath(path)).toBe(true);
    expect(isSensitivePath("/p/R/app.R")).toBe(false);
  });
});

describe("createTurnFilesStore", () => {
  it("asks once per turn, accepts the reply and rechecks on demand", () => {
    const sent: unknown[] = [];
    let clock = 10_000;
    const store = createTurnFilesStore((request) => sent.push(request), { now: () => clock });
    const listener = vi.fn();
    store.subscribe(listener);
    expect(store.start({ threadId: "t", bashKey: "b1", project: P, startedAt: 4_000, exclude: ["a", "a"], bashCount: 2 })).toBe(true);
    expect(store.start({ threadId: "t", bashKey: "b1", startedAt: 0, exclude: [], bashCount: 1 })).toBe(false);
    expect(sent).toEqual([{ version: 1, requestId: expect.any(String), threadId: "t", project: P, elapsedMs: 6_000, exclude: ["a"], candidates: [] }]);
    expect(store.get("t", "b1")?.status).toBe("pending");
    const requestId = (sent[0] as { requestId: string }).requestId;
    store.accept({ requestId, ok: false, status: "timeout", elapsedMs: 3001 });
    expect(store.get("t", "b1")).toMatchObject({ status: "timeout", elapsedMs: 3001, bashCount: 2 });
    clock = 20_000;
    expect(store.recheck("t", "b1")).toBe(true);
    expect((sent[1] as { elapsedMs: number }).elapsedMs).toBe(16_000);
    store.accept({ requestId, ok: true, files: [{ path: "stale.R" }] });
    expect(store.get("t", "b1")?.status).toBe("pending");
    store.accept({ requestId: (sent[1] as { requestId: string }).requestId, ok: true, elapsedMs: 270,
      files: [{ path: "R/utils.R", added: 3, removed: 5 }, { bad: 1 }] });
    expect(store.get("t", "b1")).toMatchObject({ status: "ok", files: [{ path: "R/utils.R", added: 3, removed: 5 }] });
    expect(listener).toHaveBeenCalled();
  });
  it("shows mtime files while git tries again, and keeps them on a git timeout (0.5.8.9041)", () => {
    const sent: Array<{ requestId: string; candidates: string[] }> = [];
    const store = createTurnFilesStore((request) => sent.push(request));
    store.start({ threadId: "t", bashKey: "b", startedAt: 0, exclude: [], bashCount: 1, candidates: ["docs/x.png", "docs/x.png"] });
    expect(sent[0].candidates).toEqual(["docs/x.png"]);
    const file = { path: "docs/x.png", binary: true, via: "mtime" };
    store.accept({ requestId: sent[0].requestId, ok: false, partial: true, status: "retrying", files: [file] });
    expect(store.get("t", "b")).toMatchObject({ status: "retrying", files: [file] });
    expect(store.recheck("t", "b")).toBe(false);
    store.accept({ requestId: sent[0].requestId, ok: false, status: "timeout", files: [file], elapsedMs: 22_000 });
    expect(store.get("t", "b")).toMatchObject({ status: "timeout", files: [file] });
    store.accept({ requestId: sent[0].requestId, ok: true, files: [] });
    expect(store.get("t", "b")?.status).toBe("timeout");
    store.clear();
  });
  it("treats a missing reply as not checked", () => {
    vi.useFakeTimers();
    const store = createTurnFilesStore(() => {}, { timeoutMs: 1000 });
    store.start({ threadId: "t", bashKey: "b", startedAt: 0, exclude: [], bashCount: 1 });
    vi.advanceTimersByTime(1001);
    expect(store.get("t", "b")?.status).toBe("timeout");
    vi.useRealTimers();
  });
});
