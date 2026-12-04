import { beforeEach, describe, expect, it } from "vitest";
import { createShinyBridge } from "./bridge";

let inputValues: Array<{ id: string; value: Record<string, unknown> }>;

beforeEach(() => {
  inputValues = [];
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  (globalThis as any).Shiny = {
    setInputValue: (id: string, value: Record<string, unknown>) => inputValues.push({ id, value }),
    addCustomMessageHandler: () => {},
  };
});

describe("bridge resumeInterrupted (Plan 191)", () => {
  it("adds resumeInterrupted to the next message of that thread only", () => {
    const bridge = createShinyBridge("chat");
    bridge.markResumeInterrupted("t1");
    bridge.sendUserMessage("hello", "t2");
    bridge.sendUserMessage("Continue from where it stopped.", "t1");
    bridge.sendUserMessage("next", "t1");
    const sent = inputValues.filter((entry) => entry.id === "chat").map((entry) => entry.value);
    expect(sent.map((value) => [value.threadId, value.resumeInterrupted ?? false])).toEqual([
      ["t2", false], ["t1", true], ["t1", false],
    ]);
  });
});
