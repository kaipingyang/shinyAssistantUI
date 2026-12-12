"use client";

// Experiment (exp/upstream-message-list): the upstream way to render a thread. Every
// message stays mounted through ThreadPrimitive.Messages; off-screen rows are skipped
// at paint/layout time with `content-visibility: auto` + `contain-intrinsic-size:
// auto 200px`, exactly as the upstream kit's thread.tsx does. No JS windowing, no
// scrollTop writes while the reader is away from the bottom: content that changes size
// above the reader is handled by the browser's native scroll anchoring.
//
// Kept equal to MessageWindow so the comparison isolates the windowing: the same row
// element and per-kind gaps, the same footer states (last turn open; no hover footers),
// bottom follow while `followingRef` is set, and the scroll-spy callback.

import {
  createContext,
  memo,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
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
  messageFooterStates,
  messageRowGaps,
  messageRowKindSignature,
  parseMessageRowKinds,
  type MessageFooterState,
  type MessageSpacing,
} from "./message-spacing";
import { MessageFooterContext, scrollViewportInstant } from "./virtualized-messages";
import { followTargetScrollTop } from "@/viewport-bottom";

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
  Message: ComponentType;
};

const RowContext = createContext<RowInfo | null>(null);
const noop = () => {};

const ROW_STYLE_BASE = {
  display: "flow-root",
  contentVisibility: "auto",
  containIntrinsicSize: "auto 200px",
} as const;

const PlainRow = () => {
  const info = useContext(RowContext);
  const id = useAuiState((s) => s.message.id);
  if (!info) return null;
  const index = info.indexById.get(id) ?? 0;
  const footer = info.footers[index] ?? "none";
  const { Message } = info;
  return (
    <div
      data-slot="aui_message-slot"
      data-message-id={id}
      data-message-index={index}
      data-footer={footer}
      style={{ ...ROW_STYLE_BASE, paddingBottom: info.gaps[index] ?? 0 }}
    >
      <MessageFooterContext.Provider value={footer}>
        <Message />
      </MessageFooterContext.Provider>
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
  const gaps = useMemo(() => messageRowGaps(kinds, spacing), [kinds, spacing]);
  const footers = useMemo(() => messageFooterStates(kinds, null), [kinds]);
  const indexById = useMemo(() => new Map(ids.map((id, index) => [id, index])), [ids]);
  const info = useMemo<RowInfo>(
    () => ({ indexById, gaps, footers, Message }),
    [indexById, gaps, footers, Message],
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

  const renderRow = useCallback(() => <PlainRow />, []);
  if (ids.length === 0) return null;
  return (
    <RowContext.Provider value={info}>
      <div
        ref={listRef}
        data-slot="aui_plain-messages"
        data-message-count={ids.length}
        style={{ display: "flow-root" }}
      >
        <ThreadPrimitive.Messages>{renderRow}</ThreadPrimitive.Messages>
      </div>
    </RowContext.Provider>
  );
});
PlainMessages.displayName = "PlainMessages";
