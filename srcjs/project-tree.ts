// 0.5.8.9011: the inspector's Project tab (file tree of the conversation's project).
// Pure parts: the request client (`<id>_project_tree` → `<id>:project-tree`), a
// per-widget store that keeps each project's loaded directories and expansion in
// memory (it outlives the tab body, so switching tabs keeps the tree), tree
// flattening for the windowed list, and the "which directories changed" rule
// used when a turn ends. No polling: directories load when expanded, and reload
// on Refresh or when a turn changed files in them.

export type ProjectTreeScope = { threadId: string; project?: string };
export type ProjectTreeRequest = ProjectTreeScope & {
  version: 1; requestId: string; op: "list" | "search";
  path?: string; cursor?: number; showHidden?: boolean; query?: string;
};
export type ProjectEntry = {
  name: string; path: string; type: "dir" | "file"; size?: number;
  /** 0.5.8.9055: modification time, ms since the epoch (the reply's `mtimes`, same stat as the listing). */
  mtime?: number;
  link?: boolean; outside?: boolean; broken?: boolean; sensitive?: boolean; hidden?: boolean; ignored?: boolean;
};
export type ProjectListResult =
  | { ok: true; root: string; path: string; entries: ProjectEntry[]; total: number; offset: number;
      nextCursor: number | null; hiddenCount: number }
  | { ok: false; error: string; detail?: string };
export type ProjectSearchEntry = { name: string; path: string; dir: string; sensitive?: boolean };
export type ProjectSearchResult =
  | { ok: true; root: string; query: string; entries: ProjectSearchEntry[]; incomplete: boolean; truncated: boolean }
  | { ok: false; error: string; detail?: string };

const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);
const str = (value: unknown): string | null => (typeof value === "string" ? value : null);
const num = (value: unknown): number | null => (typeof value === "number" && Number.isFinite(value) ? value : null);
const list = (value: unknown): unknown[] => (Array.isArray(value) ? value : []);

function parseEntry(value: unknown): ProjectEntry | null {
  if (!record(value)) return null;
  const name = str(value.name);
  const path = str(value.path);
  if (!name || !path) return null;
  const entry: ProjectEntry = { name, path, type: value.type === "dir" ? "dir" : "file" };
  const size = num(value.size);
  if (size !== null) entry.size = size;
  for (const flag of ["link", "outside", "broken", "sensitive", "hidden", "ignored"] as const) {
    if (value[flag] === true) entry[flag] = true;
  }
  return entry;
}

export function parseListResult(data: unknown): ProjectListResult {
  if (!record(data) || data.ok !== true || typeof data.root !== "string") {
    return { ok: false, error: (record(data) && str(data.error)) || "list_failed", detail: (record(data) && str(data.detail)) || undefined };
  }
  // 0.5.8.9055: `mtimes` is one array parallel to `entries` (null where unknown).
  const mtimes = list(data.mtimes);
  const entries = list(data.entries).map((raw, index) => {
    const entry = parseEntry(raw);
    const mtime = num(mtimes[index]);
    if (entry && mtime !== null) entry.mtime = mtime;
    return entry;
  }).filter((e): e is ProjectEntry => e !== null);
  return {
    ok: true, root: data.root, path: str(data.path) ?? "", entries,
    total: num(data.total) ?? entries.length, offset: num(data.offset) ?? 0,
    nextCursor: num(data.nextCursor), hiddenCount: num(data.hiddenCount) ?? 0,
  };
}

export function parseSearchResult(data: unknown): ProjectSearchResult {
  if (!record(data) || data.ok !== true || typeof data.root !== "string") {
    return { ok: false, error: (record(data) && str(data.error)) || "list_failed", detail: (record(data) && str(data.detail)) || undefined };
  }
  const entries: ProjectSearchEntry[] = [];
  for (const item of list(data.entries)) {
    if (!record(item)) continue;
    const name = str(item.name);
    const path = str(item.path);
    if (!name || !path) continue;
    entries.push({ name, path, dir: str(item.dir) ?? "", ...(item.sensitive === true ? { sensitive: true } : {}) });
  }
  return { ok: true, root: data.root, query: str(data.query) ?? "", entries, incomplete: data.incomplete === true, truncated: data.truncated === true };
}

