import { describe, expect, it } from "vitest";
import {
  buildMessageLayout,
  captureMessageAnchor,
  findMessageIndex,
  restoreMessageAnchor,
  selectMessageWindow,
  selectMountedMessageIds,
  planProgressiveFill,
  takeFillChunk,
  messageRenderWeight,
  measureRowHeight,
  selectCollapsedRows,
  PROGRESSIVE_PART_WEIGHT_CAP,
} from "./message-window";

// 虚拟化的窗口选择逻辑:给定全部消息 id、当前被观察到"在视口附近"的 id、
// 尾部强制挂载条数、正在编辑的 id,算出应该真正挂载哪些。
// 抽成纯函数以便脱离 DOM 测试 —— 滚动/观察器时序在浏览器门禁里另测。
describe("selectMountedMessageIds", () => {
  const ids = ["a", "b", "c", "d", "e", "f", "g", "h"];

  it("mounts everything when the thread is shorter than the tail window", () => {
    const short = ["a", "b"];
    expect(selectMountedMessageIds(short, new Set(), { tail: 5 })).toEqual(
      new Set(short),
    );
  });

  describe("measured message geometry", () => {
    it("includes each gap exactly once and preserves measured zero/fractional heights", () => {
      const layout = buildMessageLayout(
        ["a", "b", "c"],
        new Map([["a", 0], ["b", 50.5]]),
        100,
        24,
      );
      expect(layout.offsets).toEqual([0, 24, 98.5, 198.5]);
      expect(findMessageIndex(layout, -1)).toBe(-1);
      expect(findMessageIndex(layout, 24)).toBe(1);
      expect(findMessageIndex(layout, 98.5)).toBe(2);
      expect(findMessageIndex(layout, 10000)).toBe(2);
      expect(findMessageIndex(buildMessageLayout([], new Map()), 0)).toBe(-1);
    });

    it("replaces hidden runs with spacers instead of one placeholder per message", () => {
      const ids = Array.from({ length: 300 }, (_, i) => `m${i}`);
      const layout = buildMessageLayout(ids, new Map(), 100, 0);
      const window = selectMessageWindow(layout, 10000, 400, {
        overscan: 200,
        tail: 2,
        pinnedIds: new Set(["m3"]),
      });
      const rows = window.filter((item) => item.type === "message");
      const gaps = window.filter((item) => item.type === "spacer");
      expect(rows.map((row) => row.id)).toEqual([
        "m3", "m98", "m99", "m100", "m101", "m102", "m103", "m104",
        "m105", "m106", "m298", "m299",
      ]);
      expect(gaps).toHaveLength(3);
      expect(gaps.reduce((sum, gap) => sum + gap.height, rows.length * 100))
        .toBe(30000);
    });

    it("preserves a visible message through prepend and height correction above it", () => {
      const before = buildMessageLayout(["a", "b", "c"], new Map(), 100, 24);
      const anchor = captureMessageAnchor(before, 150);
      expect(anchor).toEqual({ id: "b", offset: 26 });
      const after = buildMessageLayout(
        ["older", "a", "b", "c"],
        new Map([["older", 250], ["a", 60]]),
        100,
        24,
      );
      expect(restoreMessageAnchor(after, anchor)).toBe(384);
      expect(restoreMessageAnchor(
        buildMessageLayout(["c"], new Map()), anchor,
      )).toBeNull();
    });

    it("keeps a partial first row stable and handles an empty replacement", () => {
      const layout = buildMessageLayout(["a", "b"], new Map(), 100, 24);
      expect(captureMessageAnchor(layout, -40)).toEqual({ id: "a", offset: -40 });
      expect(captureMessageAnchor(buildMessageLayout([], new Map()), 0)).toBeNull();
      expect(selectMessageWindow(buildMessageLayout([], new Map()), 0, 600, {
        overscan: 600, tail: 8, pinnedIds: new Set(["old"]),
      })).toEqual([]);
    });

    it("does not drift after repeating the same measurement and anchor correction", () => {
      const ids = Array.from({ length: 200 }, (_, i) => `m${i}`);
      const heights = new Map<string, number>();
      let layout = buildMessageLayout(ids, heights, 120, 24);
      let top = 100 * 144 + 17;
      for (let pass = 0; pass < 30; pass++) {
        const anchor = captureMessageAnchor(layout, top);
        heights.set("m90", 310.25);
        heights.set("m99", 55.5);
        layout = buildMessageLayout(ids, heights, 120, 24);
        top = restoreMessageAnchor(layout, anchor)!;
        expect(captureMessageAnchor(layout, top)).toEqual({ id: "m100", offset: 17 });
      }
    });
  });

  it("always mounts the tail even with nothing near the viewport", () => {
    // 尾部必须无条件挂载:流式输出和输入框邻近区域不能依赖观察器时序。
    expect(selectMountedMessageIds(ids, new Set(), { tail: 3 })).toEqual(
      new Set(["f", "g", "h"]),
    );
  });

  it("mounts the near-viewport set in addition to the tail", () => {
    expect(
      selectMountedMessageIds(ids, new Set(["b", "c"]), { tail: 2 }),
    ).toEqual(new Set(["b", "c", "g", "h"]));
  });

  it("force-mounts the message being edited even when far away", () => {
    // 正在编辑的消息若被卸载,输入焦点和草稿都会丢。
    expect(
      selectMountedMessageIds(ids, new Set(), { tail: 2, editingId: "a" }),
    ).toEqual(new Set(["a", "g", "h"]));
  });

  it("ignores visible ids that are no longer in the thread", () => {
    // 消息被删除/历史被替换后,观察器可能仍持有旧 id。
    expect(
      selectMountedMessageIds(ids, new Set(["zzz"]), { tail: 1 }),
    ).toEqual(new Set(["h"]));
  });

  it("ignores an editingId that is no longer in the thread", () => {
    expect(
      selectMountedMessageIds(ids, new Set(), { tail: 1, editingId: "gone" }),
    ).toEqual(new Set(["h"]));
  });

  it("handles an empty thread", () => {
    expect(selectMountedMessageIds([], new Set(), { tail: 5 })).toEqual(
      new Set(),
    );
  });

  it("treats a non-positive tail as no forced tail", () => {
    expect(selectMountedMessageIds(ids, new Set(["c"]), { tail: 0 })).toEqual(
      new Set(["c"]),
    );
  });
});

