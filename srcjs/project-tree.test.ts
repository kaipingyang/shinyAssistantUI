import { describe, expect, it, vi } from "vitest";
import {
  createProjectTreeClient, createProjectTreeStore, dirsToRefresh, flattenTree, joinProjectPath,
  parseListResult, projectRelative, visibleRange, type ProjectTreeRequest,
} from "./project-tree";

type Reply = (request: ProjectTreeRequest) => unknown;
const scope = { threadId: "t1", project: "/p" };
const entry = (path: string, type: "dir" | "file" = "file") => ({ name: path.split("/").pop(), path, type });

/** A fake R lister: `dirs` maps a directory to its entries; pages of `page` entries. */
function fakeServer(dirs: Record<string, ReturnType<typeof entry>[]>, page = 1000) {
  const requests: ProjectTreeRequest[] = [];
  const held: Array<() => void> = [];
  let hold = false;
  const reply: Reply = (request) => {
    if (request.op === "search") {
      const all = Object.values(dirs).flat().filter((e) => e.type === "file" && e.name!.includes(request.query ?? ""));
      return { ok: true, root: "/p", query: request.query, entries: all.map((e) => ({ ...e, dir: e.path.split("/").slice(0, -1).join("/") })), incomplete: false, truncated: false };
    }
    const list = dirs[request.path ?? ""];
    if (!list) return { ok: false, error: "not_found" };
    const offset = request.cursor ?? 0;
    const next = offset + page < list.length ? offset + page : null;
    return { ok: true, root: "/p", path: request.path, entries: list.slice(offset, offset + page), total: list.length, offset, nextCursor: next, hiddenCount: request.showHidden ? 0 : 2 };
  };
  const client = {
    request: vi.fn((_scope, op) => {
      const request = { version: 1 as const, requestId: "x", threadId: "t1", project: "/p", ...op } as ProjectTreeRequest;
      requests.push(request);
      return new Promise<unknown>((resolve) => {
        const run = () => resolve(reply(request));
        if (hold) held.push(run); else run();
      });
    }),
  };
  return { client, requests, held, setHold: (value: boolean) => { hold = value; } };
}
const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