// ── request client ──────────────────────────────────────────────────────────
let clientSequence = 0;
type ProjectTreeOp = { op: "list"; path: string; cursor?: number; showHidden: boolean } | { op: "search"; query: string; showHidden: boolean };
export type ProjectTreeClient = {
  request: (scope: ProjectTreeScope, op: ProjectTreeOp) => Promise<unknown>;
  accept: (data: unknown) => void;
  clear: () => void;
};

export function createProjectTreeClient(send: (request: ProjectTreeRequest) => void, timeoutMs = 15_000): ProjectTreeClient {
  const clientId = ++clientSequence;
  let sequence = 0;
  const pending = new Map<string, { resolve: (data: unknown) => void; timer: ReturnType<typeof setTimeout> }>();
  return {
    request(scope, op) {
      const requestId = `project-tree-${clientId}-${++sequence}`;
      return new Promise((resolve) => {
        const timer = setTimeout(() => {
          pending.delete(requestId);
          resolve({ ok: false, error: "timeout" });
        }, timeoutMs);
        pending.set(requestId, { resolve, timer });
        try {
          send({ version: 1, requestId, threadId: scope.threadId, ...(scope.project ? { project: scope.project } : {}), ...op });
        } catch {
          clearTimeout(timer);
          pending.delete(requestId);
          resolve({ ok: false, error: "send_failed" });
        }
      });
    },
    accept(data) {
      if (!record(data) || typeof data.requestId !== "string") return;
      const entry = pending.get(data.requestId);
      if (!entry) return;
      pending.delete(data.requestId);
      clearTimeout(entry.timer);
      entry.resolve(data);
    },
    clear() {
      for (const [id, entry] of pending) {
        clearTimeout(entry.timer);
        entry.resolve({ ok: false, error: "closed" });
        pending.delete(id);
      }
    },
  };
}

// ── store ───────────────────────────────────────────────────────────────────
export type DirState = {
  status: "loading" | "ready" | "error";
  entries: ProjectEntry[];
  total: number;
  nextCursor: number | null;
  hiddenCount: number;
  loadingMore?: boolean;
  error?: string;
};
export type SearchState = {
  query: string;
  status: "loading" | "ready" | "error";
  entries: ProjectSearchEntry[];
  incomplete: boolean;
  truncated: boolean;
  error?: string;
};
export type ProjectState = {
  root: string | null;
  dirs: ReadonlyMap<string, DirState>;
  expanded: ReadonlySet<string>;
  showHidden: boolean;
  search: SearchState | null;
  /** 0.5.8.9046: the folder a reference asked to show; `seq` changes on every request. */
  focus?: { path: string; seq: number };
};

const EMPTY_PROJECT: ProjectState = { root: null, dirs: new Map(), expanded: new Set(), showHidden: false, search: null };
/** Deepest folder a reference may unfold (one list request per level not yet loaded). */
export const REVEAL_MAX_DEPTH = 32;

export type ProjectTreeStore = ReturnType<typeof createProjectTreeStore>;

