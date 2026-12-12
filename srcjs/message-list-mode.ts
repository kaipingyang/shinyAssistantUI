// Experiment (branch exp/upstream-message-list): choose how the thread renders its
// messages, so both renderers can be measured from one build.
//   "window"   (default) our MessageWindow: windowing + progressive fill + anchor restore.
//   "upstream" every message mounted through ThreadPrimitive.Messages, off-screen rows
//              skipped with CSS `content-visibility: auto` (the upstream kit's default),
//              native scroll anchoring left on.
// Selected once per page by `window.__AUI_MESSAGE_LIST__` or the URL query parameter
// `aui_message_list` (the query wins).
export type MessageListMode = "window" | "upstream";

let cached: MessageListMode | null = null;

export function parseMessageListMode(value: unknown): MessageListMode | null {
  return value === "upstream" || value === "window" ? value : null;
}

export function messageListMode(): MessageListMode {
  if (cached) return cached;
  let mode: MessageListMode | null = null;
  try {
    mode = parseMessageListMode(new URLSearchParams(window.location.search).get("aui_message_list"));
  } catch {
    mode = null;
  }
  mode ??= parseMessageListMode((globalThis as { __AUI_MESSAGE_LIST__?: unknown }).__AUI_MESSAGE_LIST__);
  cached = mode ?? "window";
  return cached;
}

// Experiment only: the browser keeps at most 240 messages of a thread
// (BROWSER_MESSAGE_WINDOW). `aui_message_cap=<n>` (query) raises that cap for this page,
// so a 1000-message history can be measured. Clamped to 240..2000.
export function experimentMessageCap(fallback: number): number {
  try {
    const raw = Number(new URLSearchParams(window.location.search).get("aui_message_cap"));
    if (Number.isFinite(raw) && raw > 0) return Math.max(fallback, Math.min(2_000, Math.floor(raw)));
  } catch {
    // no window (tests): keep the fallback
  }
  return fallback;
}

// Experiment only: optimisation flags of the upstream renderer, `aui_upstream_opt=a,b`.
//   cis      per-kind contain-intrinsic-size instead of one 200px estimate
//   contain  `contain: layout style paint` on every row
//   lazy     a row renders a light shell until it first comes near the viewport
//            (IntersectionObserver); once rendered it stays rendered (never unmounted)
//   nocv     no `content-visibility: auto` on rows (diagnostic)
//   anchor   keep the reading place with a ResizeObserver on rows (overflow-anchor off)
export type UpstreamOptimisation = "cis" | "contain" | "lazy" | "nocv" | "anchor";
let cachedOpts: ReadonlySet<UpstreamOptimisation> | null = null;
export function upstreamOptimisations(): ReadonlySet<UpstreamOptimisation> {
  if (cachedOpts) return cachedOpts;
  const known = new Set<string>(["cis", "contain", "lazy", "nocv", "anchor"]);
  let raw = "";
  try {
    raw = new URLSearchParams(window.location.search).get("aui_upstream_opt") ?? "";
  } catch {
    raw = "";
  }
  cachedOpts = new Set(raw.split(",").map((s) => s.trim()).filter((s) => known.has(s)) as UpstreamOptimisation[]);
  return cachedOpts;
}
