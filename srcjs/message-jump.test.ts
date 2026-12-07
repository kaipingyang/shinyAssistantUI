import { describe, expect, it } from "vitest";
import {
  JUMP_TIMEOUT_MS,
  createMessageJumpStore,
  findJumpTarget,
} from "./message-jump";
import { normalizeThreadSearch } from "./thread-search";

const msg = (id: string, role: "user" | "assistant", ...parts: Array<Record<string, unknown>>) =>
  ({ id, role, content: parts });

describe("findJumpTarget", () => {
  const messages = [
    msg("u1", "user", { type: "text", text: "Ｆｉｎｄ the ALPHA   report" }),
    msg("a1", "assistant", { type: "text", text: "alpha report ready" }),
    msg("t1", "assistant", { type: "tool-call", toolName: "Read", argsText: "{\"q\":\"zeta\"}" }),
    msg("u2", "user", { type: "text", text: "unrelated" }),
  ];
  it("returns the newest loaded text match using the sidebar normalization", () => {
    expect(findJumpTarget(messages, normalizeThreadSearch("alpha report"))).toBe("a1");
    expect(findJumpTarget(messages, normalizeThreadSearch("find the alpha report"))).toBe("u1");
  });
  it("ignores tool parts and empty queries", () => {
    expect(findJumpTarget(messages, normalizeThreadSearch("zeta"))).toBeNull();
    expect(findJumpTarget(messages, "")).toBeNull();
  });
});

describe("message jump store", () => {
  it("keeps one pending request per thread with fresh tokens and settles once", () => {
    let now = 1000;
    const store = createMessageJumpStore(() => now);
    const seen: number[] = [];
    const off = store.subscribe(() => seen.push(1));
    store.request("t1", "  Alpha ");
    const first = store.current("t1")!;
    expect(first.query).toBe("alpha");
    expect(store.current("t2")).toBeNull();
    store.request("t1", "beta");
    const second = store.current("t1")!;
    expect(second.token).toBeGreaterThan(first.token);
    expect(store.settle("t1", first.token)).toBe(false);
    expect(store.current("t1")).toBe(second);
    expect(store.settle("t1", second.token)).toBe(true);
    expect(store.current("t1")).toBeNull();
    expect(seen.length).toBe(3);
    off();
    store.request("t1", "   ");
    expect(store.current("t1")).toBeNull();
    store.request("t1", "gamma");
    now += JUMP_TIMEOUT_MS + 1;
    expect(store.current("t1")).toBeNull();
  });
  it("a request for another thread replaces the pending one", () => {
    const store = createMessageJumpStore(() => 0);
    store.request("t1", "alpha");
    store.request("t2", "alpha");
    expect(store.current("t1")).toBeNull();
    expect(store.current("t2")?.query).toBe("alpha");
  });
});