export function createProjectTreeStore(client: Pick<ProjectTreeClient, "request">) {
  const projects = new Map<string, ProjectState>();
  const listeners = new Set<() => void>();
  // Replies for a directory request that has since been replaced are dropped.
  const tickets = new Map<string, number>();
  let ticketSequence = 0;
  let focusSequence = 0;
  const key = (scope: ProjectTreeScope) => scope.project ?? "";
  const get = (project: string | undefined) => projects.get(project ?? "") ?? EMPTY_PROJECT;
  const set = (project: string, update: (state: ProjectState) => ProjectState) => {
    projects.set(project, update(projects.get(project) ?? EMPTY_PROJECT));
    for (const listener of listeners) listener();
  };
  const setDir = (project: string, path: string, update: (dir: DirState | undefined) => DirState | undefined) =>
    set(project, (state) => {
      const dirs = new Map(state.dirs);
      const next = update(dirs.get(path));
      if (next) dirs.set(path, next); else dirs.delete(path);
      return { ...state, dirs };
    });

  function load(scope: ProjectTreeScope, path: string, more = false) {
    const project = key(scope);
    if (!scope.project) return;
    const state = get(project);
    const current = state.dirs.get(path);
    if (more && (!current || current.nextCursor === null || current.loadingMore)) return;
    const ticketKey = `${project}\u0000${path}`;
    const ticket = ++ticketSequence;
    tickets.set(ticketKey, ticket);
    const showHidden = state.showHidden;
    setDir(project, path, (dir) => more && dir
      ? { ...dir, loadingMore: true }
      : { status: "loading", entries: dir?.entries ?? [], total: dir?.total ?? 0, nextCursor: null, hiddenCount: dir?.hiddenCount ?? 0 });
    const cursor = more ? current!.nextCursor! : undefined;
    void client.request(scope, { op: "list", path, showHidden, ...(cursor !== undefined ? { cursor } : {}) }).then((data) => {
      if (tickets.get(ticketKey) !== ticket || get(project).showHidden !== showHidden) return;
      tickets.delete(ticketKey);
      const result = parseListResult(data);
      if (!result.ok) {
        // A directory that disappeared (moved, deleted) collapses on refresh.
        if (path && (result.error === "not_found" || result.error === "not_a_directory")) {
          set(project, (s) => {
            const dirs = new Map(s.dirs);
            const expanded = new Set(s.expanded);
            for (const name of [...dirs.keys()]) if (name === path || name.startsWith(`${path}/`)) dirs.delete(name);
            for (const name of [...expanded]) if (name === path || name.startsWith(`${path}/`)) expanded.delete(name);
            return { ...s, dirs, expanded };
          });
          return;
        }
        setDir(project, path, (dir) => ({ status: "error", entries: more ? dir?.entries ?? [] : [], total: dir?.total ?? 0,
          nextCursor: more ? dir?.nextCursor ?? null : null, hiddenCount: dir?.hiddenCount ?? 0, error: result.error }));
        return;
      }
      set(project, (s) => {
        const dirs = new Map(s.dirs);
        const previous = dirs.get(path);
        let entries = result.entries;
        if (more && previous) {
          const seen = new Set(previous.entries.map((e) => e.path));
          entries = previous.entries.concat(result.entries.filter((e) => !seen.has(e.path)));
        }
        dirs.set(path, { status: "ready", entries, total: result.total, nextCursor: result.nextCursor, hiddenCount: result.hiddenCount });
        return { ...s, root: result.root, dirs };
      });
    });
  }

  return {
    get,
    subscribe(listener: () => void) {
      listeners.add(listener);
      return () => { listeners.delete(listener); };
    },
    /** Loads the root the first time the tab shows a project. */
    ensure(scope: ProjectTreeScope) {
      if (scope.project && !get(scope.project).dirs.has("")) load(scope, "");
    },
    toggle(scope: ProjectTreeScope, path: string) {
      const project = key(scope);
      const state = get(project);
      const open = !state.expanded.has(path);
      set(project, (s) => {
        const expanded = new Set(s.expanded);
        if (open) expanded.add(path); else expanded.delete(path);
        return { ...s, expanded };
      });
      if (open && !state.dirs.has(path)) load(scope, path);
    },
    loadMore(scope: ProjectTreeScope, path: string) { load(scope, path, true); },
    /**
     * 0.5.8.9046: unfold the tree down to `relPath` (project-relative, "" = root) and
     * ask the tab to scroll to it. Each level not loaded yet is listed once, all at
     * once (at most REVEAL_MAX_DEPTH). A dot folder turns on "Show hidden". False when
     * the path is not a project folder path.
     */
    reveal(scope: ProjectTreeScope, relPath: string): boolean {
      if (!scope.project) return false;
      const rel = relPath.replace(/\/+$/, "");
      if (rel.startsWith("/") || /^[A-Za-z]:/.test(rel)) return false;
      const parts = rel ? rel.split("/") : [];
      if (parts.length > REVEAL_MAX_DEPTH || parts.some((part) => !part || part === "." || part === "..")) return false;
      const project = key(scope);
      if (parts.some((part) => part.startsWith(".")) && !get(project).showHidden) {
        set(project, (s) => ({ ...s, showHidden: true, dirs: new Map() }));
      }
      const prefixes = parts.map((_, i) => parts.slice(0, i + 1).join("/"));
      set(project, (s) => {
        const expanded = new Set(s.expanded);
        for (const prefix of prefixes) expanded.add(prefix);
        return { ...s, expanded, search: null, focus: { path: rel, seq: ++focusSequence } };
      });
      // Also relists folders that were open before "Show hidden" cleared the cache.
      const state = get(project);
      for (const path of ["", ...state.expanded]) {
        if (!state.dirs.has(path) && (path === "" || reachable(state, path))) load(scope, path);
      }
      return true;
    },
    /** Reloads `paths` (default: every loaded directory still reachable from the root). */
    refresh(scope: ProjectTreeScope, paths?: Iterable<string>) {
      const state = get(scope.project);
      const targets = paths ? [...paths] : [...state.dirs.keys()].filter((path) => path === "" || reachable(state, path));
      for (const path of targets) if (state.dirs.has(path)) load(scope, path);
      if (!paths && !state.dirs.has("")) load(scope, "");
    },
    setShowHidden(scope: ProjectTreeScope, showHidden: boolean) {
      const project = key(scope);
      if (get(project).showHidden === showHidden) return;
      const keep = get(project);
      set(project, (s) => ({ ...s, showHidden, dirs: new Map() }));
      for (const path of ["", ...keep.expanded]) if (path === "" || reachable(keep, path)) load(scope, path);
    },
    search(scope: ProjectTreeScope, query: string) {
      const project = key(scope);
      const trimmed = query.trim();
      const ticketKey = `${project}\u0000?search`;
      const ticket = ++ticketSequence;
      tickets.set(ticketKey, ticket);
      if (!trimmed || !scope.project) {
        if (get(project).search !== null) set(project, (s) => ({ ...s, search: null }));
        return;
      }
      const showHidden = get(project).showHidden;
      set(project, (s) => ({ ...s, search: { query: trimmed, status: "loading", entries: s.search?.entries ?? [], incomplete: false, truncated: false } }));
      void client.request(scope, { op: "search", query: trimmed, showHidden }).then((data) => {
        if (tickets.get(ticketKey) !== ticket) return;
        tickets.delete(ticketKey);
        const result = parseSearchResult(data);
        set(project, (s) => ({
          ...s,
          ...(result.ok ? { root: s.root ?? result.root } : {}),
          search: result.ok
            ? { query: trimmed, status: "ready", entries: result.entries, incomplete: result.incomplete, truncated: result.truncated }
            : { query: trimmed, status: "error", entries: [], incomplete: false, truncated: false, error: result.error },
        }));
      });
    },
  };
}

