import { describe, expect, it } from "vitest";
import type { ThreadMessageLike } from "@assistant-ui/core";
import {
  appendNewerPage,
  appendsMessages,
  withHeadCursor,
  initPageWindow,
  isDetached,
  nextNewer,
  prependOlderPage,
  reattach,
  replaceLatest,
  restoreTail,
  trimHead,
  windowHead,
  type HistoryPage,
} from "./message-window-pages";

// A conversation of `n` messages m0..m(n-1); pages of `size` from the newest end, like
// R's pager: page k (k = 0 newest) is fetched with cursor `c${k}` (k = 0: no cursor)
// and returns cursor `c${k + 1}` for the page before it.
const conversation = (n: number) => Array.from({ length: n }, (_, at): ThreadMessageLike => ({
  id: `m${at}`, role: at % 10 === 0 ? "user" : "assistant", content: [{ type: "text", text: `t${at}` }],
}));
const pager = (all: ThreadMessageLike[], size: number) => (k: number): HistoryPage => {
  const end = all.length - k * size;
  const start = Math.max(0, end - size);
  return {
    messages: all.slice(start, end),
    fetch: k === 0 ? null : `c${k}`,
    older: start > 0 ? `c${k + 1}` : null,
    hasMore: start > 0,
  };
};
const ids = (messages: readonly ThreadMessageLike[]) => messages.map((message) => message.id);
const range = (from: number, to: number) => Array.from({ length: to - from }, (_, at) => `m${from + at}`);

