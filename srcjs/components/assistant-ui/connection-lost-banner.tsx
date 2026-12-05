"use client";

import type { FC } from "react";
import { WifiOffIcon } from "lucide-react";
import type { ConnectionRecovery } from "../../connection-recovery";

const TEXT: Record<Exclude<ConnectionRecovery["phase"], "connected">, string> = {
  lost: "Connection to the addin was lost. It reconnects when you come back to this page.",
  checking: "Reconnecting to the addin…",
  unreachable: "The addin is not responding. If it stopped, reopen it from the RStudio Addins menu.",
  paused: "Connection was lost several times. Click Reconnect to continue.",
};

/**
 * Plan 194: shown above Shiny's grey "disconnected" overlay. The background job
 * usually still runs; reconnecting reloads the page and the server restores the
 * conversation.
 */
export const ConnectionLostBanner: FC<{ recovery: ConnectionRecovery | undefined }> = ({ recovery }) => {
  if (!recovery || recovery.phase === "connected") return null;
  const busy = recovery.phase === "checking";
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
    </div>
  );
};