describe("project tree store", () => {
  it("loads the root once and expands folders lazily", async () => {
    const server = fakeServer({ "": [entry("R", "dir"), entry("a.R")], R: [entry("R/x.R")] });
    const store = createProjectTreeStore(server.client);
    store.ensure(scope);
    store.ensure(scope);
    expect(flattenTree(store.get("/p"))[0].kind).toBe("loading");
    await flush();
    expect(server.requests).toHaveLength(1);
    expect(store.get("/p").root).toBe("/p");
    let rows = flattenTree(store.get("/p"));
    expect(rows.map((r) => r.kind)).toEqual(["entry", "entry", "hidden"]);
    store.toggle(scope, "R");
    await flush();
    rows = flattenTree(store.get("/p"));
    expect(rows.filter((r) => r.kind === "entry").map((r) => r.kind === "entry" && [r.entry.path, r.depth])).toEqual([["R", 0], ["R/x.R", 1], ["a.R", 0]]);
    // Collapsing keeps the loaded folder; expanding again does not ask R.
    store.toggle(scope, "R");
    store.toggle(scope, "R");
    expect(server.requests).toHaveLength(2);
  });

  it("keeps each project's state separate and stable between reads", async () => {
    const server = fakeServer({ "": [entry("a.R")] });
    const store = createProjectTreeStore(server.client);
    store.ensure(scope);
    await flush();
    const first = store.get("/p");
    expect(store.get("/p")).toBe(first);
    expect(flattenTree(first)).toBe(flattenTree(first));
    expect(store.get("/other").dirs.size).toBe(0);
  });

  it("appends 'Show more' pages without duplicates", async () => {
    const files = Array.from({ length: 3000 }, (_, i) => entry(`big/f${String(i).padStart(4, "0")}`));
    const server = fakeServer({ "": [entry("big", "dir")], big: files }, 2000);
    const store = createProjectTreeStore(server.client);
    store.ensure(scope);
    await flush();
    store.toggle(scope, "big");
    await flush();
    let rows = flattenTree(store.get("/p"));
    const more = rows.find((r) => r.kind === "more");
    expect(more && more.kind === "more" && more.remaining).toBe(1000);
    store.loadMore(scope, "big");
    store.loadMore(scope, "big"); // ignored while the first is in flight
    await flush();
    expect(server.requests.filter((r) => r.cursor === 2000)).toHaveLength(1);
    rows = flattenTree(store.get("/p"));
    expect(rows.filter((r) => r.kind === "entry")).toHaveLength(3001);
    expect(rows.some((r) => r.kind === "more")).toBe(false);
  });

  it("drops replies for a request that was replaced", async () => {
    const server = fakeServer({ "": [entry("a.R")] });
    const store = createProjectTreeStore(server.client);
    server.setHold(true);
    store.ensure(scope);
    store.refresh(scope, [""]);
    expect(server.held).toHaveLength(2);
    server.held[1]();
    await flush();
    const after = store.get("/p");
    server.held[0]();
    await flush();
    expect(store.get("/p")).toBe(after);
  });

  it("show hidden reloads the root and the open folders with the flag", async () => {
    const server = fakeServer({ "": [entry("R", "dir")], R: [entry("R/x.R")] });
    const store = createProjectTreeStore(server.client);
    store.ensure(scope);
    await flush();
    store.toggle(scope, "R");
    await flush();
    store.setShowHidden(scope, true);
    await flush();
    const last = server.requests.slice(-2);
    expect(last.map((r) => [r.path, r.showHidden])).toEqual([["", true], ["R", true]]);
    expect(flattenTree(store.get("/p")).some((r) => r.kind === "hidden")).toBe(false);
    expect(store.get("/p").expanded.has("R")).toBe(true);
  });

  it("a folder that disappeared collapses on refresh", async () => {
    const dirs: Record<string, ReturnType<typeof entry>[]> = { "": [entry("R", "dir")], R: [entry("R/x.R")] };
    const server = fakeServer(dirs);
    const store = createProjectTreeStore(server.client);
    store.ensure(scope);
    await flush();
    store.toggle(scope, "R");
    await flush();
    delete dirs.R;
    dirs[""] = [];
    store.refresh(scope);
    await flush();
    expect(store.get("/p").expanded.has("R")).toBe(false);
    expect(store.get("/p").dirs.has("R")).toBe(false);
  });

  it("search results replace the tree and clear with an empty query", async () => {
    const server = fakeServer({ "": [entry("R", "dir")], R: [entry("R/plot.R"), entry("R/x.R")] });
    const store = createProjectTreeStore(server.client);
    store.search(scope, " plot ");
    await flush();
    const search = store.get("/p").search!;
    expect(search.status).toBe("ready");
    expect(search.entries.map((e) => [e.path, e.dir])).toEqual([["R/plot.R", "R"]]);
    store.search(scope, "");
    expect(store.get("/p").search).toBeNull();
  });

  it("does nothing without a project", () => {
    const server = fakeServer({});
    const store = createProjectTreeStore(server.client);
    store.ensure({ threadId: "t1" });
    store.search({ threadId: "t1" }, "x");
    expect(server.requests).toHaveLength(0);
  });
});

describe("reveal a folder (0.5.8.9046)", () => {
  it("expands every ancestor, loads them in one go and records the focus", async () => {
    const server = fakeServer({
      "": [entry("a", "dir")], a: [entry("a/b", "dir")], "a/b": [entry("a/b/c", "dir")], "a/b/c": [entry("a/b/c/x.R")],
    });
    const store = createProjectTreeStore(server.client);
    expect(store.reveal(scope, "a/b/c")).toBe(true);
    await flush();
    expect(server.requests.map((r) => r.path)).toEqual(["", "a", "a/b", "a/b/c"]);
    const state = store.get("/p");
    expect([...state.expanded]).toEqual(["a", "a/b", "a/b/c"]);
    expect(state.focus).toEqual({ path: "a/b/c", seq: 1 });
    const rows = flattenTree(state).filter((r) => r.kind === "entry").map((r) => r.kind === "entry" && r.entry.path);
    expect(rows).toEqual(["a", "a/b", "a/b/c", "a/b/c/x.R"]);
    // Revealing again asks for nothing already loaded and bumps the focus.
    store.reveal(scope, "a/b/");
    await flush();
    expect(server.requests).toHaveLength(4);
    expect(store.get("/p").focus).toEqual({ path: "a/b", seq: 2 });
  });
  it("the project root only scrolls to the top", async () => {
    const server = fakeServer({ "": [entry("a", "dir")] });
    const store = createProjectTreeStore(server.client);
    expect(store.reveal(scope, "")).toBe(true);
    await flush();
    expect(server.requests.map((r) => r.path)).toEqual([""]);
    expect(store.get("/p").focus).toEqual({ path: "", seq: 1 });
  });
  it("turns on hidden items for a dot folder", async () => {
    const server = fakeServer({ "": [entry(".github", "dir")], ".github": [entry(".github/workflows", "dir")], ".github/workflows": [] });
    const store = createProjectTreeStore(server.client);
    store.reveal(scope, ".github/workflows");
    await flush();
    expect(store.get("/p").showHidden).toBe(true);
    expect(server.requests.every((r) => r.showHidden === true)).toBe(true);
  });
  it("refuses paths outside the project, with .. or deeper than the cap", () => {
    const server = fakeServer({ "": [] });
    const store = createProjectTreeStore(server.client);
    expect(store.reveal(scope, "../x")).toBe(false);
    expect(store.reveal(scope, "/abs")).toBe(false);
    expect(store.reveal(scope, Array.from({ length: 33 }, (_, i) => `d${i}`).join("/"))).toBe(false);
    expect(store.reveal({ threadId: "t1" }, "a")).toBe(false);
    expect(server.requests).toHaveLength(0);
  });
});

