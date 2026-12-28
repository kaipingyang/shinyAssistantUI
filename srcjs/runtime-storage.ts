// localStorage persistence of useShinyRuntime (runtime.ts): threads, archived threads,
// messages and A2UI checkpoints, keyed per widget input id. Every function is a no-op
// when `enabled` is false (server/none persistence). Moved out of runtime.ts unchanged
// (0.5.9.9017); the keys must stay byte-identical.
import type { ExternalStoreThreadData, ThreadMessageLike } from "@assistant-ui/core";
import { markStaleToolCalls, storageKey, stripAttachmentData } from "./helpers";
import type { A2uiCheckpoint } from "./a2ui/protocol";
import { boundBrowserMessages } from "./message-repository";

// ── 持久化 key ──────────────────────────────────────────────────────────────

export function loadThreads(inputId: string, enabled: boolean): ExternalStoreThreadData<"regular">[] {
  if (!enabled) return [];
  try {
    const raw = localStorage.getItem(storageKey(inputId, "threads"));
    return raw ? JSON.parse(raw) : [];
  } catch {
    return [];
  }
}

export function saveThreads(inputId: string, enabled: boolean, threads: ExternalStoreThreadData<"regular">[]) {
  if (!enabled) return;
  try {
    localStorage.setItem(storageKey(inputId, "threads"), JSON.stringify(threads));
  } catch (e) {
    console.warn("[shinyAssistantUI] saveThreads failed:", e);
  }
}

export function loadArchivedThreads(inputId: string, enabled: boolean): ExternalStoreThreadData<"archived">[] {
  if (!enabled) return [];
  try {
    const raw = localStorage.getItem(storageKey(inputId, "archived"));
    return raw ? JSON.parse(raw) : [];
  } catch {
    return [];
  }
}

export function saveArchivedThreads(inputId: string, enabled: boolean, threads: ExternalStoreThreadData<"archived">[]) {
  if (!enabled) return;
  try {
    localStorage.setItem(storageKey(inputId, "archived"), JSON.stringify(threads));
  } catch (e) {
    console.warn("[shinyAssistantUI] saveArchivedThreads failed:", e);
  }
}

// 把所有未完成（result === undefined）的 tool-call part 标记为中断。
// markStaleToolCalls 已抽到 ./helpers，此处仅保留 localStorage 读写包装。

export function loadMessages(inputId: string, enabled: boolean, threadId: string): ThreadMessageLike[] {
  if (!enabled) return [];
  try {
    const raw = localStorage.getItem(storageKey(inputId, `msgs:${threadId}`));
    if (!raw) return [];
    const msgs = JSON.parse(raw) as ThreadMessageLike[];
    // Any tool-call part without a result is stale (session ended mid-run) — mark as interrupted
    return boundBrowserMessages(
      markStaleToolCalls(msgs, "Session ended").messages,
    );
  } catch {
    return [];
  }
}

// 落盘前剥离附件大体积 base64 data（stripAttachmentData 已抽到 ./helpers）。
export function saveMessages(inputId: string, enabled: boolean, threadId: string, msgs: ThreadMessageLike[]) {
  if (!enabled) return;
  try {
    const slim = stripAttachmentData(boundBrowserMessages(msgs));
    localStorage.setItem(storageKey(inputId, `msgs:${threadId}`), JSON.stringify(slim));
  } catch (e) {
    // 配额超限等：不再完全静默，至少告警（数据仅当前会话内存可见，刷新丢失）
    console.warn(`[shinyAssistantUI] saveMessages failed (thread ${threadId}):`, e);
  }
}

export function deleteMessages(inputId: string, enabled: boolean, threadId: string) {
  if (!enabled) return;
  try {
    localStorage.removeItem(storageKey(inputId, `msgs:${threadId}`));
  } catch {}
}

export function loadA2uiCheckpoint(inputId: string, enabled: boolean, threadId: string): unknown {
  if (!enabled) return undefined;
  try {
    const raw = localStorage.getItem(storageKey(inputId, `a2ui-checkpoint:${threadId}`));
    return raw ? JSON.parse(raw) : undefined;
  } catch {
    return undefined;
  }
}

export function saveA2uiCheckpoint(
  inputId: string,
  enabled: boolean,
  threadId: string,
  checkpoint: A2uiCheckpoint | undefined,
) {
  if (!enabled || !checkpoint) return;
  try {
    localStorage.setItem(
      storageKey(inputId, `a2ui-checkpoint:${threadId}`),
      JSON.stringify(checkpoint),
    );
  } catch (error) {
    console.warn(`[shinyAssistantUI] save A2UI checkpoint failed (thread ${threadId}):`, error);
  }
}

export function pruneStoredMessages(inputId: string, enabled: boolean, retainedIds: ReadonlySet<string>) {
  if (!enabled) return;
  try {
    const prefix = storageKey(inputId, "msgs:");
    const victims: string[] = [];
    for (let index = 0; index < localStorage.length; index += 1) {
      const key = localStorage.key(index);
      if (!key?.startsWith(prefix)) continue;
      if (!retainedIds.has(key.slice(prefix.length))) victims.push(key);
    }
    for (const key of victims) localStorage.removeItem(key);
  } catch {}
}
