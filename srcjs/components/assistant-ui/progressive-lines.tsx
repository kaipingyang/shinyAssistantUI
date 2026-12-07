// Progressive rendering for large Write/Edit tool bodies (Plan 178 / OPT-004).
//
// Cards stay expanded; only the body is rendered in fixed 200-line chunks. The
// first chunk renders immediately; every other chunk is a placeholder whose height
// is the measured line height x its lines, so the virtualized message list and
// inner scroll regions keep a stable height. A chunk renders when its placeholder
// comes near the viewport (IntersectionObserver) — only what is seen is paid for.
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type ReactNode,
  type RefObject,
} from "react";
import { NEAR_VIEWPORT_MARGIN, nearestScrollRoot } from "@/viewport-roots";

export const PROGRESSIVE_CHUNK_LINES = 200;
const MIN_TOTAL_LINES = 400;
const DEFAULT_LINE_HEIGHT = 18;
const MAX_REMEMBERED = 512;

// key -> rendered chunk indices (LRU). Keeps remounted cards at the same height.
const remembered = new Map<string, number[] | "all">();
const remember = (key: string | undefined, chunks: number[] | "all") => {
  if (!key) return;
  remembered.delete(key);
  remembered.set(key, chunks);
  while (remembered.size > MAX_REMEMBERED) {
    const oldest = remembered.keys().next().value;
    if (oldest === undefined) break;
    remembered.delete(oldest);
  }
};
export function _clearProgressiveMemoryForTests() {
  remembered.clear();
}

export type ProgressiveOptions = {
  /** Stable per card + region (e.g. registry key + view kind). */
  memoryKey: string;
  /** False when the card must render fully (saved inner scroll, live streaming…). */
  enabled: boolean;
};

export function splitLineChunks(text: string, size = PROGRESSIVE_CHUNK_LINES): string[] {
  const lines = text.split("\n");
  const chunks: string[] = [];
  for (let start = 0; start < lines.length; start += size) {
    chunks.push(lines.slice(start, start + size).join("\n"));
  }
  return chunks.length ? chunks : [""];
}

