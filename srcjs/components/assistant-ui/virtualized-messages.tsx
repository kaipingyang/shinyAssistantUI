import { followTargetScrollTop } from "@/viewport-bottom";
import { classifyCanonicalPart } from "@/a2ui/protocol";
"use client";

import {
  createContext,
  memo,
  useCallback,
  useContext,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ComponentType,
  type RefObject,
} from "react";
import {
  ThreadPrimitive,
  unstable_useThreadMessageIds,
  useAui,
  useAuiState,
} from "@assistant-ui/react";
import {
  COMFORTABLE_MESSAGE_SPACING,
  hoverableTurnEnd,
  messageFooterStates,
  messageRowGaps,
  overlayFooterRows,
  withOverlayFooterGaps,
  messageRowKindSignature,
  parseMessageRowKinds,
  type MessageFooterState,
  type MessageSpacing,
} from "./message-spacing";
import {
  buildMessageLayout,
  captureMessageAnchor,
  findMessageIndex,
  measureRowHeight,
  messageRenderWeight,
  planProgressiveFill,
  restoreMessageAnchor,
  selectCollapsedRows,
  selectMessageWindow,
  takeFillChunk,
  type MessageAnchor,
  type ProgressiveFill,
} from "./message-window";
import {
  JUMP_HIGHLIGHT_MS,
  JUMP_MAX_OLDER_PAGES,
  JUMP_NOTICE_MS,
  JUMP_TIMEOUT_MS,
  MessageJumpContext,
  findJumpTarget,
  useMessageJumpRequest,
} from "@/message-jump";
import { UserBubbleContext, createUserBubbleStore } from "@/user-bubble";
import { useShinyConfig } from "@/shiny-config-context";
import {
  closedRunMembers,
  parseRunMembers,
  runMemberSignature,
  useRunOpenVersion,
} from "@/tool-ui/tool-runs";

export const MESSAGE_GAP = COMFORTABLE_MESSAGE_SPACING.turn;
// Plan 172: hover intent avoids footer flicker while the pointer crosses rows.
const FOOTER_OPEN_DELAY = 120;
const FOOTER_CLOSE_DELAY = 200;
const SMALL_THREAD = 60;
const TAIL_MOUNTED = 8;
const noop = () => {};
const NO_IDS: readonly string[] = [];
// OPT-021: an idle chunk runs at the latest this long after the previous commit.
const FILL_IDLE_TIMEOUT = 120;

type IdleHandle = { cancel: () => void };
// requestIdleCallback with a deadline; a short timer where it is unavailable (jsdom, old Safari).
const scheduleIdle = (callback: () => void, timeout: number): IdleHandle => {
  if (typeof window.requestIdleCallback === "function") {
    const id = window.requestIdleCallback(() => callback(), { timeout });
    return { cancel: () => window.cancelIdleCallback(id) };
  }
  const id = window.setTimeout(callback, 16);
  return { cancel: () => window.clearTimeout(id) };
};

type WindowProps = {
  children: ComponentType;
  viewportRef: RefObject<HTMLDivElement | null>;
  followingRef: RefObject<boolean>;
  onScrollCorrection?: () => void;
  /** Row gaps by adjacent row kinds (default COMFORTABLE_MESSAGE_SPACING). */
  spacing?: MessageSpacing;
  onVisibleMessageChange?: (index: number) => void;
};

const MessageContext = createContext<{
  Message: ComponentType;
  pinEditing: (id: string, editing: boolean) => void;
  pinA2ui: (id: string, pinned: boolean) => void;
} | null>(null);

const MessageFooterContext = createContext<MessageFooterState | null>(null);
/** True when this row's footer floats in the row gap (see overlayFooterRows). */
const MessageFooterOverlayContext = createContext(false);
/**
 * Footer state of the current message row inside the virtualized list (Plan 172):
 * `open` shows the Copy/Reload footer, `closed`/`none` reserve no space. Null outside the list.
 */
