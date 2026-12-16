// 0.5.8.9057: Back history and breadcrumb segments of the Files tab.
import { describe, expect, it } from "vitest";
import {
  FILES_HISTORY_MAX, breadcrumbCrumbs, displayPath, inferHome, popHistory, pushHistory,
} from "./files-tab-history";

describe("pushHistory / popHistory", () => {
  it("is last in, first out and empty pops nothing", () => {
    let stack = pushHistory<number>([], 1);
    stack = pushHistory(stack, 2);
    const first = popHistory(stack);
    expect(first.entry).toBe(2);
    const second = popHistory(first.stack);
    expect(second.entry).toBe(1);
    expect(popHistory(second.stack)).toEqual({ stack: [], entry: null });
  });
  it("keeps at most FILES_HISTORY_MAX entries, dropping the oldest", () => {
    let stack: number[] = [];
    for (let i = 0; i < FILES_HISTORY_MAX + 7; i++) stack = pushHistory(stack, i);
    expect(stack).toHaveLength(FILES_HISTORY_MAX);
    expect(stack[0]).toBe(7);
    expect(stack[stack.length - 1]).toBe(FILES_HISTORY_MAX + 6);
  });
  it("strips the cached payload of entries older than the newest `keep`", () => {
    type E = { id: number; data?: string };
    const strip = (entry: E): E => ({ id: entry.id });
    let stack: E[] = [];
    for (let i = 0; i < 5; i++) stack = pushHistory(stack, { id: i, data: "x" }, { strip, keep: 2 });
    expect(stack.map((entry) => entry.data)).toEqual([undefined, undefined, undefined, "x", "x"]);
  });
  it("does not change the stack it was given", () => {
    const stack = [1, 2];
    pushHistory(stack, 3);
    popHistory(stack);
    expect(stack).toEqual([1, 2]);
  });
});

describe("inferHome", () => {
  it("learns the home folder from a ~/ request and its resolved path", () => {
    expect(inferHome("~/pwb_runs/home_swap/", "/home/u/pwb_runs/home_swap")).toBe("/home/u");
    expect(inferHome("~/a.txt", "/home/u/a.txt")).toBe("/home/u");
    expect(inferHome("~/", "/home/u")).toBe("/home/u");
    expect(inferHome("~", "/home/u")).toBe("/home/u");
  });
  it("gives up when the request is not ~/ or the paths disagree (symlinks)", () => {
    expect(inferHome("/home/u/a", "/home/u/a")).toBeNull();
    expect(inferHome("~/link/a", "/data/real/a")).toBeNull();
    expect(inferHome("~/a", "")).toBeNull();
  });
});

describe("displayPath", () => {
  it("shows paths under home as ~", () => {
    expect(displayPath("/home/u/pwb_runs/x", "/home/u")).toBe("~/pwb_runs/x");
    expect(displayPath("/home/u", "/home/u")).toBe("~");
    expect(displayPath("/home/user2/x", "/home/u")).toBe("/home/user2/x");
    expect(displayPath("/data/x", undefined)).toBe("/data/x");
  });
});

const labels = (crumbs: ReturnType<typeof breadcrumbCrumbs>) => crumbs.map((crumb) => crumb.label);

describe("breadcrumbCrumbs", () => {
  it("home-relative folder: ~ first, every parent clickable, the current one not", () => {
    const crumbs = breadcrumbCrumbs("~/pwb_runs/home_swap/old_1/", { dir: true });
    expect(labels(crumbs)).toEqual(["~", "pwb_runs", "home_swap", "old_1"]);
    expect(crumbs.map((crumb) => crumb.path)).toEqual(["~/", "~/pwb_runs/", "~/pwb_runs/home_swap/", undefined]);
    expect(crumbs[3].current).toBe(true);
  });
  it("absolute file: / root, parents are folders, the file name is current", () => {
    const crumbs = breadcrumbCrumbs("/data/project/R/app.R", { dir: false });
    expect(labels(crumbs)).toEqual(["/", "data", "project", "R", "app.R"]);
    expect(crumbs.map((crumb) => crumb.path)).toEqual(["/", "/data/", "/data/project/", "/data/project/R/", undefined]);
  });
  it("the root folder itself is one current crumb", () => {
    expect(breadcrumbCrumbs("/", { dir: true })).toEqual([{ label: "/", current: true }]);
    expect(breadcrumbCrumbs("~/", { dir: true })).toEqual([{ label: "~", current: true }]);
  });
  it("relative paths keep relative folder paths", () => {
    const crumbs = breadcrumbCrumbs("R/app.R", { dir: false });
    expect(labels(crumbs)).toEqual(["R", "app.R"]);
    expect(crumbs[0].path).toBe("R/");
  });
  it("collapses the middle folders that the middle ellipsis left out into one … crumb", () => {
    const crumbs = breadcrumbCrumbs("/data/a/b/c/d/final.html", { dir: false, shown: "/data/…/d/final.html" });
    expect(labels(crumbs)).toEqual(["/", "data", "…", "d", "final.html"]);
    const more = crumbs[2];
    expect(more.ellipsis).toBe(true);
    expect(more.hidden?.map((crumb) => crumb.path)).toEqual(["/data/a/", "/data/a/b/", "/data/a/b/c/"]);
  });
  it("collapses home-relative folders too, and the …/name fallback hides the root", () => {
    const crumbs = breadcrumbCrumbs("~/pwb_runs/home_swap/old_1/", { dir: true, shown: "~/…/old_1" });
    expect(labels(crumbs)).toEqual(["~", "…", "old_1"]);
    expect(crumbs[1].hidden?.map((crumb) => crumb.label)).toEqual(["pwb_runs", "home_swap"]);
    const tight = breadcrumbCrumbs("/data/a/b/final.html", { dir: false, shown: "…/final.html" });
    expect(labels(tight)).toEqual(["…", "final.html"]);
    expect(tight[0].hidden?.map((crumb) => crumb.path)).toEqual(["/", "/data/", "/data/a/", "/data/a/b/"]);
  });
  it("ignores a shown text that does not match the path", () => {
    expect(labels(breadcrumbCrumbs("/data/a/x.R", { dir: false, shown: "/other/…/y.R" }))).toEqual(["/", "data", "a", "x.R"]);
  });
});
