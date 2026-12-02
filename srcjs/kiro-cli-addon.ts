// OPT-022 (Plan 185), Kiro addin only: the kiro-cli v3 requirement and the
// "a newer kiro-cli is available" offer. Same channel shape as the claude-kiro
// notice: config.addons.kiroCli {version: 1, state}, R -> `<id>:kiro-cli-status`,
// actions -> `<id>_kiro_cli_action`. Generic widgets never create this bridge.
import { useEffect, useMemo, useRef, useState } from "react";

declare const Shiny: {
  setInputValue: (id: string, value: unknown, opts?: { priority?: string }) => void;
  addCustomMessageHandler: (type: string, handler: (data: unknown) => void) => void;
};

export type KiroCliStatus =
  | "hidden" | "unsupported" | "update" | "upgrading" | "upgraded" | "failed"
  // Plan 189: install kiro-cli; Kiro API key after an authentication error.
  | "missing" | "installing" | "installed" | "auth" | "key_saved";

export type KiroCliState = {
  status: KiroCliStatus;
  current?: string;
  latest?: string;
  message?: string;
  command?: string;
  /** failed: which action failed ("upgrade" | "install" | "key"). */
  kind?: string;
  /** auth: the installer page, once it is running. */
  url?: string;
  /** auth: the installer is starting. */
  starting?: boolean;
};

export type KiroCliAction =
  | "ready" | "upgrade" | "later" | "dismiss" | "recheck" | "install" | "set_key";

const STATUSES: readonly KiroCliStatus[] = [
  "hidden", "unsupported", "update", "upgrading", "upgraded", "failed",
  "missing", "installing", "installed", "auth", "key_saved",
];

const str = (value: unknown): string | undefined =>
  typeof value === "string" && value.length > 0 ? value : undefined;

export function parseKiroCliState(value: unknown): KiroCliState | undefined {
  if (!value || typeof value !== "object") return undefined;
  const raw = value as Record<string, unknown>;
  if (!STATUSES.includes(raw.status as KiroCliStatus)) return undefined;
  const state: KiroCliState = { status: raw.status as KiroCliStatus };
  for (const key of ["current", "latest", "message", "command", "kind"] as const) {
    const v = str(raw[key]);
    if (v !== undefined) state[key] = v;
  }
  const url = str(raw.url);
  if (url && /^https?:\/\//.test(url)) state.url = url;
  if (raw.starting === true) state.starting = true;
  return state;
}

export function parseKiroCliAddon(
  config: Record<string, unknown> | undefined,
): KiroCliState | undefined {
  const addons = config?.addons;
  if (!addons || typeof addons !== "object") return undefined;
  const candidate = (addons as Record<string, unknown>).kiroCli as
    | { version?: unknown; state?: unknown }
    | undefined;
  if (!candidate || candidate.version !== 1) return undefined;
  return parseKiroCliState(candidate.state);
}

export type KiroCliBridge = {
  onStatus: (handler: (state: KiroCliState) => void) => void;
  act: (action: KiroCliAction) => void;
};

export function createKiroCliBridge(inputId: string): KiroCliBridge {
  let handler: ((state: KiroCliState) => void) | null = null;
  let buffered: KiroCliState | null = null;
  Shiny.addCustomMessageHandler(`${inputId}:kiro-cli-status`, (data) => {
    const state = parseKiroCliState(data);
    if (!state) return;
    if (handler) handler(state);
    else buffered = state;
  });
  return {
    onStatus(next) {
      handler = next;
      if (buffered) {
        next(buffered);
        buffered = null;
      }
    },
    act(action) {
      Shiny.setInputValue(
        `${inputId}_kiro_cli_action`,
        { action, ts: Date.now() },
        { priority: "event" },
      );
    },
  };
}

export type KiroCliView = {
  state?: KiroCliState;
  act: (action: KiroCliAction) => void;
};

/** Undefined unless the addin declared the kiroCli addon. */
export function useKiroCli(
  inputId: string,
  config: Record<string, unknown> | undefined,
): KiroCliView | undefined {
  const initial = useMemo(() => parseKiroCliAddon(config), [config]);
  const bridge = useRef<KiroCliBridge | null>(null);
  if (initial && !bridge.current) bridge.current = createKiroCliBridge(inputId);
  const [state, setState] = useState<KiroCliState | undefined>(() => initial);
  useEffect(() => {
    if (!bridge.current) return;
    bridge.current.onStatus(setState);
    bridge.current.act("ready");
  }, []);
  if (!bridge.current) return undefined;
  return { state, act: bridge.current.act };
}