/** A directory is shown when all of its ancestors are expanded. */
function reachable(state: ProjectState, path: string): boolean {
  const parts = path.split("/");
  for (let i = 1; i <= parts.length; i++) if (!state.expanded.has(parts.slice(0, i).join("/"))) return false;
  return true;
}

// ── flattening and windowing ────────────────────────────────────────────────
export type TreeRow =
  | { kind: "entry"; key: string; depth: number; entry: ProjectEntry; expanded: boolean }
  | { kind: "loading"; key: string; depth: number; dir: string }
  | { kind: "error"; key: string; depth: number; dir: string; error?: string }
  | { kind: "more"; key: string; depth: number; dir: string; remaining: number; loading: boolean }
  | { kind: "hidden"; key: string; depth: number; dir: string; count: number };

const flattenCache = new WeakMap<ProjectState, TreeRow[]>();

export function flattenTree(state: ProjectState): TreeRow[] {
  const cached = flattenCache.get(state);
  if (cached) return cached;
  const rows: TreeRow[] = [];
  const walk = (path: string, depth: number) => {
    const dir = state.dirs.get(path);
    if (!dir || (dir.status === "loading" && dir.entries.length === 0)) {
      rows.push({ kind: "loading", key: `loading:${path}`, depth, dir: path });
      return;
    }
    if (dir.status === "error" && dir.entries.length === 0) {
      rows.push({ kind: "error", key: `error:${path}`, depth, dir: path, error: dir.error });
      return;
    }
    for (const entry of dir.entries) {
      const open = entry.type === "dir" && state.expanded.has(entry.path);
      rows.push({ kind: "entry", key: entry.path, depth, entry, expanded: open });
      if (open) walk(entry.path, depth + 1);
    }
    if (dir.nextCursor !== null) {
      rows.push({ kind: "more", key: `more:${path}`, depth, dir: path,
        remaining: Math.max(0, dir.total - dir.entries.length), loading: dir.loadingMore === true });
    }
    if (dir.status === "error") rows.push({ kind: "error", key: `error:${path}`, depth, dir: path, error: dir.error });
    if (dir.hiddenCount > 0) rows.push({ kind: "hidden", key: `hidden:${path}`, depth, dir: path, count: dir.hiddenCount });
  };
  walk("", 0);
  flattenCache.set(state, rows);
  return rows;
}