// OPT-021 (Plan 184): bottom-first progressive mount of large history batches.
describe("progressive fill planning", () => {
  const ids = Array.from({ length: 10 }, (_, i) => `r${i}`);
  const heavy = () => 10_000;
  const options = { syncWeight: 25_000, chunkWeight: 15_000, rowWeight: 0 };

  it("mounts a light batch synchronously (nothing deferred)", () => {
    const fill = planProgressiveFill(null, ids, () => 100, options);
    expect(fill.deferred.size).toBe(0);
    expect([...fill.known]).toEqual(ids);
  });

  it("defers all but the newest rows of a heavy opened page, contiguous from the bottom", () => {
    const fill = planProgressiveFill(null, ids, heavy, options);
    // newest two fit the 25k budget; the first row is always synchronous
    expect([...fill.deferred].sort()).toEqual(ids.slice(0, 8).sort());
  });

  it("always mounts at least the newest row even if it alone exceeds the budget", () => {
    const fill = planProgressiveFill(null, ids, () => 99_999, options);
    expect(fill.deferred.has("r9")).toBe(false);
    expect(fill.deferred.size).toBe(9);
  });

  it("never defers rows appended one at a time (live streaming turns)", () => {
    let fill = planProgressiveFill(null, ids.slice(0, 3), () => 1, options);
    fill = planProgressiveFill(fill, ids.slice(0, 4), heavy, options);
    fill = planProgressiveFill(fill, ids.slice(0, 5), () => 99_999, options);
    expect(fill.deferred.size).toBe(0);
  });

  it("defers a whole heavy batch that does not contain the newest row (Load older)", () => {
    // Nothing new is at the bottom: mounting part of it synchronously would only move
    // the reading window in the same task (a second full restyle of the mounted rows).
    let fill = planProgressiveFill(null, ids.slice(5), () => 1, options);
    fill = planProgressiveFill(fill, ids, heavy, options);
    expect([...fill.deferred].sort()).toEqual(["r0", "r1", "r2", "r3", "r4"]);
    // a light prepended page still mounts at once
    fill = planProgressiveFill(planProgressiveFill(null, ids.slice(5), () => 1, options), ids, () => 10, options);
    expect(fill.deferred.size).toBe(0);
  });

  it("drops ids that left the thread and keeps still-deferred ids on later batches", () => {
    let fill = planProgressiveFill(null, ids, heavy, options);
    fill = planProgressiveFill(fill, [...ids.slice(3), "new"], () => 1, options);
    expect([...fill.deferred].sort()).toEqual(["r3", "r4", "r5", "r6", "r7"]);
  });

  it("treats rows that become mountable at once (not only new ids) as the batch", () => {
    // e.g. a 100-row window shrinking to 50 rows (all now mounted) or a history replace
    // that keeps ids: the batch is whatever the caller says is freshly mounting.
    let fill = planProgressiveFill(null, ids, () => 1, options);
    const mountedBefore = new Set(["r8", "r9"]);
    fill = planProgressiveFill(fill, ids.slice(), heavy, options, (id) => !mountedBefore.has(id));
    expect([...fill.deferred].sort()).toEqual(["r0", "r1", "r2", "r3", "r4", "r5", "r6", "r7"]);
    const withNewest = planProgressiveFill({ known: new Set(), deferred: new Set() }, ids, heavy, options,
      (id) => id !== "r0");
    expect([...withNewest.deferred].sort()).toEqual(["r1", "r2", "r3", "r4", "r5", "r6", "r7"]);
    // rows the caller does not report as fresh (already mounted or off-window) never defer
    fill = planProgressiveFill({ known: new Set(), deferred: new Set() }, ids, heavy, options, () => false);
    expect(fill.deferred.size).toBe(0);
  });

  it("releases chunks bottom-first within the chunk budget, at least one row", () => {
    const fill = planProgressiveFill(null, ids, heavy, options);
    const first = takeFillChunk(ids, fill.deferred, heavy, () => true, options);
    expect([...first]).toEqual(["r7"]);
    const light = takeFillChunk(ids, fill.deferred, () => 5_000, () => true, options);
    expect([...light]).toEqual(["r7", "r6", "r5"]);
    const huge = takeFillChunk(ids, fill.deferred, () => 50_000, () => true, options);
    expect([...huge]).toEqual(["r7"]);
  });

  it("releases rows that would not mount (outside the window) for free", () => {
    const fill = planProgressiveFill(null, ids, heavy, options);
    const chunk = takeFillChunk(ids, fill.deferred, heavy, (id) => id === "r7" || id === "r2", options);
    // r7 + r2 cost budget: r2 does not fit after r7, all others are free
    expect([...chunk].sort()).toEqual(["r0", "r1", "r3", "r4", "r5", "r6", "r7"]);
  });

  it("selectMessageWindow renders in-window deferred rows as per-row placeholders unless pinned", () => {
    const layout = buildMessageLayout(ids, new Map(), 100, 0);
    const items = selectMessageWindow(layout, 0, 2000, {
      overscan: Number.POSITIVE_INFINITY, tail: 2, pinnedIds: new Set(["r1"]),
      deferredIds: new Set(["r0", "r1", "r2", "r9"]),
    });
    // Every row keeps its own element (no spacer runs), so releasing a row inserts
    // content into that row instead of inserting a sibling into the list.
    expect(items.map((item) => item.type === "message" ? [item.id, Boolean(item.deferred)] : item.type))
      .toEqual([["r0", true], ["r1", false], ["r2", true], ["r3", false], ["r4", false],
        ["r5", false], ["r6", false], ["r7", false], ["r8", false], ["r9", true]]);
  });

  it("keeps deferred rows outside the virtual window as ordinary spacers", () => {
    const layout = buildMessageLayout(ids, new Map(), 100, 0);
    const items = selectMessageWindow(layout, 500, 100, {
      overscan: 0, tail: 1, pinnedIds: new Set(), deferredIds: new Set(["r0", "r5", "r6"]),
    });
    expect(items).toEqual([
      { type: "spacer", id: "before-r5", height: 500 },
      { type: "message", id: "r5", index: 5, deferred: true },
      { type: "message", id: "r6", index: 6, deferred: true },
      { type: "spacer", id: "before-r9", height: 200 },
      { type: "message", id: "r9", index: 9 },
    ]);
  });
});

