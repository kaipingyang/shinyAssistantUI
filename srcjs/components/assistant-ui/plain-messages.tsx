"use client";

// Experiment (exp/upstream-message-list): the upstream way to render a thread. Every
// message stays mounted through ThreadPrimitive.Messages; off-screen rows are skipped
// at paint/layout time with `content-visibility: auto` + `contain-intrinsic-size:
// auto 200px`, exactly as the upstream kit's thread.tsx does. No JS windowing, no
// scrollTop writes while the reader is away from the bottom: content that changes size
// above the reader is handled by the browser's native scroll anchoring.
//
// Kept equal to MessageWindow so the comparison isolates the windowing: the same row
// element and per-kind gaps, the same footer states (last turn open; an earlier turn's
// footer on hover, floating in the reserved row gap as on dev 0.5.8.9006),
// bottom follow while `followingRef` is set, and the scroll-spy callback.

import {
  createContext,
  memo,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
  type ComponentType,
  type CSSProperties,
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
  overlayFooterRows,
  withOverlayFooterGaps,
  messageRowGaps,
  messageRowKindSignature,
  parseMessageRowKinds,
  type MessageFooterState,
  type MessageRowKind,
  type MessageSpacing,
} from "./message-spacing";
import { MessageFooterContext, MessageFooterOverlayContext, scrollViewportInstant } from "./virtualized-messages";
import { followTargetScrollTop, isViewportFollowing } from "@/viewport-bottom";
import { upstreamOptimisations } from "@/message-list-mode";

type PlainProps = {
  children: ComponentType;
  viewportRef: RefObject<HTMLDivElement | null>;
  followingRef: RefObject<boolean>;
  onScrollCorrection?: () => void;
  spacing?: MessageSpacing;
  onVisibleMessageChange?: (index: number) => void;
};

type RowInfo = {
  indexById: ReadonlyMap<string, number>;
  gaps: readonly number[];
  footers: readonly MessageFooterState[];
  overlay: readonly boolean[];
  hover: HoverStore;
  kinds: readonly MessageRowKind[];
  Message: ComponentType;
};

// The hovered turn end, outside React state so a hover change re-renders only the two
// rows whose footer opens or closes (not every mounted row).
type HoverStore = {
  get: () => number | null;
  set: (value: number | null) => void;
  subscribe: (listener: () => void) => () => void;
};
const createHoverStore = (): HoverStore => {
  let value: number | null = null;
  const listeners = new Set<() => void>();
  return {
    get: () => value,
    set: (next) => {
      if (next === value) return;
      value = next;
      for (const listener of listeners) listener();
    },
    subscribe: (listener) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
  };
};
const FOOTER_OPEN_DELAY = 120;
const FOOTER_CLOSE_DELAY = 200;

const RowContext = createContext<RowInfo | null>(null);
const noop = () => {};
const noSubscribe = () => noop;

const OPTS = upstreamOptimisations();
// Typical rendered heights of the row kinds (synthetic and real histories: user prompt,
// collapsed tool card, assistant markdown). `auto` keeps the last rendered size.
const KIND_HEIGHT: Record<MessageRowKind, number> = { user: 90, tool: 44, text: 360 };
const rowStyle = (kind: MessageRowKind, gap: number): CSSProperties => ({
  display: "flow-root",
  ...(OPTS.has("nocv") ? null : { contentVisibility: "auto" }),
  containIntrinsicSize: `auto ${OPTS.has("cis") ? KIND_HEIGHT[kind] : 200}px`,
  ...(OPTS.has("contain") ? { contain: "layout style paint" } : null),
  paddingBottom: gap,
});

// OPT lazy: one shared observer per page; rows register a reveal callback.
const LAZY_MARGIN = "1500px 0px";
const LAZY_TAIL = 8;
let lazyObserver: IntersectionObserver | null = null;
const lazyCallbacks = new WeakMap<Element, () => void>();
const observeLazy = (element: Element, reveal: () => void) => {
  if (typeof IntersectionObserver === "undefined") { reveal(); return () => {}; }
  lazyObserver ??= new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      lazyCallbacks.get(entry.target)?.();
      lazyObserver?.unobserve(entry.target);
      lazyCallbacks.delete(entry.target);
    }
  }, { rootMargin: LAZY_MARGIN });
  lazyCallbacks.set(element, reveal);
  lazyObserver.observe(element);
  return () => {
    lazyObserver?.unobserve(element);
    lazyCallbacks.delete(element);
  };
};


