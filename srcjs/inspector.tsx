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
import {
  CHAT_MIN_WIDTH, PanelResizer, clearPanelWidth, rowShare, usePublishedWidth, type SetPanelWidth,
} from "@/panel-resize";

export type InspectorTab = "activity" | "artifacts" | "context" | "files" | "mcp" | "performance" | "project";
export type InspectorMode = "push" | "overlay" | "full";

export const INSPECTOR_WIDTH = 360;
// Plan 200: artifacts (documents, HTML) need more room than a status list.
export const ARTIFACTS_WIDTH = "clamp(360px, 45%, 720px)";
export const DRAWER_MIN_WIDTH = 320;
export { CHAT_MIN_WIDTH };
export const PUSH_MIN_WIDTH = 840;   // chat keeps >= ~480 px next to the drawer
export const FULL_MAX_WIDTH = 520;   // below this the drawer covers the whole widget

// 0.5.8.9035: a file preview (Preview / eye button) opens the Files tab at a width
// worked out from the addin root: half of it, at least 520 px, at most 60% of it and
// 960 px, and the chat column (root minus the expanded sidebar minus the drawer) keeps
// at least 480 px. When 520 px does not fit, the drawer keeps its usual width.
export const FILES_MIN_WIDTH = 520;
export const FILES_MAX_WIDTH = 960;
export const FILES_CHAT_MIN_WIDTH = 480;

export function filesPreviewWidth(root: number, sidebar = 0): number | null {
  if (!Number.isFinite(root) || root <= 0) return null;
  const side = Number.isFinite(sidebar) && sidebar > 0 ? sidebar : 0;
  const max = Math.min(root * 0.6, FILES_MAX_WIDTH, root - side - FILES_CHAT_MIN_WIDTH);
  const width = Math.floor(Math.min(Math.max(root * 0.5, FILES_MIN_WIDTH), max));
  return width >= FILES_MIN_WIDTH ? width : null;
}

// 0.5.8.9051: every tab has its own default width; a drag lasts for this tab and this
// opening only (switching tabs, closing the drawer or a double click go back to the
// default) and is never stored. Status tabs (Activity, Context, MCP, Performance) use
// INSPECTOR_WIDTH; the Project tree PROJECT_WIDTH (a 30-character name at levels 1-3
// still shows in full, measured in Chromium); Files the 9035 width; Artifacts its CSS clamp. In push mode
// a px default gives way so the chat column keeps DRAWER_CHAT_MIN_WIDTH and the drawer
// stays within 60% of the row, never below the drag minimum (DRAWER_MIN_WIDTH).
export const PROJECT_WIDTH = 320;
export const DRAWER_CHAT_MIN_WIDTH = FILES_CHAT_MIN_WIDTH;
const DRAWER_MAX_SHARE = 0.6;
// 0.5.8.9009–9050 kept dragged drawer widths here; they are ignored and removed.
const LEGACY_DRAWER_KEYS = ["inspector", "inspector-wide"];

function tabBaseWidth(tab: InspectorTab): number | null {
  if (tab === "artifacts" || tab === "files") return null;
  return tab === "project" ? PROJECT_WIDTH : INSPECTOR_WIDTH;
}

/** The tab's default width in px for a measured row, or null (Artifacts, or Files when 520 px does not fit). */
export function drawerDefaultWidth(tab: InspectorTab, root: number, sidebar = 0): number | null {
  if (!Number.isFinite(root) || root <= 0) return null;
  if (tab === "files") return filesPreviewWidth(root, sidebar);
  const base = tabBaseWidth(tab);
  if (base === null) return null;
  const side = Number.isFinite(sidebar) && sidebar > 0 ? sidebar : 0;
  const fit = Math.min(base, root * DRAWER_MAX_SHARE, root - side - DRAWER_CHAT_MIN_WIDTH);
  return Math.floor(Math.max(DRAWER_MIN_WIDTH, fit));
}

type DrawerRow = { root: number; sidebar: number };

/**
 * The root's width and the expanded sidebar's share of it, or null. Measured with a
 * ResizeObserver on the root and the sidebar (re-found when the sidebar mounts or
 * unmounts), never during render; only active in push mode.
 */
