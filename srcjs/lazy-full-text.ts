// Full-text lazy fetch (Plan 179 / OPT-005).
//
// Large tool arguments (JSON) and html/table/image results are useless until
// complete, unlike progressive console results. This client reuses the existing
// lazy tool-result request/chunk protocol but fetches every chunk in order and
// publishes the text only when it is complete. Completed texts are kept in a
// bounded LRU so a remounted (virtualized) card does not refetch.
import { useCallback, useEffect, useSyncExternalStore } from "react";
import type {
  LazyToolResultChunk,
  LazyToolResultDescriptor,
  LazyToolResultRequest,
} from "./lazy-tool-result";

export type LazyFullTextSnapshot = {
  text: string | null;
  loading: boolean;
  error: string | null;
  receivedBytes: number;
};

const EMPTY: LazyFullTextSnapshot = Object.freeze({
  text: null, loading: false, error: null, receivedBytes: 0,
});

type Entry = {
  descriptor: LazyToolResultDescriptor;
  active: boolean;
  parts: string[];
  received: number;
  offset: number;
  pending: LazyToolResultRequest | null;
  snapshot: LazyFullTextSnapshot;
  listeners: Set<() => void>;
};

const keyOf = (d: LazyToolResultDescriptor) => `${d.handle}::${d.generation}`;

export type LazyFullTextClient = ReturnType<typeof createLazyFullTextClient>;

export function createLazyFullTextClient(
  send: (request: LazyToolResultRequest) => void,
  options: { maxCachedBytes?: number; maxCachedEntries?: number } = {},
) {
  const maxBytes = Math.max(1, options.maxCachedBytes ?? 32 * 1024 * 1024);
  const maxEntries = Math.max(1, options.maxCachedEntries ?? 8);
  const entries = new Map<string, Entry>();
  // Completed texts, LRU by insertion order.
  const cache = new Map<string, { text: string; bytes: number }>();
  let cachedBytes = 0;
  let sequence = 0;
  const encoder = new TextEncoder();

  const evict = () => {
    while ((cachedBytes > maxBytes || cache.size > maxEntries) && cache.size > 0) {
      const [oldest, value] = cache.entries().next().value!;
      cache.delete(oldest);
      cachedBytes -= value.bytes;
      const entry = entries.get(oldest);
      if (entry && entry.snapshot.text !== null) {
        entry.snapshot = EMPTY;
        for (const listener of entry.listeners) listener();
      }
    }
  };

  const ensure = (descriptor: LazyToolResultDescriptor): Entry => {
    const key = keyOf(descriptor);
    let entry = entries.get(key);
    if (!entry) {
      const cached = cache.get(key);
      entry = {
        descriptor, active: false, parts: [], received: 0, offset: 0, pending: null,
        snapshot: cached
          ? { text: cached.text, loading: false, error: null, receivedBytes: cached.bytes }
          : EMPTY,
        listeners: new Set(),
      };
      entries.set(key, entry);
    }
    return entry;
  };

  const publish = (entry: Entry, snapshot: LazyFullTextSnapshot) => {
    entry.snapshot = snapshot;
    for (const listener of entry.listeners) listener();
  };

  const issue = (entry: Entry) => {
    const d = entry.descriptor;
    const request: LazyToolResultRequest = {
      handle: d.handle, generation: d.generation, threadId: d.threadId, toolCallId: d.toolCallId,
      requestId: `lazy-full-${Date.now()}-${++sequence}`,
      offset: entry.offset, maxBytes: d.chunkBytes,
    };
    entry.pending = request;
    send(request);
  };

  return {
    getSnapshot(descriptor: LazyToolResultDescriptor): LazyFullTextSnapshot {
      const key = keyOf(descriptor);
      const entry = entries.get(key);
      if (entry) return entry.snapshot;
      const cached = cache.get(key);
      return cached ? { text: cached.text, loading: false, error: null, receivedBytes: cached.bytes } : EMPTY;
    },

    subscribe(descriptor: LazyToolResultDescriptor, listener: () => void) {
      const entry = ensure(descriptor);
      entry.listeners.add(listener);
      return () => {
        entry.listeners.delete(listener);
        if (!entry.active && entry.listeners.size === 0) entries.delete(keyOf(descriptor));
      };
    },

    open(descriptor: LazyToolResultDescriptor) {
      const key = keyOf(descriptor);
      const entry = ensure(descriptor);
      const cached = cache.get(key);
      if (cached) {
        cache.delete(key);
        cache.set(key, cached);
        if (entry.snapshot.text === null) {
          publish(entry, { text: cached.text, loading: false, error: null, receivedBytes: cached.bytes });
        }
        return;
      }
      entry.active = true;
      if (entry.pending) return;
      entry.parts = [];
      entry.received = 0;
      entry.offset = 0;
      publish(entry, { text: null, loading: true, error: null, receivedBytes: 0 });
      issue(entry);
    },

    close(descriptor: LazyToolResultDescriptor) {
      const key = keyOf(descriptor);
      const entry = entries.get(key);
      if (!entry) return;
      entry.active = false;
      entry.pending = null;
      entry.parts = [];
      if (entry.listeners.size === 0) entries.delete(key);
    },

    accept(chunk: LazyToolResultChunk) {
      const key = `${chunk.handle}::${chunk.generation}`;
      const entry = entries.get(key);
      const pending = entry?.pending;
      if (!entry || !entry.active || !pending || chunk.requestId !== pending.requestId ||
          chunk.offset !== pending.offset || chunk.toolCallId !== pending.toolCallId ||
          chunk.threadId !== pending.threadId) return;
      entry.pending = null;
      if (typeof chunk.error === "string" && chunk.error) {
        entry.active = false;
        publish(entry, { text: null, loading: false, error: chunk.error, receivedBytes: entry.received });
        return;
      }
      if (typeof chunk.text !== "string" || typeof chunk.nextOffset !== "number" ||
          !Number.isInteger(chunk.nextOffset) || chunk.nextOffset < chunk.offset ||
          chunk.nextOffset > entry.descriptor.originalBytes) return;
      entry.parts.push(chunk.text);
      entry.received += encoder.encode(chunk.text).byteLength;
      entry.offset = chunk.nextOffset;
      const done = chunk.done === true || entry.offset >= entry.descriptor.originalBytes;
      if (!done) {
        publish(entry, { text: null, loading: true, error: null, receivedBytes: entry.received });
        issue(entry);
        return;
      }
      const text = entry.parts.join("");
      entry.parts = [];
      entry.active = false;
      cache.set(key, { text, bytes: entry.received });
      cachedBytes += entry.received;
      publish(entry, { text, loading: false, error: null, receivedBytes: entry.received });
      evict();
    },
  };
}

export function useLazyFullText(
  client: LazyFullTextClient | undefined,
  descriptor: LazyToolResultDescriptor | undefined,
  active: boolean,
): LazyFullTextSnapshot {
  const subscribe = useCallback((listener: () => void) => {
    if (!client || !descriptor) return () => {};
    return client.subscribe(descriptor, listener);
  }, [client, descriptor]);
  const getSnapshot = useCallback(
    () => (client && descriptor ? client.getSnapshot(descriptor) : EMPTY),
    [client, descriptor],
  );
  const snapshot = useSyncExternalStore(subscribe, getSnapshot, getSnapshot);
  useEffect(() => {
    if (!client || !descriptor || !active) return;
    client.open(descriptor);
  }, [client, descriptor, active]);
  return snapshot;
}
