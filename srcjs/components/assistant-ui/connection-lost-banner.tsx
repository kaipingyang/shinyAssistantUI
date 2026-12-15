"use client";

import { useState, type FC } from "react";
import { WifiOffIcon } from "lucide-react";
import { PROBE_TIMEOUT_MS, type ConnectionRecovery } from "../../connection-recovery";

const TEXT: Record<Exclude<ConnectionRecovery["phase"], "connected">, string> = {
  lost: "Connection to the addin was lost. It reconnects when you come back to this page.",
  checking: "Reconnecting to the addin…",
  unreachable: "The addin is not responding. If it stopped, reopen it from the RStudio Addins menu.",
  paused: "Connection was lost several times. Click Reconnect to continue.",
  // 0.5.8.9045: says what was seen (no answer within the heartbeat / probe limit),
  // not why: a hidden page's throttled timers once looked like a busy Job.
  not_responding: `The addin did not answer within ${Math.round(PROBE_TIMEOUT_MS / 1000)} s. This page recovers by itself when it answers again.`,
};

// 0.5.8.9039: a busy or stuck Job cannot act on Quit, so Restart explains the
// steps that work from RStudio itself.
const STATUS_COMMAND = "shinyAssistantUI::addin_status()";

/**
 * Plan 194: shown above Shiny's grey "disconnected" overlay. The background job
 * usually still runs; reconnecting reloads the page and the server restores the
 * conversation.
 */
export const ConnectionLostBanner: FC<{ recovery: ConnectionRecovery | undefined }> = ({ recovery }) => {
  const [help, setHelp] = useState(false);
  if (!recovery || recovery.phase === "connected") return null;
  const busy = recovery.phase === "checking";
  const stuck = recovery.phase === "not_responding";
  return (
    <div
      role="alert"
      data-slot="aui_connection_lost"
      data-phase={recovery.phase}
      className="fixed inset-x-0 top-2 z-[100000] mx-auto flex w-fit max-w-[calc(100%-1rem)] flex-wrap items-center gap-2 rounded-lg border border-amber-300 bg-amber-50 px-3 py-2 text-sm text-amber-900 shadow-lg"
    >
      <WifiOffIcon className="size-4 shrink-0" aria-hidden />
      <span className="aui-notice-text">{TEXT[recovery.phase]}</span>
      <button
        type="button"
        data-slot="aui_connection_reconnect"
        disabled={busy}
        onClick={recovery.reconnect}
        className="rounded border border-amber-400 bg-white px-2 py-0.5 text-xs hover:bg-amber-100 disabled:opacity-60"
      >
        {busy ? "Reconnecting…" : "Reconnect"}
      </button>
      {stuck && (
        <button
          type="button"
          data-slot="aui_connection_restart"
          aria-expanded={help}
          onClick={() => setHelp((v) => !v)}
          className="rounded border border-amber-400 bg-white px-2 py-0.5 text-xs hover:bg-amber-100"
        >
          Restart…
        </button>
      )}
      {stuck && help && (
        <div data-slot="aui_connection_restart_help" className="basis-full text-xs leading-5">
          Quit addin cannot reach an addin that does not answer. In the RStudio Console run{" "}
          <code className="rounded bg-white px-1">{STATUS_COMMAND}</code>{" "}
          <button
            type="button"
            className="underline"
            onClick={() => { void navigator.clipboard?.writeText(STATUS_COMMAND).catch(() => {}); }}
          >
            Copy
          </button>{" "}
          to see whether it is still working. To restart it, stop its job in the Background Jobs
          pane, then open the addin again from the RStudio Addins menu.
        </div>
      )}
    </div>
  );
};
