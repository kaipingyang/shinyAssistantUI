import { useCallback, useSyncExternalStore } from "react";

export type FileReferenceScope = { threadId: string; project?: string };
export type FileReferenceRequest = FileReferenceScope & {
  version: 1;
  requestId: string;
  paths: string[];
};
/** 0.5.8.9046: a confirmed folder; `projectPath` (relative, "" = root) only inside the project. */
export type DirReference = { path: string; projectPath?: string };
type FileReferenceResult = { path: string; resolvedPath: string | null; kind?: "file" | "dir"; projectPath?: string };
type Entry = {
  scope: FileReferenceScope;
  path: string;
  resolved: string | null | undefined;
  /** Set when R confirmed a folder; `resolved` then stays for the cache but file readers get null. */
  dir?: DirReference;
  checked: boolean;
  listeners: Set<() => void>;
};
export type FileReferenceClient = ReturnType<typeof createFileReferenceClient>;
export type FileReferenceView = FileReferenceScope & {
  client: FileReferenceClient;
  candidate(path: string): string;
};

let clientSequence = 0;
const keyFor = (scope: FileReferenceScope, path: string) =>
  JSON.stringify([scope.threadId, scope.project ?? "", path]);
const validPath = (value: unknown): value is string =>
  typeof value === "string" && value.length > 0 && value.length <= 4096 && !/[\0\r\n]/.test(value);
const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);
const validProjectPath = (value: unknown): value is string =>
  typeof value === "string" && value.length <= 4096 && !/[\0\r\n]/.test(value) &&
  !value.startsWith("/") && !value.split("/").includes("..");

