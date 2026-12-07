import type { ExternalStoreThreadData } from "@assistant-ui/core";
import type { SessionItem } from "./bridge";

export type WorkspaceThreadCustom = {
  project?: string;
  projectLabel?: string;
  preview?: string;
  runPhase?: string;
  activeTaskCount?: number;
};

type ThreadStatus = "regular" | "archived";
export type WorkspaceThreadLike = {
  id: string;
  custom?: unknown;
};

export type WorkspaceThreadGroup = {
  project: string;
  label: string;
  indices: number[];
  activeRuns: number;
  activeTasks: number;
};

const nonEmptyString = (value: unknown): value is string =>
  typeof value === "string" && value.trim().length > 0;

export const projectLabel = (project: string): string => {
  const normalized = project.replace(/[\\/]+$/, "");
  const parts = normalized.split(/[\\/]/).filter(Boolean);
  const leaf = parts[parts.length - 1];
  return leaf || project || "Other";
};

export function projectForThread(
  thread: { custom?: unknown } | undefined,
  fallback?: string,
): string | undefined {
  const custom = thread?.custom as Record<string, unknown> | undefined;
  return nonEmptyString(custom?.project) ? custom.project : fallback;
}

/**
 * Plan 208: a thread created in this page keeps its local id (`t_…`) while the
 * catalog lists the same conversation by its session id. Each catalog entry
 * carries the local ids that map to it; an entry whose alias is a live local
 * thread is listed under that local id, so the sidebar shows one row and the
 * running thread keeps its identity.
 */
export function adoptLocalAliases(
  sessions: SessionItem[],
  isLocal: (id: string) => boolean,
): { sessions: SessionItem[]; adopted: string[] } {
  const adopted: string[] = [];
  const used = new Set<string>();
  const out = sessions.map((session) => {
    const aliases = Array.isArray(session.aliases) ? session.aliases : [];
    const local = aliases.find((alias) =>
      typeof alias === "string" && alias.length > 0 && alias !== session.id &&
      !used.has(alias) && isLocal(alias));
    if (!local) return session;
    used.add(local);
    adopted.push(local);
    return { ...session, id: local, sessionId: session.id };
  });
  return { sessions: adopted.length ? out : sessions, adopted };
}

export function sessionsToWorkspaceThreads<T extends ThreadStatus>(
  sessions: SessionItem[],
  status: T,
): ExternalStoreThreadData<T>[] {
  return sessions.map((session) => {
    const custom = {
      ...(nonEmptyString(session.project) ? {
          project: session.project,
          projectLabel: nonEmptyString(session.projectLabel)
            ? session.projectLabel
            : projectLabel(session.project),
        } : {}),
      ...(nonEmptyString(session.preview) ? { preview: session.preview } : {}),
    };
    return {
      id: session.id,
      status,
      title: session.title || session.id,
      ...(Object.keys(custom).length ? { custom } : {}),
    };
  });
}

const sameCustom = (
  previous: Record<string, unknown> | undefined,
  next: Record<string, unknown> | undefined,
): boolean => previous === next || (
  previous !== undefined && next !== undefined &&
  Object.keys(previous).length === Object.keys(next).length &&
  Object.entries(next).every(([key, value]) =>
    Object.prototype.hasOwnProperty.call(previous, key) && Object.is(previous[key], value))
);

export function reuseThreadMetadata<T extends ThreadStatus>(
  previous: ExternalStoreThreadData<T>[],
  incoming: ExternalStoreThreadData<T>[],
): ExternalStoreThreadData<T>[] {
  const byId = new Map(previous.map((item) => [item.id, item]));
  const next = incoming.map((item) => {
    const old = byId.get(item.id);
    if (!old || Object.keys(old).length !== Object.keys(item).length) return item;
    const equal = Object.entries(item).every(([key, value]) => key === "custom"
      ? sameCustom(old.custom, item.custom)
      : Object.prototype.hasOwnProperty.call(old, key) && Object.is(Reflect.get(old, key), value));
    return equal ? old : item;
  });
  return previous.length === next.length && next.every((item, index) => item === previous[index])
    ? previous : next;
}

export function groupWorkspaceThreads(
  threadIds: readonly string[],
  itemsById: ReadonlyMap<string, WorkspaceThreadLike | undefined>,
  projectOrder: readonly string[] = [],
  includeEmptyProjects = false,
): WorkspaceThreadGroup[] {
  const groups: WorkspaceThreadGroup[] = [];
  const byProject = new Map<string, WorkspaceThreadGroup>();

  threadIds.forEach((id, index) => {
    const thread = itemsById.get(id);
    const custom = (thread?.custom ?? {}) as Record<string, unknown>;
    const project = nonEmptyString(custom.project) ? custom.project : "";
    let group = byProject.get(project);
    if (!group) {
      group = {
        project,
        label: nonEmptyString(custom.projectLabel)
          ? custom.projectLabel
          : projectLabel(project),
        indices: [],
        activeRuns: 0,
        activeTasks: 0,
      };
      byProject.set(project, group);
      groups.push(group);
    }
    group.indices.push(index);
    if (["queued", "connecting", "running"].includes(String(custom.runPhase ?? ""))) {
      group.activeRuns += 1;
    }
    if (typeof custom.activeTaskCount === "number" && Number.isFinite(custom.activeTaskCount)) {
      group.activeTasks += Math.max(0, Math.floor(custom.activeTaskCount));
    }
  });

  if (includeEmptyProjects) {
    for (const project of projectOrder) {
      if (!nonEmptyString(project) || byProject.has(project)) continue;
      const group = {
        project,
        label: projectLabel(project),
        indices: [],
        activeRuns: 0,
        activeTasks: 0,
      };
      byProject.set(project, group);
      groups.push(group);
    }
  }

  if (projectOrder.length === 0) return groups;
  const rank = new Map<string, number>();
  projectOrder.forEach((project, index) => {
    if (!rank.has(project)) rank.set(project, index);
  });
  return groups
    .map((group, firstSeen) => ({ group, firstSeen }))
    .sort((left, right) => {
      const leftRank = rank.get(left.group.project);
      const rightRank = rank.get(right.group.project);
      if (leftRank !== undefined && rightRank !== undefined) return leftRank - rightRank;
      if (leftRank !== undefined) return -1;
      if (rightRank !== undefined) return 1;
      return left.firstSeen - right.firstSeen;
    })
    .map(({ group }) => group);
}