export const useMessageFooterState = () => useContext(MessageFooterContext);
export const useMessageFooterOverlay = () => useContext(MessageFooterOverlayContext);

const WindowMessage = () => {
  const context = useContext(MessageContext);
  if (!context) throw new Error("WindowMessage requires a message window");
  const id = useAuiState((s) => s.message.id);
  const editing = useAuiState((s) => s.message.composer.isEditing);
  const hasA2ui = useAuiState((s) =>
    s.message.content.some((part) => classifyCanonicalPart(part) === "valid"),
  );
  const { Message, pinEditing, pinA2ui } = context;
  useLayoutEffect(() => {
    pinEditing(id, editing);
    return () => pinEditing(id, false);
  }, [id, editing, pinEditing]);
  useLayoutEffect(() => {
    pinA2ui(id, hasA2ui);
  }, [hasA2ui, id, pinA2ui]);
  return <Message />;
};
const MESSAGE_COMPONENTS = { Message: WindowMessage };

export const scrollViewportInstant = (viewport: HTMLDivElement, top: number) => {
  const previous = viewport.style.scrollBehavior;
  viewport.style.scrollBehavior = "auto";
  viewport.scrollTop = top;
  viewport.style.scrollBehavior = previous;
};

// OPT-008: brief outline on the jump target (inline so the host CSS cannot drop it).
const JUMP_HIGHLIGHT_STYLE = {
  outline: "2px solid var(--aui-link-color, #2563EB)",
  outlineOffset: 4,
  borderRadius: 8,
} as const;

// OPT-021: a deferred row keeps its own element with an estimated height and no content.
// Releasing it inserts the content INTO this element. Inserting a sibling row into the
// list instead makes Chromium restyle the list's whole subtree (host Bootstrap's
// `legend + *` sibling rule turns every child insertion into a parent-subtree
// invalidation), so each idle chunk would cost as much as the entire mounted page.
const MessageRow = memo(({
  id, index, gap, footer, overlayFooter = false, register, highlighted = false, placeholderHeight,
}: {
  id: string;
  index: number;
  gap: number;
  footer: MessageFooterState;
  /** The footer floats in this row's gap instead of taking layout. */
  overlayFooter?: boolean;
  register: (id: string, element: HTMLDivElement | null) => void;
  highlighted?: boolean;
  /** Set while the row is deferred: total row height (content estimate + gap). */
  placeholderHeight?: number;
}) => {
  const deferred = placeholderHeight !== undefined;
  // Placeholders are not measured: their height is the layout's own estimate.
  const ref = useCallback(
    (element: HTMLDivElement | null) => register(id, deferred ? null : element),
    [id, register, deferred],
  );
  if (deferred) {
    return (
      <div
        ref={ref}
        data-slot="aui_message-placeholder"
        data-message-id={id}
        data-message-index={index}
        aria-hidden="true"
        style={{ display: "flow-root", boxSizing: "border-box", paddingBottom: Math.min(gap, placeholderHeight), height: placeholderHeight }}
      />
    );
  }
  return (
    <div
      ref={ref}
      data-slot="aui_message-slot"
      data-message-id={id}
      data-message-index={index}
      data-footer={footer}
      data-jump-highlight={highlighted ? "true" : undefined}
      style={highlighted
        ? { display: "flow-root", paddingBottom: gap, ...JUMP_HIGHLIGHT_STYLE }
        : { display: "flow-root", paddingBottom: gap }}
    >
      <MessageFooterContext.Provider value={footer}>
        <MessageFooterOverlayContext.Provider value={overlayFooter}>
          <ThreadPrimitive.Unstable_MessageById messageId={id} components={MESSAGE_COMPONENTS} />
        </MessageFooterOverlayContext.Provider>
      </MessageFooterContext.Provider>
    </div>
  );
});
MessageRow.displayName = "VirtualizedMessageRow";