export function useDrawerRow(rootRef: RefObject<HTMLElement | null> | undefined, active: boolean): DrawerRow | null {
  const [row, setRow] = useState<DrawerRow | null>(null);
  // A passive effect: the drawer sits inside the root, and a parent's ref is attached
  // only after its children's layout effects ran. The width is measured long before
  // the drawer opens (it is measured while closed), so the first open frame has it.
  useEffect(() => {
    const root = rootRef?.current;
    if (!active || !root) { setRow(null); return undefined; }
    let sidebar: Element | null = null;
    const findSidebar = () => root.querySelector(":scope > [data-slot=aui_thread_sidebar]");
    const update = () => {
      const next = { root: root.getBoundingClientRect().width, sidebar: rowShare(sidebar) };
      setRow((previous) => (previous && previous.root === next.root && previous.sidebar === next.sidebar ? previous : next));
    };
    sidebar = findSidebar();
    update();
    if (typeof ResizeObserver === "undefined") {
      window.addEventListener("resize", update);
      return () => window.removeEventListener("resize", update);
    }
    const observer = new ResizeObserver(update);
    observer.observe(root);
    if (sidebar) observer.observe(sidebar);
    // The sidebar is removed while collapsed and added back when expanded.
    const children = typeof MutationObserver === "undefined" ? null : new MutationObserver(() => {
      const next = findSidebar();
      if (next === sidebar) return;
      if (sidebar) observer.unobserve(sidebar);
      sidebar = next;
      if (sidebar) observer.observe(sidebar);
      update();
    });
    children?.observe(root, { childList: true });
    return () => { observer.disconnect(); children?.disconnect(); };
  }, [rootRef, active]);
  return row;
}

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
  /** 0.5.8.9035: open the Files tab for a file preview (resets its width). */
  openFilesPreview?: () => void;
  /** Changes on every openFilesPreview call. */
  filesSeq?: number;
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
  const [filesSeq, setFilesSeq] = useState(0);
  const openFilesPreview = useCallback(() => {
    setFilesSeq((previous) => previous + 1);
    setState({ open: true, tab: "files" });
  }, []);
  const tab = availableList.includes(state.tab) ? state.tab : (availableList[0] ?? "activity");
  return {
    open: state.open && availableList.length > 0, tab, available: availableList, openTab, close, toggle,
    openActivityTask, activityFocus, openFilesPreview, filesSeq,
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
// 0.5.8.9051: the Project tree has its own narrower default; it still fills the body.
const WIDE_TABS = new Set<InspectorTab>(["artifacts", "files"]);
const FULL_BODY_TABS = new Set<InspectorTab>(["artifacts", "files", "project"]);

export const InspectorDrawer: FC<{
  api: InspectorApi;
  mode: InspectorMode;
  render: (tab: InspectorTab) => ReactNode;
  /** The addin root (the drawer's row); measured for the tab default widths. */
  rootRef?: RefObject<HTMLElement | null>;
}> = ({ api, mode, render, rootRef }) => {
  const panelRef = useRef<HTMLDivElement>(null);
  const wide = WIDE_TABS.has(api.tab);
  // Measured while closed too, so the first frame of an opening drawer has the width.
  const row = useDrawerRow(rootRef, mode === "push");
  const fitted = row ? drawerDefaultWidth(api.tab, row.root, row.sidebar) : null;
  const plain = tabBaseWidth(api.tab);
  const baseWidth = fitted !== null ? `${fitted}px` : plain !== null ? `${plain}px` : ARTIFACTS_WIDTH;
  const computed = api.tab === "files" && fitted !== null;
  // 0.5.8.9035 / 9051: a drag lasts for this tab and this opening (and, on Files, until
  // the next preview); a double click goes back to the default. Nothing is stored.
  const session = `${api.open ? 1 : 0}:${api.tab}:${api.filesSeq ?? 0}`;
  const [drag, setDragState] = useState<{ session: string; width: number | null }>({ session, width: null });
  let dragWidth = drag.session === session ? drag.width : null;
  if (drag.session !== session) {
    dragWidth = null;
    setDragState({ session, width: null });
  }
  const setDragWidth = useCallback<SetPanelWidth>((width) => {
    setDragState({ session, width });
  }, [session]);
  useEffect(() => { for (const key of LEGACY_DRAWER_KEYS) clearPanelWidth(key); }, []);
  // The sidebar's width formula reads this to keep the chat >= CHAT_MIN_WIDTH.
  usePublishedWidth(panelRef, "--aui-drawer-width",
    api.open && mode === "push" ? (dragWidth !== null ? `${dragWidth}px` : baseWidth) : null);
  // Dragging re-renders the drawer frame only; the tab body is reused while the inputs
  // (the parent's render function and the tab) stay the same.
  const body = useMemo(() => (api.open ? render(api.tab) : null), [render, api.open, api.tab]);
  useEffect(() => {
    if (!api.open) return undefined;
    const onKey = (event: KeyboardEvent) => {
      // 0.5.8.9055: Esc in an open file menu closes only the menu.
      if (event.key === "Escape" && !event.defaultPrevented && !document.querySelector("[data-slot=aui_file_menu]")) api.close();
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
      data-width={wide ? "wide" : "normal"}
      data-default-width={mode === "push" && fitted !== null ? fitted : undefined}
      className={cn(
        "aui-inspector bg-background flex min-h-0 flex-col border-s border-border",
        mode === "push" && "relative shrink-0",
        mode === "overlay" && "absolute inset-y-0 end-0 z-40 shadow-2xl",
        mode === "full" && "absolute inset-0 z-40",
      )}
      data-resized={mode === "push" && dragWidth !== null ? "true" : undefined}
      data-files-width={computed ? (dragWidth !== null ? "dragged" : "computed") : undefined}
      style={drawerStyle}
    >
      {mode === "push" && (
        <PanelResizer edge="start" label="Resize panel" slot="aui_inspector_resizer"
          current={() => panelRef.current?.getBoundingClientRect().width ?? DRAWER_MIN_WIDTH}
          range={drawerRange} onResize={setDragWidth} value={dragWidth} />
      )}
      {/* 0.5.8.9051: the tabs wrap; at the 320 px default the labels are wider than the
          drawer and pushed the close button out of view (verify_memory_guard_browser). */}
      <div className="flex flex-wrap items-center gap-1 border-b border-border px-2 py-1.5" role="tablist" aria-label="Inspector tabs">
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
          className="text-muted-foreground hover:bg-muted ms-auto shrink-0 rounded-md p-1"
        >
          <XIcon className="size-4" />
        </button>
      </div>
      <div className={cn("min-h-0 flex-1", FULL_BODY_TABS.has(api.tab) ? "overflow-hidden" : "overflow-y-auto p-2")}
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
