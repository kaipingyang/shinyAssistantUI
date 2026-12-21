import { describe, expect, it } from "vitest";
import { parseBashResult } from "./bash-result";

describe("parseBashResult", () => {
  it("reads the plain string the CLI writes to the transcript (history path)", () => {
    expect(parseBashResult("hello\nworld\n", false)).toEqual({
      stdout: "hello\nworld\n", stderr: "", interrupted: false, isImage: false,
    });
  });

  it("joins a text-block array", () => {
    const view = parseBashResult([{ type: "text", text: "a" }, { type: "text", text: "b" }], false);
    expect(view?.stdout).toBe("a\nb");
    expect(view?.stderr).toBe("");
  });

  it("splits stdout and stderr of the structured tool_use_result (live path)", () => {
    const view = parseBashResult({
      stdout: "out line", stderr: "warning: x", interrupted: false, isImage: false,
      noOutputExpected: false,
    }, false);
    expect(view).toEqual({ stdout: "out line", stderr: "warning: x", interrupted: false, isImage: false });
  });

  it("accepts the structured result serialized as a JSON string", () => {
    const view = parseBashResult(JSON.stringify({ stdout: "x", stderr: "y", interrupted: true }), false);
    expect(view).toMatchObject({ stdout: "x", stderr: "y", interrupted: true });
  });

  it("keeps ordinary JSON output of a command as stdout", () => {
    const text = '{"name":"pkg","version":"1.0"}';
    expect(parseBashResult(text, false)?.stdout).toBe(text);
  });

  it("takes the exit code off the first line of a failed command", () => {
    expect(parseBashResult("Exit code 2\nls: cannot access 'x'", true)).toMatchObject({
      exitCode: 2, stdout: "ls: cannot access 'x'",
    });
    expect(parseBashResult("Error: Exit code 1\nboom", true)).toMatchObject({ exitCode: 1, stdout: "boom" });
    // Successful output that happens to start with the words is left alone.
    expect(parseBashResult("Exit code 3\nnot an error", false)?.exitCode).toBeUndefined();
  });

  it("marks the synthetic Interrupted result", () => {
    expect(parseBashResult("Interrupted", true)).toMatchObject({ interrupted: true, stdout: "" });
  });

  it("reads the background task id", () => {
    expect(parseBashResult({ stdout: "", stderr: "", backgroundTaskId: "b12" }, false))
      .toMatchObject({ backgroundTaskId: "b12", stdout: "" });
  });

  it("returns null for values it cannot read", () => {
    expect(parseBashResult(undefined, false)).toBeNull();
    expect(parseBashResult({ foo: 1 }, false)).toBeNull();
    expect(parseBashResult(42, false)).toBeNull();
  });
});
