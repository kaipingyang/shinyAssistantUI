import { describe, expect, it } from "vitest";
import {
  projectForThread,
  reuseThreadMetadata,
  sessionsToWorkspaceThreads,
  groupWorkspaceThreads,
  adoptLocalAliases,
} from "./workspace-threads";

describe("workspace thread metadata", () => {
  const sessions = [
    { id: "a-1", title: "A one", preview: "", createdAt: "", project: "/work/a", projectLabel: "a" },
    { id: "b-1", title: "B one", preview: "", createdAt: "", project: "/work/b", projectLabel: "b" },
    { id: "a-2", title: "A two", preview: "", createdAt: "", project: "/work/a", projectLabel: "a" },
  ];

  it("preserves project identity in ExternalStore custom metadata", () => {
    const threads = sessionsToWorkspaceThreads(sessions, "regular");
    expect(threads[0]?.custom).toEqual({ project: "/work/a", projectLabel: "a" });
    expect(projectForThread(threads[1], "/fallback")).toBe("/work/b");
  });

  describe("replayed session metadata", () => {
    const sessions = [
      { id: "one", title: "One", preview: "First preview", createdAt: "", project: "/one" },
      { id: "two", title: "Two", preview: "Second preview", createdAt: "", project: "/two" },
    ];

    it("keeps identical catalog and custom references across a freshly decoded replay", () => {
      const previous = sessionsToWorkspaceThreads(sessions, "regular");
      const incoming = sessionsToWorkspaceThreads(sessions.map((item) => ({ ...item })), "regular");
      expect(reuseThreadMetadata(previous, incoming)).toBe(previous);
      expect(reuseThreadMetadata([], [])).toHaveLength(0);
    });

    it("applies changed previews, titles, project identity, order and removals", () => {
      const previous = sessionsToWorkspaceThreads(sessions, "regular");
      const renamed = reuseThreadMetadata(previous, sessionsToWorkspaceThreads([
        sessions[0], { ...sessions[1], title: "Renamed", preview: "New preview", project: "/new" },
      ], "regular"));
      expect(renamed).not.toBe(previous);
      expect(renamed[0]).toBe(previous[0]);
      expect(renamed[1]).toMatchObject({
        title: "Renamed", custom: { preview: "New preview", project: "/new" },
      });
      const reordered = reuseThreadMetadata(previous, sessionsToWorkspaceThreads(
        [sessions[1], sessions[0]], "regular",
      ));
      expect(reordered).toEqual([previous[1], previous[0]]);
      expect(reordered[0]).toBe(previous[1]);
      const removed = reuseThreadMetadata(previous, sessionsToWorkspaceThreads([sessions[0]], "regular"));
      expect(removed).toEqual([previous[0]]);
    });

    it("does not retain custom fields removed by an authoritative snapshot", () => {
      const previous = sessionsToWorkspaceThreads(sessions, "archived");
      const incoming = sessionsToWorkspaceThreads([
        { ...sessions[0], preview: "", project: "" }, sessions[1],
      ], "archived");
      const next = reuseThreadMetadata(previous, incoming);
      expect(next[0].custom).toBeUndefined();
      expect(next[0]).not.toBe(previous[0]);
      expect(next[1]).toBe(previous[1]);
    });
  });

  it("retains searchable previews with and without a Workspace project, including archived stubs", () => {
    const incoming = [
      { id: "plain", title: "Plain", preview: "Older search target", createdAt: "" },
      { ...sessions[0], preview: "Workspace search target" },
    ];
    for (const status of ["regular", "archived"] as const) {
      const threads = sessionsToWorkspaceThreads(incoming, status);
      expect(threads[0].custom).toEqual({ preview: "Older search target" });
      expect(threads[1].custom).toEqual({
        project: "/work/a", projectLabel: "a", preview: "Workspace search target",
      });
      expect(threads.every((thread) => thread.status === status)).toBe(true);
    }
  });

  it("groups projects in first-seen order and counts active work", () => {
    const threads = sessionsToWorkspaceThreads(sessions, "regular").map((thread) => ({
      ...thread,
      custom: {
        ...thread.custom,
        ...(thread.id === "a-1" ? { runPhase: "running", activeTaskCount: 2 } : {}),
        ...(thread.id === "b-1" ? { runPhase: "queued" } : {}),
      },
    }));
    const byId = new Map(threads.map((thread) => [thread.id, thread]));
    const groups = groupWorkspaceThreads(threads.map((thread) => thread.id), byId);

    expect(groups.map((group) => group.label)).toEqual(["a", "b"]);
    expect(groups[0]).toMatchObject({ project: "/work/a", indices: [0, 2], activeRuns: 1, activeTasks: 2 });
    expect(groups[1]).toMatchObject({ project: "/work/b", indices: [1], activeRuns: 1, activeTasks: 0 });
  });

  it("assigns a new thread to the selected project", () => {
    expect(projectForThread({ id: "new", status: "regular", title: "New chat" }, "/work/current"))
      .toBe("/work/current");
  });
});