/** Cut Markdown at a blank line outside code fences once a chunk has >= minLines lines. */
export function splitMarkdownChunks(text: string, minLines = PROGRESSIVE_CHUNK_LINES): string[] {
  const lines = text.split("\n");
  const chunks: string[] = [];
  let start = 0;
  let fence: string | null = null;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]!;
    const marker = /^\s{0,3}(`{3,}|~{3,})/.exec(line)?.[1];
    if (marker) {
      if (fence === null) fence = marker[0]!;
      else if (marker[0] === fence) fence = null;
      continue;
    }
    if (fence === null && line.trim() === "" && i - start >= minLines) {
      chunks.push(lines.slice(start, i).join("\n"));
      start = i;
    }
  }
  chunks.push(lines.slice(start).join("\n"));
  return chunks;
}

export const lineCount = (text: string) => text.split("\n").length;

export function progressiveEligible(
  options: ProgressiveOptions | undefined, totalLines: number, isRunning = false,
): boolean {
  return !!options?.enabled && !isRunning && totalLines > MIN_TOTAL_LINES &&
    typeof IntersectionObserver !== "undefined";
}

/**
 * Which chunks are rendered. Chunk 0 renders at mount; every other chunk is a
 * placeholder until it comes within 600px of the viewport (or of its scroll
 * region), so a reader at the bottom of a huge card only pays for what is seen.
 * Decided once at mount and never shrinks: a card that mounted fully (streaming,
 * saved inner scroll) stays fully rendered.
 */
export function useProgressiveChunks(
  totalChunks: number,
  eligible: boolean,
  memoryKey: string | undefined,
) {
  const [rendered, setRendered] = useState<ReadonlySet<number> | null>(() => {
    if (!eligible) return null;
    const saved = memoryKey ? remembered.get(memoryKey) : undefined;
    if (saved === "all") return null;
    return new Set(saved ?? [0]);
  });
  const complete = rendered === null || rendered.size >= totalChunks;
  const add = useCallback((indices: number[] | "all") => {
    setRendered((previous) => {
      if (previous === null) return previous;
      if (indices === "all") {
        remember(memoryKey, "all");
        return null;
      }
      const next = new Set(previous);
      for (const index of indices) next.add(index);
      if (next.size === previous.size) return previous;
      remember(memoryKey, [...next]);
      return next;
    });
  }, [memoryKey]);
  const observerRef = useRef<IntersectionObserver | null>(null);
  const elementsRef = useRef(new Set<Element>());
  useEffect(() => {
    if (complete || typeof IntersectionObserver === "undefined") return;
    // Plan 180: observe against the scroll container so the margin pre-renders.
    const first = elementsRef.current.values().next().value ?? null;
    const observer = new IntersectionObserver((entries) => {
      const hits = entries
        .filter((entry) => entry.isIntersecting)
        .map((entry) => Number((entry.target as HTMLElement).dataset.progressiveIndex))
        .filter((index) => Number.isInteger(index));
      if (hits.length) add(hits);
    }, { root: nearestScrollRoot(first), rootMargin: NEAR_VIEWPORT_MARGIN });
    observerRef.current = observer;
    for (const element of elementsRef.current) observer.observe(element);
    return () => {
      observer.disconnect();
      observerRef.current = null;
    };
  }, [complete, add]);
  // React 19 ref callback with cleanup: placeholders register while mounted.
  const placeholderRef = useCallback((element: HTMLDivElement | null) => {
    if (!element) return;
    elementsRef.current.add(element);
    observerRef.current?.observe(element);
    return () => {
      elementsRef.current.delete(element);
      observerRef.current?.unobserve(element);
    };
  }, []);
  const isRendered = useCallback(
    (index: number) => rendered === null || rendered.has(index),
    [rendered],
  );
  const showAll = useCallback(() => add("all"), [add]);
  return { isRendered, complete, placeholderRef, showAll };
}

/** Average rendered px per source line over the rendered chunks of a container. */
export function useMeasuredLineHeight(
  containerRef: RefObject<HTMLElement | null>,
  active: boolean,
  revision: unknown,
) {
  const [lineHeight, setLineHeight] = useState(DEFAULT_LINE_HEIGHT);
  useLayoutEffect(() => {
    const container = containerRef.current;
    if (!active || !container) return;
    let height = 0;
    let lines = 0;
    for (const chunk of container.querySelectorAll<HTMLElement>("[data-progressive-lines]")) {
      height += chunk.getBoundingClientRect().height;
      lines += Number(chunk.dataset.progressiveLines) || 0;
    }
    if (height <= 0 || lines <= 0) return;
    const next = height / lines;
    setLineHeight((previous) => Math.abs(previous - next) > 0.25 ? next : previous);
  }, [containerRef, active, revision]);
  return lineHeight;
}

export function ProgressivePlaceholder({
  placeholderRef, index, firstLine, lines, totalLines, lineHeight, onShowAll,
}: {
  placeholderRef: (element: HTMLDivElement | null) => void;
  index: number;
  firstLine: number;
  lines: number;
  totalLines: number;
  lineHeight: number;
  onShowAll: () => void;
}): ReactNode {
  return (
    <div
      ref={placeholderRef}
      data-progressive-placeholder="true"
      data-progressive-index={index}
      data-hidden-lines={lines}
      className="aui-progressive-placeholder text-muted-foreground relative text-[11px]"
      style={{ height: `${Math.max(24, lines * lineHeight)}px` }}
    >
      <div className="sticky top-0 flex items-center gap-2 px-2 py-1">
        <span>Lines {firstLine}–{firstLine + lines - 1} render when scrolled into view</span>
        <button
          type="button"
          className="hover:bg-accent hover:text-foreground rounded border px-1.5 py-0.5"
          onClick={onShowAll}
        >
          Show all {totalLines} lines
        </button>
      </div>
    </div>
  );
}
