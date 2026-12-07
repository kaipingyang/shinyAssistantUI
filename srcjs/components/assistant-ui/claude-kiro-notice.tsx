import { useEffect, type FC } from "react";
import type { ClaudeKiroAction, ClaudeKiroState } from "../../claude-kiro-addon";

export type ClaudeKiroNoticeProps = {
  state?: ClaudeKiroState;
  act?: (action: ClaudeKiroAction, extra?: Record<string, unknown>) => void;
  openWindow?: () => Window | null;
};

let requestCounter = 0;

// The installer URL arrives after a round trip to R, too late for the click's
// user activation, so the tab is opened at click time and pointed at the
// installer when the URL comes back. The pending tab is module-level so any
// entry point (notice, Settings, proxy status) can open it while the notice —
// always mounted when the addon exists — resolves it.
let pending: { id: string; win: Window | null } | null = null;

export function openClaudeKiroInstaller(
  act: (action: ClaudeKiroAction, extra?: Record<string, unknown>) => void,
  openWindow: () => Window | null = () => window.open("", "_blank"),
): void {
  requestCounter += 1;
  const id = `kiro-${Date.now()}-${requestCounter}`;
  // A tab from an earlier click that has not been pointed anywhere yet is reused.
  let win: Window | null = pending?.win && !pending.win.closed ? pending.win : null;
  if (!win) { try { win = openWindow(); } catch { win = null; } }
  // Keep the handle but cut the link back to this page (like rel="noopener").
  if (win) { try { win.opener = null; } catch { /* cross-origin */ } }
  pending = { id, win };
  act("upgrade", { requestId: id });
}

/** Test hook. */
export function resetClaudeKiroInstallerPending(): void { pending = null; }

export const ClaudeKiroNotice: FC<ClaudeKiroNoticeProps> = ({
  state, act, openWindow = () => window.open("", "_blank"),
}) => {
  useEffect(() => {
    const p = pending;
    if (!p || !state || state.requestId !== p.id) return;
    if (state.status === "installer" && state.url) {
      if (p.win && !p.win.closed) p.win.location.href = state.url;
      pending = null;
    } else if (state.status === "failed" || state.status === "hidden") {
      if (p.win && !p.win.closed) p.win.close();
      pending = null;
    }
  }, [state]);

  if (!state || state.status === "hidden" || !act) return null;
  const upgrade = () => openClaudeKiroInstaller(act, openWindow);
  const busy = state.status === "opening";
  return (
    <div
      data-slot="aui_claude_kiro_notice"
      data-status={state.status}
      role="status"
      aria-live="polite"
      className="aui-claude-kiro-notice flex flex-wrap items-center gap-2 rounded-lg border border-border bg-muted/40 px-3 py-2 text-sm"
    >
      <span aria-hidden="true">{state.status === "failed" ? "⚠" : "↑"}</span>
      <span className="aui-notice-text">
        {state.status === "missing" && (
          <>
            <span className="font-medium">claude-kiro is not installed.</span>
            <span className="text-muted-foreground ms-2">
              It runs Claude Code on Kiro models. Open the installer to set it up.
            </span>
          </>
        )}
        {state.status === "outdated" && (
          <>
            <span className="font-medium">claude-kiro has an update.</span>
            <span className="text-muted-foreground ms-2">
              Open the installer and click Install / repair / upgrade.
            </span>
          </>
        )}
        {busy && <span className="font-medium">Starting the claude-kiro installer…</span>}
        {state.status === "installer" && (
          <>
            <span className="font-medium">The claude-kiro installer is open.</span>
            {state.url ? (
              <a
                data-slot="aui_claude_kiro_link"
                href={state.url}
                target="_blank"
                rel="noreferrer"
                className="ms-2 underline"
              >
                Open it again
              </a>
            ) : null}
          </>
        )}
        {state.status === "failed" && (
          <>
            <span className="font-medium">Could not open the claude-kiro installer.</span>
            {state.message ? (
              <span className="text-muted-foreground ms-2">{state.message}</span>
            ) : null}
          </>
        )}
      </span>
      {(state.status === "missing" || state.status === "outdated" || state.status === "failed") && (
        <button
          type="button"
          data-slot="aui_claude_kiro_upgrade"
          onClick={upgrade}
          className="rounded border px-2 py-0.5 text-xs hover:bg-accent"
        >
          {state.status === "failed" ? "Try again" : state.status === "missing" ? "Install" : "Upgrade"}
        </button>
      )}
      {state.status === "installer" && (
        <button
          type="button"
          data-slot="aui_claude_kiro_recheck"
          onClick={() => act("recheck")}
          className="rounded border px-2 py-0.5 text-xs hover:bg-accent"
        >
          Check again
        </button>
      )}
      {!busy && (
        <button
          type="button"
          data-slot="aui_claude_kiro_dismiss"
          onClick={() => act("dismiss")}
          className="rounded px-2 py-0.5 text-xs text-muted-foreground hover:bg-accent"
        >
          Later
        </button>
      )}
    </div>
  );
};
