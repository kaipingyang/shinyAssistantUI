"use client";

import { useShinyConfig } from "../../shiny-config-context";
import { addinVersionText } from "../../addin-version-addon";
import { useEffect, useLayoutEffect, useRef, useState, type FC, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { PowerIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { addinQuitWarning, type AddinQuitView } from "../../addin-quit-addon";

export type QuitAddinButtonProps = {
  view: AddinQuitView | undefined;
  activeReplies: number;
  backgroundTasks: number;
  className?: string;
  /** Plan 210: a text button (the package-changed banner) instead of the icon. */
  label?: string;
};

/**
 * Plan 192: "Quit addin" next to the fullscreen button (Background Job only).
 * Closing the Viewer keeps the job running; this stops it after a confirmation
 * that names what is still running.
 */
const POPOVER_WIDTH = 256;

// The button sits in the sidebar header, whose box clips overflow. The popover is
// rendered into the widget root with fixed coordinates under the button, kept
// inside the window (Plan 194 fix: it was cut off by the sidebar).
const FloatingPanel: FC<{ anchor: HTMLElement | null; panelRef: React.RefObject<HTMLDivElement | null>; children: ReactNode; slot: string; role: string; label?: string; className: string }> = ({ anchor, panelRef, children, slot, role, label, className }) => {
  const [pos, setPos] = useState<{ top: number; left: number } | null>(null);
  useLayoutEffect(() => {
    if (!anchor) return undefined;
    const place = () => {
      const r = anchor.getBoundingClientRect();
      const width = Math.min(POPOVER_WIDTH, window.innerWidth - 16);
      setPos({ top: r.bottom + 4, left: Math.max(8, Math.min(r.left, window.innerWidth - width - 8)) });
    };
    place();
    window.addEventListener("resize", place);
    window.addEventListener("scroll", place, true);
    return () => { window.removeEventListener("resize", place); window.removeEventListener("scroll", place, true); };
  }, [anchor]);
  if (!anchor || !pos) return null;
  const host = (anchor.closest(".aui-root") as HTMLElement | null) ?? document.body;
  return createPortal(
    <div ref={panelRef} role={role} aria-label={label} data-slot={slot}
      className={className}
      style={{ position: "fixed", top: pos.top, left: pos.left, width: Math.min(POPOVER_WIDTH, window.innerWidth - 16) }}>
      {children}
    </div>,
    host,
  );
};

export const QuitAddinButton: FC<QuitAddinButtonProps> = ({ view, activeReplies, backgroundTasks, className, label }) => {
  const [confirming, setConfirming] = useState(false);
  const version = useShinyConfig().addinVersion;
  const rootRef = useRef<HTMLDivElement>(null);
  const buttonRef = useRef<HTMLButtonElement>(null);
  const panelRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!confirming) return undefined;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") setConfirming(false);
    };
    const onPointer = (event: PointerEvent) => {
      const target = event.target as Node;
      if (rootRef.current?.contains(target) || panelRef.current?.contains(target)) return;
      setConfirming(false);
    };
    document.addEventListener("keydown", onKey);
    document.addEventListener("pointerdown", onPointer);
    return () => {
      document.removeEventListener("keydown", onKey);
      document.removeEventListener("pointerdown", onPointer);
    };
  }, [confirming]);
  if (!view) return null;
  const pending = view.phase === "pending";
  return (
    <div ref={rootRef} className="relative" data-slot="aui_addin_quit_root">
      <button
        ref={buttonRef}
        type="button"
        onClick={() => setConfirming((value) => !value)}
        disabled={pending}
        aria-label="Quit addin"
        aria-expanded={confirming}
        aria-haspopup="dialog"
        title="Quit addin: stop the background job"
        data-slot={label ? "aui_package_changed_quit" : "aui_addin_quit"}
        className={cn(
          label
            ? "flex h-6 shrink-0 items-center gap-1 rounded px-2 text-xs transition-colors disabled:opacity-50"
            : "text-muted-foreground hover:bg-accent hover:text-destructive flex size-7 shrink-0 items-center justify-center rounded-md transition-colors disabled:opacity-50",
          className,
        )}
      >
        <PowerIcon className={label ? "size-3.5" : "size-4"} />
        {label}
      </button>
      {confirming && (
        <FloatingPanel anchor={buttonRef.current} panelRef={panelRef} role="dialog" label="Quit addin"
          slot="aui_addin_quit_confirm"
          className="bg-popover text-popover-foreground z-[100001] rounded-lg border p-3 text-xs shadow-lg">
          <p className="text-foreground font-medium">Quit the addin?</p>
          <p className="text-muted-foreground mt-1 leading-4" data-slot="aui_addin_quit_warning">
            {addinQuitWarning(activeReplies, backgroundTasks)}
          </p>
          {version && (
            <p className="text-muted-foreground mt-2 text-[11px] leading-4" data-slot="aui_addin_quit_version">
              {addinVersionText(version)}
            </p>
          )}
          <div className="mt-3 flex justify-end gap-2">
            <button
              type="button"
              className="hover:bg-accent rounded px-2 py-1"
              data-slot="aui_addin_quit_cancel"
              onClick={() => setConfirming(false)}
            >
              Cancel
            </button>
            <button
              type="button"
              className="bg-destructive hover:bg-destructive/90 rounded px-2 py-1 text-white"
              data-slot="aui_addin_quit_confirm_button"
              onClick={() => {
                setConfirming(false);
                view.quit();
              }}
            >
              Quit
            </button>
          </div>
        </FloatingPanel>
      )}
      {view.phase === "failed" && view.error && !confirming && (
        <FloatingPanel anchor={buttonRef.current} panelRef={panelRef} role="alert" slot="aui_addin_quit_error"
          className="bg-popover text-destructive z-[100001] rounded-lg border p-2 text-xs shadow-lg">
          {view.error}
        </FloatingPanel>
      )}
    </div>
  );
};

/** Covers the page once the addin has stopped (instead of Shiny's grey screen). */
export const AddinStoppedScreen: FC<{ view: AddinQuitView | undefined }> = ({ view }) => {
  if (!view || (view.phase !== "stopped" && view.phase !== "pending")) return null;
  const stopped = view.phase === "stopped";
  return (
    <div
      role="status"
      data-slot="aui_addin_stopped"
      data-phase={view.phase}
      className="bg-background/95 absolute inset-0 z-50 flex flex-col items-center justify-center gap-2 p-6 text-center"
    >
      <PowerIcon className="text-muted-foreground size-6" aria-hidden />
      <p className="text-foreground text-sm font-medium">
        {stopped ? "The addin has stopped." : "Stopping the addin…"}
      </p>
      {stopped && (
        <p className="text-muted-foreground text-xs">
          The background job has ended. Reopen it from the RStudio Addins menu.
        </p>
      )}
    </div>
  );
};
