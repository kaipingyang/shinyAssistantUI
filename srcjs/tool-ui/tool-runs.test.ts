import { describe, expect, it } from "vitest";
import {
  _clearRunStateForTests, closedRunMembers, computeMessageRuns, messageRunKey, parseRunMembers,
  runMemberSignature, setRunOpen,
} from "./tool-runs";

const msg = (id: string, toolName: string, extra: Record<string, unknown> = {}) => ({
  id, role: "assistant",
  content: [{ type: "tool-call", toolName, toolCallId: `tc-${id}`, result: "ok",
    status: { type: "complete" }, timing: { startedAt: 1000, completedAt: 2000 }, ...extra }],
});
const text = (id: string) => ({ id, role: "assistant", content: [{ type: "text", text: "hi" }] });

describe("computeMessageRuns", () => {
  it("joins consecutive single-tool messages of one tool", () => {
    const runs = computeMessageRuns([msg("a", "WebSearch"), msg("b", "WebSearch"), msg("c", "WebSearch")]);
    expect(runs.get("a")).toMatchObject({ role: "head", run: "tc-a", name: "WebSearch", count: 3, running: false, failed: 0 });
    expect(runs.get("b")).toEqual({ role: "member", run: "tc-a" });
    expect(runs.get("c")).toEqual({ role: "member", run: "tc-a" });
  });
  it("breaks on text and on another tool; single calls get nothing", () => {
    const runs = computeMessageRuns([msg("a", "Bash"), text("t"), msg("b", "Bash"), msg("c", "Read"), msg("d", "Bash")]);
    expect(runs.size).toBe(0);
  });
  it("lets ToolSearch join the following run", () => {
    const runs = computeMessageRuns([msg("s", "ToolSearch"), msg("a", "WebSearch"), msg("b", "WebSearch")]);
    expect(runs.get("s")).toMatchObject({ role: "head", name: "WebSearch", count: 2 });
    expect(runs.get("b")).toEqual({ role: "member", run: "tc-s" });
  });
  it("reports running, failures and depth", () => {
    const runs = computeMessageRuns([
      msg("p", "Agent"),
      msg("a", "Bash", { artifact: { parentToolCallId: "tc-p" }, status: { type: "incomplete", reason: "error" } }),
      msg("b", "Bash", { artifact: { parentToolCallId: "tc-p" }, result: undefined, status: { type: "running" } }),
    ]);
    expect(runs.get("a")).toMatchObject({ role: "head", count: 2, running: true, failed: 1, depth: 1 });
    expect(runs.get("a")).not.toHaveProperty("duration");
  });
  it("counts a failure reported on the part (live isError)", () => {
    const runs = computeMessageRuns([msg("a", "Bash"), msg("b", "Bash", { isError: true })]);
    expect(runs.get("a")).toMatchObject({ failed: 1 });
  });
  it("caches one string per message for the selector", () => {
    const messages = [msg("a", "Read"), msg("b", "Read")];
    expect(JSON.parse(messageRunKey(messages, "a"))).toMatchObject({ role: "head", count: 2, duration: 1000 });
    expect(messageRunKey(messages, "zzz")).toBe("");
  });
});

describe("Plan 207: total web search results on a run", () => {
  const res = (n: number) => `Web search results for query: "q"\n\nLinks: ${JSON.stringify(
    Array.from({ length: n }, (_, i) => ({ title: `t${i}`, url: `https://s${i}.example.com/` })))}\n\nok`;
  it("sums the results of the members that report them", () => {
    const runs = computeMessageRuns([
      msg("a", "WebSearch", { result: res(3) }), msg("b", "WebSearch", { result: res(5) }),
      msg("c", "WebSearch", { result: "prose without links" }),
    ]);
    expect(runs.get("a")).toMatchObject({ role: "head", count: 3, results: 8 });
  });
  it("leaves results out when no member reports them, and for other tools", () => {
    const none = computeMessageRuns([msg("a", "WebSearch"), msg("b", "WebSearch")]);
    expect(none.get("a")).not.toHaveProperty("results");
    const bash = computeMessageRuns([msg("a", "Bash", { result: res(2) }), msg("b", "Bash", { result: res(2) })]);
    expect(bash.get("a")).not.toHaveProperty("results");
  });
});

// 9056: a result its tool asked to show open (artifact.defaultOpen, e.g. HTML
// reports) never hides inside a collapsed "Tool ×N" run (verify_html_lazy_mount).
describe("results meant to be shown open", () => {
  it("do not join a run", () => {
    const open = { artifact: { resultType: "html", defaultOpen: true } };
    const runs = computeMessageRuns([msg("a", "render_report", open), msg("b", "render_report", open), msg("c", "render_report", open)]);
    expect(runs.size).toBe(0);
  });
  it("split a run without joining it", () => {
    const runs = computeMessageRuns([msg("a", "Bash"), msg("b", "Bash"),
      msg("h", "Bash", { artifact: { defaultOpen: true } }), msg("c", "Bash"), msg("d", "Bash")]);
    expect(runs.get("a")).toMatchObject({ role: "head", count: 2 });
    expect(runs.has("h")).toBe(false);
    expect(runs.get("c")).toMatchObject({ role: "head", count: 2 });
  });
  it("defaultOpen false still joins", () => {
    const closed = { artifact: { defaultOpen: false } };
    const runs = computeMessageRuns([msg("a", "Read", closed), msg("b", "Read", closed)]);
    expect(runs.get("a")).toMatchObject({ role: "head", count: 2 });
  });
});

describe("collapsed run members (0.5.9.9000)", () => {
  it("lists the members of closed runs, cached per messages array", () => {
    _clearRunStateForTests();
    const messages = [msg("a", "Bash"), msg("b", "Bash"), msg("c", "Bash"), text("t"), msg("d", "Read")];
    const signature = runMemberSignature(messages);
    expect(runMemberSignature(messages)).toBe(signature);
    const members = parseRunMembers(signature);
    expect([...members.entries()]).toEqual([["b", "tc-a"], ["c", "tc-a"]]);
    expect(closedRunMembers(members)).toEqual(new Set(["b", "c"]));
    setRunOpen("tc-a", true);
    expect(closedRunMembers(members)).toEqual(new Set());
    setRunOpen("tc-a", false);
    expect(closedRunMembers(members)).toEqual(new Set(["b", "c"]));
    expect(parseRunMembers("")).toEqual(new Map());
  });
});