// OPT anchor: Chromium's native scroll anchoring did not compensate rows that change
// size above the reader in this layout (measured: content moved against the wheel
// when a lazily revealed or content-visibility row got its real height). One page-wide
// ResizeObserver keeps the reader's place: a row whose top is above the viewport top
// shifts scrollTop by its own height change, unless the thread follows the bottom.
let rowSizeObserver: ResizeObserver | null = null;
const rowHeights = new WeakMap<Element, number>();
const observeRowSize = (element: Element) => {
  if (typeof ResizeObserver === "undefined") return () => {};
  rowSizeObserver ??= new ResizeObserver((entries) => {
    for (const entry of entries) {
      const height = entry.borderBoxSize?.[0]?.blockSize ?? entry.contentRect.height;
      const previous = rowHeights.get(entry.target);
      rowHeights.set(entry.target, height);
      if (previous === undefined || Math.abs(height - previous) <= 0.5) continue;
      const viewport = entry.target.closest<HTMLDivElement>("[data-slot=aui_thread-viewport]");
      if (!viewport || isViewportFollowing(viewport)) continue;
      if (entry.target.getBoundingClientRect().top >= viewport.getBoundingClientRect().top) continue;
      scrollViewportInstant(viewport, viewport.scrollTop + height - previous);
    }
  });
  rowSizeObserver.observe(element);
  return () => {
    rowSizeObserver?.unobserve(element);
    rowHeights.delete(element);
  };
};

// `id` comes from ThreadPrimitive.Messages' render accessor (re-run whenever the id
// list changes), so a row adds no store subscription of its own.
const PlainRow = ({ id }: { id: string }) => {
  const info = useContext(RowContext);
  const index = info?.indexById.get(id) ?? 0;
  const total = info?.indexById.size ?? 0;
  const hovered = useSyncExternalStore(
    info?.hover.subscribe ?? noSubscribe,
    () => info?.hover.get() === index,
  );
  const [revealed, setRevealed] = useState(() => !OPTS.has("lazy") || index >= total - LAZY_TAIL);
  const shellRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (revealed || !shellRef.current) return undefined;
    return observeLazy(shellRef.current, () => setRevealed(true));
  }, [revealed]);
  useEffect(() => {
    if (!OPTS.has("anchor") || !shellRef.current) return undefined;
    return observeRowSize(shellRef.current);
  }, []);
  if (!info) return null;
  const footer: MessageFooterState = hovered ? "open" : info.footers[index] ?? "none";
  const overlayFooter = info.overlay[index] ?? false;
  const kind = info.kinds[index] ?? "text";
  const gap = info.gaps[index] ?? 0;
  const { Message } = info;
  // The shell and the rendered row are the SAME element: replacing the element made
  // Chromium lose its scroll anchor when the replaced shell was the anchor node.
  return (
    <div
      ref={shellRef}
      data-slot={revealed ? "aui_message-slot" : "aui_message-placeholder"}
      data-message-id={id}
      data-message-index={index}
      data-footer={revealed ? footer : undefined}
      aria-hidden={revealed ? undefined : true}
      style={revealed
        ? rowStyle(kind, gap)
        : { display: "flow-root", boxSizing: "border-box", paddingBottom: gap, height: KIND_HEIGHT[kind] + gap }}
    >
      {revealed && (
        <MessageFooterContext.Provider value={footer}>
          <MessageFooterOverlayContext.Provider value={overlayFooter}>
            <Message />
          </MessageFooterOverlayContext.Provider>
        </MessageFooterContext.Provider>
      )}
    </div>
  );
};