it("uses explicit Workspace project order ahead of thread first-seen order", () => {
  const orderedSessions = [
    { id: "a-local", title: "A local", preview: "", createdAt: "", project: "/work/a" },
    { id: "c-1", title: "C one", preview: "", createdAt: "", project: "/work/c" },
    { id: "b-1", title: "B one", preview: "", createdAt: "", project: "/work/b" },
    { id: "unknown", title: "Unknown", preview: "", createdAt: "", project: "/work/unknown" },
  ];
  const threads = sessionsToWorkspaceThreads(orderedSessions, "regular");
  const byId = new Map(threads.map((thread) => [thread.id, thread]));
  const groups = groupWorkspaceThreads(
    threads.map((thread) => thread.id),
    byId,
    ["/work/c", "/work/a", "/work/b"],
  );

  expect(groups.map((group) => group.project)).toEqual([
    "/work/c", "/work/a", "/work/b", "/work/unknown",
  ]);
});


it("materializes empty active Workspace projects from registry order", () => {
  const threads = sessionsToWorkspaceThreads([
    { id: "a-1", title: "A", preview: "", createdAt: "", project: "/work/a" },
  ], "regular");
  const byId = new Map(threads.map((thread) => [thread.id, thread]));
  const groups = groupWorkspaceThreads(
    threads.map((thread) => thread.id),
    byId,
    ["/work/a", "/work/empty"],
    true,
  );

  expect(groups.map((group) => ({ project: group.project, count: group.indices.length })))
    .toEqual([
      { project: "/work/a", count: 1 },
      { project: "/work/empty", count: 0 },
    ]);
});

describe("adoptLocalAliases (Plan 208)", () => {
  const base = { preview: "", createdAt: "" };
  it("lists a session under the local id of a thread created in this page", () => {
    const local = new Set(["t_1_abc"]);
    const { sessions, adopted } = adoptLocalAliases([
      { ...base, id: "uuid-1", title: "AI title", aliases: ["t_1_abc"] },
      { ...base, id: "uuid-2", title: "Other", aliases: ["t_9_zzz"] },
      { ...base, id: "uuid-3", title: "Plain" },
    ], (id) => local.has(id));
    expect(sessions.map((s) => s.id)).toEqual(["t_1_abc", "uuid-2", "uuid-3"]);
    expect(sessions[0].title).toBe("AI title");
    expect(sessions[0].sessionId).toBe("uuid-1");
    expect(adopted).toEqual(["t_1_abc"]);
  });
  it("adopts one local id once and ignores malformed aliases", () => {
    const { sessions, adopted } = adoptLocalAliases([
      { ...base, id: "uuid-1", title: "A", aliases: ["t_1", "t_1"] as string[] },
      { ...base, id: "uuid-2", title: "B", aliases: ["t_1"] },
      { ...base, id: "uuid-3", title: "C", aliases: "t_1" as unknown as string[] },
    ], () => true);
    expect(sessions.map((s) => s.id)).toEqual(["t_1", "uuid-2", "uuid-3"]);
    expect(adopted).toEqual(["t_1"]);
  });
  it("leaves the snapshot untouched without a matching local thread", () => {
    const input = [{ ...base, id: "uuid-1", title: "A", aliases: ["t_1"] }];
    const { sessions, adopted } = adoptLocalAliases(input, () => false);
    expect(sessions).toEqual(input);
    expect(adopted).toEqual([]);
  });
});
