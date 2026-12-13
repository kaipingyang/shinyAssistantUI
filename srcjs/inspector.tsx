"use client";

// Plan 196: the right-hand inspector drawer. Status-line entries (activity bar,
// Performance Orb, later MCP / Context) open it on a tab. Wide widgets push the
// chat aside (the drawer sits next to it, the composer stays usable); narrow
// ones (RStudio Viewer pane) get it on top of the chat, full width when tiny.
import {
  createContext, useCallback, useContext, useEffect, useLayoutEffect, useMemo, useRef, useState,
  type FC, type ReactNode, type RefObject,
} from "react";
import { PanelRightOpen, XIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { CHAT_MIN_WIDTH, PanelResizer, rowShare, usePanelWidth, usePublishedWidth } from "@/panel-resize";

export type InspectorTab = "activity" | "artifacts" | "context" | "files" | "mcp" | "performance" | "project";
export type InspectorMode = "push" | "overlay" | "full";

export const INSPECTOR_WIDTH = 360;
// Plan 200: artifacts (documents, HTML) need more room than a status list.
export const ARTIFACTS_WIDTH = "clamp(360px, 45%, 720px)";
export const DRAWER_MIN_WIDTH = 320;
export { CHAT_MIN_WIDTH };
export const PUSH_MIN_WIDTH = 840;   // chat keeps >= ~480 px next to the drawer
export const FULL_MAX_WIDTH = 520;   // below this the drawer covers the whole widget

export function inspectorModeFor(width: number): InspectorMode {
  if (width >= PUSH_MIN_WIDTH) return "push";
  if (width >= FULL_MAX_WIDTH) return "overlay";
  return "full";
}

export type InspectorApi = {
  open: boolean;
  tab: InspectorTab;
  available: InspectorTab[];
  openTab: (tab: InspectorTab) => void;
  close: () => void;
  /** Plan 202: open on the last tab (Activity the first time) or close. */
  toggle?: () => void;
  /** LOCAL-019: open the Activity tab with one task's log expanded. */
  openActivityTask?: (taskId: string) => void;
  /** LOCAL-019: the task asked for last (`seq` changes on every request). */
  activityFocus?: { taskId: string; seq: number } | null;
};

const InspectorContext = createContext<InspectorApi | null>(null);
export const InspectorProvider = InspectorContext.Provider;
/** Null outside the widget root (plain components, tests). */
export const useInspector = () => useContext(InspectorContext);

export function useInspectorState(available: InspectorTab[]): InspectorApi {
  const [state, setState] = useState<{ open: boolean; tab: InspectorTab }>({ open: false, tab: "activity" });
  const key = available.join(",");
  const availableList = useMemo(() => available, [key]); // eslint-disable-line react-hooks/exhaustive-deps
  const openTab = useCallback((tab: InspectorTab) => setState({ open: true, tab }), []);
  const close = useCallback(() => setState((previous) => ({ ...previous, open: false })), []);
  const toggle = useCallback(() => setState((previous) => ({ ...previous, open: !previous.open })), []);
  const [activityFocus, setActivityFocus] = useState<{ taskId: string; seq: number } | null>(null);
  const openActivityTask = useCallback((taskId: string) => {
    setActivityFocus((previous) => ({ taskId, seq: (previous?.seq ?? 0) + 1 }));
    setState({ open: true, tab: "activity" });
  }, []);
  const tab = availableList.includes(state.tab) ? state.tab : (availableList[0] ?? "activity");
  return {
    open: state.open && availableList.length > 0, tab, available: availableList, openTab, close, toggle,
    openActivityTask, activityFocus,
  };
}

export function useInspectorMode(rootRef: RefObject<HTMLElement | null>): InspectorMode {
  const [mode, setMode] = useState<InspectorMode>("push");
  useLayoutEffect(() => {
    const element = rootRef.current;
    if (!element) return undefined;
    const update = () => setMode(inspectorModeFor(element.getBoundingClientRect().width));
    update();
    if (typeof ResizeObserver === "undefined") {
      window.addEventListener("resize", update);
      return () => window.removeEventListener("resize", update);
    }
    const observer = new ResizeObserver(update);
    observer.observe(element);
    return () => observer.disconnect();
  }, [rootRef]);
  return mode;
}

// ── keep the reader's place when the chat column changes width ───────────────
type ReadingAnchor = { id: string; top: number } | { bottom: true } | null;

function captureReadingAnchor(root: HTMLElement | null): ReadingAnchor {
  const viewport = root?.querySelector<HTMLElement>("[data-slot=aui_thread-viewport]");
  if (!viewport) return null;
  if (viewport.scrollHeight - viewport.scrollTop - viewport.clientHeight < 4) return { bottom: true };
  const header = root?.querySelector<HTMLElement>("[data-slot=aui_current_question]");
  const top = Math.max(viewport.getBoundingClientRect().top, header?.getBoundingClientRect().bottom ?? 0);
  const row = [...viewport.querySelectorAll<HTMLElement>("[data-slot=aui_message-slot]")]
    .find((element) => element.getBoundingClientRect().bottom > top + 4);
  const id = row?.getAttribute("data-message-id");
  return row && id ? { id, top: row.getBoundingClientRect().top } : null;
}

function restoreReadingAnchor(root: HTMLElement | null, anchor: ReadingAnchor) {
  const viewport = root?.querySelector<HTMLElement>("[data-slot=aui_thread-viewport]");
  if (!viewport || !anchor) return;
  if ("bottom" in anchor) {
    viewport.scrollTop = viewport.scrollHeight;
    return;
  }
  const row = [...viewport.querySelectorAll<HTMLElement>("[data-message-id]")]
    .find((element) => element.getAttribute("data-message-id") === anchor.id);
  if (row) viewport.scrollTop += row.getBoundingClientRect().top - anchor.top;
}

/**
 * Pushing the drawer in or out re-wraps every message. Capture the row the
 * reader is looking at before the change and put it back after layout settles
 * (two frames: the virtual list remeasures after the first).
 */
export function useReadingAnchorOnResize(rootRef: RefObject<HTMLElement | null>, layoutKey: string) {
  const anchor = useRef<ReadingAnchor>(null);
  const previousKey = useRef(layoutKey);
  // Captured during render of the new key, before the DOM changes.
  if (previousKey.current !== layoutKey) {
    anchor.current = captureReadingAnchor(rootRef.current);
    previousKey.current = layoutKey;
  }
  useLayoutEffect(() => {
    const saved = anchor.current;
    if (!saved) return undefined;
    anchor.current = null;
    restoreReadingAnchor(rootRef.current, saved);
    let second = 0;
    const first = requestAnimationFrame(() => {
      restoreReadingAnchor(rootRef.current, saved);
      second = requestAnimationFrame(() => restoreReadingAnchor(rootRef.current, saved));
    });
    return () => { cancelAnimationFrame(first); if (second) cancelAnimationFrame(second); };
  }, [layoutKey, rootRef]);
}

const LABELS: Record<InspectorTab, string> = { activity: "Activity", artifacts: "Artifacts", context: "Context", files: "Files", mcp: "MCP", performance: "Performance", project: "Project" };
// Plan 200 / 0.5.8.9003: documents and file previews need more room than a status list.
// 0.5.8.9011: the Project tree shares that width, so moving between it and Files keeps the panel still.
const WIDE_TABS = new Set<InspectorTab>(["artifacts", "files", "project"]);

export const InspectorDrawer: FC<{
  api: InspectorApi;
  mode: InspectorMode;
  render: (tab: InspectorTab) => ReactNode;
}> = ({ api, mode, render }) => {
  const panelRef = useRef<HTMLDivElement>(null);
  // Wide tabs (Artifacts, Files) and status tabs remember their own width.
  const [dragWidth, setDragWidth] = usePanelWidth(WIDE_TABS.has(api.tab) ? "inspector-wide" : "inspector");
  const wide = WIDE_TABS.has(api.tab);
  const baseWidth = wide ? ARTIFACTS_WIDTH : `${INSPECTOR_WIDTH}px`;
  // The sidebar's width formula reads this to keep the chat >= CHAT_MIN_WIDTH.
  usePublishedWidth(panelRef, "--aui-drawer-width",
    api.open && mode === "push" ? (dragWidth !== null ? `${dragWidth}px` : baseWidth) : null);
  // Dragging re-renders the drawer frame only; the tab body is reused while the inputs
  // (the parent's render function and the tab) stay the same.
  const body = useMemo(() => (api.open ? render(api.tab) : null), [render, api.open, api.tab]);
  useEffect(() => {
    if (!api.open) return undefined;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape" && !event.defaultPrevented) api.close();
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [api]);
  if (!api.open) return null;
  // 0.5.8.9009: in push mode the user can drag the drawer's left edge; the width never
  // leaves the chat less than CHAT_MIN_WIDTH and never exceeds 60% of the row.
  const drawerStyle = mode === "full" ? undefined
    : mode === "push" && dragWidth !== null
      ? { width: `max(${DRAWER_MIN_WIDTH}px, min(${dragWidth}px, 60%, calc(100% - ${CHAT_MIN_WIDTH}px - var(--aui-sidebar-width, 0px))))` }
      : { width: baseWidth };
  const drawerRange = () => {
    const rowElement = panelRef.current?.parentElement;
    const row = rowElement?.getBoundingClientRect().width ?? 0;
    const sidebar = rowShare(rowElement?.querySelector(":scope > [data-slot=aui_thread_sidebar]"));
    const max = row > 0 ? Math.min(row * 0.6, row - sidebar - CHAT_MIN_WIDTH) : 720;
    return { min: DRAWER_MIN_WIDTH, max: Math.max(DRAWER_MIN_WIDTH, max) };
  };
  return (
    <aside
      ref={panelRef}
      role="complementary"
      aria-label="Inspector"
      data-slot="aui_inspector"
      data-mode={mode}
      data-tab={api.tab}
      data-width={WIDE_TABS.has(api.tab) ? "wide" : "normal"}
      className={cn(
        "aui-inspector bg-background flex min-h-0 flex-col border-s border-border",
        mode === "push" && "relative shrink-0",
        mode === "overlay" && "absolute inset-y-0 end-0 z-40 shadow-2xl",
        mode === "full" && "absolute inset-0 z-40",
      )}
      data-resized={mode === "push" && dragWidth !== null ? "true" : undefined}
      style={drawerStyle}
    >
      {mode === "push" && (
        <PanelResizer edge="start" label="Resize panel" slot="aui_inspector_resizer"
          current={() => panelRef.current?.getBoundingClientRect().width ?? DRAWER_MIN_WIDTH}
          range={drawerRange} onResize={setDragWidth} value={dragWidth} />
      )}
      <div className="flex items-center gap-1 border-b border-border px-2 py-1.5" role="tablist" aria-label="Inspector tabs">
        {api.available.map((tab) => (
          <button
            key={tab}
            type="button"
            role="tab"
            aria-selected={api.tab === tab}
            data-slot="aui_inspector_tab"
            data-tab={tab}
            onClick={() => api.openTab(tab)}
            className={cn(
              "rounded-md px-2 py-1 text-xs",
              api.tab === tab ? "bg-muted text-foreground font-medium" : "text-muted-foreground hover:bg-muted/60",
            )}
          >
            {LABELS[tab]}
          </button>
        ))}
        <button
          type="button"
          aria-label="Close inspector"
          data-slot="aui_inspector_close"
          onClick={api.close}
          className="text-muted-foreground hover:bg-muted ms-auto rounded-md p-1"
        >
          <XIcon className="size-4" />
        </button>
      </div>
      <div className={cn("min-h-0 flex-1", WIDE_TABS.has(api.tab) ? "overflow-hidden" : "overflow-y-auto p-2")}
        role="tabpanel" data-slot="aui_inspector_body">
        {body}
      </div>
    </aside>
  );
};

/**
 * Plan 202: opens the inspector from the main panel's top-right corner, mirroring
 * the left sidebar's toggle (shown only while the drawer is closed; the drawer has
 * its own close button).
 */
export const InspectorToggleButton: FC<{ api: InspectorApi; className?: string }> = ({ api, className }) => {
  if (api.open || !api.toggle) return null;
  return (
    <button
      type="button"
      onClick={api.toggle}
      aria-label="Open side panel"
      title="Open side panel"
      data-slot="aui_inspector_toggle"
      className={cn(
        "text-muted-foreground hover:bg-accent hover:text-accent-foreground flex size-7 shrink-0 items-center justify-center rounded-md transition-colors",
        className,
      )}
    >
      <PanelRightOpen className="size-4" />
    </button>
  );
};