export const PlainMessages = memo(({
  children: Message, viewportRef, followingRef, onScrollCorrection = noop,
  onVisibleMessageChange = noop, spacing = COMFORTABLE_MESSAGE_SPACING,
}: PlainProps) => {
  const ids = unstable_useThreadMessageIds();
  const kindSignature = useAuiState((s) => messageRowKindSignature(s.thread.messages));
  const kinds = useMemo(() => parseMessageRowKinds(kindSignature), [kindSignature]);
  const overlay = useMemo(() => overlayFooterRows(kinds), [kinds]);
  const gaps = useMemo(
    () => withOverlayFooterGaps(messageRowGaps(kinds, spacing), overlay),
    [kinds, spacing, overlay],
  );
  const running = useAuiState((s) => s.thread.isRunning);
  const hoverRef = useRef<HoverStore | null>(null);
  hoverRef.current ??= createHoverStore();
  const hover = hoverRef.current;
  const hoverTimerRef = useRef<number | null>(null);
  const pendingHoverRef = useRef<number | null>(null);
  const kindsRef = useRef(kinds);
  kindsRef.current = kinds;
  const scheduleHover = useCallback((end: number | null) => {
    if (pendingHoverRef.current === end && hoverTimerRef.current !== null) return;
    if (hoverTimerRef.current !== null) window.clearTimeout(hoverTimerRef.current);
    hoverTimerRef.current = null;
    pendingHoverRef.current = end;
    if (end === hover.get()) return;
    hoverTimerRef.current = window.setTimeout(() => {
      hoverTimerRef.current = null;
      hover.set(end);
    }, end === null ? FOOTER_CLOSE_DELAY : FOOTER_OPEN_DELAY);
  }, [hover]);
  useEffect(() => {
    if (!running) return;
    if (hoverTimerRef.current !== null) window.clearTimeout(hoverTimerRef.current);
    hoverTimerRef.current = null;
    pendingHoverRef.current = null;
    hover.set(null);
  }, [running, hover]);
  useEffect(() => () => {
    if (hoverTimerRef.current !== null) window.clearTimeout(hoverTimerRef.current);
  }, []);
  const footers = useMemo(() => messageFooterStates(kinds, null), [kinds]);
  const indexById = useMemo(() => new Map(ids.map((id, index) => [id, index])), [ids]);
  const info = useMemo<RowInfo>(
    () => ({ indexById, gaps, footers, overlay, hover, kinds, Message }),
    [indexById, gaps, footers, overlay, hover, kinds, Message],
  );
  const listRef = useRef<HTMLDivElement>(null);
  // The list element exists only with rows; effects re-attach when it appears.
  const hasRows = ids.length > 0;

  // Upstream Viewport auto-follow equivalent: re-pin the bottom on content resize,
  // only while the thread's follow intent is set (wheel-up clears it).
  useEffect(() => {
    const viewport = viewportRef.current;
    const list = listRef.current;
    if (!viewport || !list || typeof ResizeObserver === "undefined") return;
    const observer = new ResizeObserver(() => {
      if (!followingRef.current || viewport.clientWidth === 0) return;
      const target = followTargetScrollTop(viewport);
      if (Math.abs(viewport.scrollTop - target) > 0.5) {
        scrollViewportInstant(viewport, target);
        onScrollCorrection();
      }
    });
    observer.observe(list);
    return () => observer.disconnect();
  }, [viewportRef, followingRef, onScrollCorrection, hasRows]);

  // Scroll-spy: first row whose bottom is below the viewport top + 40 (binary search
  // over the mounted rows, which are in document order).
  useEffect(() => {
    const viewport = viewportRef.current;
    const list = listRef.current;
    if (!viewport || !list) return;
    let frame: number | null = null;
    const report = () => {
      frame = null;
      const rows = list.children;
      const line = viewport.getBoundingClientRect().top + 40;
      let low = 0;
      let high = rows.length;
      while (low < high) {
        const middle = (low + high) >>> 1;
        if (rows[middle]!.getBoundingClientRect().bottom <= line) low = middle + 1;
        else high = middle;
      }
      const row = rows[Math.min(low, rows.length - 1)] as HTMLElement | undefined;
      const index = Number(row?.dataset.messageIndex ?? -1);
      onVisibleMessageChange(Number.isFinite(index) ? index : -1);
    };
    const onScroll = () => {
      if (frame === null) frame = window.requestAnimationFrame(report);
    };
    viewport.addEventListener("scroll", onScroll, { passive: true });
    return () => {
      viewport.removeEventListener("scroll", onScroll);
      if (frame !== null) window.cancelAnimationFrame(frame);
    };
  }, [viewportRef, onVisibleMessageChange, hasRows]);

  const renderRow = useCallback(
    ({ message }: { message: { id: string } }) => <PlainRow id={message.id} />, [],
  );
  if (ids.length === 0) return null;
  return (
    <RowContext.Provider value={info}>
      <div
        ref={listRef}
        data-slot="aui_plain-messages"
        data-message-count={ids.length}
        style={{ display: "flow-root" }}
        onPointerOver={(event) => {
          if (running || !(event.target instanceof Element)) return;
          const row = event.target.closest<HTMLElement>("[data-message-index]");
          const index = row ? Number(row.dataset.messageIndex) : NaN;
          scheduleHover(Number.isFinite(index) ? hoverableTurnEnd(kindsRef.current, index) : null);
        }}
        onPointerLeave={() => scheduleHover(null)}
      >
        <ThreadPrimitive.Messages>{renderRow}</ThreadPrimitive.Messages>
      </div>
    </RowContext.Provider>
  );
});
PlainMessages.displayName = "PlainMessages";
