// 0.5.9.9016: multi-file HTML preview (pure logic; the UI is html-preview-ui.tsx).
//
// R serves the HTML file's folder from where it is (R/html-preview.R) and tells the
// page which mode it mounted: "isolated" (sandboxed iframe, opaque origin) or
// "trusted" (a folder the user trusted; no sandbox). The page never picks the mode.
// A previewed page may ask the addin for a few things with
// `parent.postMessage({ type: "aui:<action>", id, ... }, "*")`; only messages whose
// `event.source` is the preview iframe's window are read, they are size-limited, and
// only the actions below exist. Nothing writes files or runs code.

export type HtmlPreviewMode = "isolated" | "trusted";
export type HtmlMount =
  | { ok: true; mode: HtmlPreviewMode; url: string; folder: string; mountId: string }
  | { ok: false; reason: string };

/** iframe `sandbox` tokens for isolated pages; never allow-same-origin. */
export const HTML_SANDBOX = "allow-scripts allow-forms allow-popups";

const PREFIX_RE = /^aui-html-[it][0-9a-f]{10}-[0-9a-zA-Z]+\/[^?#]+$/;

const str = (value: unknown) => (typeof value === "string" ? value : null);

/** The `html` field of a file-preview reply (null when R sent none: keep srcdoc). */
export function parseHtmlMount(value: unknown): HtmlMount | null {
  if (!value || typeof value !== "object") return null;
  const data = value as Record<string, unknown>;
  if (data.ok !== true) {
    const reason = str(data.reason);
    return data.ok === false ? { ok: false, reason: reason ?? "unavailable" } : null;
  }
  const mode = data.mode === "trusted" ? "trusted" : data.mode === "isolated" ? "isolated" : null;
  const url = str(data.url);
  const folder = str(data.folder);
  const mountId = str(data.mountId);
  // The URL must be one of R's prefixes, relative to the app (never another origin).
  if (!mode || !url || !PREFIX_RE.test(url) || url.includes("..") || !folder || !mountId) return null;
  return { ok: true, mode, url, folder, mountId };
}

/** `sandbox` attribute for the iframe; undefined = no attribute (trusted). */
export function htmlFrameSandbox(mode: HtmlPreviewMode): string | undefined {
  return mode === "trusted" ? undefined : HTML_SANDBOX;
}

/** Absolute URL of a mount, against the addin page (works behind a path proxy). */
export function htmlMountHref(url: string, base: string): string {
  return new URL(url, base).href;
}

export const HTML_MOUNT_REASONS: Record<string, string> = {
  home: "This folder is your home folder (or above it), so it is not served.",
  root: "The root folder is not served.",
  sensitive: "This folder or file may hold credentials, so it is not served.",
  too_many_files: "The folder has too many files to check, so it is not served.",
  not_readable: "The folder cannot be read.",
};

// ── postMessage bridge ─────────────────────────────────────────────────────
export const HTML_BRIDGE_MAX_BYTES = 16 * 1024;
export const HTML_BRIDGE_MAX_TEXT = 8000;

export type HtmlBridgeAction =
  | { type: "aui:insert"; id: string; text: string }
  | { type: "aui:send"; id: string; text: string }
  | { type: "aui:open-file"; id: string; path: string };

export type HtmlBridgeCheck =
  | { ok: true; action: HtmlBridgeAction }
  | { ok: false; id?: string; error: "not_frame" | "invalid" | "too_large" | "unknown_action" | "invalid_path" };

/** A project-relative path: no absolute path, `~`, `..`, backslash or control character. */
export function isProjectRelativePath(path: string): boolean {
  if (!path || path.length > 1024) return false;
  if (/[\u0000-\u001f\\]/.test(path)) return false;
  if (path.startsWith("/") || path.startsWith("~") || /^[a-zA-Z]:/.test(path) || /^[a-z][a-z0-9+.-]*:/i.test(path)) return false;
  return !path.split("/").some((part) => part === "..");
}

const jsonSize = (value: unknown): number => {
  try {
    return JSON.stringify(value)?.length ?? Infinity;
  } catch {
    return Infinity;
  }
};

/**
 * Read one `message` event. `frame` is the preview iframe's `contentWindow`; a message
 * from anywhere else (another frame, the addin, a popup) is never read.
 */
export function checkBridgeMessage(source: unknown, data: unknown, frame: unknown): HtmlBridgeCheck {
  if (!frame || source !== frame) return { ok: false, error: "not_frame" };
  if (!data || typeof data !== "object" || Array.isArray(data)) return { ok: false, error: "invalid" };
  const msg = data as Record<string, unknown>;
  const type = str(msg.type);
  if (!type || !type.startsWith("aui:")) return { ok: false, error: "invalid" };
  const id = typeof msg.id === "string" && msg.id.length <= 200 ? msg.id
    : typeof msg.id === "number" && Number.isFinite(msg.id) ? String(msg.id) : null;
  if (id === null) return { ok: false, error: "invalid" };
  if (jsonSize(data) > HTML_BRIDGE_MAX_BYTES) return { ok: false, id, error: "too_large" };
  if (type === "aui:insert" || type === "aui:send") {
    const text = str(msg.text);
    if (text === null || !text.trim()) return { ok: false, id, error: "invalid" };
    if (text.length > HTML_BRIDGE_MAX_TEXT) return { ok: false, id, error: "too_large" };
    return { ok: true, action: { type, id, text } };
  }
  if (type === "aui:open-file") {
    const path = str(msg.path);
    if (path === null || !isProjectRelativePath(path)) return { ok: false, id, error: "invalid_path" };
    return { ok: true, action: { type, id, path } };
  }
  return { ok: false, id, error: "unknown_action" };
}

export function bridgeReply(id: string, ok: boolean, extra: Record<string, unknown> = {}) {
  return { type: "aui:reply", id, ok, ...extra };
}

/** Composer text after an insert: appended on a new line when there is a draft. */
export function insertIntoDraft(draft: string, text: string): string {
  return draft.trim() ? `${draft.replace(/\s+$/, "")}\n${text}` : text;
}

// ── R channel: trust / revoke / list ───────────────────────────────────────
export type HtmlTrustOp = "trust" | "revoke" | "list";
export type HtmlTrustReply = { ok: boolean; trusted: string[]; mount?: HtmlMount | null; error?: string };

export function parseTrustReply(data: unknown): HtmlTrustReply {
  const msg = (data && typeof data === "object" ? data : {}) as Record<string, unknown>;
  const trusted = Array.isArray(msg.trusted) ? msg.trusted.filter((v): v is string => typeof v === "string")
    : typeof msg.trusted === "string" ? [msg.trusted] : [];
  return {
    ok: msg.ok === true,
    trusted,
    ...(msg.mount !== undefined ? { mount: parseHtmlMount(msg.mount) } : {}),
    ...(typeof msg.error === "string" ? { error: msg.error } : {}),
  };
}

let clientSequence = 0;
/** One request per reply (by requestId); a reply that never comes times out. */
export function createHtmlTrustClient(send: (request: Record<string, unknown>) => void, timeoutMs = 15_000) {
  const clientId = ++clientSequence;
  let sequence = 0;
  const pending = new Map<string, { resolve: (reply: HtmlTrustReply) => void; timer: ReturnType<typeof setTimeout> }>();
  return {
    request(op: HtmlTrustOp, args: { mountId?: string; folder?: string } = {}): Promise<HtmlTrustReply> {
      return new Promise((resolve) => {
        const requestId = `html-preview-${clientId}-${++sequence}`;
        const timer = setTimeout(() => {
          pending.delete(requestId);
          resolve({ ok: false, trusted: [], error: "timeout" });
        }, timeoutMs);
        pending.set(requestId, { resolve, timer });
        try {
          send({ version: 1, requestId, op, ...args });
        } catch {
          clearTimeout(timer);
          pending.delete(requestId);
          resolve({ ok: false, trusted: [], error: "send_failed" });
        }
      });
    },
    accept(data: unknown) {
      const id = data && typeof data === "object" ? (data as Record<string, unknown>).requestId : null;
      if (typeof id !== "string") return;
      const entry = pending.get(id);
      if (!entry) return;
      pending.delete(id);
      clearTimeout(entry.timer);
      entry.resolve(parseTrustReply(data));
    },
    clear() {
      for (const entry of pending.values()) clearTimeout(entry.timer);
      pending.clear();
    },
  };
}
export type HtmlTrustClient = ReturnType<typeof createHtmlTrustClient>;

export function parseHtmlPreviewConfig(config: Record<string, unknown> | undefined): boolean {
  const value = config?.html_preview;
  return !!value && typeof value === "object" && (value as Record<string, unknown>).protocol === 1;
}
