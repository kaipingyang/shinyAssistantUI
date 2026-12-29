// 0.5.9.9024: thin divider before a turn the CLI started by itself
// (srcjs/cli-notice.ts). Part of the assistant row, so the message window
// measures it with the row; the selector returns a string (no re-render
// while typing).
import type { FC } from "react";
import { useAuiState } from "@assistant-ui/react";
import { cliNoticeLabelOf } from "../../cli-notice";

export const CliNoticeDivider: FC<{ label: string }> = ({ label }) => (
  <div
    data-slot="aui_cli_notice"
    role="separator"
    aria-label={label}
    className="text-muted-foreground mb-2 flex items-center gap-2 px-2 text-xs select-none"
  >
    <span aria-hidden="true" className="bg-border h-px flex-1" />
    <span data-slot="aui_cli_notice_text" className="max-w-[80%] truncate" title={label}>
      {label}
    </span>
    <span aria-hidden="true" className="bg-border h-px flex-1" />
  </div>
);

export const MessageCliNotice: FC = () => {
  const label = useAuiState((s) => cliNoticeLabelOf(s.message));
  return label ? <CliNoticeDivider label={label} /> : null;
};
