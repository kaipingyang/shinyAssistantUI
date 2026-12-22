import type { ThreadMessageLike } from "@assistant-ui/core";
import { BROWSER_MESSAGE_WINDOW, boundBrowserMessages } from "./message-repository";

// 0.5.9.9001: a sliding window over a conversation's history pages.
//
// The browser keeps at most BROWSER_MESSAGE_WINDOW messages of a thread. Before this,
// an older page that did not fit was dropped (and Load older disappeared), so a long
// conversation could not be read back to its start. Now the window slides: an older
// page that does not fit evicts whole pages from the NEWEST end, and scrolling back
// down re-reads them ("Load newer") with the cursors that fetched them (R's history
// cursors are anchored to a record, so a cursor returns the same page again).
//
// The newest page (fetched without a cursor, the only page live messages extend) is
// not re-read: it is kept aside as `tail` while the window is detached from it.
// Memory stays bounded: the window (≤ cap) plus that one tail (≤ cap).
//
// A live message (send, reply, background turn) while detached first restores the
// tail ("reattach"), so live updates always extend the real end of the conversation.
// A history replacement while detached refreshes the tail and leaves the window,
// so the user keeps reading where they are.

export type HistoryCursor = string | number;

export type WindowPage = {
  /** Id of the first message this page added (the page spans up to the next page). */
  firstId: string;
  /** Cursor that fetched the page; null for the newest page (no cursor). */
  fetch: HistoryCursor | null;
  /** Cursor returned with the page: it fetches the page before this one. */
  older: HistoryCursor | null;
  hasMore: boolean;
};

export type WindowTail = {
  messages: ThreadMessageLike[];
  older: HistoryCursor | null;
  hasMore: boolean;
  /** First message of the tail when it was evicted. */
  firstId: string;
  /** The tail still starts where the window's newer pages end (no gap). */
  contiguous: boolean;
};

export type PageWindow = {
  /** Loaded pages, oldest first. pages[0] gives the older paging state. */
  pages: WindowPage[];
  /** Fetch cursors of evicted newer pages, nearest (oldest) first. */
  newer: HistoryCursor[];
  /** The newest page while the window is detached from it; null when attached. */
  tail: WindowTail | null;
};

export type HistoryPage = {
  messages: readonly ThreadMessageLike[];
  fetch: HistoryCursor | null;
  older: HistoryCursor | null;
  hasMore: boolean;
};

export type WindowResult = { messages: ThreadMessageLike[]; window: PageWindow };

export const EMPTY_PAGE_WINDOW: PageWindow = { pages: [], newer: [], tail: null };

const idOf = (message: ThreadMessageLike | undefined) =>
  typeof message?.id === "string" ? message.id : null;

export const isDetached = (window: PageWindow | undefined) => window?.tail != null;

/** Older paging state of the window (its first page). */
export function windowHead(window: PageWindow | undefined): {
  hasMore: boolean; cursor: HistoryCursor | null;
} {
  const head = window?.pages[0];
  if (!head || !head.hasMore || head.older == null) return { hasMore: false, cursor: null };
  return { hasMore: true, cursor: head.older };
}

/** Cursor of the next newer page, or "tail" when only the kept newest page remains. */
export function nextNewer(window: PageWindow | undefined): HistoryCursor | "tail" | null {
  if (!window?.tail) return null;
  return window.newer.length > 0 ? window.newer[0] : "tail";
}

// Start index of every page in `messages` (a page whose first message is gone starts
// where the next one does).
function pageStarts(pages: readonly WindowPage[], messages: readonly ThreadMessageLike[]) {
  const index = new Map<string, number>();
  messages.forEach((message, at) => {
    const id = idOf(message);
    if (id !== null && !index.has(id)) index.set(id, at);
  });
  const starts = new Array<number>(pages.length);
  let next = messages.length;
  for (let at = pages.length - 1; at >= 0; at--) {
    const found = index.get(pages[at].firstId);
    next = found === undefined || found > next ? next : found;
    starts[at] = next;
  }
  if (starts.length > 0) starts[0] = 0;
  return starts;
}

/**
 * A new authoritative history (thread open, refresh, or the newest page): the window
 * is that history, attached. A history longer than `cap` keeps its newest part and no
 * older paging (as before 0.5.9.9001).
 */
