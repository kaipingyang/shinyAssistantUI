export type MessageWindowOptions = {
  /** 末尾无条件挂载的条数:流式输出与输入框邻近区域不能依赖观察器时序。 */
  tail: number;
  /** 正在编辑的消息 id;若被卸载会丢失焦点与草稿,故强制挂载。 */
  editingId?: string | undefined;
};

/**
 * 算出应当真正挂载的消息 id 集合。
 *
 * 传入的 `visibleIds`(观察器认为在视口附近)与 `editingId` 都可能已经不在
 * 当前线程里 —— 历史被替换、消息被删除时观察器仍会持有旧 id —— 一律按
 * 当前 `ids` 过滤,避免把不存在的消息塞进挂载集合。
 */
export const selectMountedMessageIds = (
  ids: readonly string[],
  visibleIds: ReadonlySet<string>,
  { tail, editingId }: MessageWindowOptions,
): Set<string> => {
  const present = new Set(ids);
  const mounted = new Set<string>();

  if (tail > 0) {
    for (const id of ids.slice(Math.max(0, ids.length - tail))) mounted.add(id);
  }
  for (const id of visibleIds) if (present.has(id)) mounted.add(id);
  if (editingId !== undefined && present.has(editingId)) mounted.add(editingId);

  return mounted;
};

export type MessageLayout = {
  ids: readonly string[];
  offsets: readonly number[];
  indexById: ReadonlyMap<string, number>;
};

export type MessageAnchor = { id: string; offset: number };

export type MessageWindowItem =
  /** `deferred`: an OPT-021 placeholder row (own element, estimated height, no content). */
  | { type: "message"; id: string; index: number; deferred?: boolean }
  | { type: "spacer"; id: string; height: number };

export const buildMessageLayout = (
  ids: readonly string[],
  heights: ReadonlyMap<string, number>,
  estimate = 120,
  /** One gap for every row, or the gap below each row by index (Plan 172). */
  gap: number | readonly number[] = 24,
  /**
   * Rows that take no space at all (`display: none`, e.g. the members of a closed
   * "Tool ×N" run): neither height nor gap (0.5.9.9000). See selectCollapsedRows.
   */
  collapsed?: ReadonlySet<string>,
): MessageLayout => {
  const offsets = [0];
  const indexById = new Map<string, number>();
  ids.forEach((id, index) => {
    indexById.set(id, index);
    if (collapsed?.has(id)) {
      offsets.push(offsets[index]!);
      return;
    }
    const below = typeof gap === "number" ? gap : gap[index] ?? 0;
    offsets.push(offsets[index]! + (heights.get(id) ?? estimate) +
      (index < ids.length - 1 ? below : 0));
  });
  return { ids, offsets, indexById };
};

/**
 * Rows the layout treats as taking no space (0.5.9.9000): measured as not rendered,
 * or not measured yet and predicted hidden (closed run members). A measured visible
 * height always wins over the prediction (a run the user opened, a member awaiting
 * approval).
 */
export const selectCollapsedRows = (
  ids: readonly string[],
  heights: ReadonlyMap<string, number>,
  measuredHidden: ReadonlySet<string>,
  predictedHidden: ReadonlySet<string>,
): Set<string> => {
  const collapsed = new Set<string>();
  for (const id of ids) {
    if (heights.has(id) ? measuredHidden.has(id) : predictedHidden.has(id)) collapsed.add(id);
  }
  return collapsed;
};

type MeasurableRow = { getBoundingClientRect: () => { width: number; height: number } };

/**
 * Content height of a mounted row (without its gap padding), given the width of the
 * list it sits in. In a laid-out list (width > 0) a row with an empty box is
 * `display: none`: collapsed. In a list that is not laid out (hidden Viewer, closed
 * tab) nothing is known: null, keep the previous value. Before 0.5.9.9000 every
 * zero-width row was skipped, so hidden rows kept the estimate forever.
 */
export const measureRowHeight = (
  element: MeasurableRow,
  paddingBottom: number,
  listWidth: number,
): { height: number; collapsed: boolean } | null => {
  if (listWidth <= 0) return null;
  const rect = element.getBoundingClientRect();
  if (rect.width === 0 && rect.height === 0) return { height: 0, collapsed: true };
  if (rect.width === 0) return null;
  return { height: Math.max(0, rect.height - paddingBottom), collapsed: false };
};

