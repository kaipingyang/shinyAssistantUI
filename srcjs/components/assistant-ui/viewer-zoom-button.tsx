"use client";

import type { FC } from "react";
import { Maximize2, Minimize2 } from "lucide-react";
import { cn } from "@/lib/utils";
import { viewerZoomText, type ViewerZoomView } from "../../viewer-zoom-addon";

/**
 * OPT-024: RStudio Viewer "Fullscreen / Exit fullscreen". Renders nothing unless the
 * addin declared the viewerZoom addon (RStudio Viewer pane only). Sits next to the
 * sidebar collapse button, away from the composer. `data-zoom-source` says whether the
 * state was read from the IDE layout ("layout") or kept by the page ("local").
 */
export const ViewerZoomButton: FC<{ view: ViewerZoomView | undefined; className?: string }> = ({
  view,
  className,
}) => {
  if (!view) return null;
  const { label, tooltip } = viewerZoomText(view.zoomed);
  const title = view.error ? `${tooltip}. Last attempt failed: ${view.error}` : tooltip;
  const Icon = view.zoomed ? Minimize2 : Maximize2;
  return (
    <button
      type="button"
      onClick={view.toggle}
      disabled={view.pending}
      aria-label={label}
      title={title}
      data-slot="aui_viewer_zoom"
      data-zoomed={view.zoomed ? "true" : "false"}
      data-zoom-source={view.source}
      className={cn(
        "text-muted-foreground hover:bg-accent hover:text-accent-foreground flex size-7 shrink-0 items-center justify-center rounded-md transition-colors disabled:opacity-50",
        className,
      )}
    >
      <Icon className="size-4" />
    </button>
  );
};