export function initPageWindow(
  messages: readonly ThreadMessageLike[],
  older: HistoryCursor | null,
  hasMore: boolean,
  cap = BROWSER_MESSAGE_WINDOW,
): WindowResult {
  const bounded = boundBrowserMessages(messages, cap);
  const truncated = bounded.length < messages.length;
  const firstId = idOf(bounded[0]);
  return {
    messages: bounded,
    window: {
      pages: firstId === null ? [] : [{
        firstId, fetch: null,
        older: truncated ? null : older,
        hasMore: hasMore && older != null && !truncated,
      }],
      newer: [],
      tail: null,
    },
  };
}

/**
 * A replacement of the newest history (proactive replace, run reconcile). Attached:
 * the window becomes it. Detached: only the kept tail changes; the window the user is
 * reading stays.
 */
export function replaceLatest(
  window: PageWindow | undefined,
  current: readonly ThreadMessageLike[],
  messages: readonly ThreadMessageLike[],
  older: HistoryCursor | null,
  hasMore: boolean,
  cap = BROWSER_MESSAGE_WINDOW,
): WindowResult {
  if (!window?.tail) return initPageWindow(messages, older, hasMore, cap);
  const bounded = boundBrowserMessages(messages, cap);
  const truncated = bounded.length < messages.length;
  const tail = window.tail;
  return {
    messages: [...current],
    window: {
      ...window,
      tail: {
        messages: bounded,
        older: truncated ? null : older,
        hasMore: hasMore && older != null && !truncated,
        firstId: tail.firstId,
        contiguous: tail.contiguous && bounded.some((message) => idOf(message) === tail.firstId),
      },
    },
  };
}

/**
 * Prepend an older page. Whole pages are evicted from the newest end while the window
 * is over `cap`; the newest page becomes the kept tail, others are remembered by the
 * cursor that fetched them. A single page larger than `cap` keeps its newest part and
 * ends older paging (a turn longer than the window is shown in part).
 */
export function prependOlderPage(
  window: PageWindow | undefined,
  current: readonly ThreadMessageLike[],
  page: HistoryPage,
  cap = BROWSER_MESSAGE_WINDOW,
): WindowResult {
  const base = window ?? EMPTY_PAGE_WINDOW;
  const seen = new Set(current.map(idOf));
  const older = page.messages.filter((message) => {
    const id = idOf(message);
    if (id === null || seen.has(id)) return false;
    seen.add(id);
    return true;
  });
  if (older.length === 0) {
    // Everything was already shown: only the older paging moves on.
    const pages = base.pages.length > 0
      ? [{ ...base.pages[0], older: page.older, hasMore: page.hasMore }, ...base.pages.slice(1)]
      : base.pages;
    return { messages: [...current], window: { ...base, pages } };
  }
  let messages = [...older, ...current];
  const pages: WindowPage[] = [
    { firstId: idOf(older[0])!, fetch: page.fetch, older: page.older, hasMore: page.hasMore },
    ...base.pages,
  ];
  let newer = base.newer;
  let tail = base.tail;
  if (messages.length > cap) {
    const starts = pageStarts(pages, messages);
    const evicted: HistoryCursor[] = [];
    while (messages.length > cap && pages.length > 1) {
      const last = pages.pop()!;
      const start = starts[pages.length];
      const removed = messages.slice(start);
      messages = messages.slice(0, start);
      if (last.fetch === null) {
        tail = {
          messages: removed, older: last.older, hasMore: last.hasMore,
          firstId: last.firstId, contiguous: true,
        };
      } else {
        evicted.unshift(last.fetch);
      }
    }
    newer = [...evicted, ...newer];
    if (messages.length > cap) {
      messages = messages.slice(messages.length - cap);
      pages[0] = { ...pages[0], firstId: idOf(messages[0])!, older: null, hasMore: false };
    }
  }
  return { messages, window: { pages, newer, tail } };
}

function appendPage(
  pages: WindowPage[],
  newer: HistoryCursor[],
  current: readonly ThreadMessageLike[],
  page: HistoryPage,
  cap: number,
): WindowResult {
  const seen = new Set(current.map(idOf));
  const added = page.messages.filter((message) => {
    const id = idOf(message);
    if (id === null || seen.has(id)) return false;
    seen.add(id);
    return true;
  });
  let messages = [...current, ...added];
  const nextPages = [...pages];
  if (added.length > 0) {
    nextPages.push({
      firstId: idOf(added[0])!, fetch: page.fetch, older: page.older, hasMore: page.hasMore,
    });
  }
  if (messages.length > cap) {
    const starts = pageStarts(nextPages, messages);
    let dropped = 0;
    while (messages.length - dropped > cap && nextPages.length > 1) {
      nextPages.shift();
      starts.shift();
      dropped = starts[0];
    }
    messages = messages.slice(dropped);
    if (messages.length > cap) messages = messages.slice(0, cap);
  }
  return { messages, window: { pages: nextPages, newer, tail: null } };
}