describe("message window pages (0.5.9.9001)", () => {
  const all = conversation(500);
  const page = pager(all, 50);
  const cap = 120;

  it("keeps older pages that fit and pages older from the first one", () => {
    let state = initPageWindow(page(0).messages, page(0).older, page(0).hasMore, cap);
    expect(windowHead(state.window)).toEqual({ hasMore: true, cursor: "c1" });
    state = prependOlderPage(state.window, state.messages, page(1), cap);
    expect(ids(state.messages)).toEqual(range(400, 500));
    expect(windowHead(state.window)).toEqual({ hasMore: true, cursor: "c2" });
    expect(isDetached(state.window)).toBe(false);
  });

  it("evicts the newest pages, never the older page just loaded", () => {
    let state = initPageWindow(page(0).messages, page(0).older, page(0).hasMore, cap);
    state = prependOlderPage(state.window, state.messages, page(1), cap);
    state = prependOlderPage(state.window, state.messages, page(2), cap);
    // 150 > 120: the newest page (no cursor) is kept aside as the tail.
    expect(ids(state.messages)).toEqual(range(350, 450));
    expect(isDetached(state.window)).toBe(true);
    expect(ids(state.window.tail!.messages)).toEqual(range(450, 500));
    expect(nextNewer(state.window)).toBe("tail");
    expect(windowHead(state.window)).toEqual({ hasMore: true, cursor: "c3" });
    state = prependOlderPage(state.window, state.messages, page(3), cap);
    expect(ids(state.messages)).toEqual(range(300, 400));
    // The evicted middle page is re-read with the cursor that fetched it.
    expect(state.window.newer).toEqual(["c1"]);
    expect(nextNewer(state.window)).toBe("c1");
  });

  it("scrolls up to the first message and back down to the newest", () => {
    let state = initPageWindow(page(0).messages, page(0).older, page(0).hasMore, cap);
    let k = 1;
    while (windowHead(state.window).hasMore) {
      expect(windowHead(state.window).cursor).toBe(`c${k}`);
      state = prependOlderPage(state.window, state.messages, page(k), cap);
      expect(state.messages.length).toBeLessThanOrEqual(cap);
      k += 1;
    }
    expect(state.messages[0].id).toBe("m0");
    expect(state.window.newer).toEqual(["c7", "c6", "c5", "c4", "c3", "c2", "c1"]);
    let previousLast = state.messages[state.messages.length - 1].id;
    for (;;) {
      const next = nextNewer(state.window);
      if (next === null) break;
      if (next === "tail") {
        const restored = restoreTail(state.window, state.messages, cap);
        expect(restored.reset).toBe(false);
        state = restored;
      } else {
        state = appendNewerPage(state.window, state.messages, page(Number(String(next).slice(1))), cap);
      }
      expect(state.messages.length).toBeLessThanOrEqual(cap);
      // Contiguous: the previous last message is still followed by its successor.
      const at = state.messages.findIndex((message) => message.id === previousLast);
      expect(at).toBeGreaterThanOrEqual(0);
      expect(state.messages[at + 1]?.id).toBe(`m${Number(previousLast!.slice(1)) + 1}`);
      previousLast = state.messages[state.messages.length - 1].id;
    }
    expect(previousLast).toBe("m499");
    expect(isDetached(state.window)).toBe(false);
    // The older paging continues from the first retained page.
    expect(ids(state.messages)).toEqual(range(400, 500));
    expect(windowHead(state.window)).toEqual({ hasMore: true, cursor: "c2" });
  });

  it("a replacement while detached refreshes the tail and keeps the window", () => {
    let state = initPageWindow(page(0).messages, page(0).older, true, cap);
    state = prependOlderPage(state.window, state.messages, page(1), cap);
    state = prependOlderPage(state.window, state.messages, page(2), cap);
    const shown = state.messages;
    const grown = [...all.slice(440), ...conversation(503).slice(500)];
    state = replaceLatest(state.window, state.messages, grown, "c1x", true, cap);
    expect(state.messages).toEqual(shown);
    expect(ids(state.window.tail!.messages)).toEqual(range(440, 503));
    expect(state.window.tail!.contiguous).toBe(true);
    const restored = restoreTail(state.window, state.messages, cap);
    expect(restored.reset).toBe(false);
    expect(restored.messages[restored.messages.length - 1].id).toBe("m502");
  });

  it("a tail that no longer continues the window replaces it", () => {
    let state = initPageWindow(page(0).messages, page(0).older, true, cap);
    state = prependOlderPage(state.window, state.messages, page(1), cap);
    state = prependOlderPage(state.window, state.messages, page(2), cap);
    const later = conversation(700).slice(600);
    state = replaceLatest(state.window, state.messages, later, "z", true, cap);
    expect(state.window.tail!.contiguous).toBe(false);
    const restored = restoreTail(state.window, state.messages, cap);
    expect(restored.reset).toBe(true);
    expect(ids(restored.messages)).toEqual(range(600, 700));
    expect(windowHead(restored.window)).toEqual({ hasMore: true, cursor: "z" });
  });

  it("reattach shows the kept tail with its own older paging", () => {
    let state = initPageWindow(page(0).messages, page(0).older, true, cap);
    for (const k of [1, 2, 3]) state = prependOlderPage(state.window, state.messages, page(k), cap);
    const back = reattach(state.window, cap);
    expect(ids(back.messages)).toEqual(range(450, 500));
    expect(isDetached(back.window)).toBe(false);
    expect(windowHead(back.window)).toEqual({ hasMore: true, cursor: "c1" });
  });

  it("an attached replacement resets the window", () => {
    const state = replaceLatest(undefined, [], page(0).messages, "c1", true, cap);
    expect(ids(state.messages)).toEqual(range(450, 500));
    expect(windowHead(state.window)).toEqual({ hasMore: true, cursor: "c1" });
  });

  it("an over-long history keeps its newest part without older paging", () => {
    const state = initPageWindow(all.slice(300), "c", true, cap);
    expect(state.messages.length).toBeLessThanOrEqual(cap);
    expect(windowHead(state.window).hasMore).toBe(false);
  });

  it("an older page larger than the window keeps its newest part", () => {
    let state = initPageWindow(page(0).messages, page(0).older, true, cap);
    const huge: HistoryPage = { messages: all.slice(250, 450), fetch: "c1", older: "c2", hasMore: true };
    state = prependOlderPage(state.window, state.messages, huge, cap);
    expect(ids(state.messages)).toEqual(range(330, 450));
    expect(windowHead(state.window).hasMore).toBe(false);
    expect(isDetached(state.window)).toBe(true);
  });

  it("a fully duplicated older page only moves the older cursor", () => {
    let state = initPageWindow(all.slice(400), "c1", true, cap);
    state = prependOlderPage(state.window, state.messages, { ...page(1), messages: all.slice(420, 450) }, cap);
    expect(ids(state.messages)).toEqual(range(400, 500));
    expect(windowHead(state.window)).toEqual({ hasMore: true, cursor: "c2" });
  });

  it("live growth that trims the oldest messages re-reads a partly trimmed page", () => {
    let state = initPageWindow(page(0).messages, page(0).older, true, cap);
    state = prependOlderPage(state.window, state.messages, page(1), cap);
    const before = state.messages; // m400..m499, pages c1 (m400..) and newest (m450..)
    const after = before.slice(20);
    const trimmed = trimHead(state.window, before, after);
    expect(trimmed.pages).toHaveLength(2);
    expect(windowHead(trimmed)).toEqual({ hasMore: true, cursor: "c1" });
    const fully = trimHead(state.window, before, before.slice(60));
    expect(fully.pages).toHaveLength(1);
    // Partly trimmed newest page: it has no cursor of its own, so paging ends.
    expect(windowHead(fully).hasMore).toBe(false);
    const exact = trimHead(state.window, before, before.slice(50));
    expect(windowHead(exact)).toEqual({ hasMore: true, cursor: "c1" });
  });
});

describe("live growth and superseded history (0.5.9.9001)", () => {
  const all = conversation(60);
  it("appendsMessages tells live growth from page and in-place updates", () => {
    expect(appendsMessages(all.slice(0, 10), all.slice(0, 11))).toBe(true);
    expect(appendsMessages(all.slice(5, 10), all.slice(0, 10))).toBe(false);
    expect(appendsMessages(all.slice(0, 10), [...all.slice(0, 9), { ...all[9], content: [] }])).toBe(false);
    expect(appendsMessages(all.slice(0, 10), all.slice(0, 5))).toBe(false);
    expect(appendsMessages([], all.slice(0, 1))).toBe(true);
  });
  it("withHeadCursor pages older from a superseded reply's cursor", () => {
    expect(windowHead(withHeadCursor(undefined, all, "c9"))).toEqual({ hasMore: true, cursor: "c9" });
    const state = initPageWindow(all.slice(20), null, false);
    expect(windowHead(withHeadCursor(state.window, state.messages, "c2"))).toEqual({ hasMore: true, cursor: "c2" });
    expect(withHeadCursor(undefined, [], "c")).toBeUndefined();
  });
});
