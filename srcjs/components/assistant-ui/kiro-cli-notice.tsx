import { useEffect, useState, type FC } from "react";
import type { KiroCliAction, KiroCliState } from "../../kiro-cli-addon";
import { useShinyConfig } from "../../shiny-config-context";

export type KiroCliNoticeProps = {
  state?: KiroCliState;
  act?: (action: KiroCliAction) => void;
};

const BUTTON = "rounded border px-2 py-0.5 text-xs hover:bg-accent";
const QUIET = "rounded px-2 py-0.5 text-xs text-muted-foreground hover:bg-accent";

type Confirm = "upgrade" | "install" | null;

// OPT-022: kiro-cli must have the v3 engine; offers `kiro-cli update` (after a
// confirmation, because it replaces the user's own CLI).
// Plan 189: a missing kiro-cli offers the official installer (again only after
// a confirmation that shows the command); an authentication error offers
// "Set Kiro API key", which opens the shipped setup page (Part 2).
export const KiroCliNotice: FC<KiroCliNoticeProps> = ({ state, act }) => {
  const [confirming, setConfirming] = useState<Confirm>(null);
  const status = state?.status;
  useEffect(() => {
    if (status !== "unsupported" && status !== "update" && status !== "failed" &&
        status !== "missing") setConfirming(null);
  }, [status]);

  if (!state || state.status === "hidden" || !act) return null;
  const current = state.current ?? "unknown";
  const kind = state.status === "failed" ? (state.kind ?? "upgrade") : undefined;
  const upgradeCommand = state.command ?? "kiro-cli update";
  const installCommand = state.command;
  const run = (action: KiroCliAction) => {
    setConfirming(null);
    act(action);
  };
  const canUpgrade = state.status === "unsupported" || state.status === "update" ||
    (state.status === "failed" && kind === "upgrade");
  const canInstall = !!installCommand &&
    (state.status === "missing" || (state.status === "failed" && kind === "install"));
  const icon = state.status === "failed" || state.status === "unsupported" ||
    state.status === "missing" || state.status === "auth" ? "⚠" :
    state.status === "upgraded" || state.status === "installed" || state.status === "key_saved" ? "✓" : "↑";

  return (
    <div
      data-slot="aui_kiro_cli_notice"
      data-status={state.status}
      data-kind={kind}
      data-confirming={confirming ? "true" : undefined}
      role="status"
      aria-live="polite"
      className="aui-kiro-cli-notice flex flex-wrap items-center gap-2 rounded-lg border border-border bg-muted/40 px-3 py-2 text-sm"
    >
      <span aria-hidden="true">{icon}</span>
      <span className="aui-notice-text" data-slot="aui_kiro_cli_text">
        {confirming === "upgrade" && (
          <>
            <span className="font-medium">Run <code>{upgradeCommand}</code> now?</span>
            <span className="text-muted-foreground ms-2">
              It replaces your kiro-cli; running Kiro replies are stopped and restarted.
            </span>
          </>
        )}
        {confirming === "install" && (
          <>
            <span className="font-medium">
              Run <code data-slot="aui_kiro_cli_install_command">{installCommand}</code> now?
            </span>
            <span className="text-muted-foreground ms-2" data-slot="aui_kiro_cli_install_warning">
              The installer may change <code>~/.bashrc</code> and add files to{" "}
              <code>~/.local/bin</code>.
            </span>
          </>
        )}
        {!confirming && (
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
            {state.status === "missing" && (
              <>
                <span className="font-medium">Kiro CLI (kiro-cli) is not installed.</span>
                <span className="text-muted-foreground ms-2">
                  {installCommand
                    ? "Kiro Chat needs it to start conversations."
                    : "Install it from a terminal, then click Check again."}
                </span>
              </>
            )}
            {state.status === "installing" && (
              <span className="font-medium">Installing kiro-cli…</span>
            )}
            {state.status === "installed" && (
              <span className="font-medium">
                kiro-cli {current} was installed. You can start chatting.
              </span>
            )}
            {state.status === "auth" && (
              <>
                <span className="font-medium">
                  Kiro needs an API key (or <code>kiro-cli login</code>).
                </span>
                {state.url ? (
                  <span className="text-muted-foreground ms-2">
                    <a
                      data-slot="aui_kiro_cli_setup_link"
                      href={state.url}
                      target="_blank"
                      rel="noreferrer"
                      className="underline"
                    >
                      Open the setup page
                    </a>
                    {" "}and use Part 2 (Kiro API key); Kiro restarts once the key is saved.
                  </span>
                ) : state.starting ? (
                  <span className="text-muted-foreground ms-2">Opening the setup page…</span>
                ) : null}
              </>
            )}
            {state.status === "key_saved" && (
              <span className="font-medium">
                Kiro API key saved and Kiro restarted. Send your message again.
              </span>
            )}
            {state.status === "failed" && (
              <>
                <span className="font-medium">
                  {kind === "install" ? "Could not install kiro-cli." :
                    kind === "key" ? "Could not open the Kiro API key setup page." :
                      "Could not upgrade kiro-cli."}
                </span>
                {state.message ? (
                  <span data-slot="aui_kiro_cli_error" className="text-muted-foreground ms-2">
                    {state.message}
                  </span>
                ) : null}
                {kind !== "key" && (state.command || kind === "upgrade") ? (
                  <span className="text-muted-foreground ms-2">
                    Run <code data-slot="aui_kiro_cli_command">
                      {kind === "install" ? installCommand : upgradeCommand}
                    </code> in a terminal.
                  </span>
                ) : null}
              </>
            )}
          </>
        )}
      </span>
      {confirming ? (
        <>
          <button type="button" data-slot="aui_kiro_cli_confirm"
            onClick={() => run(confirming === "install" ? "install" : "upgrade")} className={BUTTON}>
            {confirming === "install" ? "Install now" : "Upgrade now"}
          </button>
          <button type="button" data-slot="aui_kiro_cli_cancel" onClick={() => setConfirming(null)}
            className={QUIET}>
            Cancel
          </button>
        </>
      ) : (
        <>
          {canUpgrade && (
            <button type="button" data-slot="aui_kiro_cli_upgrade" onClick={() => setConfirming("upgrade")}
              className={BUTTON}>
              {state.status === "failed" ? "Try again" : state.status === "update" ? "Upgrade" : "Upgrade kiro-cli"}
            </button>
          )}
          {canInstall && (
            <button type="button" data-slot="aui_kiro_cli_install" onClick={() => setConfirming("install")}
              className={BUTTON}>
              {state.status === "failed" ? "Try again" : "Install kiro-cli"}
            </button>
          )}
          {state.status === "auth" && !state.url && !state.starting && (
            <button type="button" data-slot="aui_kiro_cli_set_key" onClick={() => run("set_key")}
              className={BUTTON}>
              Set Kiro API key
            </button>
          )}
          {state.status === "failed" && kind === "key" && (
            <button type="button" data-slot="aui_kiro_cli_set_key" onClick={() => run("set_key")}
              className={BUTTON}>
              Try again
            </button>
          )}
          {(state.status === "unsupported" || state.status === "missing") && (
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
          {(state.status === "upgraded" || state.status === "failed" || state.status === "installed" ||
            state.status === "auth" || state.status === "key_saved") && (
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
