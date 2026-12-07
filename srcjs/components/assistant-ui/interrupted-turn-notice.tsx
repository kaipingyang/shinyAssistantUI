import type { FC } from "react";
import { formatInterruptedAt, type InterruptedTurn } from "../../interrupted-turn";
import { useShinyConfig } from "../../shiny-config-context";

const BUTTON = "rounded border px-2 py-0.5 text-xs hover:bg-accent";
const QUIET = "rounded px-2 py-0.5 text-xs text-muted-foreground hover:bg-accent";

export type InterruptedTurnNoticeProps = {
  turn?: InterruptedTurn | null;
  onResume?: () => void;
  onDismiss?: () => void;
};

// Plan 191: the restored conversation stopped in the middle of a turn (the
// Claude Code process ended). Nothing runs until the user agrees: the button,
// or typing "continue", sends the resume note with the next message.
export const InterruptedTurnNotice: FC<InterruptedTurnNoticeProps> = ({ turn, onResume, onDismiss }) => {
  if (!turn || !onResume) return null;
  const at = formatInterruptedAt(turn.endedAt);
  const step = turn.toolName ? ` (last step: ${turn.toolName})` : "";
  return (
    <div
      role="status"
      data-slot="aui_interrupted_turn"
      data-message-id={turn.messageId}
      className="aui-interrupted-turn flex flex-wrap items-center gap-2 rounded-lg border border-amber-300 bg-amber-50 px-3 py-2 text-sm text-amber-900 dark:border-amber-700 dark:bg-amber-950/40 dark:text-amber-100"
    >
      <span className="aui-notice-text" data-slot="aui_interrupted_turn_text">
        <span className="font-medium">
          The previous reply stopped{at ? ` at ${at}` : ""} before it finished{step}.
        </span>
        <span className="ms-2 opacity-80">Continue it? Nothing runs until you choose.</span>
      </span>
      <button type="button" className={BUTTON} data-slot="aui_interrupted_turn_resume" onClick={onResume}>
        Continue from where it stopped
      </button>
      {onDismiss && (
        <button type="button" className={QUIET} data-slot="aui_interrupted_turn_dismiss" onClick={onDismiss}>
          Dismiss
        </button>
      )}
    </div>
  );
};

export const ShinyInterruptedTurnNotice: FC = () => {
  const { interruptedTurn, resumeInterruptedTurn, dismissInterruptedTurn } = useShinyConfig();
  return (
    <InterruptedTurnNotice
      turn={interruptedTurn}
      onResume={resumeInterruptedTurn}
      onDismiss={dismissInterruptedTurn}
    />
  );
};