describe("windowing", () => {
  it("renders only the rows in view plus overscan", () => {
    expect(visibleRange(5000, 26, 0, 520, 8)).toEqual({ start: 0, end: 29 });
    expect(visibleRange(5000, 26, 26 * 1000, 520, 8)).toEqual({ start: 992, end: 1029 });
    expect(visibleRange(10, 26, 26 * 1000, 520, 8)).toEqual({ start: 1, end: 10 });
    expect(visibleRange(0, 26, 0, 520)).toEqual({ start: 0, end: 0 });
  });
});

describe("paths", () => {
  it("makes paths project-relative", () => {
    expect(projectRelative("/p/R/a.R", ["/p"])).toBe("R/a.R");
    expect(projectRelative("/real/R/a.R", ["/real", "/p"])).toBe("R/a.R");
    expect(projectRelative("R/a.R", ["/p"])).toBe("R/a.R");
    expect(projectRelative("./a.R", ["/p"])).toBe("a.R");
    expect(projectRelative("/elsewhere/a.R", ["/p"])).toBeNull();
    expect(projectRelative("../a.R", ["/p"])).toBeNull();
    expect(projectRelative("/p", ["/p/"])).toBe("");
    expect(joinProjectPath("/p/", "R/a.R")).toBe("/p/R/a.R");
  });

  it("refreshes the nearest loaded folder of each changed file", async () => {
    const server = fakeServer({ "": [entry("R", "dir"), entry("docs", "dir")], R: [entry("R/a.R")] });
    const store = createProjectTreeStore(server.client);
    store.ensure(scope);
    await flush();
    store.toggle(scope, "R");
    await flush();
    const state = store.get("/p");
    expect(dirsToRefresh(["/p/R/a.R", "R/b.R", "/p/new/deep/c.R", "/p/top.R", "/outside/x.R"], state, "/p").sort())
      .toEqual(["", "R"]);
    expect(dirsToRefresh(["/p/docs/x.md"], state, "/p")).toEqual([""]);
  });
});

describe("client and parsing", () => {
  it("matches replies by requestId and times out", async () => {
    vi.useFakeTimers();
    const sent: ProjectTreeRequest[] = [];
    const client = createProjectTreeClient((request) => sent.push(request), 1000);
    const first = client.request(scope, { op: "list", path: "", showHidden: false });
    const second = client.request(scope, { op: "list", path: "R", showHidden: false });
    expect(sent[0]).toMatchObject({ version: 1, op: "list", path: "", threadId: "t1", project: "/p" });
    client.accept({ requestId: sent[0].requestId, ok: true, root: "/p", entries: [] });
    client.accept({ requestId: "unknown", ok: true });
    await expect(first).resolves.toMatchObject({ ok: true });
    vi.advanceTimersByTime(1001);
    await expect(second).resolves.toEqual({ ok: false, error: "timeout" });
    vi.useRealTimers();
  });

  it("parses entries and keeps only known flags", () => {
    const result = parseListResult({ ok: true, root: "/p", path: "", total: 2, nextCursor: {}, hiddenCount: 3,
      entries: [{ name: "a", path: "a", type: "dir", link: true, evil: "<x>" }, { name: ".env", path: ".env", type: "file", sensitive: true, size: 4 }, { name: "b", path: "b", type: "file" }, { path: "bad" }],
      mtimes: [null, 1765000000000, "x", 5] });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.entries).toEqual([{ name: "a", path: "a", type: "dir", link: true }, { name: ".env", path: ".env", type: "file", sensitive: true, size: 4, mtime: 1765000000000 }, { name: "b", path: "b", type: "file" }]);
    expect(result.nextCursor).toBeNull();
    expect(parseListResult({ ok: false, error: "outside_project" })).toEqual({ ok: false, error: "outside_project", detail: undefined });
  });
});
