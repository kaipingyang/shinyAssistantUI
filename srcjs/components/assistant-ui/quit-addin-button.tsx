"use client";

import { useEffect, useRef, useState, type FC } from "react";
import { PowerIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { addinQuitWarning, type AddinQuitView } from "../../addin-quit-addon";

export type QuitAddinButtonProps = {
  view: AddinQuitView | undefined;
  activeReplies: number;
  backgroundTasks: number;
  className?: string;
};

/**
 * Plan 192: "Quit addin" next to the fullscreen button (Background Job only).
 * Closing the Viewer keeps the job running; this stops it after a confirmation
 * that names what is still running.
 */
export const QuitAddinButton: FC<QuitAddinButtonProps> = ({ view, activeReplies, backgroundTasks, className }) => {
  const [confirming, setConfirming] = useState(false);
  const rootRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!confirming) return undefined;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") setConfirming(false);
    };
    const onPointer = (event: PointerEvent) => {
      if (rootRef.current && !rootRef.current.contains(event.target as Node)) setConfirming(false);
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
        type="button"
        onClick={() => setConfirming((value) => !value)}
        disabled={pending}
        aria-label="Quit addin"
        aria-expanded={confirming}
        aria-haspopup="dialog"
        title="Quit addin: stop the background job"
        data-slot="aui_addin_quit"
        className={cn(
          "text-muted-foreground hover:bg-accent hover:text-destructive flex size-7 shrink-0 items-center justify-center rounded-md transition-colors disabled:opacity-50",
          className,
        )}
      >
        <PowerIcon className="size-4" />
      </button>
      {confirming && (
        <div
          role="dialog"
          aria-label="Quit addin"
          data-slot="aui_addin_quit_confirm"
          className="bg-popover text-popover-foreground absolute start-0 top-full z-40 mt-1 w-64 rounded-lg border p-3 text-xs shadow-lg"
        >
          <p className="text-foreground font-medium">Quit the addin?</p>
          <p className="text-muted-foreground mt-1 leading-4" data-slot="aui_addin_quit_warning">
            {addinQuitWarning(activeReplies, backgroundTasks)}
          </p>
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
        </div>
      )}
      {view.phase === "failed" && view.error && !confirming && (
        <div
          role="alert"
          data-slot="aui_addin_quit_error"
          className="bg-popover text-destructive absolute start-0 top-full z-40 mt-1 w-64 rounded-lg border p-2 text-xs shadow-lg"
        >
          {view.error}
        </div>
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
