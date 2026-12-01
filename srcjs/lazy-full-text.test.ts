import { describe, expect, it, vi } from "vitest";
import { createLazyFullTextClient } from "./lazy-full-text";
import type { LazyToolResultDescriptor } from "./lazy-tool-result";

const descriptor = (overrides: Partial<LazyToolResultDescriptor> = {}): LazyToolResultDescriptor => ({
  kind: "lazy-tool-result", version: 1, handle: "full-abc", generation: 1,
  threadId: "thread-1", toolCallId: "tool-1::args",
  originalBytes: 10, sourceBytes: 10, truncated: false, chunkBytes: 4,
  summary: "args", ...overrides,
});

describe("createLazyFullTextClient", () => {
  it("fetches every chunk in order and delivers the text only when complete", () => {
    const send = vi.fn();
    const client = createLazyFullTextClient(send);
    const d = descriptor();
    const seen: string[] = [];
    client.subscribe(d, () => seen.push(JSON.stringify(client.getSnapshot(d))));
    client.open(d);
    expect(send).toHaveBeenCalledTimes(1);
    expect(send.mock.calls[0][0]).toMatchObject({ handle: "full-abc", offset: 0, maxBytes: 4, toolCallId: "tool-1::args" });
    const r1 = send.mock.calls[0][0];
    client.accept({ ...r1, text: "abcd", nextOffset: 4, done: false });
    expect(client.getSnapshot(d).text).toBeNull();
    expect(client.getSnapshot(d).loading).toBe(true);
    expect(client.getSnapshot(d).receivedBytes).toBe(4);
    expect(send).toHaveBeenCalledTimes(2);
    const r2 = send.mock.calls[1][0];
    expect(r2.offset).toBe(4);
    client.accept({ ...r2, text: "efgh", nextOffset: 8, done: false });
    const r3 = send.mock.calls[2][0];
    client.accept({ ...r3, text: "ij", nextOffset: 10, done: true });
    expect(client.getSnapshot(d)).toMatchObject({ text: "abcdefghij", loading: false, error: null });
    expect(send).toHaveBeenCalledTimes(3);
  });

  it("ignores stale or foreign chunks", () => {
    const send = vi.fn();
    const client = createLazyFullTextClient(send);
    const d = descriptor();
    client.open(d);
    const r1 = send.mock.calls[0][0];
    client.accept({ ...r1, requestId: "other", text: "zzzz", nextOffset: 4 });
    client.accept({ ...r1, offset: 99, text: "zzzz", nextOffset: 4 });
    expect(client.getSnapshot(d).receivedBytes).toBe(0);
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("reports errors and allows a retry", () => {
    const send = vi.fn();
    const client = createLazyFullTextClient(send);
    const d = descriptor();
    client.open(d);
    client.accept({ ...send.mock.calls[0][0], error: "Tool result chunk is unavailable or stale." });
    expect(client.getSnapshot(d)).toMatchObject({ text: null, loading: false, error: expect.stringContaining("stale") });
    client.open(d);
    expect(send).toHaveBeenCalledTimes(2);
    expect(send.mock.calls[1][0].offset).toBe(0);
  });

  it("caches completed text so a remount does not refetch, within a byte budget", () => {
    const send = vi.fn();
    const client = createLazyFullTextClient(send, { maxCachedBytes: 15 });
    const a = descriptor({ handle: "full-a" });
    const b = descriptor({ handle: "full-b", toolCallId: "tool-2::args" });
    client.open(a);
    client.accept({ ...send.mock.calls[0][0], text: "0123456789", nextOffset: 10, done: true });
    client.open(a);
    expect(send).toHaveBeenCalledTimes(1);
    client.open(b);
    client.accept({ ...send.mock.calls[1][0], text: "abcdefghij", nextOffset: 10, done: true });
    expect(client.getSnapshot(b).text).toBe("abcdefghij");
    // a was evicted (15-byte budget); opening it again refetches.
    expect(client.getSnapshot(a).text).toBeNull();
    client.open(a);
    expect(send).toHaveBeenCalledTimes(3);
  });

  it("does not send for an inactive descriptor after close", () => {
    const send = vi.fn();
    const client = createLazyFullTextClient(send);
    const d = descriptor();
    client.open(d);
    client.close(d);
    client.accept({ ...send.mock.calls[0][0], text: "abcd", nextOffset: 4 });
    expect(send).toHaveBeenCalledTimes(1);
  });
});