const MessageWindow = memo(({
  ids, kindSignature, runMembers: runMemberKey, running, threadId, children: Message, viewportRef, followingRef,
  onScrollCorrection = noop, onVisibleMessageChange = noop, spacing = COMFORTABLE_MESSAGE_SPACING,
}: WindowProps & {
  ids: readonly string[]; kindSignature: string; runMembers: string; running: boolean; threadId: string;
}) => {
  const listRef = useRef<HTMLDivElement>(null);
  const rowsRef = useRef(new Map<string, HTMLDivElement>());
  const observerRef = useRef<ResizeObserver | null>(null);
  const heightsRef = useRef(new Map<string, number>());
  // 0.5.9.9000: measured rows that render no box (closed "Tool ×N" members).
  const hiddenRef = useRef(new Set<string>());
  const anchorRef = useRef<MessageAnchor | null>(null);
  const listTopRef = useRef(0);
  const [heightRevision, setHeightRevision] = useState(0);
  const [view, setView] = useState({ top: 0, height: 600 });
  const [editingIds, setEditingIds] = useState<ReadonlySet<string>>(() => new Set());
  const [a2uiIds, setA2uiIds] = useState<ReadonlySet<string>>(() => new Set());
  const [focusedId, setFocusedId] = useState<string | null>(null);
  const [hoveredEndId, setHoveredEndId] = useState<string | null>(null);
  // OPT-008 jump target: pinned, scrolled into view, its turn footer opened and
  // highlighted for JUMP_HIGHLIGHT_MS.
  const [jumpedId, setJumpedId] = useState<string | null>(null);
  // 0.5.8.9012: expanded long user bubbles, per conversation (this window is keyed by thread).
  const [bubbleStore] = useState(createUserBubbleStore);
  const [jumpNotice, setJumpNotice] = useState(false);
  const jumpStore = useContext(MessageJumpContext);
  const jumpRequest = useMessageJumpRequest(threadId);
  const jumpQuery = jumpRequest?.query ?? null;
  const jumpTargetId = useAuiState((s) =>
    jumpQuery === null ? null : findJumpTarget(s.thread.messages, jumpQuery));
  const { historyHasMore, loadingOlder, loadOlderHistory, historyOlderError } = useShinyConfig();
  const jumpPagesRef = useRef({ token: 0, pages: 0, waitingKey: "" });
  const hoverTimerRef = useRef<number | null>(null);
  const pendingHoverRef = useRef<string | null>(null);
  // OPT-021 bottom-first progressive mount: when `ids` changes (thread open, history
  // replace, Load older, window-mode switch) the rows that would newly mount form a
  // batch; only its newest rows (by weight) mount in this commit, older ones are
  // placeholders released bottom-first in idle-time chunks. Derived-state pattern: the
  // plan is applied in the same render, before anything mounts (see below windowTop).
  const aui = useAui();
  const weightReader = useCallback(() => {
    let byId: Map<string, number> | null = null;
    return (id: string) => {
      if (!byId) {
        byId = new Map();
        for (const message of aui.thread().getState().messages) {
          byId.set(message.id, messageRenderWeight(message as never));
        }
      }
      return byId.get(id) ?? 0;
    };
  }, [aui]);
  const [fill, setFill] = useState<ProgressiveFill & { ids: readonly string[] }>(
    () => ({ ids: NO_IDS, known: new Set(), deferred: new Set() }),
  );
  // Rows mounted (not placeholders) in the last commit.
  const mountedRef = useRef<ReadonlySet<string>>(new Set());
  const kinds = useMemo(() => parseMessageRowKinds(kindSignature), [kindSignature]);
  const overlayFooters = useMemo(() => overlayFooterRows(kinds), [kinds]);
  const gaps = useMemo(
    () => withOverlayFooterGaps(messageRowGaps(kinds, spacing), overlayFooters),
    [kinds, spacing, overlayFooters],
  );
  // Members of a closed run are `display: none`: predicted to take no space before
  // they are measured, so a long "Bash ×9" does not reserve 8 estimated rows.
  const runOpenVersion = useRunOpenVersion();
  const runMembers = useMemo(() => parseRunMembers(runMemberKey), [runMemberKey]);
  const predictedHidden = useMemo(
    () => closedRunMembers(runMembers),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [runMembers, runOpenVersion],
  );
  const layout = useMemo(
    () => buildMessageLayout(ids, heightsRef.current, 120, gaps, selectCollapsedRows(
      ids, heightsRef.current, hiddenRef.current, predictedHidden,
    )),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [ids, heightRevision, gaps, predictedHidden],
  );
  // An earlier turn's footer opens on hover/focus, never while a run streams.
  const openEnd = useMemo(() => {
    if (running) return null;
    const endOf = (id: string | null) => {
      const index = id === null ? undefined : layout.indexById.get(id);
      return index === undefined ? null : hoverableTurnEnd(kinds, index);
    };
    const hovered = hoveredEndId === null ? undefined : layout.indexById.get(hoveredEndId);
    if (hovered !== undefined && hoverableTurnEnd(kinds, hovered) === hovered) return hovered;
    const focused = endOf(focusedId);
    if (focused !== null) return focused;
    // A jumped-to user prompt opens the footer of the turn that answers it.
    const jumped = jumpedId === null ? undefined : layout.indexById.get(jumpedId);
    if (jumped === undefined) return null;
    return hoverableTurnEnd(kinds, kinds[jumped] === "user" ? jumped + 1 : jumped);
  }, [running, hoveredEndId, focusedId, jumpedId, layout, kinds]);
  const footers = useMemo(() => messageFooterStates(kinds, openEnd), [kinds, openEnd]);
  // While an earlier footer is open, its growth keeps the reading anchor instead of
  // re-pinning the bottom, so the hovered turn does not move under the pointer.
  const footerHoldRef = useRef(false);
  footerHoldRef.current = openEnd !== null;
  const hoverStateRef = useRef({ kinds, layout, hoveredEndId });
  hoverStateRef.current = { kinds, layout, hoveredEndId };
  const scheduleHover = useCallback((endId: string | null) => {
    if (pendingHoverRef.current === endId && hoverTimerRef.current !== null) return;
    if (hoverTimerRef.current !== null) window.clearTimeout(hoverTimerRef.current);
    hoverTimerRef.current = null;
    pendingHoverRef.current = endId;
    if (endId === hoverStateRef.current.hoveredEndId) return;
    hoverTimerRef.current = window.setTimeout(() => {
      hoverTimerRef.current = null;
      setHoveredEndId(endId);
    }, endId === null ? FOOTER_CLOSE_DELAY : FOOTER_OPEN_DELAY);
  }, []);
  useEffect(() => {
    if (!running) return;
    if (hoverTimerRef.current !== null) window.clearTimeout(hoverTimerRef.current);
    hoverTimerRef.current = null;
    pendingHoverRef.current = null;
    setHoveredEndId(null);
  }, [running]);
  useEffect(() => () => {
    if (hoverTimerRef.current !== null) window.clearTimeout(hoverTimerRef.current);
  }, []);
  const layoutRef = useRef(layout);
  const anchor = layout !== layoutRef.current ? anchorRef.current : null;
  const windowTop = restoreMessageAnchor(layout, anchor) ?? view.top;
  const overscan = ids.length <= SMALL_THREAD
    ? Number.POSITIVE_INFINITY : Math.min(300, view.height / 2);
  let progressive = fill;
  if (fill.ids !== ids) {
    const wouldMount = new Set<string>();
    for (const item of selectMessageWindow(layout, windowTop, view.height, {
      overscan, tail: TAIL_MOUNTED, pinnedIds: new Set(),
    })) if (item.type === "message") wouldMount.add(item.id);
    progressive = {
      ids,
      ...planProgressiveFill(fill, ids, weightReader(), undefined,
        (id) => wouldMount.has(id) && !mountedRef.current.has(id)),
    };
    setFill(progressive);
  }
  const deferredIds = progressive.deferred;
  const items = useMemo(() => {
    const pinnedIds = new Set(editingIds);
    for (const id of a2uiIds) pinnedIds.add(id);
    if (focusedId) pinnedIds.add(focusedId);
    if (jumpedId) pinnedIds.add(jumpedId);
    // Select the corrected window before React can unmount the reading anchor.
    // A deferred anchor is a spacer, not a mounted row: keep it deferred (OPT-021).
    if (anchor && !deferredIds.has(anchor.id)) pinnedIds.add(anchor.id);
    return selectMessageWindow(layout, windowTop, view.height, {
      overscan,
      tail: TAIL_MOUNTED,
      pinnedIds,
      deferredIds,
    });
  }, [layout, windowTop, view.height, overscan, editingIds, a2uiIds, focusedId, jumpedId, anchor, deferredIds]);
  useLayoutEffect(() => {
    mountedRef.current = new Set(items.flatMap((item) =>
      item.type === "message" && !item.deferred ? [item.id] : []));
  }, [items]);
  // Window geometry of the latest render, for the idle fill's "would this row mount" test.
  const windowArgsRef = useRef({ layout, windowTop, height: view.height });
  windowArgsRef.current = { layout, windowTop, height: view.height };

  useEffect(() => {
    if (fill.deferred.size === 0 || fill.ids !== ids) return;
    const handle = scheduleIdle(() => {
      const { layout: current, windowTop: top, height } = windowArgsRef.current;
      const candidates = new Set<string>();
      for (const item of selectMessageWindow(current, top, height, {
        overscan: current.ids.length <= SMALL_THREAD
          ? Number.POSITIVE_INFINITY : Math.min(300, height / 2),
        tail: TAIL_MOUNTED,
        pinnedIds: new Set(),
      })) if (item.type === "message") candidates.add(item.id);
      const released = takeFillChunk(fill.ids, fill.deferred, weightReader(), (id) => candidates.has(id));
      if (released.size === 0) return;
      setFill((previous) => {
        if (previous !== fill) return previous;
        const deferred = new Set(previous.deferred);
        for (const id of released) deferred.delete(id);
        return { ...previous, deferred };
      });
    }, FILL_IDLE_TIMEOUT);
    return () => handle.cancel();
  }, [fill, ids, weightReader]);

  const pinEditing = useCallback((id: string, editing: boolean) => {
    setEditingIds((previous) => {
      if (previous.has(id) === editing) return previous;
      const next = new Set(previous);
      if (editing) next.add(id);
      else next.delete(id);
      return next;
    });
  }, []);
  const pinA2ui = useCallback((id: string, pinned: boolean) => {
    setA2uiIds((previous) => {
      if (previous.has(id) === pinned) return previous;
      const next = new Set(previous);
      if (pinned) next.add(id);
      else next.delete(id);
      return next;
    });
  }, []);
  useEffect(() => {
    const present = new Set(ids);
    setA2uiIds((previous) => {
      const next = new Set([...previous].filter((id) => present.has(id)));
      return next.size === previous.size && [...next].every((id) => previous.has(id))
        ? previous
        : next;
    });
  }, [ids]);
  const context = useMemo(
    () => ({ Message, pinEditing, pinA2ui }),
    [Message, pinEditing, pinA2ui],
  );

  const updateViewport = useCallback(() => {
    const viewport = viewportRef.current;
    const list = listRef.current;
    if (!viewport || !list) return;
    const listTop = list.getBoundingClientRect().top -
      viewport.getBoundingClientRect().top + viewport.scrollTop;
    listTopRef.current = listTop;
    const top = viewport.scrollTop - listTop;
    const height = viewport.clientHeight;
    anchorRef.current = captureMessageAnchor(layoutRef.current, top);
    setView((previous) => previous.top === top && previous.height === height
      ? previous : { top, height });
    onVisibleMessageChange(findMessageIndex(layoutRef.current, top + 40));
  }, [viewportRef, onVisibleMessageChange]);

  const correctScroll = useCallback(() => {
    const viewport = viewportRef.current;
    const list = listRef.current;
    if (!viewport || !list || viewport.clientWidth === 0) return;
    const listTop = list.getBoundingClientRect().top -
      viewport.getBoundingClientRect().top + viewport.scrollTop;
    const restored = restoreMessageAnchor(layoutRef.current, anchorRef.current);
    const target = followingRef.current && !footerHoldRef.current
      ? followTargetScrollTop(viewport)
      : restored === null ? viewport.scrollTop : listTop + restored;
    if (Math.abs(viewport.scrollTop - Math.max(0, target)) > 0.5) {
      scrollViewportInstant(viewport, target);
      onScrollCorrection();
    }
    updateViewport();
  }, [viewportRef, followingRef, onScrollCorrection, updateViewport]);

  const register = useCallback((id: string, element: HTMLDivElement | null) => {
    const previous = rowsRef.current.get(id);
    if (previous) observerRef.current?.unobserve(previous);
    if (element) {
      rowsRef.current.set(id, element);
      observerRef.current?.observe(element);
    } else {
      rowsRef.current.delete(id);
    }
  }, []);

  const measureRows = useCallback(() => {
    let changed = false;
    // A list that is not laid out (hidden Viewer, closed tab) tells nothing about rows.
    const listWidth = listRef.current?.getBoundingClientRect().width ?? 0;
    const hidden = hiddenRef.current;
    for (const [id, element] of rowsRef.current) {
      if (!element.isConnected) continue;
      const measured = measureRowHeight(
        element, Number.parseFloat(element.style.paddingBottom || "0"), listWidth,
      );
      if (!measured) continue;
      const previous = heightsRef.current.get(id);
      if (measured.collapsed !== hidden.has(id)) {
        if (measured.collapsed) hidden.add(id);
        else hidden.delete(id);
        changed = true;
      }
      if (previous === undefined || Math.abs(measured.height - previous) > 0.5) {
        heightsRef.current.set(id, measured.height);
        changed = true;
      }
    }
    if (changed) setHeightRevision((revision) => revision + 1);
    return changed;
  }, []);

  // OPT-008: resolve a pending jump against loaded messages; request a bounded
  // number of older pages through the existing pager; otherwise report a miss.
  useEffect(() => {
    if (!jumpRequest || !jumpStore) return;
    const { token } = jumpRequest;
    if (jumpPagesRef.current.token !== token) {
      jumpPagesRef.current = { token, pages: 0, waitingKey: "" };
    }
    const pages = jumpPagesRef.current;
    if (jumpTargetId !== null && layout.indexById.has(jumpTargetId)) {
      jumpStore.settle(threadId, token);
      followingRef.current = false;
      setJumpNotice(false);
      // A collapsed long prompt opens so the match is visible.
      bubbleStore.setExpanded(jumpTargetId, true);
      setJumpedId(jumpTargetId);
      return;
    }
    // 0.5.8.9036: an older page that failed ends the jump (no automatic retry).
    if (historyOlderError) {
      jumpStore.settle(threadId, token);
      setJumpNotice(true);
      return;
    }
    // 0.5.9.9022: a full window slides (an older page evicts as many of the newest
    // messages), so its length stays the same; the oldest message tells the page arrived.
    const pageKey = `${ids.length}:${ids[0] ?? ""}`;
    if (loadingOlder || pages.waitingKey === pageKey) return;
    pages.waitingKey = "";
    if (historyHasMore && loadOlderHistory && pages.pages < JUMP_MAX_OLDER_PAGES) {
      pages.pages += 1;
      pages.waitingKey = pageKey;
      followingRef.current = false;
      loadOlderHistory();
      return;
    }
    jumpStore.settle(threadId, token);
    setJumpNotice(true);
  }, [jumpRequest, jumpStore, jumpTargetId, layout, ids, historyHasMore, loadingOlder,
    loadOlderHistory, historyOlderError, threadId, followingRef, bubbleStore]);
  // A page that never arrives must not strand the request.
  useEffect(() => {
    if (!jumpRequest || !jumpStore) return;
    const { token } = jumpRequest;
    const timer = window.setTimeout(() => {
      if (jumpStore.settle(threadId, token)) setJumpNotice(true);
    }, Math.max(0, Math.min(JUMP_TIMEOUT_MS, jumpRequest.deadline - Date.now())));
    return () => window.clearTimeout(timer);
  }, [jumpRequest, jumpStore, threadId]);
  useEffect(() => {
    if (!jumpNotice) return;
    const timer = window.setTimeout(() => setJumpNotice(false), JUMP_NOTICE_MS);
    return () => window.clearTimeout(timer);
  }, [jumpNotice]);

  useLayoutEffect(() => {
    layoutRef.current = layout;
    for (const id of heightsRef.current.keys()) {
      if (!layout.indexById.has(id)) heightsRef.current.delete(id);
    }
    for (const id of hiddenRef.current) {
      if (!layout.indexById.has(id)) hiddenRef.current.delete(id);
    }
    correctScroll();
  }, [layout, correctScroll]);

  useLayoutEffect(() => {
    measureRows();
  }, [items, measureRows]);

  // OPT-008: place the jump target ~25% from the top; re-place for a few frames
  // while row heights above it settle, then let the highlight/footer expire.
  useEffect(() => {
    if (jumpedId === null) return;
    let frame: number | null = null;
    let attempts = 0;
    const place = () => {
      frame = null;
      const viewport = viewportRef.current;
      const list = listRef.current;
      const index = layoutRef.current.indexById.get(jumpedId);
      if (!viewport || !list || index === undefined) return;
      const listTop = list.getBoundingClientRect().top -
        viewport.getBoundingClientRect().top + viewport.scrollTop;
      const top = listTop + (layoutRef.current.offsets[index] ?? 0);
      const target = Math.max(0, top - viewport.clientHeight * 0.25);
      followingRef.current = false;
      scrollViewportInstant(viewport, target);
      anchorRef.current = captureMessageAnchor(layoutRef.current, target - listTop);
      updateViewport();
      attempts += 1;
      if (attempts < 3) frame = window.requestAnimationFrame(place);
    };
    place();
    const timer = window.setTimeout(() => setJumpedId(null), JUMP_HIGHLIGHT_MS);
    return () => {
      if (frame !== null) window.cancelAnimationFrame(frame);
      window.clearTimeout(timer);
    };
  }, [jumpedId, viewportRef, followingRef, updateViewport]);

  // Ancestor DOM refs are attached after child layout effects.
  useEffect(() => {
    const viewport = viewportRef.current;
    if (!viewport) return;
    let frame: number | null = null;
    let resizePending = false;
    let width = viewport.clientWidth;
    const schedule = (resize: boolean) => {
      resizePending ||= resize;
      if (frame !== null) return;
      frame = window.requestAnimationFrame(() => {
        frame = null;
        const resized = resizePending;
        resizePending = false;
        if (resized) {
          const nextWidth = viewport.clientWidth;
          if (nextWidth > 0 && nextWidth !== width) {
            heightsRef.current.clear();
            hiddenRef.current.clear();
            width = nextWidth;
          }
          if (measureRows()) return;
          correctScroll();
        } else {
          updateViewport();
        }
      });
    };
    const onScroll = () => {
      anchorRef.current = captureMessageAnchor(
        layoutRef.current, viewport.scrollTop - listTopRef.current,
      );
      schedule(false);
    };
    viewport.addEventListener("scroll", onScroll, { passive: true });
    const observer = typeof ResizeObserver === "undefined"
      ? null : new ResizeObserver(() => schedule(true));
    observerRef.current = observer;
    observer?.observe(viewport);
    const containers = new Set<Element>();
    const observeContainers = () => {
      for (const element of containers) {
        if (element.parentElement !== viewport) {
          observer?.unobserve(element);
          containers.delete(element);
        }
      }
      for (const element of viewport.children) {
        if (!containers.has(element)) observer?.observe(element);
        containers.add(element);
      }
      schedule(true);
    };
    observeContainers();
    const childrenObserver = new MutationObserver(observeContainers);
    childrenObserver.observe(viewport, { childList: true });
    for (const element of rowsRef.current.values()) observer?.observe(element);
    return () => {
      if (frame !== null) window.cancelAnimationFrame(frame);
      viewport.removeEventListener("scroll", onScroll);
      childrenObserver.disconnect();
      observer?.disconnect();
      observerRef.current = null;
    };
  }, [viewportRef, updateViewport, correctScroll, measureRows]);

  return (
    <UserBubbleContext.Provider value={bubbleStore}>
    <MessageContext.Provider value={context}>
      <div
        ref={listRef}
        data-slot="aui_virtualized-messages"
        data-message-count={ids.length}
        data-progressive-pending={deferredIds.size}
        style={{ display: "flow-root", overflowAnchor: "none" }}
        onFocusCapture={(event) => {
          if (!(event.target instanceof HTMLElement)) return;
          setFocusedId(event.target.closest<HTMLElement>("[data-message-id]")?.dataset.messageId ?? null);
        }}
        onPointerOver={(event) => {
          if (!(event.target instanceof Element)) return;
          const id = event.target.closest<HTMLElement>("[data-message-id]")?.dataset.messageId;
          const { kinds: rowKinds, layout: rowLayout } = hoverStateRef.current;
          const index = id === undefined ? undefined : rowLayout.indexById.get(id);
          const end = index === undefined ? null : hoverableTurnEnd(rowKinds, index);
          scheduleHover(end === null ? null : rowLayout.ids[end] ?? null);
        }}
        onPointerLeave={() => scheduleHover(null)}
        onBlurCapture={(event) => {
          if (event.relatedTarget instanceof Node && event.currentTarget.contains(event.relatedTarget)) return;
          setFocusedId(null);
        }}
      >
        {jumpNotice && (
          <div data-slot="aui_jump_notice" role="status" aria-live="polite"
            style={{ position: "sticky", top: 8, height: 0, zIndex: 20, display: "flex", justifyContent: "center" }}>
            <span className="bg-popover text-muted-foreground rounded-full border px-3 py-1 text-xs shadow-sm">Match not in loaded history</span>
          </div>
        )}
        {items.map((item) => item.type === "spacer" ? (
          <div
            key={`spacer-${item.id}`}
            data-slot="aui_message-spacer"
            aria-hidden="true"
            style={{ height: item.height }}
          />
        ) : (
          <MessageRow
            key={item.id}
            id={item.id}
            index={item.index}
            gap={gaps[item.index] ?? 0}
            footer={footers[item.index] ?? "none"}
            overlayFooter={overlayFooters[item.index] ?? false}
            register={register}
            highlighted={item.id === jumpedId}
            placeholderHeight={item.deferred
              ? (layout.offsets[item.index + 1] ?? 0) - (layout.offsets[item.index] ?? 0)
              : undefined}
          />
        ))}
      </div>
    </MessageContext.Provider>
    </UserBubbleContext.Provider>
  );
});
MessageWindow.displayName = "MessageWindow";

// Keep the experimental upstream API and thread-scoped height cache in one adapter.
export const VirtualizedMessages = memo((props: WindowProps) => {
  const ids = unstable_useThreadMessageIds();
  const threadId = useAuiState((s) => s.threads.mainThreadId);
  // A primitive string: streaming tokens do not rerender the window unless a row changes kind.
  const kindSignature = useAuiState((s) => messageRowKindSignature(s.thread.messages));
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const runMembers = useAuiState((s) => runMemberSignature(s.thread.messages as any));
  const running = useAuiState((s) => s.thread.isRunning);
  if (ids.length === 0) return null;
  return (
    <MessageWindow
      key={threadId}
      {...props}
      ids={ids}
      kindSignature={kindSignature}
      runMembers={runMembers}
      running={running}
      threadId={threadId}
    />
  );
});
VirtualizedMessages.displayName = "VirtualizedMessages";
