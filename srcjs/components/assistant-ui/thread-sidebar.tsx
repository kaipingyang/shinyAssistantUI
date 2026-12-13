"use client";

import {
  useCallback,
  useRef,
  useState,
  type ButtonHTMLAttributes,
  type FC,
  type PropsWithChildren,
  type ReactNode,
} from "react";
import { PanelLeftClose, PanelLeftOpen } from "lucide-react";
import { cn } from "@/lib/utils";
import { CHAT_MIN_WIDTH, PanelResizer, rowShare, usePanelWidth, usePublishedWidth } from "@/panel-resize";

export const SIDEBAR_MIN_WIDTH = 200;
export const SIDEBAR_MAX_WIDTH = 420;

function readCollapsed(storageKey?: string): boolean {
  if (!storageKey) return false;
  try {
    return localStorage.getItem(storageKey) === "1";
  } catch {
    return false;
  }
}

/** Collapse state for the thread-list sidebar, optionally persisted (client mode). */
export function useSidebarCollapse(storageKey?: string) {
  const [collapsed, setCollapsed] = useState(() => readCollapsed(storageKey));
  const toggle = useCallback(() => {
    setCollapsed((current) => {
      const next = !current;
      if (storageKey) {
        try {
          localStorage.setItem(storageKey, next ? "1" : "0");
        } catch {
          /* storage disabled — keep in-memory only */
        }
      }
      return next;
    });
  }, [storageKey]);
  return { collapsed, toggle };
}

/**
 * Collapse/expand toggle. Rendered inside the sidebar when expanded, and inside
 * the main panel when collapsed (so a collapsed sidebar leaves no leftover rail).
 */
export const SidebarToggleButton: FC<
  { collapsed: boolean; onToggle: () => void } & Omit<
    ButtonHTMLAttributes<HTMLButtonElement>,
    "onClick" | "type"
  >
> = ({ collapsed, onToggle, className, ...rest }) => (
  <button
    type="button"
    onClick={onToggle}
    aria-label={collapsed ? "Expand sidebar" : "Collapse sidebar"}
    title={collapsed ? "Expand sidebar" : "Collapse sidebar"}
    data-slot="aui_sidebar_toggle"
    className={cn(
      "text-muted-foreground hover:bg-accent hover:text-accent-foreground flex size-7 shrink-0 items-center justify-center rounded-md transition-colors",
      className,
    )}
    {...rest}
  >
    {collapsed ? (
      <PanelLeftOpen className="size-4" />
    ) : (
      <PanelLeftClose className="size-4" />
    )}
  </button>
);

/**
 * Expanded thread-list sidebar. Renders nothing when collapsed — the caller
 * shows an expand button in the main panel instead, so no narrow leftover rail
 * remains. Editing 10 files and popping them all open helps no one; same spirit:
 * fully get out of the way when collapsed.
 */
export const ThreadSidebar: FC<
  PropsWithChildren<{ collapsed: boolean; onToggle: () => void; headerActions?: ReactNode; headerStart?: ReactNode }>
> = ({ collapsed, onToggle, headerActions, headerStart, children }) => {
  const panelRef = useRef<HTMLDivElement>(null);
  const [width, setWidth] = usePanelWidth("sidebar");
  // 0.5.8.9009: the drawer's width formula reads this to keep the chat >= CHAT_MIN_WIDTH.
  usePublishedWidth(panelRef, "--aui-sidebar-width", collapsed ? null : width !== null ? `${width}px` : "14rem");
  if (collapsed) return null;
  const range = () => {
    const row = panelRef.current?.parentElement;
    const rowWidth = row?.getBoundingClientRect().width ?? 0;
    const drawer = rowShare(row?.querySelector(":scope > [data-slot=aui_inspector]"));
    return { min: SIDEBAR_MIN_WIDTH,
      max: rowWidth > 0 ? Math.min(SIDEBAR_MAX_WIDTH, rowWidth - drawer - CHAT_MIN_WIDTH) : SIDEBAR_MAX_WIDTH };
  };
  return (
    <div
      ref={panelRef}
      data-slot="aui_thread_sidebar"
      data-collapsed="false"
      data-resized={width !== null ? "true" : undefined}
      className={cn("aui-thread-list-sidebar relative flex shrink-0 flex-col overflow-hidden border-r p-2", width === null && "w-56")}
      style={width !== null
        ? { width: `max(${SIDEBAR_MIN_WIDTH}px, min(${width}px, calc(100% - ${CHAT_MIN_WIDTH}px - var(--aui-drawer-width, 0px))))` }
        : undefined}
    >
      <PanelResizer edge="end" label="Resize sidebar" slot="aui_sidebar_resizer"
        current={() => panelRef.current?.getBoundingClientRect().width ?? SIDEBAR_MIN_WIDTH}
        range={range} onResize={setWidth} value={width} />
      <div className="mb-1 flex items-center gap-1">
        {/* Plan 202: the addin's Quit button sits at the far left of the header. */}
        {headerStart}
        <div className="ms-auto flex items-center gap-1">
          {headerActions}
          <SidebarToggleButton collapsed={false} onToggle={onToggle} />
        </div>
      </div>
      {children}
    </div>
  );
};
