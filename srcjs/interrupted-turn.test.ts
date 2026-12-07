import { describe, expect, it } from "vitest";
import { detectInterruptedTurn, isContinueText } from "./interrupted-turn";

const tool = (toolName = "Bash") => ({ type: "tool-call", toolCallId: "t", toolName, args: {}, result: "ok" });
const text = (value: string) => ({ type: "text", text: value });

describe("detectInterruptedTurn", () => {
  it("flags restored history that ends on a tool call", () => {
    expect(detectInterruptedTurn([
      { id: "h-u1", role: "user", content: [text("run")] },
      { id: "h-a1", role: "assistant", content: [tool()], metadata: { custom: { endedAt: "2026-12-04T12:31:06Z" } } },
    ])).toEqual({ messageId: "h-a1", toolName: "Bash", endedAt: "2026-12-04T12:31:06Z" });
  });

  it("ignores a turn that ended with text, a user stop, a user message, or a live run", () => {
    expect(detectInterruptedTurn([{ id: "h-a1", role: "assistant", content: [tool(), text("Done.")] }])).toBeNull();
    expect(detectInterruptedTurn([
      { id: "h-a1", role: "assistant", content: [tool()], metadata: { custom: { userStopped: true } } },
    ])).toBeNull();
    expect(detectInterruptedTurn([
      { id: "h-a1", role: "assistant", content: [tool()] },
      { id: "user-1", role: "user", content: [text("继续")] },
    ])).toBeNull();
    expect(detectInterruptedTurn([{ id: "tool-abc", role: "assistant", content: [tool()] }])).toBeNull();
    expect(detectInterruptedTurn([])).toBeNull();
    expect(detectInterruptedTurn(undefined)).toBeNull();
  });

  it("ignores a reply still running in the background after its page left (Plan 203)", () => {
    expect(detectInterruptedTurn([
      { id: "h-a1", role: "assistant", content: [tool()], metadata: { custom: { stillRunning: true } } },
    ])).toBeNull();
  });
});

describe("isContinueText", () => {
  it("accepts short continue requests only", () => {
    for (const value of ["继续", " 继续。", "Continue", "go on!", "继续吧", "resume"]) {
      expect(isContinueText(value)).toBe(true);
    }
    for (const value of ["继续看看 teal.slice 的问题", "don't continue", "", "continue with plan B"]) {
      expect(isContinueText(value)).toBe(false);
    }
  });
});
