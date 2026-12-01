import { createContext, useContext, useSyncExternalStore } from "react";
import { normalizeThreadSearch } from "./thread-search";

/**
 * OPT-008 (Plan 182): jump from a sidebar search hit to the matching message.
 *
 * Scope is deliberately honest: the sidebar still matches only loaded titles and
 * previews (Plan 151 — no per-key R requests, no content index of unloaded
 * sessions). After the session opens, its loaded page(s) are scanned for the same
 * normalized query; a bounded number of older pages may be requested through the
 * existing "Load older messages" path. Nothing found → a transient notice.
 */
export const JUMP_HIGHLIGHT_MS = 2500;
export const JUMP_NOTICE_MS = 4000;
export const JUMP_MAX_OLDER_PAGES = 4;
export const JUMP_TIMEOUT_MS = 30_000;

export type MessageJumpRequest = {
  readonly threadId: string;
  readonly query: string;
  readonly token: number;
  readonly deadline: number;
};

export type MessageJumpStore = {
  request(threadId: string, query: string): void;
  current(threadId: string): MessageJumpRequest | null;
  settle(threadId: string, token: number): boolean;
  subscribe(listener: () => void): () => void;
};

export function createMessageJumpStore(now: () => number = Date.now): MessageJumpStore {
  let pending: MessageJumpRequest | null = null;
  let serial = 0;
  const listeners = new Set<() => void>();
  const notify = () => { for (const listener of listeners) listener(); };
  return {
    request(threadId, query) {
      const normalized = normalizeThreadSearch(query);
      if (!threadId || !normalized) return;
      serial += 1;
      pending = { threadId, query: normalized, token: serial, deadline: now() + JUMP_TIMEOUT_MS };
      notify();
    },
    current(threadId) {
      if (!pending || pending.threadId !== threadId) return null;
      return now() > pending.deadline ? null : pending;
    },
    settle(threadId, token) {
      if (!pending || pending.threadId !== threadId || pending.token !== token) return false;
      pending = null;
      notify();
      return true;
    },
    subscribe(listener) {
      listeners.add(listener);
      return () => { listeners.delete(listener); };
    },
  };
}

export const MessageJumpContext = createContext<MessageJumpStore | null>(null);

const noopSubscribe = () => () => {};
/** The pending jump for `threadId`, or null (always null without a provider). */
export function useMessageJumpRequest(threadId: string | undefined): MessageJumpRequest | null {
  const store = useContext(MessageJumpContext);
  return useSyncExternalStore(
    store ? store.subscribe : noopSubscribe,
    () => (store && threadId ? store.current(threadId) : null),
    () => null,
  );
}

type JumpMessage = {
  readonly id: string;
  readonly role: string;
  readonly content: readonly unknown[];
};
const normalizedText = new WeakMap<object, string>();
const messageText = (message: JumpMessage): string => {
  const cached = normalizedText.get(message);
  if (cached !== undefined) return cached;
  const text = message.content.map((part) => {
    const value = part as { type?: unknown; text?: unknown };
    return value?.type === "text" && typeof value.text === "string" ? value.text : "";
  }).filter(Boolean).join("\n");
  const normalized = normalizeThreadSearch(text);
  normalizedText.set(message, normalized);
  return normalized;
};

/** Newest loaded user/assistant message whose text contains the normalized query. */
export function findJumpTarget(messages: readonly JumpMessage[], query: string): string | null {
  if (!query) return null;
  for (let index = messages.length - 1; index >= 0; index -= 1) {
    const message = messages[index]!;
    if (message.role !== "user" && message.role !== "assistant") continue;
    if (messageText(message).includes(query)) return message.id;
  }
  return null;
}
