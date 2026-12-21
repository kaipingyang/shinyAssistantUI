import { describe, it, expect } from "vitest";
import { ComposerDrafts, draftAttachmentBytes } from "./composer-drafts";

const att = (id: string, bytes: number) => ({
  id, type: "image", name: `${id}.png`, contentType: "image/png",
  file: new File([new Uint8Array(bytes)], `${id}.png`, { type: "image/png" }),
  status: { type: "requires-action", reason: "composer-send" },
});

describe("ComposerDrafts", () => {
  it("keeps text and attachments per thread; delete and clear drop both", () => {
    const d = new ComposerDrafts();
    d.remember("a", "hello", [att("1", 10), att("2", 20)]);
    d.remember("b", "", [att("3", 5)]);
    expect(d.get("a")).toBe("hello");
    expect(d.getAttachments("a").map((x) => x.id)).toEqual(["1", "2"]);
    expect(d.get("b")).toBeUndefined();
    expect(d.hasDraft("b")).toBe(true);
    d.delete("a");
    expect(d.get("a")).toBeUndefined();
    expect(d.getAttachments("a")).toEqual([]);
    d.clear();
    expect(d.hasDraft("b")).toBe(false);
  });

  it("set() changes only the text (restore targets keep attachments)", () => {
    const d = new ComposerDrafts();
    d.remember("a", "x", [att("1", 1)]);
    d.set("a", "y");
    expect(d.get("a")).toBe("y");
    expect(d.getAttachments("a")).toHaveLength(1);
  });

  it("remembering an empty composer forgets the thread's draft", () => {
    const d = new ComposerDrafts();
    d.remember("a", "x", [att("1", 1)]);
    d.remember("a", "", []);
    expect(d.hasDraft("a")).toBe(false);
  });

  it("measures files by size and complete attachments by their content", () => {
    expect(draftAttachmentBytes(att("1", 1234))).toBe(1234);
    expect(draftAttachmentBytes({ id: "t", content: [{ type: "text", text: "abcd" }] })).toBeGreaterThan(4);
  });

  it("evicts the oldest thread's attachments beyond the thread cap, keeping its text", () => {
    const d = new ComposerDrafts({ maxThreads: 2, maxBytes: 1000 });
    d.remember("a", "text a", [att("1", 10)]);
    d.remember("b", "", [att("2", 10)]);
    d.remember("c", "", [att("3", 10)]);
    expect(d.getAttachments("a")).toEqual([]);
    expect(d.get("a")).toBe("text a");
    expect(d.getAttachments("b")).toHaveLength(1);
    expect(d.getAttachments("c")).toHaveLength(1);
  });

  it("re-remembering a thread makes it the newest", () => {
    const d = new ComposerDrafts({ maxThreads: 2, maxBytes: 1000 });
    d.remember("a", "", [att("1", 10)]);
    d.remember("b", "", [att("2", 10)]);
    d.remember("a", "", [att("1", 10)]);
    d.remember("c", "", [att("3", 10)]);
    expect(d.getAttachments("a")).toHaveLength(1);
    expect(d.getAttachments("b")).toEqual([]);
  });

  it("evicts older threads beyond the byte budget, and trims one oversized draft from the end", () => {
    const d = new ComposerDrafts({ maxThreads: 8, maxBytes: 100 });
    d.remember("a", "", [att("1", 60)]);
    d.remember("b", "", [att("2", 60)]);
    expect(d.getAttachments("a")).toEqual([]);
    expect(d.getAttachments("b")).toHaveLength(1);
    const dropped = d.remember("c", "", [att("3", 50), att("4", 40), att("5", 30)]);
    expect(dropped).toBe(1);
    expect(d.getAttachments("c").map((x) => x.id)).toEqual(["3", "4"]);
    expect(d.getAttachments("b")).toEqual([]);
    expect(d.totalBytes()).toBe(90);
  });
});
