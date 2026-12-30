// Session-list handlers of useShinyRuntime's mount-only bridge effect (runtime.ts):
// :working-dir, :git-branch, :projects, the :proactive-messages registration and
// :sessions (the server's conversation list replaces the local thread list).
// Moved out of runtime.ts unchanged (0.5.9.9027, decouple plan step 11).
// registerSessionHandlers() is called inside the same effect at the same place, so
// registration order and the first-render values it closes over are unchanged;
// sendReady() stays last there. `deps` is destructured once.
import type { Dispatch, SetStateAction } from "react";
import type { AppendMessage, ExternalStoreThreadData, ThreadMessageLike } from "@assistant-ui/core";
import type { ProactiveMessagesPayload, SessionsPayload, ShinyBridge } from "./bridge";
import type { ComposerDrafts } from "./composer-drafts";
import type { MessageQueueStore } from "./message-queue";
import type { PageView } from "./viewer-restore";
import { adoptLocalAliases, projectLabel, reuseThreadMetadata, sessionsToWorkspaceThreads } from "./workspace-threads";
import { makeThreadId } from "./helpers";
import { loadMessages, pruneStoredMessages, saveArchivedThreads, saveThreads } from "./runtime-storage";
import type { HistoryPageState } from "./runtime-constants";

type Ref<T> = { current: T };
type Setter<T> = Dispatch<SetStateAction<T>>;

export type SessionHandlerDeps = {
  inputId: string;
  persistence: "client" | "none" | "server";
  usesClientPersistence: boolean;
  workspaceMode: boolean;
  activeRunsRef: Ref<Set<string>>;
  composerDraftsRef: Ref<ComposerDrafts>;
  currentThreadIdRef: Ref<string>;
  deletedThreadIdsRef: Ref<Set<string>>;
  hasSessionsSnapshotRef: Ref<boolean>;
  historyOlderRequestsRef: Ref<Map<string, string>>;
  historyPageStatesRef: Ref<Record<string, HistoryPageState>>;
  historyReplaceRequestsRef: Ref<Map<string, { requestId: string; runSeq: number; a2uiGeneration: number }>>;
  historyRequiresRequestIdRef: Ref<Set<string>>;
  knownThreadIdsRef: Ref<Set<string>>;
  messageQueueRef: Ref<MessageQueueStore>;
  messagesMapRef: Ref<Record<string, ThreadMessageLike[]>>;
  olderPageRetryTimers: Ref<Map<string, number>>;
  pendingCancelledEditsRef: Ref<Map<string, AppendMessage>>;
  pendingSubmissionsRef: Ref<Array<{ threadId: string }>>;
  proactiveBeforeSessionsRef: Ref<Map<string, ProactiveMessagesPayload[]>>;
  restoreTargetRef: Ref<PageView | null | undefined>;
  runtimeRef: Ref<{ thread: { composer: { setText: (text: string) => void } } } | null>;
  serverSessionIdsRef: Ref<Set<string>>;
  sessionLoadRetryTimers: Ref<Map<string, number>>;
  sessionLoadStates: Ref<Map<string, "loaded" | "loading" | "unloaded">>;
  thisSessionThreadIds: Ref<Set<string>>;
  threadProjectsRef: Ref<Map<string, string>>;
  workingDirRef: Ref<string>;
  setArchivedThreads: Setter<ExternalStoreThreadData<"archived">[]>;
  setGitBranch: Setter<string | undefined>;
  setHistoryPageStates: Setter<Record<string, HistoryPageState>>;
  setMessagesMap: (action: SetStateAction<Record<string, ThreadMessageLike[]>>) => void;
  setPendingRestore: Setter<(PageView & { switchTo: boolean }) | null>;
  setProjects: Setter<string[]>;
  setRecentDirs: Setter<string[]>;
  setThreads: Setter<ExternalStoreThreadData<"regular">[]>;
  setWorkingDirState: Setter<string>;
  setWorkspaceProjectOrder: Setter<string[]>;
  cancelPendingSubmissions: (threadIdArg?: string) => void;
  clearProactiveThreadTracking: (threadId: string) => void;
  clearThreadHistoryTracking: (threadId: string) => void;
  handleProactiveReplacement: (payload: ProactiveMessagesPayload) => void;
  requestSessionLoad: (threadId: string, refresh?: boolean) => void;
  switchCurrentThread: (threadId: string, preserveCurrent?: boolean) => void;
};

