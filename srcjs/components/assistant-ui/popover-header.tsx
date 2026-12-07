// LOCAL-013 (0.5.7.9055): the fixed header shared by the quick popovers (Background
// activity, MCP servers, Context usage, Performance): title on the left, "Open in
// panel →" on the right as a pill chip in the Read tile colours. Only the body below
// it scrolls.
import type { FC, ReactNode } from "react";

export const PopoverHeader: FC<{
  title: ReactNode;
  /** data-slot of the chip (gates look for the per-popover name). */
  chipSlot: string;
  onOpenPanel?: () => void;
  className?: string;
}> = ({ title, chipSlot, onOpenPanel, className }) => (
  <div data-slot="aui_popover_header"
    className={`aui-popover-header flex shrink-0 items-center gap-2 border-b border-border px-3 py-1.5 ${className ?? ""}`}>
    <span className="min-w-0 flex-1 truncate text-xs font-medium text-foreground">{title}</span>
    {onOpenPanel && (
      <button type="button" data-slot={chipSlot} onClick={onOpenPanel}
        className="aui-open-panel-chip shrink-0 rounded-full px-2 py-0.5 text-xs font-medium">
        Open in panel →
      </button>
    )}
  </div>
);
