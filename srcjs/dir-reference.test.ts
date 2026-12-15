import { describe, expect, it } from "vitest";
import { dirReferenceAction } from "./dir-reference";

describe("folder reference click route (0.5.8.9046)", () => {
  const both = { projectTab: true, filesPane: true };
  it("a folder inside the project opens the Project tab", () => {
    expect(dirReferenceAction({ path: "/p/R", projectPath: "R" }, both)).toEqual({ kind: "project", projectPath: "R" });
    expect(dirReferenceAction({ path: "/p", projectPath: "" }, both)).toEqual({ kind: "project", projectPath: "" });
  });
  it("a folder outside the project goes to the Files pane", () => {
    expect(dirReferenceAction({ path: "/home/u/out" }, both)).toEqual({ kind: "files-pane", path: "/home/u/out" });
  });
  it("falls back to the Files pane without a Project tab, and offers nothing without either", () => {
    expect(dirReferenceAction({ path: "/p/R", projectPath: "R" }, { projectTab: false, filesPane: true }))
      .toEqual({ kind: "files-pane", path: "/p/R" });
    expect(dirReferenceAction({ path: "/home/u/out" }, { projectTab: true, filesPane: false })).toBeNull();
    expect(dirReferenceAction({ path: "/p/R", projectPath: "R" }, { projectTab: false, filesPane: false })).toBeNull();
    expect(dirReferenceAction(null, both)).toBeNull();
  });
});
