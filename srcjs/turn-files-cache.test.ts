// 0.5.8.9024: turn summaries and turn file changes are cached per turn (not per messages
// array), and the line diffs per tool call, so a streaming chunk recomputes only the turn
// that changed. The results must match the uncached 0.5.8.9021 logic item by item.
import { fromThreadMessageLike, type ThreadMessageLike } from "@assistant-ui/core";
import { describe, expect, it } from "vitest";
import { diffStats, turnFileChanges } from "./file-preview";
import { turnSummaries, turnSummaryFor } from "./turn-files";
import * as ref from "./test-support/turn-files-reference";

type Msg = { id: string; role: "user" | "assistant"; content: Array<Record<string, unknown>> };

const body = Array.from({ length: 120 }, (_, i) => `line ${i} some code x <- f(${i})`).join("\n");
const ok = (path: string) => `The file ${path} has been updated successfully.`;

/** A synthetic history: per turn a user row and four assistant rows with edits, agents, Bash and prose. */
function history(turns: number, offset = 0): Msg[] {
  const out: Msg[] = [];
  for (let t = offset; t < offset + turns; t++) {
    out.push({ id: `u${t}`, role: "user", content: [{ type: "text", text: `do it ${t}` }] });
    for (let k = 0; k < 4; k++) {
      const content: Array<Record<string, unknown>> = [
        { type: "text", text: `Edited \`R/server.R:12\` and \`srcjs/runtime.ts\` turn ${t} `.repeat(5) },
        { type: "tool-call", toolCallId: `c${t}_${k}`, toolName: "Edit", result: ok(`/p/R/f${k}.R`),
          args: { file_path: `/p/R/f${k}.R`, old_string: body, new_string: body.replace("line 5", `LINE 5 ${t}`).replace("line 90", "L90") } },
      ];
      if (k === 1) {
        content.push({ type: "tool-call", toolCallId: `ag${t}`, toolName: "Agent", result: "done",
          args: { subagent_type: "test-writer", description: "Write tests" } });
        content.push({ type: "tool-call", toolCallId: `w${t}`, toolName: "Write", result: `File created successfully at: /p/tests/t${t}.R`,
          args: { file_path: `/p/tests/t${t}.R`, content: `a\nb ${t}\n` }, artifact: { parentToolCallId: `ag${t}` } });
      }
      if (k === 2) {
        content.push({ type: "tool-call", toolCallId: `b${t}`, toolName: "Bash", result: "ok", args: { command: "ls" } });
        content.push({ type: "tool-call", toolCallId: `m${t}`, toolName: "MultiEdit", result: ok("/p/R/m.R"),
          args: { file_path: "/p/R/m.R", edits: [{ old_string: "a\nb", new_string: "a\nB" }, { old_string: "x", new_string: "y\nz" }] } });
        content.push({ type: "tool-call", toolCallId: `x${t}`, toolName: "Edit", result: "<tool_use_error>no match</tool_use_error>",
          args: { file_path: "/p/R/bad.R", old_string: "q", new_string: "r" } });
      }
      out.push({ id: `a${t}_${k}`, role: "assistant", content });
    }
  }
  return out;
}

/** What the store hands the UI: fresh message and tool-call part objects, same args/result/text refs. */
const exported = (messages: readonly Msg[]) =>
  messages.map((m) => fromThreadMessageLike(m as unknown as ThreadMessageLike, m.id, { type: "complete", reason: "stop" }));

/** A streaming chunk: the last assistant row's first text part grows (as runtime.ts onChunk does). */
function appendChunk(messages: readonly Msg[], chunk: string): Msg[] {
  const last = messages.length - 1;
  return messages.map((m, i) => (i !== last ? m : {
    ...m,
    content: m.content.map((p, j) => (j === m.content.findIndex((q) => q.type === "text") ? { ...p, text: `${p.text}${chunk}` } : p)),
  }));
}

const assistantIds = (messages: readonly { id: string; role: string }[]) =>
  messages.filter((m) => m.role === "assistant").map((m) => m.id);

// 0.5.8.9041: `candidates` is newer than the oracle (turn-files.test.ts covers it).
const withoutCandidates = <T,>(summary: T): T => {
  if (!summary || typeof summary !== "object") return summary;
  const { candidates: _candidates, ...rest } = summary as Record<string, unknown>;
  return rest as T;
};

function expectSameAsReference(messages: readonly unknown[]) {
  const got = turnSummaries(messages);
  const want = ref.turnSummaries(messages);
  expect([...got.keys()]).toEqual([...want.keys()]);
  for (const [id, summary] of want) expect(withoutCandidates(got.get(id))).toEqual(summary);
  const ids = assistantIds(messages as Array<{ id: string; role: string }>);
  for (const id of [...ids, "missing"]) {
    for (const running of [false, true]) {
      expect(turnFileChanges(messages, id, running)).toEqual(ref.turnFileChanges(messages, id, running));
      expect(withoutCandidates(turnSummaryFor(messages, id, running))).toEqual(ref.turnSummaryFor(messages, id, running));
    }
  }
}