describe("messageRenderWeight", () => {
  it("counts text, reasoning and tool args/results, capped per part", () => {
    expect(messageRenderWeight({ content: [{ type: "text", text: "abcd" }] })).toBe(4);
    expect(messageRenderWeight({ content: [
      { type: "tool-call", argsText: "x".repeat(10), result: "y".repeat(5) },
      { type: "reasoning", text: "zz" },
    ] })).toBe(17);
    expect(messageRenderWeight({ content: [{ type: "text", text: "a".repeat(500_000) }] })).toBe(PROGRESSIVE_PART_WEIGHT_CAP);
    expect(messageRenderWeight({ content: [{ type: "tool-call", args: { a: 1 } }] })).toBe(7);
    expect(messageRenderWeight(undefined)).toBe(0);
  });
});

// 0.5.9.9000: the members of a closed "Tool ×N" run are `display: none` rows. They
// were never measured (width 0 was read as "not laid out yet"), so each kept the
// 120 px estimate plus its gap: blank space above/below the run and an anchor that
// pointed at the wrong row, which made the scroll position jump back and forth.
describe("collapsed rows", () => {
  it("adds neither height nor gap for a collapsed row", () => {
    const layout = buildMessageLayout(
      ["head", "m1", "m2", "text"],
      new Map([["head", 30], ["text", 40]]),
      120,
      [2, 2, 8, 0],
      new Set(["m1", "m2"]),
    );
    expect(layout.offsets).toEqual([0, 32, 32, 32, 72]);
    // A collapsed run between two rows is not a reading position of its own.
    expect(findMessageIndex(layout, 32)).toBe(3);
    expect(captureMessageAnchor(layout, 40)).toEqual({ id: "text", offset: 8 });
  });

  it("keeps a measured visible height over the prediction", () => {
    const collapsed = selectCollapsedRows(
      ["a", "b", "c", "d"],
      new Map([["a", 50], ["b", 0]]),
      new Set(["b"]),
      new Set(["a", "c"]),
    );
    // a: predicted hidden but measured visible (its run was opened); b: measured hidden;
    // c: not measured, predicted hidden; d: not measured, no prediction.
    expect(collapsed).toEqual(new Set(["b", "c"]));
  });

  it("does not mount spacers for a long closed run", () => {
    const ids = ["u", ...Array.from({ length: 9 }, (_, i) => `b${i}`), "t"];
    const collapsed = new Set(ids.slice(2, 10));
    const layout = buildMessageLayout(ids, new Map([["u", 40], ["b0", 30], ["t", 60]]), 120, 2, collapsed);
    expect(layout.offsets[ids.length]).toBe(40 + 2 + 30 + 2 + 60);
    const items = selectMessageWindow(layout, 0, 400, { overscan: 0, tail: 0, pinnedIds: new Set() });
    expect(items.filter((item) => item.type === "spacer")).toEqual([]);
  });

  it("reads a display:none row as collapsed and a hidden list as unknown", () => {
    const row = (width: number, height: number) => ({
      getBoundingClientRect: () => ({ width, height }) as DOMRect,
    });
    expect(measureRowHeight(row(0, 0), 2, 600)).toEqual({ height: 0, collapsed: true });
    expect(measureRowHeight(row(600, 52), 2, 600)).toEqual({ height: 50, collapsed: false });
    // The list itself is not laid out: every row reads 0 x 0, keep the old values.
    expect(measureRowHeight(row(0, 0), 2, 0)).toBeNull();
    expect(measureRowHeight(row(0, 30), 2, 600)).toBeNull();
  });
});
