// 0.5.8.9057: Back history and the clickable path (breadcrumb) of the Files tab.
// Pure helpers; the store (useFilePreviewStore) keeps the stack in memory only.

/** Entries kept behind the current view (per addin page). */
export const FILES_HISTORY_MAX = 50;
/** Newest entries that keep their listing / file reply, so Back needs no request. */
export const FILES_HISTORY_CACHED = 10;

export type PushOptions<T> = { max?: number; strip?: (entry: T) => T; keep?: number };

/** A new stack with `entry` on top; the oldest drop past `max`, older ones lose their payload. */
export function pushHistory<T>(stack: readonly T[], entry: T, options: PushOptions<T> = {}): T[] {
  const max = options.max ?? FILES_HISTORY_MAX;
  const next = [...stack, entry];
  if (next.length > max) next.splice(0, next.length - max);
  const { strip } = options;
  if (strip) {
    const keep = options.keep ?? FILES_HISTORY_CACHED;
    for (let i = 0; i < next.length - keep; i++) next[i] = strip(next[i]);
  }
  return next;
}

export function popHistory<T>(stack: readonly T[]): { stack: T[]; entry: T | null } {
  if (!stack.length) return { stack: [], entry: null };
  return { stack: stack.slice(0, -1), entry: stack[stack.length - 1] };
}

const trimSlash = (path: string) => (path.length > 1 ? path.replace(/\/+$/, "") : path);

/** The home folder, learned from a `~/` request and R's resolved path (null when unsure). */
export function inferHome(requested: string, resolved: string): string | null {
  if (!resolved.startsWith("/")) return null;
  if (requested !== "~" && !requested.startsWith("~/")) return null;
  const rel = requested.slice(2).replace(/\/+$/, "");
  const real = trimSlash(resolved);
  if (!rel) return real;
  return real.endsWith(`/${rel}`) && real.length > rel.length + 1 ? real.slice(0, real.length - rel.length - 1) : null;
}

/** `full` with the home folder written as `~`. */
export function displayPath(full: string, home: string | null | undefined): string {
  if (!home || home === "/") return full;
  if (full === home) return "~";
  return full.startsWith(`${home}/`) ? `~${full.slice(home.length)}` : full;
}

export type Crumb = {
  label: string;
  /** Folder to list (ends with "/"); absent for the current crumb and for "…". */
  path?: string;
  current?: boolean;
  ellipsis?: boolean;
  /** The folders "…" stands for. */
  hidden?: Crumb[];
};

/**
 * Segments of `path` (as displayed: `~/…`, `/…` or relative). Every folder before the
 * last segment is clickable. `shown` is the middle-ellipsis text of the same path
 * (`head/…/tail`); the folders it leaves out become one "…" crumb.
 */
export function breadcrumbCrumbs(path: string, options: { dir: boolean; shown?: string }): Crumb[] {
  const text = trimSlash(path);
  const parts = text === "/" ? [""] : text.split("/");
  const crumbs: Crumb[] = [];
  let prefix = "";
  parts.forEach((part, i) => {
    const label = i === 0 && part === "" ? "/" : part;
    prefix = i === 0 ? (part === "" ? "/" : `${part}/`) : `${prefix}${part}/`;
    if (i === parts.length - 1) crumbs.push({ label, current: true });
    else crumbs.push({ label, path: prefix });
  });
  const shown = options.shown === undefined ? undefined : trimSlash(options.shown);
  if (!shown || shown === text) return crumbs;
  const shownParts = shown.split("/");
  const at = shownParts.indexOf("…");
  if (at < 0) return crumbs;
  const tail = shownParts.length - at - 1;
  const hiddenCount = parts.length - at - tail;
  const matches = hiddenCount > 0
    && shownParts.slice(0, at).every((part, i) => part === parts[i])
    && shownParts.slice(at + 1).every((part, i) => part === parts[parts.length - tail + i]);
  if (!matches) return crumbs;
  const hidden = crumbs.slice(at, at + hiddenCount);
  return [...crumbs.slice(0, at), { label: "…", ellipsis: true, hidden }, ...crumbs.slice(at + hiddenCount)];
}