/** Registers the working-dir, git-branch, projects, proactive-messages and sessions handlers on `b`. */
export function registerSessionHandlers(b: ShinyBridge, deps: SessionHandlerDeps): void {
  const {
    inputId, persistence, usesClientPersistence, workspaceMode, activeRunsRef, composerDraftsRef,
    currentThreadIdRef, deletedThreadIdsRef, hasSessionsSnapshotRef, historyOlderRequestsRef,
    historyPageStatesRef, historyReplaceRequestsRef, historyRequiresRequestIdRef, knownThreadIdsRef,
    messageQueueRef, messagesMapRef, olderPageRetryTimers, pendingCancelledEditsRef,
    pendingSubmissionsRef, proactiveBeforeSessionsRef, restoreTargetRef, runtimeRef,
    serverSessionIdsRef, sessionLoadRetryTimers, sessionLoadStates, thisSessionThreadIds,
    threadProjectsRef, workingDirRef, setArchivedThreads, setGitBranch, setHistoryPageStates,
    setMessagesMap, setPendingRestore, setProjects, setRecentDirs, setThreads, setWorkingDirState,
    setWorkspaceProjectOrder, cancelPendingSubmissions, clearProactiveThreadTracking,
    clearThreadHistoryTracking, handleProactiveReplacement, requestSessionLoad, switchCurrentThread
  } = deps;

  // ── 注册 :working-dir（工作目录切换：更新显示 + 清本次实例的本地线程，
  //    随后到达的 :sessions 会用新目录的会话替换整份列表）──────────────────
  b.onWorkingDir((d) => {
    if (typeof d?.dir === "string") {
      workingDirRef.current = d.dir;
      setWorkingDirState(d.dir);
      setGitBranch(undefined);
      if (workspaceMode) {
        setWorkspaceProjectOrder((previous) =>
          previous.includes(d.dir!) ? previous : [d.dir!, ...previous]
        );
      }
    }
    if (Array.isArray(d?.recent)) setRecentDirs(d.recent as string[]);
    if (!workspaceMode) {
      // Ordinary Chat owns one cwd, so queued work and local threads cannot cross it.
      cancelPendingSubmissions();
      messageQueueRef.current.clear();
      pendingCancelledEditsRef.current.clear();
      composerDraftsRef.current.clear();
      runtimeRef.current?.thread.composer.setText("");
      thisSessionThreadIds.current.clear();
    }
  });
  b.onGitBranch((data) => {
    if (typeof data?.project !== "string" ||
        data.project !== workingDirRef.current) return;
    setGitBranch(
      typeof data.branch === "string" && data.branch.length > 0
        ? data.branch
        : undefined,
    );
  });
  b.onProjects((d) => {
    if (Array.isArray(d?.projects)) setProjects(d.projects as string[]);
  });
  b.onProactiveMessages(handleProactiveReplacement);
  // ── 注册 :sessions（侧边栏注入历史 Claude session）─────────────────────
  // 策略：server 列表到达时【替换】localStorage 线程，而非追加。
  // 只保留本次 React 实例新建（thisSessionThreadIds）且尚未在 server 上的线程，
  // 避免旧 localStorage 孤儿线程（t_XXXX）和 server sessions（UUID）同时显示。
  b.onSessions(({ sessions: incomingSessions, projectOrder }: SessionsPayload) => {
    hasSessionsSnapshotRef.current = true;
    // Plan 208: drop sessions whose local thread was deleted here, then list a
    // session under the local id of a thread created in this page (one row).
    const { sessions, adopted } = adoptLocalAliases(
      incomingSessions.filter((session) =>
        !deletedThreadIdsRef.current.has(session.id) &&
        !(Array.isArray(session.aliases) &&
          session.aliases.some((alias) => deletedThreadIdsRef.current.has(alias)))
      ),
      (id) => thisSessionThreadIds.current.has(id) && knownThreadIdsRef.current.has(id) &&
        !deletedThreadIdsRef.current.has(id),
    );
    // Its messages are already here; never reload it over a live thread.
    for (const id of adopted) {
      if (!sessionLoadStates.current.has(id)) sessionLoadStates.current.set(id, "loaded");
    }
    if (workspaceMode && Array.isArray(projectOrder)) {
      const order = Array.from(new Set(
        projectOrder.filter((project): project is string =>
          typeof project === "string" && project.length > 0
        ),
      ));
      setWorkspaceProjectOrder((previous) =>
        previous.length === order.length && order.every((project, index) => project === previous[index])
          ? previous : order);
    }
    // In explicit server mode even an empty snapshot is authoritative: discard
    // every previously displayed server/local thread instead of treating the
    // payload as "no update". Keep one fresh blank thread so the runtime always
    // has a valid mainThreadId.
    if (sessions.length === 0) {
      if (persistence !== "server") return;
      // OPT-054: a conversation started in this page before the first snapshot
      // arrived (a send within the first few hundred ms) is not on disk yet. Keep
      // it, its messages and its run; drop only what the server snapshot covers.
      const keep = new Set(Array.from(knownThreadIdsRef.current).filter((id) =>
        thisSessionThreadIds.current.has(id) && !deletedThreadIdsRef.current.has(id) &&
        ((messagesMapRef.current[id]?.length ?? 0) > 0 || activeRunsRef.current.has(id))
      ));
      if (keep.size > 0) {
        for (const item of pendingSubmissionsRef.current) {
          if (!keep.has(item.threadId)) cancelPendingSubmissions(item.threadId);
        }
        for (const trackedId of Array.from(sessionLoadStates.current.keys())) {
          if (!keep.has(trackedId)) clearThreadHistoryTracking(trackedId);
        }
        serverSessionIdsRef.current.clear();
        knownThreadIdsRef.current = new Set(keep);
        setThreads((previous) => previous.filter((thread) => keep.has(thread.id)));
        setArchivedThreads([]);
        setMessagesMap((previous) => Object.fromEntries(
          Object.entries(previous).filter(([id]) => keep.has(id)),
        ));
        if (!keep.has(currentThreadIdRef.current)) {
          switchCurrentThread(keep.values().next().value as string, false);
        }
        return;
      }
      cancelPendingSubmissions();
      messageQueueRef.current.clear();
      pendingCancelledEditsRef.current.clear();
      for (const timer of sessionLoadRetryTimers.current.values()) {
        window.clearTimeout(timer);
      }
      sessionLoadRetryTimers.current.clear();
      for (const timer of olderPageRetryTimers.current.values()) {
        window.clearTimeout(timer);
      }
      olderPageRetryTimers.current.clear();
      for (const trackedId of new Set([
        ...sessionLoadStates.current.keys(),
        ...historyReplaceRequestsRef.current.keys(),
        ...historyOlderRequestsRef.current.keys(),
      ])) {
        historyRequiresRequestIdRef.current.add(trackedId);
      }
      sessionLoadStates.current.clear();
      serverSessionIdsRef.current.clear();
      historyReplaceRequestsRef.current.clear();
      historyOlderRequestsRef.current.clear();
      historyPageStatesRef.current = {};
      setHistoryPageStates({});
      const newId = makeThreadId();
      for (const knownId of knownThreadIdsRef.current) {
        clearProactiveThreadTracking(knownId);
      }
      proactiveBeforeSessionsRef.current.clear();
      knownThreadIdsRef.current.clear();
      knownThreadIdsRef.current.add(newId);
      thisSessionThreadIds.current.clear();
      thisSessionThreadIds.current.add(newId);
      const project = workspaceMode ? workingDirRef.current || undefined : undefined;
      if (project) threadProjectsRef.current.set(newId, project);
      setThreads([{
        id: newId, status: "regular", title: "New chat",
        ...(project ? { custom: { project, projectLabel: projectLabel(project) } } : {}),
      }]);
      setArchivedThreads([]);
      setMessagesMap({ [newId]: [] });
      composerDraftsRef.current.clear();
      switchCurrentThread(newId, false);
      return;
    }

    const serverIds = new Set(sessions.map((s) => s.id));
    for (const session of sessions) {
      if (session.project) threadProjectsRef.current.set(session.id, session.project);
    }
    for (const trackedId of Array.from(sessionLoadStates.current.keys())) {
      if (!serverIds.has(trackedId)) clearThreadHistoryTracking(trackedId);
    }
    serverSessionIdsRef.current = serverIds;

    // 每个 server session 在当前页面生命周期都必须由 R 至少 hydrate 一次。
    // localStorage 缓存只用于点击后的即时展示，不能代表本次 R/SDK 生命周期
    // 已恢复 session 映射或完成 warmup；只有 :load-thread 确认后才进入 loaded。
    // 已经 loading/loaded 的条目不被后续 :sessions 快照重置。
    for (const s of sessions) {
      if (!sessionLoadStates.current.has(s.id)) {
        sessionLoadStates.current.set(s.id, "unloaded");
      }
    }

    // 方案B：按服务端权威 archived 标记分流到 active / archived 两区。
    const activeSessions = sessions.filter((s) => !s.archived);
    const archivedSessions = sessions.filter((s) => s.archived);
    const activeIds = new Set(activeSessions.map((s) => s.id));

    const serverThreads = sessionsToWorkspaceThreads(activeSessions, "regular");
    const serverArchived = sessionsToWorkspaceThreads(archivedSessions, "archived");
    const retainedLocalIds = Array.from(knownThreadIdsRef.current).filter((id) =>
      thisSessionThreadIds.current.has(id) && !serverIds.has(id) &&
      !deletedThreadIdsRef.current.has(id)
    );
    knownThreadIdsRef.current = new Set([...retainedLocalIds, ...serverIds]);
    pruneStoredMessages(inputId, usesClientPersistence, knownThreadIdsRef.current);

    setThreads((prev) => {
      // 保留本次 session 新建且尚未上传 server 的线程（例如用户正在输入）
      const localNew = prev.filter(
        (t) => !serverIds.has(t.id) && thisSessionThreadIds.current.has(t.id)
      );
      // 本地新建线程排前面，server 历史线程排后面
      const merged = reuseThreadMetadata(prev, [...localNew, ...serverThreads]);
      if (merged !== prev) saveThreads(inputId, usesClientPersistence, merged);
      return merged;
    });

    // 归档区完全由服务端快照决定（权威），本地不新增归档项。
    setArchivedThreads((previous) => {
      const next = reuseThreadMetadata(previous, serverArchived);
      if (next !== previous) saveArchivedThreads(inputId, usesClientPersistence, next);
      return next;
    });

    setMessagesMap((prev) => {
      const patch: Record<string, ThreadMessageLike[]> = {};
      let changed = false;
      for (const [threadId, threadMessages] of Object.entries(prev)) {
        if (knownThreadIdsRef.current.has(threadId)) patch[threadId] = threadMessages;
        else changed = true;
      }
      for (const s of sessions) {
        if (patch[s.id] !== undefined) continue;
        patch[s.id] = loadMessages(inputId, usesClientPersistence, s.id);
        changed = true;
      }
      return changed ? patch : prev;
    });

    for (const [threadId, buffered] of proactiveBeforeSessionsRef.current) {
      proactiveBeforeSessionsRef.current.delete(threadId);
      if (!knownThreadIdsRef.current.has(threadId) ||
          deletedThreadIdsRef.current.has(threadId)) continue;
      for (const payload of buffered) handleProactiveReplacement(payload);
    }

    // 当前线程若是被替换掉的 localStorage 孤儿线程，切换并加载第一个 active
    // session；本次新建的空白线程则继续保持冷启动，历史项等用户点击。
    // 注意：只看 active（归档项不该被 auto-load）。
    // Plan 211: reopen the conversation the previous page showed (once).
    const restoreTarget = restoreTargetRef.current;
    if (restoreTarget) {
      restoreTargetRef.current = null;
      const match = activeSessions.find((s) => s.id === restoreTarget.threadId ||
        (Array.isArray(s.aliases) && s.aliases.includes(restoreTarget.threadId)));
      if (match) {
        setPendingRestore({
          threadId: match.id, project: match.project || restoreTarget.project,
          draft: restoreTarget.draft, switchTo: true,
        });
        return;
      }
      if (restoreTarget.draft) {
        setPendingRestore({ threadId: currentThreadIdRef.current, draft: restoreTarget.draft, switchTo: false });
      }
    }

    const cur = currentThreadIdRef.current;
    if (!serverIds.has(cur) && !thisSessionThreadIds.current.has(cur)) {
      if (activeSessions.length > 0) {
        const firstSessionId = activeSessions[0].id;
        switchCurrentThread(firstSessionId, false);
        requestSessionLoad(firstSessionId);
      }
    } else if (activeIds.has(cur)) {
      requestSessionLoad(cur);
    }
  });
}
