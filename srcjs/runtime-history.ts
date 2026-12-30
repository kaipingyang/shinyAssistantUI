// The :load-thread handler of useShinyRuntime's mount-only bridge effect (runtime.ts):
// history pages from R (first page, older and newer pages, refreshes) and their
// request bookkeeping. Moved out of runtime.ts unchanged (0.5.9.9027, decouple plan
// step 11). registerLoadThreadHandler() is called inside the same effect at the same
// place, so registration order and the first-render values it closes over are
// unchanged; sendReady() stays last there. `deps` is destructured once.
import type { SetStateAction } from "react";
import type { ThreadMessageLike } from "@assistant-ui/core";
import type { ShinyBridge } from "./bridge";
import type { DesktopNotifier } from "./desktop-notify";
import type { DiagnosticsMonitor } from "./diagnostics";
import type { FileReferenceClient } from "./file-reference";
import type { AppMessageRepository } from "./message-repository";
import {
  A2uiProtocolController, classifyCanonicalPart, getCanonicalA2uiMarker, toPresentA2uiPart,
} from "./a2ui/protocol";
import { historySnapshotMetrics } from "./diagnostics";
import { mergePendingUiMessages, reuseUnchangedMessages } from "./helpers";
import {
  appendNewerPage, initPageWindow, prependOlderPage, withHeadCursor, type HistoryCursor, type PageWindow,
} from "./message-window-pages";
import { saveMessages } from "./runtime-storage";
import { windowOp, type HistoryPageState } from "./runtime-constants";

type Ref<T> = { current: T };

export type LoadThreadHandlerDeps = {
  inputId: string;
  usesClientPersistence: boolean;
  a2uiControllerRef: Ref<A2uiProtocolController | null>;
  a2uiGenerationRef: Ref<Record<string, number>>;
  currentThreadIdRef: Ref<string>;
  desktopNotifierRef: Ref<DesktopNotifier | null | undefined>;
  diagnosticsMonitorRef: Ref<DiagnosticsMonitor | null>;
  endedAgentCallsRef: Ref<Map<string, Set<string>>>;
  fileReferenceClient: Ref<FileReferenceClient>;
  historyLateRequestsRef: Ref<Map<string, { requestId: string; runSeq: number; a2uiGeneration: number }>>;
  historyNewerRequestsRef: Ref<Map<string, { requestId: string; fetch: HistoryCursor }>>;
  historyOlderFetchRef: Ref<Map<string, HistoryCursor>>;
  historyOlderRequestsRef: Ref<Map<string, string>>;
  historyReplaceRequestsRef: Ref<Map<string, { requestId: string; runSeq: number; a2uiGeneration: number }>>;
  historyRequiresRequestIdRef: Ref<Set<string>>;
  messageRepositoriesRef: Ref<Map<string, AppMessageRepository>>;
  messagesMapRef: Ref<Record<string, ThreadMessageLike[]>>;
  messageWindowsRef: Ref<Map<string, PageWindow>>;
  olderPageRetryTimers: Ref<Map<string, number>>;
  runSeqRef: Ref<Record<string, number>>;
  sessionLoadRetryTimers: Ref<Map<string, number>>;
  sessionLoadStates: Ref<Map<string, "loaded" | "loading" | "unloaded">>;
  setMessagesMap: (action: SetStateAction<Record<string, ThreadMessageLike[]>>) => void;
  clearNewerRequest: (threadId: string) => void;
  jumpToLatest: (threadId?: string) => boolean;
  snapshotPendingActionAckIds: (threadId: string) => Set<string>;
  syncA2uiMessageParts: (threadId: string) => void;
  updateHistoryPage: (threadId: string, updater: (previous: HistoryPageState) => HistoryPageState) => void;
};