export const findMessageIndex = (layout: MessageLayout, offset: number): number => {
  if (offset < 0 || layout.ids.length === 0) return -1;
  let low = 0;
  let high = layout.ids.length;
  while (low < high) {
    const middle = (low + high) >>> 1;
    if (layout.offsets[middle]! <= offset) low = middle + 1;
    else high = middle;
  }
  return low - 1;
};

export const captureMessageAnchor = (
  layout: MessageLayout,
  offset: number,
): MessageAnchor | null => {
  if (layout.ids.length === 0) return null;
  const index = Math.max(0, findMessageIndex(layout, offset));
  return { id: layout.ids[index]!, offset: offset - layout.offsets[index]! };
};

export const restoreMessageAnchor = (
  layout: MessageLayout,
  anchor: MessageAnchor | null,
): number | null => {
  if (!anchor) return null;
  const index = layout.indexById.get(anchor.id);
  return index === undefined ? null : layout.offsets[index]! + anchor.offset;
};

export const selectMessageWindow = (
  layout: MessageLayout,
  top: number,
  viewportHeight: number,
  { overscan, tail, pinnedIds, deferredIds }: {
    overscan: number;
    tail: number;
    pinnedIds: ReadonlySet<string>;
    /**
     * OPT-021: rows not released yet by the progressive fill. In the window they are
     * per-row placeholders (pinned rows still mount); outside it, ordinary spacers.
     */
    deferredIds?: ReadonlySet<string>;
  },
): MessageWindowItem[] => {
  const { ids, offsets } = layout;
  if (ids.length === 0) return [];
  const start = Math.max(0, findMessageIndex(layout, top - overscan));
  const end = Math.max(start, findMessageIndex(layout, top + viewportHeight + overscan));
  const visible = new Set(ids.slice(start, end + 1));
  for (const id of pinnedIds) visible.add(id);
  const mounted = selectMountedMessageIds(ids, visible, { tail });
  const items: MessageWindowItem[] = [];
  let previousEnd = 0;
  ids.forEach((id, index) => {
    if (!mounted.has(id)) return;
    if (offsets[index]! > previousEnd) {
      items.push({ type: "spacer", id: `before-${id}`, height: offsets[index]! - previousEnd });
    }
    items.push(deferredIds?.has(id) && !pinnedIds.has(id)
      ? { type: "message", id, index, deferred: true }
      : { type: "message", id, index });
    previousEnd = offsets[index + 1]!;
  });
  const total = offsets[ids.length]!;
  if (total > previousEnd) {
    items.push({ type: "spacer", id: "after-last", height: total - previousEnd });
  }
  return items;
};

// ---------------------------------------------------------------------------
// OPT-021 (Plan 184): bottom-first progressive mount.
//
// Opening a history page of heavy messages used to mount every row in one commit;
// the following style recalculation/layout of ~50k elements froze the main thread
// for seconds. A large batch of rows that arrives at once (thread open, history
// replace, "Load older") now mounts only its rows nearest the bottom of that batch
// synchronously; the rest are estimated-height placeholders released bottom-first
// in idle-time chunks. Rows appended one at a time (live streaming) are never deferred.
// Weights are a render-cost proxy (characters that become DOM), not exact costs.

/** Weight budget for rows mounted in the same commit as their batch. About one heavy
 * row (a 400-line Write card is ~14k): with the app mount on reload, or the history
 * frame handling on open, the first commit must stay well under 500 ms. Light rows
 * still mount many at once (e.g. a whole turn of short messages). */
export const PROGRESSIVE_SYNC_WEIGHT = 16_000;
/** Weight budget per idle-time chunk. */
export const PROGRESSIVE_CHUNK_WEIGHT = 16_000;
/** Fixed per-row cost (row chrome, footer, tool-card frame). */
export const PROGRESSIVE_ROW_WEIGHT = 200;
/** One part never weighs more than this (long Write/Edit cards render progressively). */
export const PROGRESSIVE_PART_WEIGHT_CAP = 64_000;

export type ProgressiveFillOptions = {
  syncWeight?: number;
  chunkWeight?: number;
  rowWeight?: number;
};

export type ProgressiveFill = {
  known: ReadonlySet<string>;
  deferred: ReadonlySet<string>;
};

type WeightedPart = {
  type?: string;
  text?: unknown;
  argsText?: unknown;
  args?: unknown;
  result?: unknown;
};

