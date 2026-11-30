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
  useAuiState,
} from "@assistant-ui/react";
import {
  COMFORTABLE_MESSAGE_SPACING,
  hoverableTurnEnd,
  messageFooterStates,
  messageRowGaps,
  messageRowKindSignature,
  parseMessageRowKinds,
  type MessageFooterState,
  type MessageSpacing,
} from "./message-spacing";
import {
  buildMessageLayout,
  captureMessageAnchor,
  findMessageIndex,
  restoreMessageAnchor,
  selectMessageWindow,
  type MessageAnchor,
} from "./message-window";

export const MESSAGE_GAP = COMFORTABLE_MESSAGE_SPACING.turn;
// Plan 172: hover intent avoids footer flicker while the pointer crosses rows.
const FOOTER_OPEN_DELAY = 120;
const FOOTER_CLOSE_DELAY = 200;
const SMALL_THREAD = 60;
const TAIL_MOUNTED = 8;
const noop = () => {};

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
/**
 * Footer state of the current message row inside the virtualized list (Plan 172):
 * `open` shows the Copy/Reload footer, `closed`/`none` reserve no space. Null outside the list.
 */
export const useMessageFooterState = () => useContext(MessageFooterContext);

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

const MessageRow = memo(({
  id, index, gap, footer, register,
}: {
  id: string;
  index: number;
  gap: number;
  footer: MessageFooterState;
  register: (id: string, element: HTMLDivElement | null) => void;
}) => {
  const ref = useCallback((element: HTMLDivElement | null) => register(id, element), [id, register]);
  return (
    <div
      ref={ref}
      data-slot="aui_message-slot"
      data-message-id={id}
      data-message-index={index}
      data-footer={footer}
      style={{ display: "flow-root", paddingBottom: gap }}
    >
      <MessageFooterContext.Provider value={footer}>
        <ThreadPrimitive.Unstable_MessageById messageId={id} components={MESSAGE_COMPONENTS} />
      </MessageFooterContext.Provider>
    </div>
  );
});
MessageRow.displayName = "VirtualizedMessageRow";

const MessageWindow = memo(({
  ids, kindSignature, running, children: Message, viewportRef, followingRef,
  onScrollCorrection = noop, onVisibleMessageChange = noop, spacing = COMFORTABLE_MESSAGE_SPACING,
}: WindowProps & { ids: readonly string[]; kindSignature: string; running: boolean }) => {
  const listRef = useRef<HTMLDivElement>(null);
  const rowsRef = useRef(new Map<string, HTMLDivElement>());
  const observerRef = useRef<ResizeObserver | null>(null);
  const heightsRef = useRef(new Map<string, number>());
  const anchorRef = useRef<MessageAnchor | null>(null);
  const listTopRef = useRef(0);
  const [heightRevision, setHeightRevision] = useState(0);
  const [view, setView] = useState({ top: 0, height: 600 });
  const [editingIds, setEditingIds] = useState<ReadonlySet<string>>(() => new Set());
  const [a2uiIds, setA2uiIds] = useState<ReadonlySet<string>>(() => new Set());
  const [focusedId, setFocusedId] = useState<string | null>(null);
  const [hoveredEndId, setHoveredEndId] = useState<string | null>(null);
  const hoverTimerRef = useRef<number | null>(null);
  const pendingHoverRef = useRef<string | null>(null);
  const kinds = useMemo(() => parseMessageRowKinds(kindSignature), [kindSignature]);
  const gaps = useMemo(() => messageRowGaps(kinds, spacing), [kinds, spacing]);
  const layout = useMemo(
    () => buildMessageLayout(ids, heightsRef.current, 120, gaps),
    [ids, heightRevision, gaps],
  );
  // An earlier turn's footer opens on hover/focus, never while a run streams.
  const openEnd = useMemo(() => {
    if (running) return null;
    const endOf = (id: string | null) => {
      const index = id === null ? undefined : layout.indexById.get(id);
      return index === undefined ? null : hoverableTurnEnd(kinds, index);
    };
    const hovered = hoveredEndId === null ? undefined : layout.indexById.get(hoveredEndId);
    return hovered !== undefined && hoverableTurnEnd(kinds, hovered) === hovered
      ? hovered : endOf(focusedId);
  }, [running, hoveredEndId, focusedId, layout, kinds]);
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
  const items = useMemo(() => {
    const pinnedIds = new Set(editingIds);
    for (const id of a2uiIds) pinnedIds.add(id);
    if (focusedId) pinnedIds.add(focusedId);
    // Select the corrected window before React can unmount the reading anchor.
    if (anchor) pinnedIds.add(anchor.id);
    return selectMessageWindow(layout, windowTop, view.height, {
      overscan: ids.length <= SMALL_THREAD
        ? Number.POSITIVE_INFINITY : Math.min(300, view.height / 2),
      tail: TAIL_MOUNTED,
      pinnedIds,
    });
  }, [layout, windowTop, view.height, ids.length, editingIds, a2uiIds, focusedId, anchor]);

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
      ? viewport.scrollHeight - viewport.clientHeight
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
    for (const [id, element] of rowsRef.current) {
      if (!element.isConnected) continue;
      const rect = element.getBoundingClientRect();
      if (rect.width === 0) continue;
      const height = Math.max(0, rect.height - Number.parseFloat(element.style.paddingBottom || "0"));
      const previous = heightsRef.current.get(id);
      if (previous === undefined || Math.abs(height - previous) > 0.5) {
        heightsRef.current.set(id, height);
        changed = true;
      }
    }
    if (changed) setHeightRevision((revision) => revision + 1);
    return changed;
  }, []);

  useLayoutEffect(() => {
    layoutRef.current = layout;
    for (const id of heightsRef.current.keys()) {
      if (!layout.indexById.has(id)) heightsRef.current.delete(id);
    }
    correctScroll();
  }, [layout, correctScroll]);

  useLayoutEffect(() => {
    measureRows();
  }, [items, measureRows]);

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
    <MessageContext.Provider value={context}>
      <div
        ref={listRef}
        data-slot="aui_virtualized-messages"
        data-message-count={ids.length}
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
            register={register}
          />
        ))}
      </div>
    </MessageContext.Provider>
  );
});
MessageWindow.displayName = "MessageWindow";

// Keep the experimental upstream API and thread-scoped height cache in one adapter.
export const VirtualizedMessages = memo((props: WindowProps) => {
  const ids = unstable_useThreadMessageIds();
  const threadId = useAuiState((s) => s.threads.mainThreadId);
  // A primitive string: streaming tokens do not rerender the window unless a row changes kind.
  const kindSignature = useAuiState((s) => messageRowKindSignature(s.thread.messages));
  const running = useAuiState((s) => s.thread.isRunning);
  if (ids.length === 0) return null;
  return (
    <MessageWindow
      key={threadId}
      {...props}
      ids={ids}
      kindSignature={kindSignature}
      running={running}
    />
  );
});
VirtualizedMessages.displayName = "VirtualizedMessages";
