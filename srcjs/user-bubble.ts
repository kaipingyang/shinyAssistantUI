// 0.5.8.9012: long user message bubbles start collapsed (first lines + fade +
// Show more). Collapsing is decided from the text, never measured, so a row never
// changes height after the windowed list measured it; only a click (or a history
// search jump) expands. Expansion lives in memory per conversation.
import { createContext, useCallback, useContext, useState, useSyncExternalStore } from "react";

export const USER_BUBBLE_MAX_LINES = 10;
export const USER_BUBBLE_MAX_CHARS = 800;
/** Lines shown while collapsed. */
export const USER_BUBBLE_PREVIEW_LINES = 6;

export function userBubbleCollapsible(text: string): boolean {
  if (text.length > USER_BUBBLE_MAX_CHARS) return true;
  let lines = 1;
  for (let i = 0; i < text.length; i++) {
    if (text.charCodeAt(i) === 10 && ++lines > USER_BUBBLE_MAX_LINES) return true;
  }
  return false;
}

/** Joined text of a message's text parts. */
export function userMessageText(content: readonly unknown[]): string {
  let out = "";
  for (const part of content) {
    const p = part as { type?: unknown; text?: unknown } | null;
    if (p && p.type === "text" && typeof p.text === "string") out += (out ? "\n" : "") + p.text;
  }
  return out;
}

export type UserBubbleStore = {
  isExpanded: (messageId: string) => boolean;
  setExpanded: (messageId: string, expanded: boolean) => void;
  subscribe: (listener: () => void) => () => void;
};

export function createUserBubbleStore(): UserBubbleStore {
  const expanded = new Set<string>();
  const listeners = new Set<() => void>();
  return {
    isExpanded: (id) => expanded.has(id),
    setExpanded: (id, next) => {
      if (expanded.has(id) === next) return;
      if (next) expanded.add(id); else expanded.delete(id);
      for (const l of [...listeners]) l();
    },
    subscribe: (listener) => {
      listeners.add(listener);
      return () => { listeners.delete(listener); };
    },
  };
}

/** One store per conversation (the message list creates a new one per thread). */
export const UserBubbleContext = createContext<UserBubbleStore | null>(null);

/** [expanded, setExpanded]; outside a list it falls back to local state. */
export function useUserBubbleExpanded(messageId: string): [boolean, (next: boolean) => void] {
  const store = useContext(UserBubbleContext);
  const [local, setLocal] = useState(false);
  const subscribe = useCallback(
    (l: () => void) => (store ? store.subscribe(l) : () => {}),
    [store],
  );
  const shared = useSyncExternalStore(
    subscribe,
    () => (store ? store.isExpanded(messageId) : false),
    () => false,
  );
  const set = useCallback(
    (next: boolean) => (store ? store.setExpanded(messageId, next) : setLocal(next)),
    [store, messageId],
  );
  return [store ? shared : local, set];
}
