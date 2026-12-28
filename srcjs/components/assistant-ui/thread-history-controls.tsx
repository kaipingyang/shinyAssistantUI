import type { FC } from "react";
import { useShinyConfig } from "@/shiny-config-context";

export const ShinyHistoryControls: FC<{ onLoadOlder: () => void }> = ({ onLoadOlder }) => {
  const {
    readingHistory, historyIndexing, historyHasMore, loadingOlder, historyStalled, retryHistory,
    historyReadFailed,
    historyOlderStalled, historyOlderError, retryOlderHistory,
  } = useShinyConfig();
  if (historyStalled && !readingHistory) {
    // Plan 193: R did not answer within the normal wait (busy with a large
    // transcript or another reply). The late history is still shown when it
    // arrives; Retry asks again.
    return (
      <div
        data-slot="aui_history_stalled"
        data-error={historyReadFailed ? "read-failed" : undefined}
        role="status"
        aria-live="polite"
        className="text-muted-foreground flex flex-wrap items-center justify-center gap-2 py-3 text-sm"
      >
        {!historyReadFailed && (
          <span className="inline-block size-3 animate-spin rounded-full border-2 border-primary border-t-transparent" />
        )}
        <span>{historyReadFailed
          ? "Could not read this conversation's history."
          : "History is taking longer than expected…"}</span>
        {retryHistory && (
          <button type="button" data-slot="aui_history_retry" onClick={retryHistory}
            className="hover:bg-accent rounded-full border px-3 py-0.5 text-xs">
            Retry
          </button>
        )}
      </div>
    );
  }
  if (readingHistory && historyIndexing) {
    // OPT-012: a large first index build is progress, not an error; the
    // history arrives automatically when the server finishes.
    return (
      <div
        data-slot="aui_history_indexing"
        role="status"
        aria-live="polite"
        className="text-muted-foreground flex items-center justify-center gap-2 py-3 text-sm"
      >
        <span className="inline-block size-3 animate-spin rounded-full border-2 border-primary border-t-transparent" />
        <span>Indexing large conversation history…</span>
      </div>
    );
  }
  if (readingHistory) {
    return (
      <div
        data-slot="aui_history_reading"
        className="text-muted-foreground flex items-center justify-center gap-2 py-3 text-sm"
      >
        <span className="inline-block size-3 animate-spin rounded-full border-2 border-primary border-t-transparent" />
        <span>Loading history…</span>
      </div>
    );
  }
  // 0.5.8.9036: an older page never leaves "Loading…" up: after its wait it
  // says so (a late page is still shown), and an error from R says why.
  if (!readingHistory && (historyOlderStalled || historyOlderError)) {
    const text = historyOlderError === "stale"
      ? "The conversation changed since it was opened."
      : historyOlderError === "index-failed"
        ? "Could not read older messages (indexing this conversation failed)."
        : historyOlderError
          ? "Could not read older messages in time."
          : "Older messages are taking longer than expected…";
    return (
      <div
        data-slot="aui_history_older_error"
        data-error={historyOlderError ?? "stalled"}
        role="status"
        aria-live="polite"
        className="text-muted-foreground flex flex-wrap items-center justify-center gap-2 py-3 text-sm"
      >
        {!historyOlderError && (
          <span className="inline-block size-3 animate-spin rounded-full border-2 border-primary border-t-transparent" />
        )}
        <span>{text}</span>
        {retryOlderHistory && (
          <button type="button" data-slot="aui_history_older_retry" onClick={retryOlderHistory}
            className="hover:bg-accent rounded-full border px-3 py-0.5 text-xs">
            {historyOlderError === "stale" ? "Reload" : "Retry"}
          </button>
        )}
      </div>
    );
  }
  if (!historyHasMore) return null;
  return (
    <div className="flex justify-center">
      <button
        type="button"
        data-slot="aui_load_older"
        disabled={loadingOlder}
        onClick={onLoadOlder}
        className="text-muted-foreground hover:bg-accent rounded-full border px-3 py-1 text-xs disabled:cursor-wait disabled:opacity-60"
      >
        {loadingOlder ? "Loading older messages…" : "Load older messages"}
      </button>
    </div>
  );
};

// 0.5.9.9001: the window evicted newer pages while scrolling up; they load again
// when scrolling down (or with this button).
export const ShinyHistoryNewer: FC<{ onLoadNewer: () => void }> = ({ onLoadNewer }) => {
  const { historyHasNewer, loadingNewer } = useShinyConfig();
  if (!historyHasNewer) return null;
  return (
    <div className="flex justify-center">
      <button
        type="button"
        data-slot="aui_load_newer"
        disabled={loadingNewer}
        onClick={onLoadNewer}
        className="text-muted-foreground hover:bg-accent rounded-full border px-3 py-1 text-xs disabled:cursor-wait disabled:opacity-60"
      >
        {loadingNewer ? "Loading newer messages…" : "Load newer messages"}
      </button>
    </div>
  );
};
