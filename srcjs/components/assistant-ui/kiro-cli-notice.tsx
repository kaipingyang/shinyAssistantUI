import { useEffect, useState, type FC } from "react";
import type { KiroCliAction, KiroCliState } from "../../kiro-cli-addon";
import { useShinyConfig } from "../../shiny-config-context";

export type KiroCliNoticeProps = {
  state?: KiroCliState;
  act?: (action: KiroCliAction) => void;
};

const BUTTON = "rounded border px-2 py-0.5 text-xs hover:bg-accent";
const QUIET = "rounded px-2 py-0.5 text-xs text-muted-foreground hover:bg-accent";

// OPT-022: kiro-cli must have the v3 engine; offers `kiro-cli update` (after a
// confirmation, because it replaces the user's own CLI).
export const KiroCliNotice: FC<KiroCliNoticeProps> = ({ state, act }) => {
  const [confirming, setConfirming] = useState(false);
  const status = state?.status;
  useEffect(() => {
    if (status !== "unsupported" && status !== "update" && status !== "failed") setConfirming(false);
  }, [status]);

  if (!state || state.status === "hidden" || !act) return null;
  const current = state.current ?? "unknown";
  const command = state.command ?? "kiro-cli update";
  const upgrade = () => {
    setConfirming(false);
    act("upgrade");
  };
  const canUpgrade = state.status === "unsupported" || state.status === "update" ||
    state.status === "failed";

  return (
    <div
      data-slot="aui_kiro_cli_notice"
      data-status={state.status}
      data-confirming={confirming ? "true" : undefined}
      role="status"
      aria-live="polite"
      className="aui-kiro-cli-notice flex flex-wrap items-center gap-2 rounded-lg border border-border bg-muted/40 px-3 py-2 text-sm"
    >
      <span aria-hidden="true">
        {state.status === "failed" || state.status === "unsupported" ? "⚠" :
          state.status === "upgraded" ? "✓" : "↑"}
      </span>
      <span className="min-w-0 flex-1" data-slot="aui_kiro_cli_text">
        {confirming ? (
          <>
            <span className="font-medium">Run <code>{command}</code> now?</span>
            <span className="text-muted-foreground ms-2">
              It replaces your kiro-cli; running Kiro replies are stopped and restarted.
            </span>
          </>
        ) : (
          <>
            {state.status === "unsupported" && (
              <>
                <span className="font-medium">
                  This addin needs a kiro-cli with the v3 engine (current {current}).
                </span>
                <span className="text-muted-foreground ms-2">
                  Kiro Chat cannot start conversations until kiro-cli is upgraded.
                </span>
              </>
            )}
            {state.status === "update" && (
              <span className="font-medium">
                kiro-cli {state.latest} is available (current {current}). Upgrade?
              </span>
            )}
            {state.status === "upgrading" && (
              <span className="font-medium">Upgrading kiro-cli…</span>
            )}
            {state.status === "upgraded" && (
              <span className="font-medium">
                kiro-cli was upgraded to {current}. Kiro was restarted.
              </span>
            )}
            {state.status === "failed" && (
              <>
                <span className="font-medium">Could not upgrade kiro-cli.</span>
                {state.message ? (
                  <span data-slot="aui_kiro_cli_error" className="text-muted-foreground ms-2">
                    {state.message}
                  </span>
                ) : null}
                <span className="text-muted-foreground ms-2">
                  Run <code data-slot="aui_kiro_cli_command">{command}</code> in a terminal.
                </span>
              </>
            )}
          </>
        )}
      </span>
      {confirming ? (
        <>
          <button type="button" data-slot="aui_kiro_cli_confirm" onClick={upgrade} className={BUTTON}>
            Upgrade now
          </button>
          <button type="button" data-slot="aui_kiro_cli_cancel" onClick={() => setConfirming(false)}
            className={QUIET}>
            Cancel
          </button>
        </>
      ) : (
        <>
          {canUpgrade && (
            <button type="button" data-slot="aui_kiro_cli_upgrade" onClick={() => setConfirming(true)}
              className={BUTTON}>
              {state.status === "failed" ? "Try again" : state.status === "update" ? "Upgrade" : "Upgrade kiro-cli"}
            </button>
          )}
          {state.status === "unsupported" && (
            <button type="button" data-slot="aui_kiro_cli_recheck" onClick={() => act("recheck")}
              className={QUIET}>
              Check again
            </button>
          )}
          {state.status === "update" && (
            <button type="button" data-slot="aui_kiro_cli_later" onClick={() => act("later")}
              className={QUIET}>
              Later
            </button>
          )}
          {(state.status === "upgraded" || state.status === "failed") && (
            <button type="button" data-slot="aui_kiro_cli_dismiss" onClick={() => act("dismiss")}
              className={QUIET}>
              Close
            </button>
          )}
        </>
      )}
    </div>
  );
};

/** Context-bound notice for the thread footer (renders nothing outside the Kiro addin). */
export const ShinyKiroCliNotice: FC = () => {
  const { kiroCli } = useShinyConfig();
  if (!kiroCli) return null;
  return <KiroCliNotice state={kiroCli.state} act={kiroCli.act} />;
};