export function createFileReferenceClient(send: (request: FileReferenceRequest) => void) {
  const clientId = ++clientSequence;
  const entries = new Map<string, Entry>();
  const queued = new Set<Entry>();
  let sequence = 0;
  let batchTimer: ReturnType<typeof setTimeout> | undefined;
  let inFlight: {
    request: FileReferenceRequest; entries: Entry[]; timeout: ReturnType<typeof setTimeout>;
  } | undefined;
  const notify = (entry: Entry) => { for (const listener of entry.listeners) listener(); };
  const trim = () => {
    for (const [key, entry] of entries) {
      if (entries.size <= 256) break;
      if (!entry.listeners.size && !queued.has(entry) && !inFlight?.entries.includes(entry)) entries.delete(key);
    }
  };
  const schedule = () => {
    if (batchTimer !== undefined || inFlight || !queued.size) return;
    batchTimer = setTimeout(flush, 25);
  };
  const finish = (results?: FileReferenceResult[]) => {
    if (!inFlight) return;
    const batch = inFlight;
    clearTimeout(batch.timeout);
    inFlight = undefined;
    const resolved = new Map(results?.map((result) => [result.path, result]));
    for (const entry of batch.entries) {
      if (results) {
        const result = resolved.get(entry.path);
        entry.resolved = result?.resolvedPath ?? null;
        const dir = result?.kind === "dir" && entry.resolved ? entry.resolved : null;
        if (!dir) entry.dir = undefined;
        else if (entry.dir?.path !== dir || entry.dir.projectPath !== result?.projectPath) {
          entry.dir = result?.projectPath !== undefined ? { path: dir, projectPath: result.projectPath } : { path: dir };
        }
      }
      entry.checked = true;
      notify(entry);
    }
    trim();
    schedule();
  };
  function flush() {
    batchTimer = undefined;
    if (inFlight) return;
    const first = queued.values().next().value as Entry | undefined;
    if (!first) return;
    const batch: Entry[] = [];
    for (const entry of queued) {
      if (entry.scope.threadId !== first.scope.threadId || entry.scope.project !== first.scope.project) continue;
      queued.delete(entry);
      if (entry.listeners.size) batch.push(entry);
      if (batch.length === 32) break;
    }
    if (!batch.length) { schedule(); return; }
    const request: FileReferenceRequest = {
      version: 1, requestId: `file-ref-${clientId}-${++sequence}`,
      ...first.scope, paths: batch.map((entry) => entry.path),
    };
    inFlight = {
      request, entries: batch,
      timeout: setTimeout(() => {
        console.warn("[shinyAssistantUI] File reference check timed out; keeping the previous confirmation state.");
        finish();
      }, 5000),
    };
    try { send(request); } catch (error) {
      console.warn("[shinyAssistantUI] Unable to request file reference confirmation.", error);
      finish();
    }
  }
  return {
    getSnapshot(scope: FileReferenceScope, path: string): string | null {
      const entry = entries.get(keyFor(scope, path));
      return entry?.dir ? null : entry?.resolved ?? null;
    },
    /** 0.5.8.9046: the confirmed folder (same object until it changes), or null. */
    getDirSnapshot(scope: FileReferenceScope, path: string): DirReference | null {
      return entries.get(keyFor(scope, path))?.dir ?? null;
    },
    subscribe(scope: FileReferenceScope, path: string, listener: () => void) {
      if (!validPath(path)) return () => {};
      const key = keyFor(scope, path);
      let entry = entries.get(key);
      if (!entry) {
        entry = {
          scope: { threadId: scope.threadId, project: scope.project },
          path, resolved: undefined, checked: false, listeners: new Set(),
        };
      }
      entries.delete(key);
      entries.set(key, entry);
      entry.listeners.add(listener);
      if (!entry.checked && !inFlight?.entries.includes(entry)) queued.add(entry);
      trim();
      schedule();
      return () => {
        entry.listeners.delete(listener);
        if (!entry.listeners.size) queued.delete(entry);
        if (inFlight && inFlight.entries.every((item) => !item.listeners.size)) {
          clearTimeout(inFlight.timeout);
          inFlight = undefined;
          schedule();
        }
        if (!queued.size && batchTimer !== undefined) {
          clearTimeout(batchTimer);
          batchTimer = undefined;
        }
        trim();
      };
    },
    accept(data: unknown) {
      if (!inFlight || !record(data) || data.requestId !== inFlight.request.requestId ||
          data.threadId !== inFlight.request.threadId) return;
      const expected = new Set(inFlight.request.paths);
      const results: FileReferenceResult[] = [];
      if (data.version === 1 && Array.isArray(data.files) && data.files.length === expected.size) {
        for (const file of data.files) {
          if (!record(file) || typeof file.path !== "string" || !expected.delete(file.path) ||
              (file.resolvedPath !== null && !validPath(file.resolvedPath)) ||
              (file.kind !== undefined && file.kind !== "file" && file.kind !== "dir") ||
              (file.projectPath !== undefined && !validProjectPath(file.projectPath))) break;
          results.push({
            path: file.path, resolvedPath: file.resolvedPath,
            ...(file.kind === "dir" ? { kind: "dir" as const } : {}),
            ...(file.kind === "dir" && typeof file.projectPath === "string" ? { projectPath: file.projectPath } : {}),
          });
        }
      }
      if (results.length !== inFlight.request.paths.length) {
        console.warn("[shinyAssistantUI] Invalid file reference confirmation; keeping the previous confirmation state.");
        finish();
        return;
      }
      finish(results);
    },
    invalidate(threadId?: string) {
      if (inFlight && (!threadId || inFlight.request.threadId === threadId)) {
        clearTimeout(inFlight.timeout);
        inFlight = undefined;
      }
      for (const entry of entries.values()) {
        if (threadId && entry.scope.threadId !== threadId) continue;
        entry.checked = false;
        if (entry.listeners.size) queued.add(entry);
        notify(entry);
      }
      schedule();
    },
    clear() {
      if (batchTimer !== undefined) clearTimeout(batchTimer);
      if (inFlight) clearTimeout(inFlight.timeout);
      batchTimer = undefined;
      inFlight = undefined;
      queued.clear();
      entries.clear();
    },
  };
}

export function useResolvedFileReference(view: FileReferenceView | undefined, path: string | undefined) {
  const client = view?.client;
  const threadId = view?.threadId;
  const project = view?.project;
  const candidate = path && view ? view.candidate(path) : undefined;
  const subscribe = useCallback((listener: () => void) =>
    client && threadId && candidate
      ? client.subscribe({ threadId, project }, candidate, listener)
      : () => {}, [client, threadId, project, candidate]);
  const snapshot = useCallback(() =>
    client && threadId && candidate ? client.getSnapshot({ threadId, project }, candidate) : null,
  [client, threadId, project, candidate]);
  return useSyncExternalStore(subscribe, snapshot, snapshot);
}

/** 0.5.8.9046: the confirmed folder for an inline folder candidate, or null. */
export function useResolvedDirReference(view: FileReferenceView | undefined, path: string | undefined): DirReference | null {
  const client = view?.client;
  const threadId = view?.threadId;
  const project = view?.project;
  const subscribe = useCallback((listener: () => void) =>
    client && threadId && path
      ? client.subscribe({ threadId, project }, path, listener)
      : () => {}, [client, threadId, project, path]);
  const snapshot = useCallback(() =>
    client && threadId && path ? client.getDirSnapshot({ threadId, project }, path) : null,
  [client, threadId, project, path]);
  return useSyncExternalStore(subscribe, snapshot, snapshot);
}
