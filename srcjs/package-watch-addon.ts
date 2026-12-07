// Plan 210 (LOCAL-005, addin Background Job only): the package was reinstalled
// while this addin runs. R declares config.addons.packageWatch {version: 1, status}
// (the state when the page connected) and sends `<id>:package-changed` with the same
// shape when it changes. The page shows a banner; it never restarts by itself.
import { useEffect, useMemo, useRef, useState } from "react";

declare const Shiny: {
  addCustomMessageHandler: (type: string, handler: (data: unknown) => void) => void;
};

export type PackageWatchState = "unchanged" | "updated" | "reinstalling";

export type PackageWatchStatus = {
  state: PackageWatchState;
  running?: string;
  installed?: string;
};

const STATES: PackageWatchState[] = ["unchanged", "updated", "reinstalling"];
const text = (value: unknown): string | undefined =>
  typeof value === "string" && value.length > 0 && value.length <= 64 ? value : undefined;

/** A valid status message, or null. */
export function parsePackageWatchStatus(value: unknown): PackageWatchStatus | null {
  if (!value || typeof value !== "object") return null;
  const v = value as Record<string, unknown>;
  if (v.version !== 1 || !STATES.includes(v.state as PackageWatchState)) return null;
  return { state: v.state as PackageWatchState, running: text(v.running), installed: text(v.installed) };
}

/** Undefined unless declared; otherwise the status the page started with. */
export function parsePackageWatchAddon(config: Record<string, unknown> | undefined): PackageWatchStatus | undefined {
  const addons = config?.addons;
  if (!addons || typeof addons !== "object") return undefined;
  const candidate = (addons as Record<string, unknown>).packageWatch as
    { version?: unknown; status?: unknown } | undefined;
  if (!candidate || candidate.version !== 1) return undefined;
  return parsePackageWatchStatus(candidate.status) ?? { state: "unchanged" };
}

/** Banner text; null when there is nothing to say. */
export function packageWatchText(status: PackageWatchStatus | undefined, canQuit: boolean): string | null {
  if (!status || status.state === "unchanged") return null;
  const running = status.running ? ` ${status.running}` : "";
  const reopen = `${canQuit ? "quit" : "stop"} and reopen it from the Addins menu.`;
  if (status.state === "reinstalling") {
    return `shinyAssistantUI is being reinstalled; this window still runs${running}. When it finishes, ${reopen}`;
  }
  const installed = status.installed ? ` to ${status.installed}` : "";
  return `shinyAssistantUI was updated${installed}; this window still runs${running}. ${canQuit ? "Quit" : "Stop"} and reopen it from the Addins menu.`;
}

/** The current status (undefined unless the addin declared the addon). */
export function usePackageWatch(
  inputId: string,
  config: Record<string, unknown> | undefined,
): PackageWatchStatus | undefined {
  const initial = useMemo(() => parsePackageWatchAddon(config), [config]);
  const [status, setStatus] = useState<PackageWatchStatus | undefined>(initial);
  const latest = useRef<(s: PackageWatchStatus) => void>(() => {});
  latest.current = setStatus;
  const registered = useRef(false);
  if (initial && !registered.current) {
    registered.current = true;
    Shiny.addCustomMessageHandler(`${inputId}:package-changed`, (data) => {
      const parsed = parsePackageWatchStatus(data);
      if (parsed) latest.current(parsed);
    });
  }
  useEffect(() => {
    // A newer config (re-render of the output) carries the server's current state.
    if (initial) setStatus(initial);
  }, [initial]);
  return initial ? status : undefined;
}