describe("turn caches: why per-array caching misses", () => {
  it("a streaming chunk yields a new array of new message and part objects, but keeps args, result and untouched text refs", () => {
    const base = history(3);
    const before = exported(base);
    const after = exported(appendChunk(base, " more"));
    expect(after).not.toBe(before);
    for (let i = 0; i < before.length; i++) expect(after[i]).not.toBe(before[i]);
    const tool = (ms: typeof before, i: number) => ms[i].content.find((p) => p.type === "tool-call") as { args: unknown; result: unknown };
    expect(tool(after, 1)).not.toBe(tool(before, 1));
    expect(tool(after, 1).args).toBe(tool(before, 1).args);
    expect(tool(after, 1).result).toBe(tool(before, 1).result);
    expect(after[1].content[0]).toBe(before[1].content[0]);
    // The 0.5.8.9021 cache is keyed by the array, so every chunk recomputed every turn.
    expect(ref.turnSummaries(after)).not.toBe(ref.turnSummaries(before));
    expect(ref.turnSummaries(after).get("a0_0")).not.toBe(ref.turnSummaries(before).get("a0_0"));
  });
});

describe("turn caches: same results as 0.5.8.9021", () => {
  it("matches on raw and exported messages, for every assistant row, running or not", () => {
    const base = history(6);
    expectSameAsReference(base);
    expectSameAsReference(exported(base));
    expectSameAsReference(exported(appendChunk(base, " tail `DESCRIPTION`")));
  });
  it("matches with edge rows: leading assistant rows, no-id rows, empty and string content", () => {
    const base = history(2);
    const odd: unknown[] = [
      { id: "lead", role: "assistant", content: [{ type: "text", text: "see `a.R`" }] },
      { role: "assistant", content: [{ type: "text", text: "no id" }] },
      ...base.slice(0, 3),
      { id: "s1", role: "assistant", content: "plain string" },
      { id: "sys", role: "system", content: [{ type: "text", text: "x" }] },
      { id: "e1", role: "assistant", content: [] },
      ...base.slice(3),
    ];
    expectSameAsReference(odd);
  });
});

describe("turn caches: what is recomputed", () => {
  it("diffs each tool call once, shared by turnSummaries and turnFileChanges", () => {
    const base = history(4);
    const start = diffStats.calls;
    turnSummaries(base);
    const first = diffStats.calls - start;
    // 4 Edits + 2 MultiEdit pairs + 1 Write per turn (the failed Edit is skipped).
    expect(first).toBe(4 * 7);
    for (const id of assistantIds(base)) turnFileChanges(base, id, false);
    expect(diffStats.calls - start).toBe(first);
  });
  it("does not rediff or rebuild unchanged turns on a new array of new message objects", () => {
    const base = history(5);
    const before = exported(base);
    const old = turnSummaries(before);
    const oldChanges = turnFileChanges(before, "a2_3", false);
    const start = diffStats.calls;
    const after = exported(appendChunk(base, " streamed"));
    const next = turnSummaries(after);
    expect(diffStats.calls).toBe(start);
    for (const id of assistantIds(base).filter((id) => !id.startsWith("a4_"))) expect(next.get(id)).toBe(old.get(id));
    expect(next.get("a4_3")).not.toBe(old.get("a4_3"));
    expect(turnFileChanges(after, "a2_3", false)).toBe(oldChanges);
    expect(diffStats.calls).toBe(start);
  });
  it("rediffs only the tool call whose args changed and rebuilds only its turn", () => {
    const base = history(5);
    const old = turnSummaries(exported(base));
    const changed = base.map((m) => (m.id !== "a2_0" ? m : {
      ...m, content: m.content.map((p) => (p.type !== "tool-call" ? p
        : { ...p, args: { ...(p.args as object), new_string: "only\nthis" } })),
    }));
    const start = diffStats.calls;
    const next = turnSummaries(exported(changed));
    expect(diffStats.calls - start).toBe(1);
    expect(next.get("a2_0")).not.toBe(old.get("a2_0"));
    expect(next.get("a1_0")).toBe(old.get("a1_0"));
    expect(next.get("a3_0")).toBe(old.get("a3_0"));
    expectSameAsReference(exported(changed));
  });
  it("rebuilds a turn whose tool result arrives (same args object)", () => {
    const base = history(2);
    const pending = base.map((m) => (m.id !== "a1_3" ? m : {
      ...m, content: m.content.map((p) => (p.type === "tool-call" ? { ...p, result: undefined } : p)),
    }));
    expect(turnFileChanges(pending, "a1_3", false)?.find((c) => c.path === "/p/R/f3.R")).toBeUndefined();
    expectSameAsReference(base);
    expect(turnFileChanges(base, "a1_3", false)?.find((c) => c.path === "/p/R/f3.R")?.added).toBe(2);
  });
});