const partSize = (value: unknown): number => {
  if (value === undefined || value === null) return 0;
  if (typeof value === "string") return value.length;
  try {
    return JSON.stringify(value)?.length ?? 0;
  } catch {
    return 0;
  }
};

/** Render-cost proxy of one message: characters of text/reasoning and tool args/results. */
export const messageRenderWeight = (
  message: { content?: readonly unknown[] | string } | undefined,
): number => {
  const content = message?.content;
  if (!content) return 0;
  if (typeof content === "string") return Math.min(content.length, PROGRESSIVE_PART_WEIGHT_CAP);
  let weight = 0;
  for (const raw of content) {
    const part = (raw ?? {}) as WeightedPart;
    let size = 0;
    if (part.type === "tool-call") {
      size = (typeof part.argsText === "string" ? part.argsText.length : partSize(part.args)) +
        partSize(part.result);
    } else {
      size = typeof part.text === "string" ? part.text.length : 0;
    }
    weight += Math.min(size, PROGRESSIVE_PART_WEIGHT_CAP);
  }
  return weight;
};

/**
 * Plan which rows of a new `ids` list mount now (a heavy batch that does not include
 * the newest row is deferred whole). The batch is the rows `isFresh`
 * reports (the caller passes "would mount now and was not mounted in the last commit",
 * which also covers a window that suddenly mounts kept ids); without it, the rows not
 * seen before. Already deferred rows are never part of a new batch;
 * if the whole batch fits `syncWeight` it mounts at once. Otherwise its rows are taken
 * from the highest index down (always at least one) while they fit, and every older
 * row of the batch is deferred. Previously deferred rows stay deferred while present.
 */
export const planProgressiveFill = (
  previous: ProgressiveFill | null,
  ids: readonly string[],
  weightOf: (id: string) => number,
  {
    syncWeight = PROGRESSIVE_SYNC_WEIGHT,
    rowWeight = PROGRESSIVE_ROW_WEIGHT,
  }: ProgressiveFillOptions = {},
  isFresh?: (id: string) => boolean,
): ProgressiveFill => {
  const known = new Set(ids);
  const deferred = new Set<string>();
  if (previous) for (const id of previous.deferred) if (known.has(id)) deferred.add(id);
  const added: string[] = [];
  for (const id of ids) {
    if (deferred.has(id)) continue;
    if (isFresh ? isFresh(id) : !previous?.known.has(id)) added.push(id);
  }
  if (added.length <= 1) return { known, deferred };
  const weights = added.map((id) => weightOf(id) + rowWeight);
  const total = weights.reduce((sum, weight) => sum + weight, 0);
  if (total <= syncWeight) return { known, deferred };
  // A heavy batch without the newest row (Load older, a window growing above the
  // reader) is deferred whole: the reader is looking at already mounted rows, and a
  // synchronously mounted row above them would move the window in the same task.
  if (added[added.length - 1] !== ids[ids.length - 1]) {
    for (const id of added) deferred.add(id);
    return { known, deferred };
  }
  let used = 0;
  let index = added.length - 1;
  for (; index >= 0; index--) {
    const weight = weights[index]!;
    if (index < added.length - 1 && used + weight > syncWeight) break;
    used += weight;
  }
  for (let i = 0; i <= index; i++) deferred.add(added[i]!);
  return { known, deferred };
};

/**
 * Next idle-time chunk of deferred rows to release, bottom-first. Rows that would
 * mount spend the chunk budget (at least one per chunk); rows the virtual window
 * would not mount anyway are released for free.
 */
export const takeFillChunk = (
  ids: readonly string[],
  deferred: ReadonlySet<string>,
  weightOf: (id: string) => number,
  wouldMount: (id: string) => boolean,
  {
    chunkWeight = PROGRESSIVE_CHUNK_WEIGHT,
    rowWeight = PROGRESSIVE_ROW_WEIGHT,
  }: ProgressiveFillOptions = {},
): Set<string> => {
  const released = new Set<string>();
  let used = 0;
  let spent = false;
  let full = false;
  for (let index = ids.length - 1; index >= 0; index--) {
    const id = ids[index]!;
    if (!deferred.has(id)) continue;
    if (!wouldMount(id)) {
      released.add(id);
      continue;
    }
    if (full) continue;
    const weight = weightOf(id) + rowWeight;
    if (spent && used + weight > chunkWeight) {
      full = true;
      continue;
    }
    released.add(id);
    used += weight;
    spent = true;
  }
  return released;
};
