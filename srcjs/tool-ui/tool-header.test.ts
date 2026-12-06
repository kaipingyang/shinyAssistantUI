import { describe, expect, it } from "vitest";
import {
  lineChange, runToolName, toolHeaderName, toolKind, toolResultSummary, toolRunKeys,
} from "./tool-header";

describe("toolKind / toolHeaderName", () => {
  it("maps tools to line-icon kinds", () => {
    expect(toolKind("Bash")).toBe("terminal");
    expect(toolKind("Read")).toBe("file");
    expect(toolKind("Edit")).toBe("edit");
    expect(toolKind("Write")).toBe("edit");
    expect(toolKind("WebSearch")).toBe("search");
    expect(toolKind("WebFetch")).toBe("web");
    expect(toolKind("Grep")).toBe("code-search");
    expect(toolKind("Agent")).toBe("agent");
    expect(toolKind("TodoWrite")).toBe("todo");
    expect(toolKind("mcp__r_session__run_r")).toBe("mcp");
    expect(toolKind("Something")).toBe("other");
  });
  it("shows MCP tools as server · tool", () => {
    expect(toolHeaderName("mcp__r_session__run_r")).toBe("r_session · run_r");
    expect(toolHeaderName("Bash")).toBe("Bash");
  });
});

describe("toolResultSummary", () => {
  it("is empty while the call is pending", () => {
    expect(toolResultSummary("Bash", {}, undefined, false, true)).toBeNull();
  });
  it("reports the Bash exit code", () => {
    expect(toolResultSummary("Bash", { command: "ls" }, "a\nb", false, false)).toEqual({ text: "exit 0", tone: "default" });
    expect(toolResultSummary("Bash", {}, "Exit code 2\nboom", true, false)).toEqual({ text: "exit 2", tone: "error" });
    expect(toolResultSummary("Bash", {}, "Command running in background with ID: x", false, false))
      .toEqual({ text: "background", tone: "default" });
    expect(toolResultSummary("Bash", {}, "Interrupted", true, false)).toBeNull();
    expect(toolResultSummary("Bash", {}, "some error", true, false)).toBeNull();
  });
  it("counts numbered Read lines only", () => {
    expect(toolResultSummary("Read", {}, "     1\ta\n     2\tb\n     3\tc", false, false))
      .toEqual({ text: "3 lines", tone: "default" });
    expect(toolResultSummary("Read", {}, "1→only", false, false)).toEqual({ text: "1 line", tone: "default" });
    expect(toolResultSummary("Read", {}, "no numbers here", false, false)).toBeNull();
  });
  it("reports Edit / MultiEdit / Write line changes", () => {
    expect(toolResultSummary("Edit", { old_string: "a\nb\nc", new_string: "a\nB\nB2\nc" }, "ok", false, false))
      .toEqual({ text: "+2 −1", tone: "default" });
    expect(toolResultSummary("MultiEdit", { edits: [
      { old_string: "x", new_string: "y" }, { old_string: "", new_string: "z\nw" },
    ] }, "ok", false, false)).toEqual({ text: "+3 −1", tone: "default" });
    expect(toolResultSummary("Write", { content: "a\nb\n" }, "ok", false, false)).toEqual({ text: "+2", tone: "default" });
    expect(toolResultSummary("Edit", { old_string: "a" }, "ok", false, false)).toBeNull();
    expect(toolResultSummary("Edit", { old_string: "a", new_string: "b" }, "err", true, false)).toBeNull();
  });
  it("leaves other tools without a summary", () => {
    expect(toolResultSummary("WebSearch", { query: "q" }, "results", false, false)).toBeNull();
  });
  it("lineChange keeps common prefix and suffix out", () => {
    expect(lineChange("a\nb", "a\nb")).toEqual({ added: 0, removed: 0 });
    expect(lineChange("", "x")).toEqual({ added: 1, removed: 0 });
  });
});

const tc = (toolName: string, parent?: string) => ({
  type: "tool-call", toolName, artifact: parent ? { parentToolCallId: parent } : {},
});

describe("toolRunKeys", () => {
  it("merges consecutive calls of the same tool and splits on another tool", () => {
    const keys = toolRunKeys([tc("WebSearch"), tc("WebSearch"), tc("Bash"), tc("WebSearch")]);
    expect(keys[0]).toBe(keys[1]);
    expect(keys[1]).not.toBe(keys[2]);
    expect(keys[2]).not.toBe(keys[3]);
    expect(keys[3]).toBe(keys[0]); // same string; the Bash in between still splits the run
  });
  it("splits on non tool parts", () => {
    const keys = toolRunKeys([tc("Read"), { type: "text" }, tc("Read")]);
    expect(keys[1]).toBeNull();
    expect(keys[0]).toBe("group-run:Read::");
  });
  it("lets ToolSearch join the next real tool, else the previous one", () => {
    const k1 = toolRunKeys([tc("ToolSearch"), tc("WebSearch"), tc("WebSearch")]);
    expect(k1[0]).toBe(k1[1]);
    const k2 = toolRunKeys([tc("Bash"), tc("ToolSearch")]);
    expect(k2[1]).toBe(k2[0]);
    const k3 = toolRunKeys([tc("ToolSearch")]);
    expect(k3[0]).toBe("group-run:ToolSearch::");
  });
  it("never merges calls with different parents (sub-agent depth)", () => {
    const keys = toolRunKeys([tc("Bash", "agent-1"), tc("Bash", "agent-1"), tc("Bash")]);
    expect(keys[0]).toBe(keys[1]);
    expect(keys[1]).not.toBe(keys[2]);
  });
  it("names a run after its first real member", () => {
    expect(runToolName(["ToolSearch", "WebSearch", "WebSearch"])).toEqual({ name: "WebSearch", count: 2 });
    expect(runToolName(["ToolSearch"])).toEqual({ name: "ToolSearch", count: 1 });
  });
});