/** Rows [start, end) to render for a fixed row height, plus `overscan` rows each side. */
export function visibleRange(count: number, rowHeight: number, scrollTop: number, viewportHeight: number, overscan = 8) {
  if (count <= 0 || rowHeight <= 0) return { start: 0, end: 0 };
  const first = Math.floor(Math.max(0, scrollTop) / rowHeight);
  const visible = Math.ceil(Math.max(0, viewportHeight) / rowHeight) + 1;
  const start = Math.max(0, Math.min(count - 1, first) - overscan);
  const end = Math.min(count, first + visible + overscan);
  return { start, end: Math.max(start, end) };
}

// ── paths ───────────────────────────────────────────────────────────────────
const slashes = (path: string) => path.replace(/\\/g, "/");

/** `path` relative to the project (absolute under `root`/`project`, or already relative); null outside. */
export function projectRelative(path: string, roots: Array<string | null | undefined>): string | null {
  const clean = slashes(path).replace(/^\.\//, "");
  const absolute = clean.startsWith("/") || /^[A-Za-z]:/.test(clean);
  if (!absolute) return clean.split("/").some((part) => part === "..") ? null : clean.replace(/\/+$/, "");
  for (const root of roots) {
    if (!root) continue;
    const base = slashes(root).replace(/\/+$/, "");
    if (clean === base) return "";
    if (clean.startsWith(`${base}/`)) return clean.slice(base.length + 1).replace(/\/+$/, "");
  }
  return null;
}

/**
 * Directories to reload after a turn changed `files`: for each file, its directory
 * when loaded, else the nearest loaded ancestor (a new folder shows up in its parent).
 */
export function dirsToRefresh(files: readonly string[], state: ProjectState, project?: string): string[] {
  const out = new Set<string>();
  for (const file of files) {
    const rel = projectRelative(file, [state.root, project]);
    if (rel === null || rel === "") continue;
    const parts = rel.split("/");
    parts.pop();
    for (let i = parts.length; i >= 0; i--) {
      const dir = parts.slice(0, i).join("/");
      if (state.dirs.has(dir)) { out.add(dir); break; }
    }
  }
  return [...out];
}

export const joinProjectPath = (root: string, rel: string) => (rel ? `${root.replace(/\/+$/, "")}/${rel}` : root);
