// 0.5.9.9011: per-thread queue of messages waiting for the current reply to end
// (composer Queue button, sends while a run is active, recovery continuations).
// The runtime reads and changes it without re-rendering; the queued list above
// the composer subscribes to one thread through useQueuedMessages(). Each change
// replaces that thread's array, so a snapshot stays the same object until the
// thread's queue really changes (typing never touches it).
import { useCallback, useSyncExternalStore } from "react";
import type { AutoContinueKind } from "./bridge";

export type QueuedMessage = {
  id: string;
  text: string;
  sendText: string;
  project?: string;
  continuationKind?: AutoContinueKind;
};
export type QueuedMessageInput = Omit<QueuedMessage, "id">;

const EMPTY: readonly QueuedMessage[] = Object.freeze([]);

export type MessageQueueStore = {
  get: (threadId: string) => readonly QueuedMessage[];
  size: (threadId: string) => number;
  push: (threadId: string, item: QueuedMessageInput | QueuedMessage) => QueuedMessage;
  unshift: (threadId: string, item: QueuedMessageInput | QueuedMessage) => QueuedMessage;
  shift: (threadId: string) => QueuedMessage | undefined;
  remove: (threadId: string, id: string) => QueuedMessage | undefined;
  delete: (threadId: string) => void;
  clear: () => void;
  subscribe: (listener: () => void) => () => void;
};

export function createMessageQueueStore(): MessageQueueStore {
  const queues = new Map<string, readonly QueuedMessage[]>();
  const listeners = new Set<() => void>();
  let seq = 0;
  const notify = () => { for (const listener of Array.from(listeners)) listener(); };
  const write = (threadId: string, next: readonly QueuedMessage[]) => {
    if (next.length === 0) queues.delete(threadId);
    else queues.set(threadId, next);
    notify();
  };
  const withId = (item: QueuedMessageInput | QueuedMessage): QueuedMessage =>
    "id" in item && typeof item.id === "string" && item.id
      ? item as QueuedMessage
      : { ...item, id: `queued-${++seq}` };
  return {
    get: (threadId) => queues.get(threadId) ?? EMPTY,
    size: (threadId) => queues.get(threadId)?.length ?? 0,
    push: (threadId, item) => {
      const entry = withId(item);
      write(threadId, [...(queues.get(threadId) ?? EMPTY), entry]);
      return entry;
    },
    unshift: (threadId, item) => {
      const entry = withId(item);
      write(threadId, [entry, ...(queues.get(threadId) ?? EMPTY)]);
      return entry;
    },
    shift: (threadId) => {
      const current = queues.get(threadId);
      if (!current?.length) return undefined;
      write(threadId, current.slice(1));
      return current[0];
    },
    remove: (threadId, id) => {
      const current = queues.get(threadId);
      const index = current?.findIndex((item) => item.id === id) ?? -1;
      if (!current || index < 0) return undefined;
      write(threadId, current.filter((_, i) => i !== index));
      return current[index];
    },
    delete: (threadId) => {
      if (!queues.has(threadId)) return;
      write(threadId, EMPTY);
    },
    clear: () => {
      if (queues.size === 0) return;
      queues.clear();
      notify();
    },
    subscribe: (listener) => {
      listeners.add(listener);
      return () => { listeners.delete(listener); };
    },
  };
}

/** Text put back in the composer when a queued message is edited. */
export function composerTextWithQueued(current: string, queued: string): string {
  return current.trim() ? `${current.replace(/\s+$/, "")}\n${queued}` : queued;
}

export function useQueuedMessages(
  store: MessageQueueStore | undefined, threadId: string | undefined,
): readonly QueuedMessage[] {
  const subscribe = useCallback(
    (listener: () => void) => store ? store.subscribe(listener) : () => undefined,
    [store],
  );
  const read = () => (store && threadId ? store.get(threadId) : EMPTY);
  return useSyncExternalStore(subscribe, read, read);
}
