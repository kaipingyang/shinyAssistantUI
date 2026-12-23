import { describe, expect, it } from "vitest";
import { createComposerPrewarm } from "./composer-prewarm";

describe("createComposerPrewarm", () => {
  it("sends once per conversation", () => {
    const sent: string[] = [];
    const prewarm = createComposerPrewarm({ isEligible: () => true, send: (id) => sent.push(id) });
    expect(prewarm.trigger("a")).toBe(true);
    expect(prewarm.trigger("a")).toBe(false);
    expect(prewarm.trigger("a")).toBe(false);
    expect(prewarm.trigger("b")).toBe(true);
    expect(sent).toEqual(["a", "b"]);
  });

  it("waits until the conversation is eligible", () => {
    const sent: string[] = [];
    let eligible = false;
    const prewarm = createComposerPrewarm({ isEligible: () => eligible, send: (id) => sent.push(id) });
    expect(prewarm.trigger("a")).toBe(false);
    eligible = true;
    expect(prewarm.trigger("a")).toBe(true);
    expect(sent).toEqual(["a"]);
  });

  it("skips empty ids and conversations marked done", () => {
    const sent: string[] = [];
    const prewarm = createComposerPrewarm({ isEligible: () => true, send: (id) => sent.push(id) });
    prewarm.markDone("ran");
    expect(prewarm.trigger("ran")).toBe(false);
    expect(prewarm.trigger("")).toBe(false);
    expect(prewarm.trigger(null)).toBe(false);
    expect(sent).toEqual([]);
  });
});