describe("turn caches: invalidation", () => {
  it("history replacement with equal content gives equal results; with new content, the new ones", () => {
    const base = history(3);
    turnSummaries(base);
    const clone = JSON.parse(JSON.stringify(base)) as Msg[];
    expectSameAsReference(clone);
    const rewritten = clone.map((m) => (m.id !== "a1_0" ? m : {
      ...m, content: [{ type: "text", text: "now `other/file.R`" }],
    }));
    expectSameAsReference(rewritten);
    expect(turnSummaries(rewritten).get("a1_0")!.mentions).toContain("other/file.R");
    expect(turnSummaries(rewritten).get("a1_0")!.changes.map((c) => c.path)).not.toContain("/p/R/f0.R");
  });
  it("prepending an older page that completes a split turn rebuilds that turn only", () => {
    const full = history(4);
    const page = full.slice(7);
    expect(page[0].role).toBe("assistant");
    const old = turnSummaries(page);
    expectSameAsReference(page);
    const next = turnSummaries(full);
    expectSameAsReference(full);
    expect(next.get("a1_3")).not.toBe(old.get("a1_3"));
    expect(next.get("a1_3")!.changes.length).toBeGreaterThan(old.get("a1_3")!.changes.length);
    expect(next.get("a3_0")).toBe(old.get("a3_0"));
  });
  it("editing a user message (truncate and resend) and a truncated last turn are recomputed", () => {
    const base = history(4);
    turnSummaries(base);
    const userAt = base.findIndex((m) => m.id === "u2");
    const edited: Msg[] = [...base.slice(0, userAt), { id: "u2b", role: "user", content: [{ type: "text", text: "edited" }] },
      { id: "r1", role: "assistant", content: [{ type: "text", text: "redo `R/x.R`" }] }];
    expectSameAsReference(edited);
    expect(turnSummaryFor(edited, "a1_3", false)).toBe(turnSummaryFor(base, "a1_3", false));
    const cut = base.slice(0, base.length - 2);
    expectSameAsReference(cut);
    expect(turnSummaries(cut).get("a3_1")!.endId).toBe("a3_1");
  });
});

// Under the full suite (many workers on a 4-CPU container) one sample can stall for
// reasons unrelated to the cache, and the uncached reference alone takes ~1.3 s per
// run. So: the gate is the median of 15 cached samples against a looser 40 ms bound
// (the cached path takes ~2.6 ms when idle; the uncached one ~1300 ms), the reference
// runs once and is only logged, and the test has its own 60 s timeout instead of
// vitest's default 5 s.
describe("turn caches: performance gate", () => {
  it("1000 loaded messages: recomputing after one chunk takes < 40 ms (median of 15)", () => {
    const base = history(200); // 1000 messages
    expect(base.length).toBe(1000);
    const time = (fn: () => void) => { const s = performance.now(); fn(); return performance.now() - s; };
    // What one store update costs: summaries, every row's turnSummaryFor (thread.tsx),
    // and the last turn's file changes (AssistantUI.tsx).
    const recompute = (impl: typeof ref | { turnSummaries: typeof turnSummaries; turnSummaryFor: typeof turnSummaryFor; turnFileChanges: typeof turnFileChanges }, messages: ReturnType<typeof exported>) => {
      impl.turnSummaries(messages);
      for (const m of messages) if (m.role === "assistant") impl.turnSummaryFor(messages, m.id, true);
      impl.turnFileChanges(messages, messages[messages.length - 1].id, false);
    };
    const cached = { turnSummaries, turnSummaryFor, turnFileChanges };
    let current = base;
    recompute(cached, exported(current));
    const after: number[] = [];
    for (let i = 0; i < 15; i++) {
      current = appendChunk(current, ` chunk ${i}`);
      const view = exported(current);
      after.push(time(() => recompute(cached, view)));
    }
    const before: number[] = [];
    for (let i = 0; i < 1; i++) {
      current = appendChunk(current, ` chunk r${i}`);
      const view = exported(current);
      before.push(time(() => recompute(ref, view)));
    }
    const median = (xs: number[]) => [...xs].sort((a, b) => a - b)[Math.floor(xs.length / 2)];
    console.info(`[turn-files perf] 1000 msgs, one chunk: 0.5.8.9021 ${median(before).toFixed(1)} ms, cached ${median(after).toFixed(2)} ms`);
    expect(median(after)).toBeLessThan(40);
  }, 60_000);
});