/** Registers the :load-thread handler on `b` (history pages sent by R). */
export function registerLoadThreadHandler(b: ShinyBridge, deps: LoadThreadHandlerDeps): void {
  const {
    inputId, usesClientPersistence, a2uiControllerRef, a2uiGenerationRef, currentThreadIdRef,
    desktopNotifierRef, diagnosticsMonitorRef, endedAgentCallsRef, fileReferenceClient,
    historyLateRequestsRef, historyNewerRequestsRef, historyOlderFetchRef, historyOlderRequestsRef,
    historyReplaceRequestsRef, historyRequiresRequestIdRef, messageRepositoriesRef, messagesMapRef,
    messageWindowsRef, olderPageRetryTimers, runSeqRef, sessionLoadRetryTimers, sessionLoadStates,
    setMessagesMap, clearNewerRequest, jumpToLatest, snapshotPendingActionAckIds, syncA2uiMessageParts,
    updateHistoryPage,
  } = deps;

  b.onLoadThread((data) => {
    const { threadId } = data;
    const isOlderPage = data.prepend === true;
    let requestedAtRunSeq: number | undefined;
    let requestedAtA2uiGeneration: number | undefined;

    // 0.5.9.9001: a newer page (scrolling back down) arrives like an older one.
    const newerPending = historyNewerRequestsRef.current.get(threadId);
    const isNewerPage = isOlderPage && typeof data.requestId === "string" &&
      newerPending?.requestId === data.requestId;
    if (isNewerPage) {
      clearNewerRequest(threadId);
      const pageWindow = messageWindowsRef.current.get(threadId);
      // The window moved meanwhile (jump to latest, history replace): drop the page.
      if (!pageWindow?.tail || pageWindow.newer[0] !== newerPending!.fetch) {
        updateHistoryPage(threadId, (previous) => ({ ...previous, loadingNewer: false }));
        return;
      }
      // R could not read it (e.g. the transcript changed): show the newest messages.
      if (typeof data.error === "string" && data.error) {
        updateHistoryPage(threadId, (previous) => ({ ...previous, loadingNewer: false }));
        jumpToLatest(threadId);
        return;
      }
    } else if (isOlderPage) {
      const pendingRequestId = historyOlderRequestsRef.current.get(threadId);
      const legacyAmbiguous = !data.requestId &&
        (pendingRequestId === undefined || historyRequiresRequestIdRef.current.has(threadId));
      if (legacyAmbiguous || (data.requestId && data.requestId !== pendingRequestId)) return;
      historyOlderRequestsRef.current.delete(threadId);
      const olderTimer = olderPageRetryTimers.current.get(threadId);
      if (olderTimer !== undefined) window.clearTimeout(olderTimer);
      olderPageRetryTimers.current.delete(threadId);
      // 0.5.8.9036: R could not read the page; keep what is shown and say why.
      if (typeof data.error === "string" && data.error) {
        const error = data.error;
        updateHistoryPage(threadId, (previous) => ({
          ...previous,
          loadingOlder: false,
          olderStalled: false,
          olderError: error,
        }));
        return;
      }
    } else {
      // Plan 193: a reply to a request whose wait expired is still the newest one.
      const late = historyLateRequestsRef.current.get(threadId);
      if (late && data.requestId === late.requestId &&
          !historyReplaceRequestsRef.current.has(threadId) &&
          sessionLoadStates.current.get(threadId) === "unloaded") {
        historyLateRequestsRef.current.delete(threadId);
        historyReplaceRequestsRef.current.set(threadId, late);
        sessionLoadStates.current.set(threadId, "loading");
      }
      const pending = historyReplaceRequestsRef.current.get(threadId);
      const legacyAmbiguous = !data.requestId &&
        (pending === undefined || historyRequiresRequestIdRef.current.has(threadId));
      if (legacyAmbiguous || (data.requestId && data.requestId !== pending?.requestId)) return;
      requestedAtRunSeq = pending?.runSeq;
      requestedAtA2uiGeneration = pending?.a2uiGeneration;
      historyReplaceRequestsRef.current.delete(threadId);
      const retryTimer = sessionLoadRetryTimers.current.get(threadId);
      if (retryTimer !== undefined) window.clearTimeout(retryTimer);
      sessionLoadRetryTimers.current.delete(threadId);
      sessionLoadStates.current.set(threadId, "loaded");
    }

    const runSuperseded = !isOlderPage && requestedAtRunSeq !== undefined &&
      (runSeqRef.current[threadId] ?? 0) !== requestedAtRunSeq;
    if (runSuperseded) {
      // OPT-054: the request cleared hasMore/cursor. The snapshot is not applied,
      // but when the shown messages still contain its first message, its cursor
      // continues the shown window, so older pages stay reachable during the run.
      const incoming = Array.isArray(data.messages) ? data.messages as ThreadMessageLike[] : [];
      const firstId = incoming[0]?.id;
      const contiguous = data.hasMore === true && data.cursor != null && firstId != null &&
        (messagesMapRef.current[threadId] ?? []).some((message) => message.id === firstId);
      if (contiguous) {
        const shown = messagesMapRef.current[threadId] ?? [];
        const pageWindow = withHeadCursor(messageWindowsRef.current.get(threadId), shown, data.cursor!);
        if (pageWindow) messageWindowsRef.current.set(threadId, pageWindow);
      }
      updateHistoryPage(threadId, (previous) => ({
        ...previous, reading: false, loadingOlder: false, indexing: false,
      }));
      return;
    }
    const a2uiSuperseded = !isOlderPage && requestedAtA2uiGeneration !== undefined &&
      (a2uiGenerationRef.current[threadId] ?? 0) !== requestedAtA2uiGeneration;

    let incomingForWindow = data.messages as ThreadMessageLike[];
    if (a2uiSuperseded) {
      incomingForWindow = incomingForWindow.map((message) => ({
        ...message,
        content: (message.content as unknown[]).filter((part) =>
          classifyCanonicalPart(part) === "legacy"
        ),
      } as ThreadMessageLike));
    }
    if (isOlderPage) {
      incomingForWindow = incomingForWindow.map((message) => ({
        ...message,
        content: (message.content as unknown[]).flatMap((part) => {
          const classification = classifyCanonicalPart(part);
          if (classification === "legacy" || classification === "invalid") return [part];
          const marker = getCanonicalA2uiMarker(part)!;
          if (a2uiControllerRef.current!.getThread(threadId)?.lineage.has(marker.surfaceId)) return [];
          const reader = new A2uiProtocolController();
          const hydrated = reader.hydrateThread(threadId, [part]);
          if (hydrated.status === "recovery-failed") return [];
          const rebuilt = reader.canonicalParts(threadId).find(
            (candidate) => candidate.a2ui.surfaceId === marker.surfaceId,
          );
          return rebuilt ? [toPresentA2uiPart(rebuilt)] : [];
        }),
      } as ThreadMessageLike));
    }
    let hydratedA2ui = false;
    if (!isOlderPage && !a2uiSuperseded) {
      const canonicalParts = incomingForWindow.flatMap((message) =>
        (message.content as unknown[]).filter((part) =>
          classifyCanonicalPart(part) !== "legacy"
        )
      );
      if (canonicalParts.length > 0 || data.a2uiCheckpoint != null) {
        const authoritativeCheckpoint = data.a2uiCheckpoint == null
          ? undefined : data.a2uiCheckpoint;
        const hydrated = a2uiControllerRef.current!.hydrateThread(
          threadId,
          canonicalParts,
          authoritativeCheckpoint,
          { authoritative: authoritativeCheckpoint !== undefined },
        );
        hydratedA2ui = hydrated.status !== "recovery-failed";
        if (hydratedA2ui) {
          a2uiGenerationRef.current[threadId] = a2uiControllerRef.current!.getThread(threadId)?.generation ?? 0;
        }
      }
    }
    fileReferenceClient.current.invalidate(threadId);
    const pendingActionAckIds = snapshotPendingActionAckIds(threadId);
    const dataCursor = typeof data.cursor === "string" || typeof data.cursor === "number"
      ? data.cursor as HistoryCursor : null;
    const historyPage = {
      messages: incomingForWindow,
      fetch: isNewerPage ? newerPending!.fetch : historyOlderFetchRef.current.get(threadId) ?? null,
      older: dataCursor,
      hasMore: data.hasMore === true && dataCursor != null,
    };
    if (isOlderPage && !isNewerPage) historyOlderFetchRef.current.delete(threadId);
    // 0.5.9.9001: the page window decides what stays shown (message-window-pages.ts).
    const windowBefore = messageWindowsRef.current.get(threadId);
    // 0.5.9.9002: an explicit history read always replaces the window (attached).
    if (!isNewerPage && data.prepend !== true) {
      diagnosticsMonitorRef.current?.record("history_snapshot", historySnapshotMetrics(
        "history", threadId !== currentThreadIdRef.current ? "not_current" : "applied",
        threadId, incomingForWindow.length));
    }

    setMessagesMap(windowOp((prev) => {
      const current = prev[threadId] ?? [];
      let result;
      if (isNewerPage) {
        result = appendNewerPage(windowBefore!, current, historyPage);
      } else if (data.prepend === true) {
        result = prependOlderPage(windowBefore, current, historyPage);
      } else {
        // An explicit history read (open, refresh) shows the newest messages.
        const base = windowBefore?.tail ? windowBefore.tail.messages : current;
        result = initPageWindow(mergePendingUiMessages(
          reuseUnchangedMessages(incomingForWindow, base),
          base,
          pendingActionAckIds,
          { endedAgentCalls: endedAgentCallsRef.current.get(threadId) },
        ), dataCursor, historyPage.hasMore);
      }
      const updated = result.messages;
      messageWindowsRef.current.set(threadId, result.window);
      messageRepositoriesRef.current.get(threadId)?.resetVisiblePath(updated);
      if (usesClientPersistence) saveMessages(inputId, usesClientPersistence, threadId, updated);
      return { ...prev, [threadId]: updated };
    }));
    if (data.prepend !== true) desktopNotifierRef.current?.history(threadId, incomingForWindow);
    if (hydratedA2ui) {
      syncA2uiMessageParts(threadId);
      b.sendA2uiRestore(
        threadId,
        data.a2uiCheckpoint ?? null,
        a2uiControllerRef.current!.canonicalParts(threadId).map((part) => part.a2ui),
      );
    }

    updateHistoryPage(threadId, (previous) => isNewerPage
      ? { ...previous, loadingNewer: false }
      : {
        reading: false,
        stalled: false, readFailed: false,
        loadingOlder: false,
        loadingNewer: isOlderPage ? previous.loadingNewer : false,
        indexing: false,
      });
  });
}
