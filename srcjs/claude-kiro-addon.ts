// Addin-only: notice that the user's claude-kiro launcher is missing or out of
// date, with a button that opens the installer app. Generic widgets never create this bridge.
declare const Shiny: {
  setInputValue: (id: string, value: unknown, opts?: { priority?: string }) => void;
  addCustomMessageHandler: (type: string, handler: (data: unknown) => void) => void;
};

export type ClaudeKiroStatus =
  | "hidden" | "missing" | "outdated" | "opening" | "installer" | "failed";

export type ModelBackend = "kiro" | "copilot";

export type ClaudeKiroState = {
  status: ClaudeKiroStatus;
  backend?: ModelBackend;
  message?: string;
  url?: string;
  requestId?: string;
};

export type ClaudeKiroAction = "ready" | "upgrade" | "dismiss" | "recheck" | "set_backend";

const STATUSES: readonly ClaudeKiroStatus[] = [
  "hidden", "missing", "outdated", "opening", "installer", "failed",
];

export function parseClaudeKiroState(value: unknown): ClaudeKiroState | undefined {
  if (!value || typeof value !== "object") return undefined;
  const raw = value as Record<string, unknown>;
  if (!STATUSES.includes(raw.status as ClaudeKiroStatus)) return undefined;
  const state: ClaudeKiroState = { status: raw.status as ClaudeKiroStatus };
  if (typeof raw.message === "string") state.message = raw.message;
  if (typeof raw.url === "string" && /^https?:\/\//.test(raw.url)) state.url = raw.url;
  if (typeof raw.requestId === "string") state.requestId = raw.requestId;
  if (raw.backend === "kiro" || raw.backend === "copilot") state.backend = raw.backend;
  return state;
}

export function parseClaudeKiroAddon(
  config: Record<string, unknown> | undefined,
): ClaudeKiroState | undefined {
  const addons = config?.addons;
  if (!addons || typeof addons !== "object") return undefined;
  const candidate = (addons as Record<string, unknown>).claudeKiro as
    | { version?: unknown; state?: unknown }
    | undefined;
  if (!candidate || candidate.version !== 1) return undefined;
  return parseClaudeKiroState(candidate.state);
}

export type ClaudeKiroBridge = {
  onStatus: (handler: (state: ClaudeKiroState) => void) => void;
  act: (action: ClaudeKiroAction, extra?: Record<string, unknown>) => void;
};

export function createClaudeKiroBridge(inputId: string): ClaudeKiroBridge {
  let handler: ((state: ClaudeKiroState) => void) | null = null;
  let buffered: ClaudeKiroState | null = null;
  Shiny.addCustomMessageHandler(`${inputId}:claude-kiro-status`, (data) => {
    const state = parseClaudeKiroState(data);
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
    act(action, extra = {}) {
      Shiny.setInputValue(
        `${inputId}_claude_kiro_action`,
        { ...extra, action, ts: Date.now() },
        { priority: "event" },
      );
    },
  };
}