/**
 * Append the next newer page (fetched with `nextNewer()`'s cursor). Whole pages are
 * evicted from the oldest end while over `cap`; the older paging then continues from
 * the new first page's own cursor.
 */
export function appendNewerPage(
  window: PageWindow,
  current: readonly ThreadMessageLike[],
  page: HistoryPage,
  cap = BROWSER_MESSAGE_WINDOW,
): WindowResult {
  const result = appendPage(window.pages, window.newer.slice(1), current, page, cap);
  return { messages: result.messages, window: { ...result.window, tail: window.tail } };
}

/**
 * Scrolling down reached the kept tail: append it (the window is attached again). A
 * tail that no longer continues the window (it grew past a whole page while detached)
 * replaces the window instead.
 */
export function restoreTail(
  window: PageWindow,
  current: readonly ThreadMessageLike[],
  cap = BROWSER_MESSAGE_WINDOW,
): WindowResult & { reset: boolean } {
  const tail = window.tail;
  if (!tail) return { messages: [...current], window, reset: false };
  if (!tail.contiguous || window.newer.length > 0) return { ...reattach(window, cap), reset: true };
  return {
    ...appendPage(window.pages, [], current, {
      messages: tail.messages, fetch: null, older: tail.older, hasMore: tail.hasMore,
    }, cap),
    reset: false,
  };
}

/** Jump to the newest messages: the window becomes the kept tail, attached. */
export function reattach(window: PageWindow, cap = BROWSER_MESSAGE_WINDOW): WindowResult {
  const tail = window.tail!;
  return initPageWindow(tail.messages, tail.older, tail.hasMore, cap);
}

/**
 * Live growth trimmed the oldest messages of an attached window (`after` is a suffix
 * of `before`). Fully trimmed pages are dropped; a page trimmed in part pages older by
 * re-reading itself (its own fetch cursor; the shown part is de-duplicated).
 */
export function trimHead(
  window: PageWindow,
  before: readonly ThreadMessageLike[],
  after: readonly ThreadMessageLike[],
): PageWindow {
  const cut = before.length - after.length;
  if (cut <= 0 || window.pages.length === 0) return window;
  if (idOf(before[cut]) !== idOf(after[0])) {
    // Not a plain suffix (pinned A2UI rows): stop older paging, as before.
    return { ...window, pages: [{ ...window.pages[0], older: null, hasMore: false }, ...window.pages.slice(1)] };
  }
  const starts = pageStarts(window.pages, before);
  let first = 0;
  while (first + 1 < window.pages.length && starts[first + 1] <= cut) first += 1;
  const pages = window.pages.slice(first);
  if (starts[first] < cut) {
    const page = pages[0];
    pages[0] = {
      firstId: idOf(after[0])!, fetch: page.fetch,
      older: page.fetch, hasMore: page.fetch != null,
    };
  }
  return { ...window, pages };
}

/** The update adds a message after the last one shown (live growth, not a page). */
export function appendsMessages(
  before: readonly ThreadMessageLike[],
  after: readonly ThreadMessageLike[],
): boolean {
  const last = idOf(after[after.length - 1]);
  if (last === null || last === idOf(before[before.length - 1])) return false;
  return !before.some((message) => idOf(message) === last);
}

/**
 * OPT-054: a history reply superseded by a send still tells where older pages start
 * when the shown messages contain its first message: page older from that cursor.
 */
export function withHeadCursor(
  window: PageWindow | undefined,
  current: readonly ThreadMessageLike[],
  older: HistoryCursor,
): PageWindow | undefined {
  if (window?.tail) return window;
  const head = window?.pages[0];
  if (head) {
    return { ...window!, pages: [{ ...head, older, hasMore: true }, ...window!.pages.slice(1)] };
  }
  const firstId = idOf(current[0]);
  if (firstId === null) return window;
  return { pages: [{ firstId, fetch: null, older, hasMore: true }], newer: [], tail: null };
}
