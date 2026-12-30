// @vitest-environment jsdom
import React from "react";
import { describe, it, expect, beforeEach, afterEach, vi } from "vitest";
import { renderHook, act, cleanup } from "@testing-library/react";
import { useShinyRuntime } from "./runtime";
import { shortKey } from "./diagnostics";
import {
  A2uiProtocolController,
  classifyCanonicalPart,
  getCanonicalA2uiMarker,
  toPresentA2uiPart,
} from "./a2ui/protocol";

describe("confirmed file references", () => {
  it("keeps an open pending until its matching backend acknowledgement arrives", async () => {
    const { result } = setup({ file_open: true, file_open_protocol: 1 });
    const threadId = currentThreadId(result);
    let opened: Promise<boolean> | void;
    act(() => { opened = result.current.openFile("R/app.R", 17); });
    const request = inputs.filter((item) => item.id === "test_open_file").at(-1)!.value;
    expect(request).toMatchObject({ version: 1, path: "R/app.R", line: 17, threadId });
    expect(typeof request.requestId).toBe("string");
    await fireR("file-open-result", {
      version: 1, requestId: request.requestId, threadId, ok: true,
    });
    await expect(opened).resolves.toBe(true);
  });

  it("uses structured hints but not Bash guesses after history load and isolates threads", async () => {
    const { result } = setup({ persistence: "server", file_open: true, file_reference_protocol: 1 });
    await fireR("sessions", { sessions: [{ id: "file-history", title: "File history" }] });
    await act(async () => result.current.runtime.threads.switchToThread("file-history"));
    const request = inputs.filter((item) => item.value?.type === "load_session").at(-1)!.value;
    await fireR("load-thread", {
      threadId: "file-history", requestId: request.requestId,
      messages: [
        { id: "file-history-text", role: "assistant",
          content: [{ type: "text", text: "Now update `settings.json:7`." }] },
        { id: "file-history-bash", role: "assistant",
          content: [{ type: "tool-call", toolCallId: "history-bash", toolName: "Bash",
            args: { command: "ls -l ~/.config/example/settings.json" }, result: "Listed" }] },
        { id: "file-history-read", role: "assistant",
          content: [{ type: "tool-call", toolCallId: "history-read", toolName: "Read",
            args: { file_path: "~/.config/example/known.json" }, result: "Read" }] },
      ],
    });
    expect(result.current.fileReferences?.candidate("settings.json")).toBe("settings.json");
    expect(result.current.fileReferences?.candidate("known.json")).toBe("~/.config/example/known.json");
    const view = result.current.fileReferences!;
    const unsubscribe = view.client.subscribe(view, "settings.json", () => {});
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)); });
    const check = inputs.filter((item) => item.id === "test_resolve_files").at(-1)!.value;
    expect(check).toMatchObject({ version: 1, threadId: "file-history", paths: ["settings.json"] });
    await fireR("file-references", {
      version: 1, requestId: check.requestId, threadId: "file-history",
      files: [{ path: "settings.json", resolvedPath: null }],
    });
    expect(view.client.getSnapshot(view, "settings.json")).toBeNull();
    unsubscribe();
    await act(async () => result.current.switchToNewThread());
    const freshId = currentThreadId(result);
    expect(result.current.fileReferences?.threadId).toBe(freshId);
    expect(result.current.fileReferences?.candidate("known.json")).toBe("known.json");
    await act(async () => {
      result.current.runtime.thread.composer.setText("List the active config");
      await result.current.runtime.thread.composer.send();
    });
    await fireR("tool-call", {
      threadId: freshId, toolCallId: "live-read", toolName: "Read",
      args: { file_path: "/tmp/other-project/known.json" },
    });
    await act(async () => result.current.openFile("/tmp/other-project/known.json", 9));
    expect(inputs.filter((item) => item.id === "test_open_file").at(-1)?.value)
      .toMatchObject({ path: "/tmp/other-project/known.json", line: 9, threadId: freshId });
  });
});

describe("long-task error recovery", () => {
  it("renders background approval after cold history load without starting a foreground run", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = "cold-background";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Cold history" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const requests = inputs.filter((item) => item.value?.type === "load_session");
    await fireR("load-thread", {
      threadId, requestId: requests[requests.length - 1].value.requestId,
      messages: [{ id: "existing", role: "assistant", content: [{ type: "text", text: "History" }] }],
    });
    await fireR("tool-call", {
      threadId, toolCallId: "cold-permission", toolName: "Bash", args: {},
      argsText: "{}", annotations: { requiresApproval: true, inputId: "test" },
    });
    expect(JSON.stringify(messages(result))).toContain("cold-permission");
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
    await act(async () => result.current.sendToolApproval("cold-permission", true));
    await fireR("tool-result", { threadId, toolCallId: "cold-permission", result: "Recovered tool result" });
    expect(JSON.stringify(messages(result))).toContain("Recovered tool result");
    await fireR("proactive-messages", {
      version: 1, operation: "replace", threadId, revision: 1, afterRunId: null,
      messages: [{ id: "cold-reply", role: "assistant",
        content: [{ type: "text", text: "Cold recovered reply" }] }],
    });
    expect(JSON.stringify(messages(result))).toContain("Cold recovered reply");
    expect(inputs.filter((item) => item.id === "test" && item.value?.text)).toHaveLength(0);
    await fireR("tool-call", {
      threadId, runId: "old-browser-run", toolCallId: "stale-tool", toolName: "Bash", args: {},
    });
    await fireR("tool-call", {
      threadId: "unknown-history", toolCallId: "unknown-tool", toolName: "Bash", args: {},
    });
    expect(JSON.stringify(messages(result))).not.toContain("stale-tool");
    expect(result.current.runtime.threads.getState().threadIds).not.toContain("unknown-history");
    await act(async () => result.current.runtime.threads.getItemById(threadId).delete());
    await fireR("tool-call", {
      threadId, toolCallId: "deleted-tool", toolName: "Bash", args: {},
    });
    expect(result.current.runtime.threads.getState().threadIds).not.toContain(threadId);
  });

  it("keeps answered background approvals in place across snapshots and tracks the queue (0.5.9.9008)", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = "bg-dock";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Background dock" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const requests = inputs.filter((item) => item.value?.type === "load_session");
    const history = [
      { id: "h1", role: "assistant", content: [{ type: "text", text: "Launched agents" }] },
    ];
    await fireR("load-thread", {
      threadId, requestId: requests[requests.length - 1].value.requestId, messages: history,
    });
    await fireR("tool-call", {
      threadId, toolCallId: "bg-1", toolName: "Bash", args: {}, argsText: "{}",
      annotations: { requiresApproval: true, backgroundApproval: true, inputId: "test",
        agentId: "agent-1", parentToolCallId: "agent-call-1", agentLabel: "Review" },
    });
    await fireR("approval-queue", { threadId, entries: [{ requestId: "r2", toolCallId: "bg-2", toolName: "Bash" }] });
    expect(result.current.approvalQueue).toEqual([
      { requestId: "r2", toolCallId: "bg-2", toolName: "Bash", agentId: undefined, agentLabel: undefined },
    ]);
    await act(async () => result.current.sendToolApproval("bg-1", true));
    // A snapshot without the sidechain call keeps the answered card where it was.
    await fireR("proactive-messages", {
      version: 1, operation: "replace", threadId, revision: 1, afterRunId: null,
      messages: [...history, { id: "h2", role: "assistant", content: [{ type: "text", text: "Tick" }] }],
    });
    expect(messages(result).map((message) => message.id)).toEqual(["h1", "tool-bg-1", "h2"]);
    expect(JSON.stringify(messages(result))).toContain('"approvalResult":"approved"');
    // The agent ended: its answered card leaves with the next snapshot.
    await fireR("task", { threadId, taskId: "agent-1", kind: "notification", status: "completed", toolUseId: "agent-call-1" });
    await fireR("proactive-messages", {
      version: 1, operation: "replace", threadId, revision: 2, afterRunId: null, messages: history,
    });
    expect(messages(result).map((message) => message.id)).toEqual(["h1"]);
    await fireR("approval-queue", { threadId, entries: [] });
    expect(result.current.approvalQueue).toEqual([]);
  });

  it("applies matching authoritative history after an error and retains the error notice", async () => {
    const { result } = setup({ persistence: "server" });
    await act(async () => {
      result.current.runtime.thread.composer.setText("Progress question");
      await result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(result);
    const runId = inputs.find((item) => item.id === "test" && item.value?.text === "Progress question")!.value.runId;
    const replacement = {
      version: 1, operation: "replace", threadId, revision: 1, afterRunId: runId,
      messages: [
        { id: "canonical-user", role: "user", content: [{ type: "text", text: "Progress question" }] },
        { id: "canonical-answer", role: "assistant", content: [{ type: "text", text: "Completed progress report" }] },
      ],
    };
    await fireR("proactive-messages", replacement);
    await fireR("error", { threadId, runId, message: "Synthetic upstream failure" });
    expect(messages(result).some((message) => message.id === "canonical-answer")).toBe(true);
    expect(JSON.stringify(messages(result))).toContain("Synthetic upstream failure");
    await fireR("proactive-messages", {
      ...replacement, revision: 2,
      messages: [...replacement.messages,
        { id: "late-detail", role: "assistant", content: [{ type: "text", text: "Late detail" }] }],
    });
    expect(messages(result).some((message) => message.id === "late-detail")).toBe(true);
    expect(JSON.stringify(messages(result))).toContain("Synthetic upstream failure");
  });

  it("does not apply the failed run's history over a later foreground question", async () => {
    const { result } = setup({ persistence: "server" });
    await act(async () => {
      result.current.runtime.thread.composer.setText("First question");
      await result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(result);
    const runId = inputs.find((item) => item.id === "test")!.value.runId;
    await fireR("error", { threadId, runId, message: "First failure" });
    await act(async () => {
      result.current.runtime.thread.composer.setText("Second question");
      await result.current.runtime.thread.composer.send();
    });
    await fireR("proactive-messages", {
      version: 1, operation: "replace", threadId, revision: 99, afterRunId: runId,
      messages: [{ id: "obsolete", role: "assistant", content: [{ type: "text", text: "Old answer" }] }],
    });
    expect(messages(result).some((message) => message.id === "obsolete")).toBe(false);
    expect(JSON.stringify(messages(result))).toContain("Second question");
  });

  it("allows retrying a Task Stop after an explicit action failure", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = currentThreadId(result);
    await fireR("task", { threadId, taskId: "background", kind: "started" });
    await act(async () => result.current.stopTask("background"));
    const request = inputs.find((item) => item.id === "test_action")!.value;
    await fireR("action-result", {
      threadId, requestId: request.requestId, actionId: "stoptask:background",
      status: "error", message: "Stop was rejected",
    });
    expect(result.current.tasks[0].stopping).toBe(false);
    await act(async () => result.current.stopTask("background"));
    expect(inputs.filter((item) => item.id === "test_action")).toHaveLength(2);
  });

  it("does not restore a cancelled run when its drain ends with an error", async () => {
    const { result } = setup({ persistence: "server" });
    await act(async () => {
      result.current.runtime.thread.composer.setText("Cancel this question");
      await result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(result);
    const runId = inputs.find((item) => item.id === "test")!.value.runId;
    await act(async () => result.current.cancelRun());
    const replacement = {
      version: 1, operation: "replace", threadId, revision: 1, afterRunId: runId,
      messages: [{ id: "cancelled-answer", role: "assistant",
        content: [{ type: "text", text: "Must not restore after Stop" }] }],
    };
    await fireR("proactive-messages", replacement);
    await fireR("error", { threadId, runId, message: "Connection closed during Stop" });
    await fireR("proactive-messages", { ...replacement, revision: 2 });
    expect(messages(result).some((message) => message.id === "cancelled-answer")).toBe(false);
    expect(JSON.stringify(messages(result))).toContain("Cancel this question");
  });

  it("keeps Stop unconfirmed after ACK and allows a retry after the terminal deadline", async () => {
    vi.useFakeTimers();
    const { result } = setup({ persistence: "server" });
    const threadId = currentThreadId(result);
    await fireR("task", { threadId, taskId: "background", kind: "started" });
    await act(async () => result.current.stopTask("background"));
    const first = inputs.find((item) => item.id === "test_action")!.value;
    await fireR("action-result", {
      threadId, requestId: first.requestId, actionId: "stoptask:background",
      status: "ok", message: "Stop requested",
    });
    expect(result.current.tasks[0].stopping).toBe(true);
    await act(async () => { await vi.advanceTimersByTimeAsync(15_001); });
    expect(result.current.tasks[0]).toMatchObject({
      stopping: false, stopError: expect.stringContaining("not confirmed"),
    });
    await act(async () => result.current.stopTask("background"));
    const requests = inputs.filter((item) => item.id === "test_action");
    expect(requests).toHaveLength(2);
    expect(result.current.tasks[0]).toMatchObject({ stopping: true });
    expect(result.current.tasks[0].stopError).toBeUndefined();

    await fireR("action-result", {
      threadId, requestId: first.requestId, actionId: "stoptask:background",
      status: "error", message: "Late failure from old request",
    });
    expect(result.current.tasks[0].stopping).toBe(true);
    await fireR("task", {
      threadId, taskId: "background", kind: "notification", status: "stopped",
    });
    await fireR("action-result", {
      threadId, requestId: requests[1].value.requestId, actionId: "stoptask:background",
      status: "error", message: "Late failure after terminal",
    });
    await act(async () => { await vi.advanceTimersByTimeAsync(15_001); });
    expect(result.current.tasks).toHaveLength(0);
    await act(async () => result.current.stopTask("background"));
    expect(inputs.filter((item) => item.id === "test_action")).toHaveLength(2);
    expect(JSON.stringify(messages(result))).toContain("Task is stopped");
    expect(JSON.stringify(messages(result))).not.toContain("Late failure");
  });

  it("marks disconnected task status as terminal without claiming Stop succeeded", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = currentThreadId(result);
    await fireR("task", { threadId, taskId: "background", kind: "started" });
    await act(async () => result.current.stopTask("background"));
    await fireR("task", {
      threadId, taskId: "background", kind: "updated", status: "disconnected",
      summary: "Connection closed; task outcome is unknown.",
    });
    expect(result.current.tasks).toHaveLength(0);
    await act(async () => result.current.stopTask("background"));
    expect(inputs.filter((item) => item.id === "test_action")).toHaveLength(1);
    expect(JSON.stringify(messages(result))).toContain("disconnected");
    expect(JSON.stringify(messages(result))).not.toContain("Task is stopped");
  });

  it("preserves an unanswered background approval across history refresh and proactive snapshots", async () => {
    const { result } = setup({ persistence: "server" });
    const original = currentThreadId(result);
    const threadId = "approval-history";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Background approval" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const initial = inputs.filter((item) => item.value?.type === "load_session");
    await fireR("load-thread", {
      threadId, requestId: initial[initial.length - 1].value.requestId, messages: [],
    });
    await act(async () => {
      result.current.runtime.thread.composer.setText("Start a background task");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = inputs.filter((item) => item.id === "test" && item.value?.runId);
    const runId = outbound[outbound.length - 1].value.runId;
    await fireR("done", { threadId, runId });
    await fireR("tool-call", {
      threadId, toolCallId: "background-permission", toolName: "Bash",
      args: { command: "echo synthetic" }, argsText: '{"command":"echo synthetic"}',
      annotations: { requiresApproval: true, inputId: "test" },
    });
    await act(async () => result.current.runtime.threads.switchToThread(original));
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const refreshes = inputs.filter((item) => item.value?.type === "load_session");
    await fireR("load-thread", {
      threadId, requestId: refreshes[refreshes.length - 1].value.requestId, messages: [],
    });
    expect(JSON.stringify(messages(result))).toContain("background-permission");
    await fireR("proactive-messages", {
      version: 1, operation: "replace", threadId, revision: 1, afterRunId: runId, messages: [],
    });
    expect(JSON.stringify(messages(result))).toContain("background-permission");
    await act(async () => result.current.sendToolApproval("background-permission", true));
    expect(JSON.stringify(messages(result))).toContain('"approvalResult":"approved"');
    await fireR("tool-result", {
      threadId, toolCallId: "background-permission", result: "Actual background result",
    });
    expect(JSON.stringify(messages(result))).toContain("Actual background result");
    await fireR("proactive-messages", {
      version: 1, operation: "replace", threadId, revision: 2, afterRunId: runId, messages: [],
    });
    expect(messages(result)).toHaveLength(0);
  });
});

// mock 全局 Shiny：捕获注册的 customMessageHandler + 记录 setInputValue
type Handler = (data: unknown) => void;
let handlers: Map<string, Handler>;
let inputs: Array<{ id: string; value: any }>;

beforeEach(() => {
  handlers = new Map();
  inputs = [];
  localStorage.clear();
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  (globalThis as any).Shiny = {
    addCustomMessageHandler: (t: string, h: Handler) => handlers.set(t, h),
    setInputValue: (id: string, value: unknown) => inputs.push({ id, value }),
  };
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  vi.useRealTimers();
});

// 模拟 R 发送 customMessage（带 inputId 前缀 "test:"）
async function fireR(type: string, data: unknown) {
  await act(async () => {
    handlers.get(`test:${type}`)?.(data);
  });
}

function setup(config: Record<string, unknown> = {}) {
  return renderHook(() => useShinyRuntime("test", config));
}

function setupCopilot(status: "disabled" | "checking" | "starting" | "ready" | "failed" = "checking", autoStart = true) {
  return setup({
    addons: {
      copilotService: { version: 1, state: { status, autoStart } },
    },
  });
}

// 当前线程消息
function messages(result: ReturnType<typeof setup>["result"]) {
  return result.current.runtime.thread.getState().messages;
}
function currentThreadId(result: ReturnType<typeof setup>["result"]) {
  return result.current.runtime.threads.getState().mainThreadId;
}

describe("useShinyRuntime — onNew 基本流", () => {
  it("发消息 → user 气泡 + 出站 setInputValue", async () => {
    const { result } = setup();
    expect(result.current.submissionRevision).toBe(0);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("hello");
      await result.current.runtime.thread.composer.send();
    });
    expect(result.current.submissionRevision).toBe(1);
    const msgs = messages(result);
    const userMsg = msgs.find((m) => m.role === "user");
    expect(userMsg).toBeTruthy();
    // 出站消息发到 inputId "test"
    const sent = inputs.find((i) => i.id === "test");
    expect(sent).toBeTruthy();
    expect(sent!.value.text).toBe("hello");
  });

  it("chunk 累积到同一 assistant 消息", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("hi");
      await result.current.runtime.thread.composer.send();
    });

    const tid = currentThreadId(result);
    await fireR("chunk", { text: "Hello ", threadId: tid });
    await fireR("chunk", { text: "world", threadId: tid });
    const msgs = messages(result);
    const assistant = msgs.find((m) => m.role === "assistant");
    expect(assistant).toBeTruthy();
    const text = (assistant!.content as any[]).filter((p) => p.type === "text").map((p) => p.text).join("");
    expect(text).toBe("Hello world");
  });

  it("done → isRunning false + localStorage 落盘", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("hi");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("chunk", { text: "reply", threadId: tid });
    await fireR("done", { threadId: tid });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
    const saved = localStorage.getItem(`shinyAssistantUI:test:msgs:${tid}`);
    expect(saved).toBeTruthy();
    expect(saved).toContain("reply");
  });
});

describe("useShinyRuntime — per-thread composer drafts", () => {
  it("preserves independent unsent text while switching between threads", async () => {
    const { result } = setup();
    const threadA = currentThreadId(result);

    await act(async () => {
      result.current.runtime.thread.composer.setText("draft A");
      result.current.switchToNewThread();
    });
    const threadB = currentThreadId(result);
    expect(threadB).not.toBe(threadA);
    expect(result.current.runtime.thread.composer.getState().text).toBe("");

    await act(async () => {
      result.current.runtime.thread.composer.setText("draft B");
      result.current.runtime.threads.switchToThread(threadA);
    });
    expect(result.current.runtime.thread.composer.getState().text).toBe("draft A");

    await act(async () => result.current.runtime.threads.switchToThread(threadB));
    expect(result.current.runtime.thread.composer.getState().text).toBe("draft B");
  });

  // 0.5.9.9000: switching threads rebuilds the composer; attachments used to be lost.
  const png = (name: string) =>
    new File([new Uint8Array([137, 80, 78, 71, 1, 2, 3])], name, { type: "image/png" });
  const attachmentNames = (result: ReturnType<typeof setup>["result"]) =>
    result.current.runtime.thread.composer.getState().attachments.map((a) => a.name);
  const settle = async () => {
    for (let i = 0; i < 5; i++) await act(async () => { await Promise.resolve(); });
  };

  it("keeps every pasted image of a draft across repeated thread switches", async () => {
    const { result } = setup();
    const threadA = currentThreadId(result);
    await act(async () => {
      result.current.runtime.thread.composer.setText("look");
      await result.current.runtime.thread.composer.addAttachment(png("shot1.png"));
    });
    await act(async () => result.current.switchToNewThread());
    const threadB = currentThreadId(result);
    expect(attachmentNames(result)).toEqual([]);
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    await settle();
    expect(result.current.runtime.thread.composer.getState().text).toBe("look");
    expect(attachmentNames(result)).toEqual(["shot1.png"]);

    await act(async () => {
      await result.current.runtime.thread.composer.addAttachment(png("shot2.png"));
    });
    await act(async () => result.current.runtime.threads.switchToThread(threadB));
    await settle();
    expect(attachmentNames(result)).toEqual([]);
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    await settle();
    expect(attachmentNames(result)).toEqual(["shot1.png", "shot2.png"]);

    await act(async () => result.current.runtime.threads.switchToThread(threadB));
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    await settle();
    expect(attachmentNames(result)).toEqual(["shot1.png", "shot2.png"]);
    expect(result.current.runtime.thread.composer.getState().text).toBe("look");
  });

  it("a removed attachment stays removed after switching away and back", async () => {
    const { result } = setup();
    const threadA = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.addAttachment(png("one.png"));
      await result.current.runtime.thread.composer.addAttachment(png("two.png"));
    });
    await act(async () => {
      await result.current.runtime.thread.composer.getAttachmentByIndex(0).remove();
    });
    expect(attachmentNames(result)).toEqual(["two.png"]);
    await act(async () => result.current.switchToNewThread());
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    await settle();
    expect(attachmentNames(result)).toEqual(["two.png"]);
  });

  it("does not move a draft's attachments into the thread opened while restoring", async () => {
    const { result } = setup();
    const threadA = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.addAttachment(png("a1.png"));
      await result.current.runtime.thread.composer.addAttachment(png("a2.png"));
    });
    await act(async () => result.current.switchToNewThread());
    const threadB = currentThreadId(result);
    await act(async () => {
      void result.current.runtime.threads.switchToThread(threadA);
    });
    await act(async () => result.current.runtime.threads.switchToThread(threadB));
    await settle();
    expect(attachmentNames(result)).toEqual([]);
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    await settle();
    expect(attachmentNames(result)).toEqual(["a1.png", "a2.png"]);
  });

  it("sending a draft with an attachment clears it for later switches", async () => {
    const { result } = setup();
    const threadA = currentThreadId(result);
    await act(async () => {
      result.current.runtime.thread.composer.setText("with file");
      await result.current.runtime.thread.composer.addAttachment(
        new File(["notes"], "notes.txt", { type: "text/plain" }),
      );
      await result.current.runtime.thread.composer.send();
    });
    await settle();
    expect(attachmentNames(result)).toEqual([]);
    await act(async () => result.current.switchToNewThread());
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    await settle();
    expect(attachmentNames(result)).toEqual([]);
    expect(result.current.runtime.thread.composer.getState().text).toBe("");
  });

  it("does not restore a submitted draft after switching away and back", async () => {
    const { result } = setup();
    const threadA = currentThreadId(result);

    await act(async () => {
      result.current.runtime.thread.composer.setText("send once");
      await result.current.runtime.thread.composer.send();
    });
    expect(result.current.runtime.thread.composer.getState().text).toBe("");

    await act(async () => result.current.switchToNewThread());
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    expect(result.current.runtime.thread.composer.getState().text).toBe("");
  });

  it("clears drafts when the addin switches working directories", async () => {
    const { result } = setup({ working_dir: "/old-project" });
    const oldThread = currentThreadId(result);

    await act(async () => {
      result.current.runtime.thread.composer.setText("old project draft");
      result.current.switchToNewThread();
    });
    await fireR("working-dir", { dir: "/new-project", recent: [] });
    expect(result.current.runtime.thread.composer.getState().text).toBe("");

    await act(async () => result.current.runtime.threads.switchToThread(oldThread));
    expect(result.current.runtime.thread.composer.getState().text).toBe("");
  });

  it("accepts Git branch updates only for the selected project", async () => {
    const { result } = setup({ working_dir: "/project/a", git_branch: "main" });
    expect(result.current.gitBranch).toBe("main");

    await fireR("git-branch", { project: "/project/old", branch: "stale" });
    expect(result.current.gitBranch).toBe("main");

    await fireR("working-dir", { dir: "/project/b", recent: [] });
    expect(result.current.gitBranch).toBeUndefined();
    await fireR("git-branch", { project: "/project/a", branch: "late-main" });
    expect(result.current.gitBranch).toBeUndefined();

    await fireR("git-branch", { project: "/project/b", branch: "feature/b" });
    expect(result.current.gitBranch).toBe("feature/b");
    await fireR("git-branch", { project: "/project/b", branch: null });
    expect(result.current.gitBranch).toBeUndefined();
  });

  it("does not resurrect a submitted local slash action", async () => {
    const { result } = setup({
      action_items: [{ id: "context", command: "context", label: "Context" }],
    });
    const threadA = currentThreadId(result);

    await act(async () => {
      result.current.runtime.thread.composer.setText("/context");
      await result.current.runtime.thread.composer.send();
      result.current.switchToNewThread();
    });
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    expect(result.current.runtime.thread.composer.getState().text).toBe("");
    expect(inputs.some((item) => item.id === "test")).toBe(false);
  });

  it("preserves archived drafts and clears permanently deleted drafts", async () => {
    const { result } = setup({ persistence: "server" });
    const threadA = "draft-server-a";
    const threadB = "draft-server-b";
    const sessions = [
      { id: threadA, title: "Draft A" },
      { id: threadB, title: "Draft B" },
    ];
    await fireR("sessions", { sessions });

    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    await act(async () => {
      result.current.runtime.thread.composer.setText("archive me");
      result.current.runtime.threads.switchToThread(threadB);
    });
    await act(async () => result.current.runtime.threads.getItemById(threadA).archive());
    await act(async () => result.current.runtime.threads.getItemById(threadA).unarchive());
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    expect(result.current.runtime.thread.composer.getState().text).toBe("archive me");

    await act(async () => result.current.runtime.threads.switchToThread(threadB));
    await act(async () => result.current.runtime.threads.getItemById(threadA).delete());
    await fireR("sessions", { sessions });
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    expect(result.current.runtime.thread.composer.getState().text).toBe("");
  });
});



describe("useShinyRuntime — globally bounded server thread windows", () => {
  it("evicts inactive windows and orphan localStorage keys across session snapshots", async () => {
    setup({ persistence: "client" });
    const makeSessions = (prefix: string) => Array.from({ length: 20 }, (_, index) => ({
      id: `${prefix}-${index}`,
      title: `${prefix} ${index}`,
    }));
    const seed = (sessions: Array<{ id: string }>) => {
      for (const session of sessions) {
        localStorage.setItem(
          `shinyAssistantUI:test:msgs:${session.id}`,
          JSON.stringify([{
            id: `message-${session.id}`,
            role: "user",
            content: [{ type: "text", text: session.id }],
          }]),
        );
      }
    };
    const messageKeys = () => Object.keys(localStorage)
      .filter((key) => key.startsWith("shinyAssistantUI:test:msgs:"));

    const first = makeSessions("first");
    seed(first);
    await fireR("sessions", { sessions: first });
    expect(messageKeys().length).toBeLessThanOrEqual(8);

    const second = makeSessions("second");
    seed(second);
    await fireR("sessions", { sessions: second });
    const retained = messageKeys();
    expect(retained.length).toBeLessThanOrEqual(8);
    expect(retained.some((key) => key.includes(":first-"))).toBe(false);
  });
});


describe("useShinyRuntime — optional memory monitor addin", () => {
  it("keeps manual refresh available if a queued retry fails after a fast reopen", () => {
    vi.useFakeTimers();
    const inputId = "memory-runtime-failed-reopen";
    let available = false;
    vi.stubGlobal("Shiny", {
      addCustomMessageHandler: (type: string, handler: Handler) => handlers.set(type, handler),
      setInputValue: (id: string, value: unknown) => {
        if (id === `${inputId}_memory_monitor_visible` && !available) throw new Error("transport unavailable");
        inputs.push({ id, value });
      },
    });
    const rendered = renderHook(() => useShinyRuntime(inputId, {
      addons: { memoryMonitor: { version: 2, ownerSeed: 71, lastRevision: 0 } },
    }));
    try {
      act(() => {
        rendered.result.current.memoryMonitor?.setVisible(true);
        rendered.result.current.memoryMonitor?.setVisible(false);
        rendered.result.current.memoryMonitor?.setVisible(true);
      });
      act(() => vi.runOnlyPendingTimers());
      expect(rendered.result.current.memoryMonitor?.refreshing).toBe(false);
      available = true;
      act(() => rendered.result.current.memoryMonitor?.refresh());
      expect(rendered.result.current.memoryMonitor?.refreshing).toBe(true);
      expect(inputs.find((input) => input.id === `${inputId}_memory_monitor_visible`)?.value)
        .toMatchObject({ version: 2, ownerId: 71, openId: 1, revision: 0 });
    } finally {
      rendered.unmount();
      vi.unstubAllGlobals();
    }
  });

  it("freezes one exact v2 snapshot per opening and cleans visibility", async () => {
    const inputId = "memory-runtime";
    const enabled = { addons: { memoryMonitor: { version: 2, ownerSeed: 10, lastRevision: 0 } } };
    const rendered = renderHook(
      ({ config }) => useShinyRuntime(inputId, config),
      { initialProps: { config: enabled as Record<string, unknown> }, reactStrictMode: true },
    );
    expect(rendered.result.current.memoryMonitor?.state).toBe("waiting");
    const dispatch = handlers.get(`${inputId}:memory-monitor-sample`);
    expect(dispatch).toBeTypeOf("function");

    act(() => rendered.result.current.memoryMonitor?.setVisible(true));
    const opens = () => inputs.filter((item) => item.id === `${inputId}_memory_monitor_visible`);
    const open1Envelope = opens().at(-1)?.value as { ownerId: number; openId: number };
    const open1 = { ownerId: open1Envelope.ownerId, openId: open1Envelope.openId };
    expect(open1.ownerId).toBeGreaterThanOrEqual(10);
    expect(open1.openId).toBe(1);
    const sample = { state: "normal", pssBytes: 80, rssBytes: 90,
      treeRssBytes: 260, treeProcessCount: 3,
      cgroupCurrentBytes: 2465 * 1024 ** 2, cgroupMaxBytes: 29296 * 1024 ** 2,
      cgroupLimited: true,
      softPssBytes: 100, hardPssBytes: 200, softRssBytes: 125, hardRssBytes: 225 };
    await act(async () => dispatch?.({ version: 2, ...open1, revision: 7, sample }));
    await act(async () => dispatch?.({ version: 2, ...open1, revision: 8, sample: { ...sample, pssBytes: 99 } }));
    expect(rendered.result.current.memoryMonitor?.sample?.pssBytes).toBe(80);
    expect(rendered.result.current.memoryMonitor?.frame?.revision).toBe(7);

    act(() => rendered.result.current.memoryMonitor?.setVisible(false));
    expect(opens().at(-1)?.value).toMatchObject({ visible: false, revision: 7 });
    act(() => rendered.result.current.memoryMonitor?.setVisible(true));
    const open2Envelope = opens().at(-1)?.value as { ownerId: number; openId: number };
    const open2 = { ownerId: open2Envelope.ownerId, openId: open2Envelope.openId };
    expect(open2.openId).toBe(open1.openId + 1);
    await act(async () => dispatch?.({ version: 2, ...open2, revision: 7, sample }));
    expect(rendered.result.current.memoryMonitor?.sample?.pssBytes).toBe(80);

    rendered.rerender({ config: {} });
    expect(rendered.result.current.memoryMonitor).toBeUndefined();
    expect(opens().at(-1)?.value).toMatchObject({ visible: false });
    await act(async () => dispatch?.({ version: 2, ...open2, revision: 9, sample }));
    expect(rendered.result.current.memoryMonitor).toBeUndefined();
    rendered.unmount();
  });

  it("exposes refresh that advances openId in place and accepts one new frame", async () => {
    const inputId = "memory-runtime-refresh";
    const enabled = { addons: { memoryMonitor: { version: 2, ownerSeed: 20, lastRevision: 0 } } };
    const rendered = renderHook(
      ({ config }) => useShinyRuntime(inputId, config),
      { initialProps: { config: enabled as Record<string, unknown> }, reactStrictMode: true },
    );
    const dispatch = handlers.get(`${inputId}:memory-monitor-sample`);
    const opens = () => inputs.filter((item) => item.id === `${inputId}_memory_monitor_visible`);
    const sample = { state: "normal", pssBytes: 80, rssBytes: 90,
      treeRssBytes: 260, treeProcessCount: 3,
      cgroupCurrentBytes: 2465 * 1024 ** 2, cgroupMaxBytes: 29296 * 1024 ** 2,
      cgroupLimited: true,
      softPssBytes: 100, hardPssBytes: 200, softRssBytes: 125, hardRssBytes: 225 };

    expect(rendered.result.current.memoryMonitor?.refresh).toBeTypeOf("function");
    act(() => rendered.result.current.memoryMonitor?.setVisible(true));
    const open1Envelope = opens().at(-1)?.value as { ownerId: number; openId: number };
    const open1 = { ownerId: open1Envelope.ownerId, openId: open1Envelope.openId };
    await act(async () => dispatch?.({ version: 2, ...open1, revision: 3, sample }));
    expect(rendered.result.current.memoryMonitor?.sample?.pssBytes).toBe(80);

    act(() => rendered.result.current.memoryMonitor?.refresh?.());
    const open2 = opens().at(-1)?.value as
      { ownerId: number; openId: number; visible: boolean; revision: number };
    expect(open2.openId).toBe(open1.openId + 1);
    expect(open2.visible).toBe(true);
    expect(open2.revision).toBe(3);

    await act(async () => dispatch?.({ version: 2, ...open1, revision: 4, sample: { ...sample, pssBytes: 55 } }));
    expect(rendered.result.current.memoryMonitor?.sample?.pssBytes).toBe(80);
    await act(async () => dispatch?.({
      version: 2, ownerId: open2.ownerId, openId: open2.openId,
      revision: 5, sample: { ...sample, pssBytes: 120 },
    }));
    expect(rendered.result.current.memoryMonitor?.sample?.pssBytes).toBe(120);
    rendered.unmount();
  });
});

describe("useShinyRuntime — optional diagnostics settings addin", () => {
  it("uses exact owner-ready/CAS ack, canonical visibility, and immutable launch state", async () => {
    const inputId = "diagnostics-settings-runtime";
    const config = { addons: { diagnosticsSettings: {
      version: 2, kind: "settings_bind", ownerSeed: 41, ownerId: 41, fields: {
      autoStartCopilotApi: { value: true, revision: 0 },
      defaultPermissionMode: { value: "default", revision: 0 },
      modeVisibility: { value: { showBypass: true, showYolo: true }, revision: 0 },
      composerDensity: { value: "comfortable", revision: 0 },
      assistantTextSize: { value: "medium", revision: 0 },
      runREnabled: { value: true, revision: 0 },
      showClaudeEditsInRStudio: { value: true, revision: 0 },
      diagnosticsEnabled: { value: true, revision: 0 },
      showPerformanceOrb: { value: true, revision: 0 },
    },
    }, diagnosticsLaunch: {
      version: 2, launchEnabled: false, environmentOverride: "none",
      launchKind: "job", writerStartup: "off",
    } } };
    const rendered = renderHook(() => useShinyRuntime(inputId, config));
    const ready = inputs.find((item) => item.id === `${inputId}_diagnostics_settings_ready`);
    expect(ready?.value).toEqual({ version: 2, kind: "settings_ready", ownerId: 41 });
    expect(rendered.result.current.diagnosticsLogging).toMatchObject({
      desired: true, launchEnabled: false, writerStartup: "off", saving: false,
    });
    expect(rendered.result.current.showPerformanceOrb).toBe(true);

    act(() => rendered.result.current.diagnosticsLogging?.setEnabled(false));
    const request = inputs.find((item) => item.id === `${inputId}_diagnostics_setting`);
    expect(request?.value).toEqual({
      version: 2, kind: "settings_request", field: "diagnosticsEnabled", ownerId: 41,
      requestId: 1, expectedRevision: 0, value: false,
    });
    expect(rendered.result.current.diagnosticsLogging?.desired).toBe(true);
    expect(rendered.result.current.diagnosticsLogging?.saving).toBe(true);

    await act(async () => handlers.get(`${inputId}:diagnostics-settings-canonical`)?.({
      version: 2, kind: "settings_canonical", field: "diagnosticsEnabled", revision: 1, value: false,
    }));
    expect(rendered.result.current.diagnosticsLogging).toMatchObject({
      desired: false, launchEnabled: false, writerStartup: "off", saving: true,
    });
    await act(async () => handlers.get(`${inputId}:diagnostics-settings-result`)?.({
      version: 2, kind: "settings_result", field: "diagnosticsEnabled", ownerId: 41,
      requestId: 1, revision: 1, ok: true, category: "ok", value: false,
    }));
    expect(rendered.result.current.diagnosticsLogging?.saving).toBe(false);

    act(() => rendered.result.current.setShowPerformanceOrb?.(false));
    await act(async () => handlers.get(`${inputId}:diagnostics-settings-canonical`)?.({
      version: 2, kind: "settings_canonical", field: "showPerformanceOrb", revision: 1, value: false,
    }));
    expect(rendered.result.current.showPerformanceOrb).toBe(false);
    expect(rendered.result.current.diagnosticsLogging?.launchEnabled).toBe(false);
    rendered.unmount();
  });
});

describe("useShinyRuntime — optional copilot addin", () => {
  it("registers no copilot channels and applies no readiness barrier without the addon", async () => {
    const { result } = setup();
    expect(handlers.has("test:copilot-service-status")).toBe(false);

    expect(inputs.some((item) => item.id === "test_copilot_service_ready")).toBe(false);

    await act(async () => {
      await result.current.runtime.thread.composer.setText("generic submit");
      await result.current.runtime.thread.composer.send();
    });
    expect(inputs.filter((item) => item.id === "test").map((item) => item.value.text))
      .toEqual(["generic submit"]);
  });
});
describe("useShinyRuntime — copilot-api readiness barrier", () => {
  it("exposes authoritative service state updates from the backend", async () => {
    const { result } = setupCopilot();

    await fireR("copilot-service-status", {
      status: "checking",
      autoStart: true,
      message: "Checking copilot-api",
    });
    expect(result.current.serviceState).toMatchObject({
      status: "checking",
      autoStart: true,
      message: "Checking copilot-api",
    });

    await fireR("copilot-service-status", {
      status: "failed",
      autoStart: true,
      message: "copilot-api did not become ready",
    });
    expect(result.current.serviceState).toMatchObject({
      status: "failed",
      message: "copilot-api did not become ready",
    });
  });

  it("holds an explicit pre-ready submission and dispatches it exactly once when ready", async () => {
    const { result } = setupCopilot();
    await fireR("copilot-service-status", { status: "checking", autoStart: true });

    await act(async () => {
      await result.current.runtime.thread.composer.setText("wait for copilot");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = () => inputs.filter((item) => item.id === "test");
    expect(outbound()).toHaveLength(0);

    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    expect(outbound()).toHaveLength(1);
    expect(outbound()[0].value.text).toBe("wait for copilot");

    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    expect(outbound()).toHaveLength(1);
  });

  it("releases multiple explicit submissions FIFO, one terminal result at a time", async () => {
    const { result } = setupCopilot();
    await fireR("copilot-service-status", { status: "starting", autoStart: true });

    for (const text of ["first", "second"]) {
      await act(async () => {
        await result.current.runtime.thread.composer.setText(text);
        await result.current.runtime.thread.composer.send();
      });
    }
    const outbound = () => inputs.filter((item) => item.id === "test");
    expect(outbound()).toHaveLength(0);
    expect(result.current.pendingServiceSubmissions).toBe(2);

    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    expect(outbound().map((item) => item.value.text)).toEqual(["first"]);
    const tid = currentThreadId(result);
    await fireR("done", { threadId: tid });
    expect(outbound().map((item) => item.value.text)).toEqual(["first", "second"]);
    await fireR("done", { threadId: tid });
    expect(outbound()).toHaveLength(2);
  });

  it("ignores a stale same-thread terminal and only advances the matching run", async () => {
    const { result } = setupCopilot();
    await fireR("copilot-service-status", { status: "starting", autoStart: true });
    for (const text of ["first", "second"]) {
      await act(async () => {
        await result.current.runtime.thread.composer.setText(text);
        await result.current.runtime.thread.composer.send();
      });
    }
    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    const outbound = () => inputs.filter((item) => item.id === "test");
    const tid = currentThreadId(result);
    const firstRunId = outbound()[0].value.runId as string;

    await fireR("done", { threadId: tid, runId: "older-run" });
    expect(outbound().map((item) => item.value.text)).toEqual(["first"]);

    await fireR("done", { threadId: tid, runId: firstRunId });
    expect(outbound().map((item) => item.value.text)).toEqual(["first", "second"]);
  });

  it("serializes the service FIFO before a clock-queued message", async () => {
    const { result } = setupCopilot();
    await fireR("copilot-service-status", { status: "starting", autoStart: true });
    for (const text of ["service A", "service B"]) {
      await act(async () => {
        await result.current.runtime.thread.composer.setText(text);
        await result.current.runtime.thread.composer.send();
      });
    }
    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    const outbound = () => inputs.filter((item) => item.id === "test");
    const tid = currentThreadId(result);
    await act(async () => result.current.enqueueMessage("clock C"));

    await fireR("done", { threadId: tid, runId: outbound()[0].value.runId });
    expect(outbound().map((item) => item.value.text)).toEqual(["service A", "service B"]);
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 60)); });
    expect(outbound().map((item) => item.value.text)).toEqual(["service A", "service B"]);

    await fireR("done", { threadId: tid, runId: outbound()[1].value.runId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 60)); });
    expect(outbound().map((item) => item.value.text)).toEqual([
      "service A", "service B", "clock C",
    ]);
  });

  it("serializes Enter submissions made while the same thread is running", async () => {
    const { result } = setupCopilot("ready");
    for (const text of ["running first", "enter second"]) {
      await act(async () => {
        await result.current.runtime.thread.composer.setText(text);
        await result.current.runtime.thread.composer.send();
      });
    }
    const outbound = () => inputs.filter((item) => item.id === "test");
    expect(outbound().map((item) => item.value.text)).toEqual(["running first"]);
    expect(result.current.pendingServiceSubmissions).toBe(1);
    const tid = currentThreadId(result);
    await fireR("done", { threadId: tid, runId: outbound()[0].value.runId });
    expect(outbound().map((item) => item.value.text)).toEqual([
      "running first", "enter second",
    ]);
  });

  it("does not let another thread service run starve this thread clock queue", async () => {
    const { result } = setupCopilot();
    const threadA = currentThreadId(result);
    await fireR("copilot-service-status", { status: "checking", autoStart: true });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("service A");
      await result.current.runtime.thread.composer.send();
    });
    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    const outbound = () => inputs.filter((item) => item.id === "test");

    await act(async () => result.current.switchToNewThread());
    const threadB = currentThreadId(result);
    expect(threadB).not.toBe(threadA);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("ordinary B");
      await result.current.runtime.thread.composer.send();
      result.current.enqueueMessage("clock B");
    });
    const ordinaryB = outbound().find((item) => item.value.text === "ordinary B")!;
    await fireR("done", { threadId: threadB, runId: ordinaryB.value.runId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 60)); });
    expect(outbound().map((item) => item.value.text)).toContain("clock B");
  });

  it("derives running UI from the current thread while a background service run proceeds", async () => {
    const { result } = setupCopilot();
    const threadA = currentThreadId(result);
    await fireR("copilot-service-status", { status: "checking", autoStart: true });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("background A");
      await result.current.runtime.thread.composer.send();
      result.current.switchToNewThread();
    });
    const threadB = currentThreadId(result);
    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    expect(result.current.runtime.thread.getState().isRunning).toBe(true);
    await act(async () => result.current.runtime.threads.switchToThread(threadB));
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
  });

  it("requeues a clock dispatch if another run starts during its delay window", async () => {
    const { result } = setupCopilot("ready");
    await act(async () => {
      await result.current.runtime.thread.composer.setText("first run");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = () => inputs.filter((item) => item.id === "test");
    const tid = currentThreadId(result);
    await act(async () => result.current.enqueueMessage("clock delayed"));
    await fireR("done", { threadId: tid, runId: outbound()[0].value.runId });

    await act(async () => {
      await result.current.runtime.thread.composer.setText("wins window");
      await result.current.runtime.thread.composer.send();
    });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 60)); });
    expect(outbound().map((item) => item.value.text)).toEqual(["first run", "wins window"]);

    await fireR("done", { threadId: tid, runId: outbound()[1].value.runId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 60)); });
    expect(outbound().map((item) => item.value.text)).toEqual([
      "first run", "wins window", "clock delayed",
    ]);
  });

  it("waits for an existing ordinary run before draining a ready service submission", async () => {
    const { result } = setupCopilot("ready");
    await act(async () => {
      await result.current.runtime.thread.composer.setText("ordinary run");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = () => inputs.filter((item) => item.id === "test");
    const tid = currentThreadId(result);
    const ordinaryRunId = outbound()[0].value.runId;

    await fireR("copilot-service-status", { status: "checking", autoStart: true });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("service queued");
      await result.current.runtime.thread.composer.send();
    });
    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    expect(outbound().map((item) => item.value.text)).toEqual(["ordinary run"]);

    await fireR("done", { threadId: tid, runId: ordinaryRunId });
    expect(outbound().map((item) => item.value.text)).toEqual([
      "ordinary run", "service queued",
    ]);
  });

  it("does not let reload bypass pending service work", async () => {
    const { result } = setupCopilot("ready");
    await act(async () => {
      await result.current.runtime.thread.composer.setText("original");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    const originalRun = inputs.find((item) => item.id === "test")!.value.runId;
    await fireR("chunk", { text: "answer", threadId: tid });
    await fireR("done", { threadId: tid, runId: originalRun });
    const assistant = messages(result).find((message) => message.role === "assistant")!;

    await fireR("copilot-service-status", { status: "checking", autoStart: true });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("queued");
      await result.current.runtime.thread.composer.send();
      result.current.runtime.thread.getMessageById(assistant.id).reload();
    });
    expect(inputs.filter((item) => item.id === "test" && item.value.type === "reload"))
      .toHaveLength(0);
    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    expect(inputs.filter((item) => item.id === "test").map((item) => item.value.text))
      .toEqual(["original", "queued"]);
  });

  it("drops clock-queued text when the working directory changes", async () => {
    const { result } = setupCopilot("ready");
    await act(async () => {
      await result.current.runtime.thread.composer.setText("old cwd running");
      await result.current.runtime.thread.composer.send();
      result.current.enqueueMessage("old cwd clock");
    });
    const outbound = () => inputs.filter((item) => item.id === "test");
    const tid = currentThreadId(result);
    await fireR("working-dir", { dir: "/new-cwd", recent: [] });
    await fireR("done", { threadId: tid, runId: outbound()[0].value.runId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 60)); });
    expect(outbound().map((item) => item.value.text)).toEqual(["old cwd running"]);
  });

  it("cancels waiting submissions on cwd change or when auto-start is disabled", async () => {
    const { result } = setupCopilot();
    await fireR("copilot-service-status", { status: "failed", autoStart: true });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("old project");
      await result.current.runtime.thread.composer.send();
    });
    expect(result.current.pendingServiceSubmissions).toBe(1);
    await fireR("working-dir", { dir: "/new-project", recent: [] });
    expect(result.current.pendingServiceSubmissions).toBe(0);
    expect(messages(result).filter((message) => message.role === "user")).toHaveLength(0);
    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    expect(inputs.filter((item) => item.id === "test")).toHaveLength(0);
    expect(inputs.some((item) => item.id === "test_cancel_reserved_submissions")).toBe(true);

    await fireR("copilot-service-status", { status: "failed", autoStart: true });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("disabled wait");
      await result.current.runtime.thread.composer.send();
    });
    await act(async () => {
      result.current.setAutoStartCopilotApi?.(false);
    });
    expect(result.current.pendingServiceSubmissions).toBe(0);
    expect(result.current.serviceState?.status).toBe("disabled");
    expect(messages(result).filter((message) => message.role === "user")).toHaveLength(0);

    await act(async () => {
      await result.current.runtime.thread.composer.setText("after disable");
      await result.current.runtime.thread.composer.send();
    });
    expect(inputs.filter((item) => item.id === "test").map((item) => item.value.text))
      .toEqual(["after disable"]);
    await fireR("copilot-service-status", { status: "disabled", autoStart: false });
    expect(result.current.pendingServiceSubmissions).toBe(0);
  });

  it("enters checking immediately when auto-start is re-enabled", async () => {
    const { result } = setupCopilot("disabled", false);
    await fireR("copilot-service-status", { status: "disabled", autoStart: false });
    await act(async () => result.current.setAutoStartCopilotApi?.(true));
    expect(result.current.serviceState?.status).toBe("checking");

    await act(async () => {
      await result.current.runtime.thread.composer.setText("wait after enable");
      await result.current.runtime.thread.composer.send();
    });
    expect(inputs.filter((item) => item.id === "test")).toHaveLength(0);
    expect(result.current.pendingServiceSubmissions).toBe(1);
    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    expect(inputs.filter((item) => item.id === "test").map((item) => item.value.text))
      .toEqual(["wait after enable"]);
  });

  it("retains waiting submissions through failure and never auto-sends an ordinary draft", async () => {
    const { result } = setupCopilot();
    await fireR("copilot-service-status", { status: "checking", autoStart: true });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("draft only");
    });
    expect(inputs.filter((item) => item.id === "test")).toHaveLength(0);

    await act(async () => {
      await result.current.runtime.thread.composer.send();
    });
    await fireR("copilot-service-status", { status: "failed", autoStart: true });
    expect(inputs.filter((item) => item.id === "test")).toHaveLength(0);
    expect(result.current.pendingServiceSubmissions).toBe(1);

    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    expect(inputs.filter((item) => item.id === "test").map((item) => item.value.text))
      .toEqual(["draft only"]);
  });

  it("replaces the current thread server-command snapshot, including an empty clear", async () => {
    const { result } = setupCopilot();
    const tid = currentThreadId(result);
    await fireR("server-commands", {
      threadId: tid,
      commands: [{ name: "old" }, { name: "removed" }],
    });
    expect(result.current.serverCommands.map((command) => command.name)).toEqual(["old", "removed"]);

    await fireR("server-commands", { threadId: tid, commands: [] });
    expect(result.current.serverCommands).toEqual([]);

    await fireR("server-commands", { threadId: tid, commands: [{ name: "new" }] });
    expect(result.current.serverCommands.map((command) => command.name)).toEqual(["new"]);
  });
});

describe("useShinyRuntime — onError / thinking", () => {
  it("keeps every non-terminal background task active across turn completion until its own terminal event", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("go");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("task", {
      taskId: "t-1", kind: "started", description: "Inspect repository",
      toolName: "Read", status: "running", threadId: tid,
    });
    await fireR("task", {
      taskId: "t-2", kind: "started", description: "Run tests",
      toolName: "Bash", status: "running", threadId: tid,
    });
    expect(result.current.tasks.map((task) => task.taskId)).toEqual(["t-1", "t-2"]);

    await fireR("done", { threadId: tid });
    expect(result.current.tasks.map((task) => task.taskId)).toEqual(["t-1", "t-2"]);

    await fireR("task", {
      taskId: "t-1", kind: "updated", status: "completed", threadId: tid,
    });
    expect(result.current.tasks.map((task) => task.taskId)).toEqual(["t-2"]);

    await fireR("task", {
      taskId: "t-2", kind: "updated", status: "killed", threadId: tid,
    });
    expect(result.current.tasks).toEqual([]);
  });

  it("exposes only the current run's latest terminal activity and rejects an old run during a new turn", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("first turn");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    const firstRunId = inputs.filter((item) => item.id === "test").at(-1)?.value.runId;
    expect(firstRunId).toBeTruthy();

    await fireR("task", {
      taskId: "t-1", kind: "notification", description: "Read files",
      status: "completed", threadId: tid, runId: firstRunId,
    });
    expect(result.current.recentTasks.map((task) => task.taskId)).toEqual(["t-1"]);

    await fireR("task", {
      taskId: "t-2", kind: "notification", description: "Run tests",
      status: "failed", threadId: tid, runId: firstRunId,
    });
    expect(result.current.recentTasks.map((task) => task.taskId)).toEqual(["t-2"]);

    await fireR("done", { threadId: tid, runId: firstRunId });
    expect(result.current.recentTasks).toEqual([]);

    await act(async () => {
      await result.current.runtime.thread.composer.setText("second turn");
      await result.current.runtime.thread.composer.send();
    });
    const secondRunId = inputs.filter((item) => item.id === "test").at(-1)?.value.runId;
    expect(secondRunId).toBeTruthy();
    expect(secondRunId).not.toBe(firstRunId);

    await fireR("task", {
      taskId: "late-old-run", kind: "notification", description: "Late event",
      status: "completed", threadId: tid, runId: firstRunId,
    });
    expect(result.current.runtime.thread.getState().isRunning).toBe(true);
    expect(result.current.recentTasks).toEqual([]);

    await fireR("task", {
      taskId: "current-run", kind: "notification", description: "Current event",
      status: "completed", threadId: tid, runId: secondRunId,
    });
    expect(result.current.recentTasks.map((task) => task.taskId)).toEqual(["current-run"]);
  });

  it("error → 追加错误消息、清除当前latest activity并结束running", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("hi");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    const runId = inputs.filter((item) => item.id === "test").at(-1)?.value.runId;
    expect(runId).toBeTruthy();
    await fireR("task", {
      taskId: "before-error", kind: "notification", description: "Before error",
      status: "completed", threadId: tid, runId,
    });
    expect(result.current.recentTasks.map((task) => task.taskId)).toEqual(["before-error"]);

    await fireR("status", { status: "thinking_tokens", threadId: tid });
    expect(result.current.statusText).toBe("Thinking\u2026");
    await fireR("error", { message: "boom", threadId: tid, runId });
    const msgs = messages(result);
    const err = msgs.find((m) => {
      const t = (m.content as any[]).filter((p) => p.type === "text").map((p) => p.text).join("");
      return t.includes("boom");
    });
    expect(err).toBeTruthy();
    expect(result.current.recentTasks).toEqual([]);
    expect(result.current.statusText).toBeNull();
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
  });

  it("does not revive transient run status after the run has completed", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("think once");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = inputs.filter((item) => item.id === "test").at(-1)!.value;
    const threadId = outbound.threadId as string;
    const runId = outbound.runId as string;

    await fireR("status", { threadId, status: "thinking_tokens" });
    expect(result.current.statusText).toBe("Thinking\u2026");
    await fireR("status", { threadId, status: "requesting" });
    expect(result.current.statusText).toBe("requesting");

    await fireR("done", { threadId, runId });
    expect(result.current.statusText).toBeNull();

    await fireR("status", { threadId, status: "thinking_tokens" });
    expect(result.current.statusText).toBeNull();
    await fireR("status", { threadId, status: "requesting" });
    expect(result.current.statusText).toBeNull();
    // The CLI starts every turn (also background wake-ups) with a system init.
    await fireR("status", { threadId, status: "init" });
    expect(result.current.statusText).toBeNull();

    await fireR("status", { threadId, status: "working", text: "Background task ready" });
    expect(result.current.statusText).toBe("Background task ready");
  });

  it("thinking → reasoning part 累积", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("hi");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("thinking", { text: "let me ", threadId: tid });
    await fireR("thinking", { text: "think", threadId: tid });
    const msgs = messages(result);
    const reasoning = msgs.flatMap((m) => (m.content as any[]) ?? []).find((p) => p.type === "reasoning");
    expect(reasoning?.text).toBe("let me think");
  });
});

describe("useShinyRuntime — tool 流式三段", () => {
  it("start → 空壳 tool-call；delta 保留计时；result → 填充并结束计时", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("do it");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("tool-call-start", { toolCallId: "tc1", toolName: "bash", threadId: tid });
    let tc = messages(result).flatMap((m) => (m.content as any[]) ?? []).find((p) => p.type === "tool-call");
    expect(tc).toBeTruthy();
    expect(tc.toolName).toBe("bash");
    expect(tc.timing?.startedAt).toEqual(expect.any(Number));
    expect(tc.timing?.completedAt).toBeUndefined();
    const startedAt = tc.timing.startedAt;

    await fireR("tool-call-delta", { toolCallId: "tc1", delta: "{\"cmd", threadId: tid });
    await fireR("tool-call-delta", { toolCallId: "tc1", delta: "\":\"ls\"}", threadId: tid });
    tc = messages(result).flatMap((m) => (m.content as any[]) ?? []).find((p) => p.type === "tool-call");
    expect(tc.argsText).toBe("{\"cmd\":\"ls\"}");
    expect(tc.timing).toEqual({ startedAt });

    await fireR("tool-result", { toolCallId: "tc1", result: "file1\nfile2", threadId: tid });
    tc = messages(result).flatMap((m) => (m.content as any[]) ?? []).find((p) => p.type === "tool-call");
    expect(tc.result).toBe("file1\nfile2");
    expect(tc.timing.startedAt).toBe(startedAt);
    expect(tc.timing.completedAt).toBeGreaterThanOrEqual(startedAt);

    await fireR("tool-call", {
      toolCallId: "tc-no-start",
      toolName: "get_weather",
      args: { city: "BJ" },
      argsText: "{\"city\":\"BJ\"}",
      threadId: tid,
    });
    const noStart = messages(result)
      .flatMap((m) => (m.content as any[]) ?? [])
      .find((p) => p.type === "tool-call" && p.toolCallId === "tc-no-start");
    expect(noStart.timing?.startedAt).toEqual(expect.any(Number));
    expect(noStart.timing?.completedAt).toBeUndefined();
  });

  it("keeps the thread callback route after done for associated background approval", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("start background task");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("chunk", { text: "foreground complete", threadId: tid });
    await fireR("done", { threadId: tid });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
    await fireR("chunk", { text: "late chunk must be ignored", threadId: tid });
    expect(JSON.stringify(messages(result))).not.toContain("late chunk must be ignored");

    await fireR("tool-call", {
      toolCallId: "associated-after-done",
      toolName: "Bash",
      args: { command: "echo safe" },
      argsText: "{\"command\":\"echo safe\"}",
      annotations: { requiresApproval: true },
      threadId: tid,
    });

    const approval = messages(result)
      .flatMap((message) => (message.content as any[]) ?? [])
      .find((part) => part.type === "tool-call" && part.toolCallId === "associated-after-done");
    expect(approval?.artifact?.requiresApproval).toBe(true);
  });

  it("projects growing Write Markdown args before the final canonical tool-call", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("write it");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("tool-call-start", {
      toolCallId: "write-stream",
      toolName: "Write",
      annotations: { parentToolCallId: null },
      threadId: tid,
    });

    await fireR("tool-call-delta", {
      toolCallId: "write-stream",
      delta: '{"file_path":"report.md","content":"# Liv',
      threadId: tid,
    });
    await fireR("tool-call-delta", {
      toolCallId: "write-stream",
      delta: 'e\\n\\n- first',
      threadId: tid,
    });

    let tc = messages(result)
      .flatMap((m) => (m.content as any[]) ?? [])
      .find((p) => p.type === "tool-call" && p.toolCallId === "write-stream");
    expect(tc.argsText).toBe('{"file_path":"report.md","content":"# Live\\n\\n- first');
    expect(tc.args).toEqual({
      file_path: "report.md",
      content: "# Live\n\n- first",
    });
    expect(tc.artifact.argsStreaming).toBe(true);

    await fireR("tool-call", {
      toolCallId: "write-stream",
      toolName: "Write",
      args: { file_path: "report.md", content: "# Live\n\n- first\n- final" },
      argsText: '{"file_path":"report.md","content":"# Live\\n\\n- first\\n- final"}',
      annotations: { defaultOpen: true, argsStreaming: true },
      threadId: tid,
    });

    tc = messages(result)
      .flatMap((m) => (m.content as any[]) ?? [])
      .find((p) => p.type === "tool-call" && p.toolCallId === "write-stream");
    expect(tc.args.content).toBe("# Live\n\n- first\n- final");
    expect(tc.artifact).toMatchObject({
      parentToolCallId: null,
      defaultOpen: true,
      argsStreaming: false,
    });
  });

  it("preserves Edit diffStartLine through canonical and result updates", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("edit it");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("tool-call-start", {
      toolCallId: "edit-line",
      toolName: "Edit",
      annotations: { parentToolCallId: null },
      threadId: tid,
    });
    await fireR("tool-call", {
      toolCallId: "edit-line",
      toolName: "Edit",
      args: { file_path: "demo.R", old_string: "old", new_string: "new" },
      argsText: '{"file_path":"demo.R","old_string":"old","new_string":"new"}',
      annotations: { requiresApproval: true },
      threadId: tid,
    });
    await fireR("tool-call", {
      toolCallId: "edit-line",
      toolName: "Edit",
      args: { file_path: "demo.R", old_string: "old", new_string: "new" },
      argsText: '{"file_path":"demo.R","old_string":"old","new_string":"new"}',
      annotations: { diffStartLine: 42 },
      threadId: tid,
    });
    await fireR("tool-result", {
      toolCallId: "edit-line",
      result: "done",
      isError: false,
      threadId: tid,
    });

    const toolCalls = messages(result)
      .flatMap((m) => (m.content as any[]) ?? [])
      .filter((p) => p.type === "tool-call" && p.toolCallId === "edit-line");
    expect(toolCalls).toHaveLength(1);
    const tc = toolCalls[0];
    expect(tc.artifact).toMatchObject({
      parentToolCallId: null,
      requiresApproval: true,
      diffStartLine: 42,
      argsStreaming: false,
    });
  });

  it("clears provisional streaming state when a result arrives without a canonical tool-call", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("write it");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("tool-call-start", { toolCallId: "write-result", toolName: "Write", threadId: tid });
    await fireR("tool-call-delta", {
      toolCallId: "write-result",
      delta: '{"file_path":"x.md","content":"partial',
      threadId: tid,
    });
    await fireR("tool-result", {
      toolCallId: "write-result",
      result: "done",
      isError: false,
      threadId: tid,
    });
    const tc = messages(result)
      .flatMap((m) => (m.content as any[]) ?? [])
      .find((p) => p.type === "tool-call" && p.toolCallId === "write-result");
    expect(tc.result).toBe("done");
    expect(tc.artifact.argsStreaming).toBe(false);
  });

  it("settles a partial Write card when the run errors", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("write it");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("tool-call-start", { toolCallId: "write-error", toolName: "Write", threadId: tid });
    await fireR("tool-call-delta", {
      toolCallId: "write-error",
      delta: '{"file_path":"x.md","content":"partial',
      threadId: tid,
    });
    await fireR("error", { message: "backend failed", threadId: tid });
    const tc = messages(result)
      .flatMap((m) => (m.content as any[]) ?? [])
      .find((p) => p.type === "tool-call" && p.toolCallId === "write-error");
    expect(tc.result).toBe("Interrupted");
    expect(tc.isError).toBe(true);
    expect(tc.artifact.argsStreaming).toBe(false);
  });

  it("ellmer 路径：仅 tool-call（无 start）整包新建", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("do it");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("tool-call", { toolCallId: "tc2", toolName: "get_weather", args: { city: "BJ" }, argsText: "{\"city\":\"BJ\"}", threadId: tid });
    const tc = messages(result).flatMap((m) => (m.content as any[]) ?? []).find((p) => p.type === "tool-call");
    expect(tc.toolName).toBe("get_weather");
    expect(tc.argsText).toBe("{\"city\":\"BJ\"}");
  });
});

describe("useShinyRuntime — 多线程隔离", () => {
  it("不同 threadId 的 chunk 不串（切线程后旧 run 仍归旧线程）", async () => {
    const { result } = setup();
    // 线程 1 发消息
    await act(async () => {
      await result.current.runtime.thread.composer.setText("msg1");
      await result.current.runtime.thread.composer.send();
    });
    const t1 = currentThreadId(result);
    // 新建线程 2
    await act(async () => { result.current.switchToNewThread(); });
    const t2 = currentThreadId(result);
    expect(t2).not.toBe(t1);
    // 旧线程 t1 的 chunk 到达（后台 run）
    await fireR("chunk", { text: "late reply", threadId: t1 });
    // t1 的消息落到 t1，不污染当前 t2
    const currentMsgs = messages(result);
    const leaked = currentMsgs.some((m) => {
      const txt = (m.content as any[]).filter((p) => p.type === "text").map((p) => p.text).join("");
      return txt.includes("late reply");
    });
    expect(leaked).toBe(false);
  });

  it("keeps each thread streaming message id isolated across interleaved terminals", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("A");
      await result.current.runtime.thread.composer.send();
    });
    const threadA = currentThreadId(result);
    const runA = inputs.find((item) => item.id === "test" && item.value.text === "A")!.value.runId;
    await act(async () => result.current.switchToNewThread());
    const threadB = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("B");
      await result.current.runtime.thread.composer.send();
    });

    await fireR("chunk", { text: "A1", threadId: threadA });
    await fireR("chunk", { text: "B1", threadId: threadB });
    await fireR("done", { threadId: threadA, runId: runA });
    await fireR("chunk", { text: "B2", threadId: threadB });

    const assistantTexts = messages(result)
      .filter((message) => message.role === "assistant")
      .map((message) => (message.content as any[])
        .filter((part) => part.type === "text")
        .map((part) => part.text)
        .join(""));
    expect(assistantTexts).toEqual(["B1B2"]);
  });
});

describe("useShinyRuntime — 多 tab storage 守卫", () => {
  it("正在流式的线程不被跨 tab storage 覆盖", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("mine");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("chunk", { text: "streaming...", threadId: tid });
    // 此刻 tid 正在跑（activeRunsRef 有它）。模拟另一 tab 写盘该线程
    // 真写 localStorage（守卫失效时 loadMessages 会读到并覆盖，确保测试非假阳性）
    localStorage.setItem(`shinyAssistantUI:test:msgs:${tid}`, JSON.stringify([
      { id: "ghost", role: "user", content: [{ type: "text", text: "OVERWRITE" }] },
    ]));
    await act(async () => {
      window.dispatchEvent(new StorageEvent("storage", {
        key: `shinyAssistantUI:test:msgs:${tid}`,
        newValue: JSON.stringify([{ id: "ghost", role: "user", content: [{ type: "text", text: "OVERWRITE" }] }]),
      }));
    });
    // 流式中的消息未被磁盘覆盖
    const msgs = messages(result);
    const overwritten = msgs.some((m) => {
      const txt = (m.content as any[]).filter((p) => p.type === "text").map((p) => p.text).join("");
      return txt.includes("OVERWRITE");
    });
    expect(overwritten).toBe(false);
    // 原流式内容仍在
    const stillThere = msgs.some((m) => {
      const txt = (m.content as any[]).filter((p) => p.type === "text").map((p) => p.text).join("");
      return txt.includes("streaming...");
    });
    expect(stillThere).toBe(true);
  });

  it("非活动（非当前）线程的 storage 变化被同步", async () => {
    const { result } = setup();
    // 当前线程 t1
    await act(async () => {
      await result.current.runtime.thread.composer.setText("t1msg");
      await result.current.runtime.thread.composer.send();
    });
    const t1 = currentThreadId(result);
    await fireR("done", { threadId: t1 });
    // 切到新线程 t2（t1 变成非当前、非活动）
    await act(async () => { result.current.switchToNewThread(); });
    const t2 = currentThreadId(result);
    // 另一 tab 给 t1 写盘（t1 非当前、非 active → 应被同步进 map）
    // 注意：storage 监听里走 loadMessages 从 localStorage 读，故必须真写入 localStorage，
    // StorageEvent 仅作为触发信号（jsdom 不会因 dispatch 自动改 localStorage）。
    const ghostMsg = { id: "sync1", role: "user", content: [{ type: "text", text: "SYNCED" }] };
    localStorage.setItem(`shinyAssistantUI:test:msgs:${t1}`, JSON.stringify([ghostMsg]));
    await act(async () => {
      window.dispatchEvent(new StorageEvent("storage", {
        key: `shinyAssistantUI:test:msgs:${t1}`,
        newValue: JSON.stringify([ghostMsg]),
      }));
    });
    // 切回 t1，应看到同步的消息
    await act(async () => {
      result.current.runtime.threads.switchToThread(t1);
    });
    const msgs = messages(result);
    const synced = msgs.some((m) => {
      const txt = (m.content as any[]).filter((p) => p.type === "text").map((p) => p.text).join("");
      return txt.includes("SYNCED");
    });
    expect(synced).toBe(true);
    expect(t2).not.toBe(t1);
  });
});

describe("useShinyRuntime — 跨线程 run 收尾隔离", () => {
  it("切线程后旧线程的 done 到达，不误清当前线程 running", async () => {
    const { result } = setup();
    // 线程 t1 发消息（run 中）
    await act(async () => {
      await result.current.runtime.thread.composer.setText("q1");
      await result.current.runtime.thread.composer.send();
    });
    const t1 = currentThreadId(result);
    await fireR("chunk", { text: "t1 reply", threadId: t1 });

    // 切到新线程 t2 并发消息（t2 也在 run）
    await act(async () => { result.current.switchToNewThread(); });
    const t2 = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("q2");
      await result.current.runtime.thread.composer.send();
    });
    expect(result.current.runtime.thread.getState().isRunning).toBe(true); // t2 在跑

    // 旧线程 t1 的 done 到达（后台 run 完成）——不应清当前 t2 的 running
    await fireR("done", { threadId: t1 });
    expect(result.current.runtime.thread.getState().isRunning).toBe(true); // t2 仍在跑

    // t2 自己的 done 才清 t2 running
    await fireR("done", { threadId: t2 });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
    expect(t2).not.toBe(t1);
  });

  it("切线程后旧线程 chunk 仍写入旧线程（切回可见）", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("q1");
      await result.current.runtime.thread.composer.send();
    });
    const t1 = currentThreadId(result);
    await act(async () => { result.current.switchToNewThread(); });
    // 旧线程 t1 后台继续流式
    await fireR("chunk", { text: "background reply", threadId: t1 });
    await fireR("done", { threadId: t1 });
    // 切回 t1，应看到后台完成的回复
    await act(async () => { result.current.runtime.threads.switchToThread(t1); });
    const msgs = messages(result);
    const seen = msgs.some((m) => {
      const txt = (m.content as any[]).filter((p) => p.type === "text").map((p) => p.text).join("");
      return txt.includes("background reply");
    });
    expect(seen).toBe(true);
  });
});






describe("useShinyRuntime — permission mode capability", () => {
  const permissionConfig = {
    ui_capabilities: {
      permission_mode: {
        value: "plan",
        options: [
          { value: "default", label: "Manual" },
          { value: "plan", label: "Plan" },
          { value: "acceptEdits", label: "Auto-edit" },
          { value: "bypassPermissions", label: "Bypass" },
        ],
      },
    },
  };

  it("capability absent keeps permission UI disabled", () => {
    const { result } = setup();
    expect(result.current.permissionMode).toBeUndefined();
  });

  it("exposes the capability initial mode and options", () => {
    const { result } = setup(permissionConfig);
    expect(result.current.permissionMode?.value).toBe("plan");
    expect(result.current.permissionMode?.options.map((x) => x.value)).toEqual([
      "default", "plan", "acceptEdits", "bypassPermissions",
    ]);
  });

  it("submits a silent action without chat bubbles and accepts matching canonical value", async () => {
    const { result } = setup(permissionConfig);
    const before = messages(result).length;
    await act(async () => { result.current.permissionMode?.setValue("acceptEdits"); });

    expect(messages(result)).toHaveLength(before);
    const sent = inputs.find((x) => x.id === "test_action")!;
    expect(sent.value).toMatchObject({
      id: "permissions:acceptEdits", silent: true,
    });
    expect(sent.value.requestId).toBeTruthy();
    expect(result.current.permissionMode).toMatchObject({ value: "acceptEdits", pending: true });

    await fireR("action-result", {
      threadId: sent.value.threadId, requestId: sent.value.requestId,
      actionId: sent.value.id, status: "ok", value: "acceptEdits",
    });
    expect(result.current.permissionMode).toMatchObject({
      value: "acceptEdits", pending: false, error: null,
    });
  });

  it("submits bypassPermissions as a silent permission action", async () => {
    const { result } = setup(permissionConfig);
    await act(async () => {
      result.current.permissionMode?.setValue("bypassPermissions");
    });
    const sent = inputs.find((item) => item.id === "test_action");
    expect(sent?.value).toMatchObject({
      id: "permissions:bypassPermissions",
      silent: true,
    });
    expect(messages(result)).toHaveLength(0);
  });

  it("reverts to the previous value on error and ignores stale results", async () => {
    const { result } = setup(permissionConfig);
    await act(async () => { result.current.permissionMode?.setValue("acceptEdits"); });
    const first = inputs.find((x) => x.id === "test_action")!.value;
    await act(async () => { result.current.permissionMode?.setValue("default"); });
    const second = inputs.filter((x) => x.id === "test_action")[1].value;

    await fireR("action-result", {
      threadId: first.threadId, requestId: first.requestId,
      actionId: first.id, status: "ok", value: "acceptEdits",
    });
    expect(result.current.permissionMode).toMatchObject({ value: "default", pending: true });

    await fireR("action-result", {
      threadId: second.threadId, requestId: second.requestId,
      actionId: second.id, status: "error", message: "rejected",
    });
    expect(result.current.permissionMode).toMatchObject({
      value: "plan", pending: false, error: "rejected",
    });
  });

  it("isolates canonical and pending modes by thread", async () => {
    const { result } = setup(permissionConfig);
    const firstThread = currentThreadId(result);
    await act(async () => { result.current.permissionMode?.setValue("acceptEdits"); });
    const request = inputs.find((x) => x.id === "test_action")!.value;

    await act(async () => { result.current.switchToNewThread(); });
    expect(currentThreadId(result)).not.toBe(firstThread);
    expect(result.current.permissionMode).toMatchObject({ value: "plan", pending: false });

    await fireR("action-result", {
      threadId: firstThread, requestId: request.requestId,
      actionId: request.id, status: "ok", value: "acceptEdits",
    });
    expect(result.current.permissionMode?.value).toBe("plan");

    await act(async () => { result.current.runtime.threads.switchToThread(firstThread); });
    expect(result.current.permissionMode).toMatchObject({ value: "acceptEdits", pending: false });
  });
});




describe("useShinyRuntime — model acknowledgement correlation", () => {
  const modelConfig = {
    ui_capabilities: {
      model: {
        value: "default",
        options: [
          { value: "default", label: "Default" },
          { value: "sonnet", label: "Sonnet" },
          { value: "opus", label: "Opus" },
        ],
      },
    },
  };

  it("commits only a matching success and preserves the old value on error", async () => {
    const { result } = setup(modelConfig);
    const firstThread = currentThreadId(result);
    expect(result.current.model?.value).toBe("default");

    await act(async () => { result.current.model?.setValue("sonnet"); });
    const first = inputs.find((item) => item.id === "test_action")!.value;
    expect(first).toMatchObject({ id: "model:sonnet", silent: true });
    expect(result.current.model).toMatchObject({
      value: "default", pending: true, requested: "sonnet", error: null,
    });

    await act(async () => { result.current.model?.setValue("opus"); });
    expect(inputs.filter((item) => item.id === "test_action")).toHaveLength(1);

    await fireR("action-result", {
      threadId: first.threadId, requestId: first.requestId,
      actionId: first.id, status: "error", message: "rejected",
    });
    expect(result.current.model).toMatchObject({
      value: "default", pending: false, requested: null, error: "rejected",
    });

    await act(async () => { result.current.model?.setValue("sonnet"); });
    const second = inputs.filter((item) => item.id === "test_action")[1].value;
    await fireR("action-result", {
      threadId: second.threadId, requestId: second.requestId,
      actionId: second.id, status: "ok", value: "sonnet",
    });
    expect(result.current.model?.value).toBe("sonnet");

    await fireR("action-result", {
      threadId: first.threadId, requestId: first.requestId,
      actionId: first.id, status: "ok", value: "opus",
    });
    expect(result.current.model?.value).toBe("sonnet");

    await act(async () => { result.current.switchToNewThread(); });
    const secondThread = currentThreadId(result);
    expect(secondThread).not.toBe(firstThread);
    expect(result.current.model?.value).toBe("default");
    await act(async () => { result.current.model?.setValue("opus"); });
    const third = inputs.filter((item) => item.id === "test_action")[2].value;

    await act(async () => { result.current.runtime.threads.switchToThread(firstThread); });
    expect(result.current.model?.value).toBe("sonnet");
    await fireR("action-result", {
      threadId: third.threadId, requestId: third.requestId,
      actionId: third.id, status: "ok", value: "opus",
    });
    expect(result.current.model?.value).toBe("sonnet");

    await act(async () => { result.current.runtime.threads.switchToThread(secondThread); });
    expect(result.current.model?.value).toBe("opus");
  });
});
describe("useShinyRuntime — CLI model list (0.5.8.9019)", () => {
  const modelConfig = {
    ui_capabilities: {
      model: {
        value: "default",
        options: [
          { value: "default", label: "Default" },
          { value: "haiku", label: "Haiku" },
          { value: "sonnet", label: "Sonnet" },
        ],
      },
    },
  };
  it("replaces the built-in options when R sends models and sends CLI values unchanged", async () => {
    const { result } = setup(modelConfig);
    const thread = currentThreadId(result);
    expect(result.current.model?.options.map((o) => o.value)).toEqual(["default", "haiku", "sonnet"]);
    // A server-commands frame without models keeps the built-in list.
    await fireR("server-commands", { threadId: thread, commands: [] });
    expect(result.current.model?.options.map((o) => o.value)).toEqual(["default", "haiku", "sonnet"]);
    await fireR("server-commands", {
      threadId: thread, commands: [],
      models: [
        { value: "default", label: "Default (recommended)", description: "Use the default model" },
        { value: "claude-opus-5.5[1m]", label: "Opus 1M" },
        { value: "fable", label: "Fable" },
      ],
    });
    expect(result.current.model?.options.map((o) => o.label))
      .toEqual(["Default (recommended)", "Opus 1M", "Fable"]);
    await act(async () => { result.current.model?.setValue("claude-opus-5.5[1m]"); });
    const sent = inputs.find((item) => item.id === "test_action")!.value;
    expect(sent).toMatchObject({ id: "model:claude-opus-5.5[1m]" });
  });
  it("keeps a selection the CLI does not offer, marked as not offered", async () => {
    const { result } = setup({ ui_capabilities: { model: { ...modelConfig.ui_capabilities.model, value: "haiku" } } });
    const thread = currentThreadId(result);
    await fireR("server-commands", {
      threadId: thread, commands: [], models: [{ value: "default", label: "Default" }, { value: "fable", label: "Fable" }],
    });
    expect(result.current.model?.value).toBe("haiku");
    const last = result.current.model?.options.at(-1);
    expect(last).toMatchObject({ value: "haiku", label: "Haiku (not offered by the CLI)" });
    await act(async () => { result.current.model?.setValue("haiku"); });
    expect(inputs.filter((item) => item.id === "test_action")).toHaveLength(0);
  });
});
describe("useShinyRuntime — ordinary action correlation", () => {
  it("keeps user/ack bubbles and updates concurrent actions by requestId", async () => {
    const { result } = setup();
    await act(async () => {
      result.current.invokeAction({ id: "first", label: "First action" });
      result.current.invokeAction({ id: "second", label: "Second action" });
    });
    expect(messages(result)).toHaveLength(4);
    const requests = inputs.filter((item) => item.id === "test_action").map((item) => item.value);
    expect(requests).toHaveLength(2);
    expect(requests[0].requestId).not.toBe(requests[1].requestId);

    await fireR("action-result", {
      threadId: requests[1].threadId,
      requestId: requests[1].requestId,
      actionId: "second",
      status: "ok",
      message: "Second completed",
    });
    const actionText = messages(result).map((message) =>
      (message.content as any[]).map((part) => part.text ?? "").join(""),
    );
    expect(actionText.some((text) => text.includes("Second completed"))).toBe(true);
    expect(actionText.some((text) => text.includes("First action"))).toBe(true);
  });

  it("keeps multiline action Markdown block structure", async () => {
    const { result } = setup();
    await act(async () => {
      result.current.invokeAction({ id: "context", label: "Context usage" });
    });
    const request = inputs.find((item) => item.id === "test_action")!.value;
    await fireR("action-result", {
      threadId: request.threadId,
      requestId: request.requestId,
      actionId: "context",
      status: "ok",
      message: "# Context Usage\n\n| Category | Tokens |\n| --- | --- |",
    });
    const ack = messages(result).find((message) => message.id.startsWith("ack-"))!;
    const text = (ack.content as any[]).map((part) => part.text ?? "").join("");
    expect(text).toBe("✓\n\n# Context Usage\n\n| Category | Tokens |\n| --- | --- |");
  });
});


describe("useShinyRuntime — action acknowledgements across history replacement", () => {
  it.each([
    ["history", "progress", "compacting"],
    ["history", "ok", "complete"],
    ["history", "error", "error"],
    ["proactive", "progress", "compacting"],
    ["proactive", "ok", "complete"],
    ["proactive", "error", "error"],
  ] as const)("retains the pending card when %s is batched with %s", async (source, status, phase) => {
    const { result } = setup({ persistence: "server" });
    const original = currentThreadId(result);
    const threadId = "compact-history";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Compact history" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const initialLoads = inputs.filter((item) => item.value?.type === "load_session");
    await fireR("load-thread", {
      threadId, requestId: initialLoads[initialLoads.length - 1].value.requestId, messages: [],
    });
    await act(async () => result.current.invokeAction({ id: "compact", label: "Compact conversation" }));
    const request = inputs.find((item) => item.id === "test_action")!.value;
    const ackId = `ack-${request.requestId}`;
    let loadRequestId: string | undefined;
    if (source === "history") {
      await act(async () => result.current.runtime.threads.switchToThread(original));
      await act(async () => result.current.runtime.threads.switchToThread(threadId));
      const refreshes = inputs.filter((item) => item.value?.type === "load_session");
      loadRequestId = refreshes[refreshes.length - 1].value.requestId;
    }
    const canonical = [
      { id: "canonical-command", role: "user", content: [{ type: "text", text: "/compact" }] },
      { id: "canonical-summary", role: "assistant", content: [{ type: "text", text: "Compacted summary" }] },
    ];
    const progress = {
      threadId, requestId: request.requestId, actionId: "compact",
      status: "progress", message: "Compacting conversation",
      value: { kind: "compact", phase: "compacting", startedAt: Date.now() },
    };
    await act(async () => {
      handlers.get("test:action-result")?.(progress);
      if (source === "history") {
        handlers.get("test:load-thread")?.({ threadId, requestId: loadRequestId, messages: canonical });
      } else {
        handlers.get("test:proactive-messages")?.({
          version: 1, operation: "replace", threadId, revision: 1, messages: canonical,
        });
      }
      handlers.get("test:action-result")?.({
        ...progress, status, value: { ...progress.value, phase },
      });
    });
    expect(messages(result).map((message) => message.id))
      .toEqual(["canonical-command", "canonical-summary", ackId]);
    expect(messages(result).find((message) => message.id === ackId)?.content[0]).toMatchObject({
      type: "data", name: "action-progress", data: { kind: "compact", phase },
    });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
    if (status === "progress") {
      expect(result.current.blockingAction).toMatchObject({ kind: "compact", phase });
      await fireR("action-result", {
        ...progress, status: "ok", value: { ...progress.value, phase: "complete" },
      });
    }
    expect(result.current.blockingAction).toBeUndefined();
    await fireR("proactive-messages", {
      version: 1, operation: "replace", threadId, revision: 2, messages: canonical,
    });
    expect(messages(result).map((message) => message.id))
      .toEqual(["canonical-command", "canonical-summary"]);
  });

  it("retains an inactive thread's pending card without switching or mixing another action", async () => {
    localStorage.setItem("shinyAssistantUI:test:threads", JSON.stringify([
      { id: "owner", status: "regular", title: "Owner" },
      { id: "other", status: "regular", title: "Other" },
    ]));
    const { result } = setup({ persistence: "client" });
    await act(async () => result.current.invokeAction({ id: "compact", label: "Compact" }));
    const request = inputs.find((item) => item.id === "test_action")!.value;
    await act(async () => result.current.runtime.threads.switchToThread("other"));
    await act(async () => result.current.invokeAction({ id: "context", label: "Other context" }));
    const otherMessages = messages(result).map((message) => message.id);
    await fireR("proactive-messages", {
      version: 1, operation: "replace", threadId: "owner", revision: 1,
      messages: [{ id: "owner-summary", role: "assistant", content: [{ type: "text", text: "Summary" }] }],
    });
    expect(currentThreadId(result)).toBe("other");
    expect(messages(result).map((message) => message.id)).toEqual(otherMessages);
    expect(result.current.blockingAction).toBeUndefined();
    await act(async () => result.current.runtime.threads.switchToThread("owner"));
    expect(messages(result).map((message) => message.id))
      .toEqual(["owner-summary", `ack-${request.requestId}`]);
    expect(result.current.blockingAction).toMatchObject({ kind: "compact" });
    await fireR("action-result", {
      threadId: "owner", requestId: request.requestId, actionId: "compact",
      status: "ok", message: "Conversation compacted",
      value: { kind: "compact", phase: "complete", startedAt: Date.now() },
    });
    expect(messages(result)[1]?.content[0]).toMatchObject({
      type: "data", name: "action-progress", data: { phase: "complete" },
    });
  });
});

describe("useShinyRuntime — permission progress correlation", () => {

  it.each([
    ["ok", "Conversation compacted", "complete"],
    ["error", "Compact timed out", "error"],
  ] as const)("settles compact progress with %s without starting an AI run", async (status, message, phase) => {
    const { result } = setup();
    await act(async () => {
      result.current.invokeAction({ id: "compact", label: "Compact conversation" });
    });
    const request = inputs.find((item) => item.id === "test_action")!.value;
    let ack = messages(result).find((item) => item.id.startsWith("ack-"))!;
    expect((ack.content as any[])[0]).toMatchObject({
      type: "data",
      name: "action-progress",
      data: { kind: "compact", phase: "starting" },
    });
    expect(result.current.blockingAction).toMatchObject({ kind: "compact" });

    await fireR("action-result", {
      threadId: request.threadId,
      requestId: request.requestId,
      actionId: "compact",
      status: "progress",
      message: "Compacting conversation…",
      value: {
        kind: "compact", phase: "compacting", startedAt: Date.now(),
        message: "Compacting conversation…",
      },
    });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
    ack = messages(result).find((item) => item.id.startsWith("ack-"))!;
    expect((ack.content as any[])[0]).toMatchObject({
      type: "data", name: "action-progress",
      data: { kind: "compact", phase: "compacting" },
    });
    expect(result.current.blockingAction).toMatchObject({ kind: "compact" });

    await fireR("action-result", {
      threadId: request.threadId,
      requestId: request.requestId,
      actionId: "compact",
      status,
      message,
      value: { kind: "compact", phase, startedAt: Date.now(), message },
    });
    ack = messages(result).find((item) => item.id.startsWith("ack-"))!;
    expect((ack.content as any[])[0]).toMatchObject({
      type: "data", name: "action-progress", data: { kind: "compact", phase },
    });
    expect(result.current.blockingAction).toBeUndefined();
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
  });

  it("client watchdog settles compact and releases blocking when terminal is lost", async () => {
    vi.useFakeTimers();
    try {
      const { result } = setup();
      await act(async () => {
        result.current.invokeAction({ id: "compact", label: "Compact conversation" });
      });
      expect(result.current.blockingAction).toMatchObject({ kind: "compact" });

      await act(async () => {
        vi.advanceTimersByTime(186_000);
      });

      const ack = messages(result).find((item) => item.id.startsWith("ack-"))!;
      expect((ack.content as any[])[0]).toMatchObject({
        type: "data",
        name: "action-progress",
        data: { kind: "compact", phase: "error" },
      });
      expect(result.current.blockingAction).toBeUndefined();
      expect(result.current.runtime.thread.getState().isRunning).toBe(false);
    } finally {
      vi.useRealTimers();
    }
  });

  const config = {
    ui_capabilities: {
      permission_mode: {
        value: "default",
        options: [
          { value: "default", label: "Manual" },
          { value: "plan", label: "Plan" },
        ],
      },
    },
  };

  it.each([
    ["ok", "plan", null],
    ["error", undefined, "denied"],
  ] as const)("keeps request correlation across progress then %s", async (status, value, error) => {
    const { result } = setup(config);
    await act(async () => { result.current.permissionMode?.setValue("plan"); });
    const request = inputs.find((item) => item.id === "test_action")!.value;
    await fireR("action-result", {
      threadId: request.threadId, requestId: request.requestId,
      actionId: request.id, status: "progress", message: "Submitting",
    });
    expect(result.current.permissionMode).toMatchObject({ value: "plan", pending: true });

    await fireR("action-result", {
      threadId: request.threadId, requestId: request.requestId,
      actionId: request.id, status, value, message: error ?? "submitted",
    });
    expect(result.current.permissionMode?.pending).toBe(false);
    if (status === "ok") {
      expect(result.current.permissionMode).toMatchObject({ value: "plan", error: null });
    } else {
      expect(result.current.permissionMode).toMatchObject({ value: "default", error: "denied" });
    }
  });

  it("sends backend-specific permission modes offered by the server (Kiro ask / trust_all)", async () => {
    const { result } = setup({
      ui_capabilities: {
        permission_mode: {
          value: "ask",
          options: [
            { value: "ask", label: "Ask every time" },
            { value: "trust_all", label: "Trust all" },
          ],
        },
      },
    });
    await act(async () => { result.current.permissionMode?.setValue("trust_all"); });
    const request = inputs.find((item) => item.id === "test_action")?.value;
    expect(request?.id).toBe("permissions:trust_all");
    // A value the server did not offer is still refused.
    inputs.length = 0;
    await act(async () => { result.current.permissionMode?.setValue("bypassPermissions"); });
    expect(inputs.find((item) => item.id === "test_action")).toBeUndefined();
  });

  it("ignores a saved Claude default mode that the current backend does not offer", async () => {
    const { result } = setup({
      default_permission_mode: "default",
      ui_capabilities: {
        permission_mode: {
          value: "trust_all",
          options: [
            { value: "ask", label: "Ask every time" },
            { value: "trust_all", label: "Trust all" },
          ],
        },
      },
    });
    expect(result.current.permissionMode?.value).toBe("trust_all");
  });

  // 0.5.9.9026: R sends Auto-edit as the default when the user never chose one;
  // a saved choice (here Manual) is sent instead and wins the same way.
  const claudeModes = {
    value: "acceptEdits",
    options: [
      { value: "default", label: "Manual" },
      { value: "plan", label: "Plan" },
      { value: "acceptEdits", label: "Auto-edit" },
      { value: "bypassPermissions", label: "Bypass" },
    ],
  };
  it("starts in the Auto-edit default the server sends", () => {
    const { result } = setup({ default_permission_mode: "acceptEdits", ui_capabilities: { permission_mode: claudeModes } });
    expect(result.current.permissionMode?.value).toBe("acceptEdits");
  });
  it("keeps a saved Manual default over the backend's Auto-edit value", () => {
    const { result } = setup({ default_permission_mode: "default", ui_capabilities: { permission_mode: claudeModes } });
    expect(result.current.permissionMode?.value).toBe("default");
  });
});


describe("useShinyRuntime — direct slash actions", () => {
  const config = {
    action_items: [
      { id: "compact", command: "compact", label: "Compact conversation", section: "Context" },
      { id: "context", command: "context", label: "Context usage", section: "Context" },
    ],
  };

  it.each(["compact", "context"])("direct /%s invokes an action and never starts an AI run", async (name) => {
    const { result } = setup(config);
    await act(async () => {
      await result.current.runtime.thread.composer.setText(`/${name}`);
      await result.current.runtime.thread.composer.send();
    });

    expect(inputs.filter((item) => item.id === "test")).toHaveLength(0);
    const action = inputs.find((item) => item.id === "test_action")?.value;
    expect(action).toMatchObject({ id: name });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
    const text = messages(result).map((message) =>
      (message.content as any[]).map((part) => part.text ?? "").join(""),
    );
    expect(text).toContain(`/${name}`);
  });

  it("unknown slash text remains a normal AI message", async () => {
    const { result } = setup(config);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("/unknown arg");
      await result.current.runtime.thread.composer.send();
    });
    expect(inputs.find((item) => item.id === "test")?.value.text).toBe("/unknown arg");
    expect(inputs.filter((item) => item.id === "test_action")).toHaveLength(0);
  });

  it("a skill invocation remains literal for Claude Code to resolve", async () => {
    const { result } = setup({
      ...config,
      commands: [{ name: "github", description: "GitHub skill", prompt: "/github", category: "Personal Skills" }],
    });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("/github issue 42");
      await result.current.runtime.thread.composer.send();
    });
    expect(inputs.find((item) => item.id === "test")?.value.text).toBe("/github issue 42");
  });
});


describe("useShinyRuntime — clear action effect", () => {
  const config = {
    action_items: [
      { id: "clear", command: "clear", label: "New conversation", section: "Context" },
    ],
  };

  it("switches to an empty new thread only after a successful backend result", async () => {
    const { result } = setup(config);
    const oldThread = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("/clear");
      await result.current.runtime.thread.composer.send();
    });
    const request = inputs.find((item) => item.id === "test_action")!.value;
    expect(currentThreadId(result)).toBe(oldThread);

    await fireR("action-result", {
      threadId: oldThread,
      requestId: request.requestId,
      actionId: "clear",
      status: "ok",
      message: "Starting new conversation",
      value: { effect: "new-thread" },
    });

    expect(currentThreadId(result)).not.toBe(oldThread);
    expect(messages(result)).toHaveLength(0);
  });

  it("keeps the current thread when clear fails", async () => {
    const { result } = setup(config);
    const oldThread = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("/clear");
      await result.current.runtime.thread.composer.send();
    });
    const request = inputs.find((item) => item.id === "test_action")!.value;
    await fireR("action-result", {
      threadId: oldThread,
      requestId: request.requestId,
      actionId: "clear",
      status: "error",
      message: "Clear failed",
      value: { effect: "new-thread" },
    });
    expect(currentThreadId(result)).toBe(oldThread);
  });
});


describe("useShinyRuntime — live IDE context capability", () => {
  const config = {
    ui_capabilities: {
      contract_version: 1,
      ide_context: { submit: true, preview: true, selection_visibility: true },
      workspace_mentions: { search: true, kinds: ["file", "folder"], line_ranges: true, literal: true },
    },
  };

  it("refreshes metadata and sends visibility without browser-side selection text", async () => {
    const { result } = setup(config);
    const refresh = inputs.find((x) => x.id === "test_ide_context_refresh")!;
    expect(refresh.value.threadId).toBe(currentThreadId(result));
    await fireR("ide-context", {
      requestId: refresh.value.requestId, threadId: refresh.value.threadId,
      relativePath: "R/app.R", startLine: 4, endLine: 6, hasSelection: true,
    });
    expect(result.current.ideContext).toMatchObject({ relativePath: "R/app.R", startLine: 4, endLine: 6 });

    await act(async () => { result.current.setSelectionVisible(false); });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("explain");
      await result.current.runtime.thread.composer.send();
    });
    const sent = inputs.find((x) => x.id === "test")!.value;
    expect(sent.ideContext).toEqual({ selectionVisible: false });
    expect(JSON.stringify(sent)).not.toContain("selectionText");
  });

  it("drops stale workspace results and accepts the latest correlated query", async () => {
    const { result } = setup(config);
    await act(async () => { result.current.searchWorkspace("old"); await new Promise((r) => setTimeout(r, 160)); });
    const first = inputs.filter((x) => x.id === "test_workspace_search").at(-1)!.value;
    await act(async () => { result.current.searchWorkspace("app"); await new Promise((r) => setTimeout(r, 160)); });
    const second = inputs.filter((x) => x.id === "test_workspace_search").at(-1)!.value;

    await fireR("workspace-results", {
      requestId: first.requestId, threadId: first.threadId,
      items: [{ kind: "file", path: "old.txt", insertText: "@old.txt" }],
    });
    expect(result.current.workspaceMentions.items).toEqual([]);
    await fireR("workspace-results", {
      requestId: second.requestId, threadId: second.threadId,
      items: [{ kind: "file", path: "R/app.R", insertText: "@R/app.R" }],
    });
    expect(result.current.workspaceMentions.items[0].path).toBe("R/app.R");
  });

  it("0.5.8.9042: indexing results keep the menu waiting until the same request is answered again", async () => {
    const { result } = setup(config);
    await act(async () => { result.current.searchWorkspace("app"); await new Promise((r) => setTimeout(r, 160)); });
    const request = inputs.filter((x) => x.id === "test_workspace_search").at(-1)!.value;
    await fireR("workspace-results", {
      requestId: request.requestId, threadId: request.threadId, items: [], indexing: true,
    });
    expect(result.current.workspaceMentions).toMatchObject({ indexing: true, items: [] });
    await fireR("workspace-results", {
      requestId: request.requestId, threadId: request.threadId,
      items: [{ kind: "file", path: "R/app.R", insertText: "@R/app.R" }],
    });
    expect(result.current.workspaceMentions.indexing).toBe(false);
    expect(result.current.workspaceMentions.items[0].path).toBe("R/app.R");
  });

  it("debounces rapid workspace queries into a single backend call", async () => {
    const { result } = setup(config);
    const before = inputs.filter((x) => x.id === "test_workspace_search").length;
    await act(async () => {
      result.current.searchWorkspace("a");
      result.current.searchWorkspace("ap");
      result.current.searchWorkspace("app");
      await new Promise((r) => setTimeout(r, 160));
    });
    const sent = inputs.filter((x) => x.id === "test_workspace_search");
    expect(sent.length - before).toBe(1);                 // 三次连打 → 只发一次
    expect(sent.at(-1)!.value.query).toBe("app");
  });

  it("reload never sends an IDE context policy", async () => {
    const { result } = setup(config);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("first");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("chunk", { text: "answer", threadId: tid });
    await fireR("done", { threadId: tid });
    const assistant = messages(result).find((message) => message.role === "assistant")!;
    expect(assistant).toBeDefined();
    await act(async () => {
      result.current.runtime.thread.getMessageById(assistant.id).reload();
    });
    const reload = inputs.find((item) => item.id === "test" && item.value.type === "reload");
    expect(reload).toBeDefined();
    expect(reload!.value.ideContext).toBeUndefined();
  });

  it("reload preserves replayable metadata supplied by a server-loaded message", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = "session-reload-fidelity";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Reload fidelity" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    await fireR("load-thread", {
      threadId,
      messages: [
        {
          id: "quoted-user", role: "user", content: [{ type: "text", text: "analyze" }],
          attachments: [{
            name: "notes.txt", contentType: "text/plain",
            content: [{ type: "text", text: "ATTACHMENT_BODY" }],
          }],
          metadata: { custom: { quote: { text: "ORIGINAL_QUOTE", messageId: "source-1" } } },
        },
        {
          id: "quoted-answer", role: "assistant",
          status: { type: "complete", reason: "stop" },
          content: [{ type: "text", text: "answer" }],
        },
      ],
    });

    await act(async () => {
      result.current.runtime.thread.getMessageById("quoted-answer").reload();
    });
    const reload = inputs.find((item) => item.id === "test" && item.value.type === "reload");
    expect(reload?.value.attachments).toEqual([{
      type: "text", name: "notes.txt", data: "ATTACHMENT_BODY", contentType: "text/plain",
    }]);
    expect(reload?.value.quote).toEqual({ text: "ORIGINAL_QUOTE", messageId: "source-1" });
  });

  it("reload from a later row of a multi-row turn replays the turn's user message", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = "session-reload-turn-end";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Reload turn end" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    await fireR("load-thread", {
      threadId,
      messages: [
        { id: "turn-user", role: "user", content: [{ type: "text", text: "run adpc" }] },
        {
          id: "turn-text", role: "assistant", status: { type: "complete", reason: "stop" },
          content: [{ type: "text", text: "running" }],
        },
        {
          id: "turn-tool", role: "assistant", status: { type: "complete", reason: "stop" },
          content: [{
            type: "tool-call", toolCallId: "tc-end", toolName: "Bash",
            args: { command: "ls" }, argsText: "{\"command\":\"ls\"}", result: "ok",
          }],
        },
      ],
    });

    await act(async () => {
      result.current.runtime.thread.getMessageById("turn-tool").reload();
    });
    const reload = inputs.find((item) => item.id === "test" && item.value.type === "reload");
    expect(reload?.value.text).toBe("run adpc");
    expect(result.current.runtime.thread.getState().messages.map((m) => m.id).slice(0, 1))
      .toEqual(["turn-user"]);
    expect(result.current.runtime.thread.getState().messages.some((m) => m.id === "turn-tool"))
      .toBe(false);
  });

  it("reload fails closed when server-loaded binary attachment data was stripped", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = "session-reload-stripped";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Stripped" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    await fireR("load-thread", {
      threadId,
      messages: [
        {
          id: "binary-user", role: "user", content: [{ type: "text", text: "inspect" }],
          attachments: [{
            name: "plot.png", contentType: "image/png",
            content: [{ type: "image", image: "" }],
          }],
        },
        {
          id: "binary-answer", role: "assistant",
          status: { type: "complete", reason: "stop" },
          content: [{ type: "text", text: "original answer" }],
        },
      ],
    });

    await act(async () => {
      result.current.runtime.thread.getMessageById("binary-answer").reload();
    });
    expect(inputs.filter((item) => item.id === "test" && item.value.type === "reload"))
      .toHaveLength(0);
    expect(messages(result).some((message) => message.id === "binary-answer")).toBe(true);
    expect(messages(result).some((message) =>
      message.role === "assistant" && message.content.some((part) =>
        part.type === "text" && part.text.includes("attachment data is no longer available"),
      ),
    )).toBe(true);
  });

  it("reload fails closed when its source vanished before the adapter ran", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = "session-reload-stale-source";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Stale reload" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    await fireR("load-thread", {
      threadId,
      messages: [
        { id: "stale-reload-user", role: "user", content: [{ type: "text", text: "old prompt" }] },
        {
          id: "stale-reload-answer", role: "assistant",
          status: { type: "complete", reason: "stop" },
          content: [{ type: "text", text: "old answer" }],
        },
      ],
    });
    const reload = result.current.runtime.thread.getMessageById("stale-reload-answer").reload;

    await act(async () => {
      handlers.get("test:proactive-messages")?.({
        version: 1,
        operation: "replace",
        threadId,
        revision: 1,
        messages: [{
          id: "authoritative-replacement", role: "user",
          content: [{ type: "text", text: "new history" }],
        }],
      });
      await reload();
    });

    expect(inputs.some((item) => item.id === "test" && item.value.type === "reload"))
      .toBe(false);
    expect(messages(result).map((message) => message.id)).toEqual(["authoritative-replacement"]);
  });

  it("reload preserves a concurrent chunk written to another thread", async () => {
    const { result } = setup({ persistence: "server" });
    const reloadThread = "session-reload-concurrent-a";
    const streamingThread = "session-reload-concurrent-b";
    await fireR("sessions", {
      sessions: [
        { id: reloadThread, title: "Reloaded" },
        { id: streamingThread, title: "Streaming" },
      ],
    });
    await act(async () => result.current.runtime.threads.switchToThread(reloadThread));
    await fireR("load-thread", {
      threadId: reloadThread,
      messages: [
        { id: "reload-concurrent-user", role: "user", content: [{ type: "text", text: "retry me" }] },
        {
          id: "reload-concurrent-answer", role: "assistant",
          status: { type: "complete", reason: "stop" },
          content: [{ type: "text", text: "answer" }],
        },
      ],
    });
    const reload = result.current.runtime.thread.getMessageById("reload-concurrent-answer").reload;

    await act(async () => result.current.runtime.threads.switchToThread(streamingThread));
    await fireR("load-thread", { threadId: streamingThread, messages: [] });
    await act(async () => {
      result.current.runtime.thread.composer.setText("background run");
      await result.current.runtime.thread.composer.send();
    });
    await act(async () => result.current.runtime.threads.switchToThread(reloadThread));
    await act(async () => {
      handlers.get("test:chunk")?.({ text: "reload concurrent chunk", threadId: streamingThread });
      await reload();
    });

    await act(async () => result.current.runtime.threads.switchToThread(streamingThread));
    const backgroundText = messages(result).flatMap((message) =>
      (message.content as Array<{ type: string; text?: string }>))
      .filter((part) => part.type === "text")
      .map((part) => part.text ?? "")
      .join("\n");
    expect(backgroundText).toContain("reload concurrent chunk");
  });

  it("reload clears stale clock-queued text before starting the replacement run", async () => {
    const { result } = setup(config);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("original");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    const firstRun = inputs.find((item) => item.id === "test")!.value.runId;
    await fireR("chunk", { text: "answer", threadId: tid });
    await fireR("done", { threadId: tid, runId: firstRun });
    const assistant = messages(result).find((message) => message.role === "assistant")!;
    await act(async () => {
      result.current.enqueueMessage("stale queued text");
      result.current.runtime.thread.getMessageById(assistant.id).reload();
    });
    const reload = inputs.find((item) => item.id === "test" && item.value.type === "reload")!;
    await fireR("done", { threadId: tid, runId: reload.value.runId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 60)); });
    expect(inputs.filter((item) => item.id === "test").map((item) => item.value.text))
      .not.toContain("stale queued text");
  });

  it("edit clears stale clock-queued text before starting the replacement run", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = "session-edit-queue";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Edit queue" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    await fireR("load-thread", {
      threadId,
      messages: [
        { id: "edit-parent", role: "assistant", status: { type: "complete", reason: "stop" }, content: [{ type: "text", text: "parent" }] },
        { id: "edit-user", role: "user", content: [{ type: "text", text: "before" }] },
        { id: "edit-answer", role: "assistant", status: { type: "complete", reason: "stop" }, content: [{ type: "text", text: "answer" }] },
      ],
    });
    const editor = result.current.runtime.thread.getMessageById("edit-user").composer;
    await act(async () => {
      editor.beginEdit();
      editor.setText("after edit");
      result.current.enqueueMessage("stale after edit");
      editor.send();
    });
    const editRun = inputs.find((item) => item.id === "test" && item.value.text === "after edit")!;
    expect(editRun).toBeDefined();
    await fireR("done", { threadId, runId: editRun.value.runId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 60)); });
    expect(inputs.filter((item) => item.id === "test").map((item) => item.value.text))
      .not.toContain("stale after edit");
  });

  it("edit fails closed when its parent vanished after the editor opened", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = "session-edit-stale-parent";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Stale edit" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    await fireR("load-thread", {
      threadId,
      messages: [
        { id: "initial-user", role: "user", content: [{ type: "text", text: "first" }] },
        { id: "stale-parent", role: "assistant", status: { type: "complete", reason: "stop" }, content: [{ type: "text", text: "parent" }] },
        { id: "stale-user", role: "user", content: [{ type: "text", text: "before" }] },
        { id: "stale-answer", role: "assistant", status: { type: "complete", reason: "stop" }, content: [{ type: "text", text: "answer" }] },
      ],
    });
    const editor = result.current.runtime.thread.getMessageById("stale-user").composer;
    await act(async () => {
      editor.beginEdit();
      editor.setText("must not send");
    });
    await act(async () => {
      handlers.get("test:proactive-messages")?.({
        version: 1,
        operation: "replace",
        threadId,
        revision: 1,
        messages: [{
          id: "replacement", role: "user",
          content: [{ type: "text", text: "new history" }],
        }],
      });
      await editor.send();
    });

    expect(inputs.some((item) => item.id === "test" && item.value.text === "must not send"))
      .toBe(false);
    expect(messages(result).map((message) => message.id)).toEqual(["replacement"]);
  });

  it("edit preserves a concurrent chunk written to another thread", async () => {
    const { result } = setup({ persistence: "server" });
    const editedThread = "session-edit-concurrent-a";
    const streamingThread = "session-edit-concurrent-b";
    await fireR("sessions", {
      sessions: [
        { id: editedThread, title: "Edited" },
        { id: streamingThread, title: "Streaming" },
      ],
    });
    await act(async () => result.current.runtime.threads.switchToThread(editedThread));
    await fireR("load-thread", {
      threadId: editedThread,
      messages: [
        { id: "concurrent-initial-user", role: "user", content: [{ type: "text", text: "first" }] },
        { id: "concurrent-parent", role: "assistant", status: { type: "complete", reason: "stop" }, content: [{ type: "text", text: "parent" }] },
        { id: "concurrent-user", role: "user", content: [{ type: "text", text: "before" }] },
        { id: "concurrent-answer", role: "assistant", status: { type: "complete", reason: "stop" }, content: [{ type: "text", text: "answer" }] },
      ],
    });
    await act(async () => result.current.runtime.threads.switchToThread(streamingThread));
    await fireR("load-thread", { threadId: streamingThread, messages: [] });
    await act(async () => {
      result.current.runtime.thread.composer.setText("background run");
      await result.current.runtime.thread.composer.send();
    });
    await act(async () => result.current.runtime.threads.switchToThread(editedThread));
    const editor = result.current.runtime.thread.getMessageById("concurrent-user").composer;
    await act(async () => {
      editor.beginEdit();
      editor.setText("edited while background streams");
      handlers.get("test:chunk")?.({ text: "concurrent chunk", threadId: streamingThread });
      await editor.send();
    });

    await act(async () => result.current.runtime.threads.switchToThread(streamingThread));
    const backgroundText = messages(result).flatMap((message) =>
      (message.content as Array<{ type: string; text?: string }>))
      .filter((part) => part.type === "text")
      .map((part) => part.text ?? "")
      .join("\n");
    expect(backgroundText).toContain("concurrent chunk");
  });

  it("queues an edit submitted during cancelled-run drain and sends it once after terminal", async () => {
    const { result } = setup({ persistence: "server" });
    await act(async () => {
      result.current.runtime.thread.composer.setText("cancel then edit");
      await result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(result);
    const first = inputs.find((item) => item.id === "test" && item.value.text === "cancel then edit")!;
    await fireR("chunk", { threadId, runId: first.value.runId, text: "partial answer" });
    const user = messages(result).find((message) => message.role === "user")!;

    await act(async () => result.current.cancelRun());
    const editor = result.current.runtime.thread.getMessageById(user.id).composer;
    await act(async () => {
      editor.beginEdit();
      editor.setText("edited after cancel");
      await editor.send();
    });

    expect(inputs.filter((item) => item.id === "test" && item.value.text === "edited after cancel"))
      .toHaveLength(0);
    await fireR("done", { threadId, runId: first.value.runId, cancelled: true });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });

    const edited = inputs.filter(
      (item) => item.id === "test" && item.value.text === "edited after cancel",
    );
    expect(edited).toHaveLength(1);
    expect(messages(result).filter((message) => message.role === "user"))
      .toHaveLength(1);
    expect(JSON.stringify(messages(result))).toContain("edited after cancel");
    expect(JSON.stringify(messages(result))).not.toContain("partial answer");
  });

  it("releases a cancelled-run edit after an error terminal without retaining old output", async () => {
    const { result } = setup({ persistence: "server" });
    await act(async () => {
      result.current.runtime.thread.composer.setText("cancel before error");
      await result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(result);
    const first = inputs.find((item) => item.id === "test" && item.value.text === "cancel before error")!;
    await fireR("chunk", { threadId, runId: first.value.runId, text: "old partial" });
    const user = messages(result).find((message) => message.role === "user")!;
    await act(async () => result.current.cancelRun());
    const editor = result.current.runtime.thread.getMessageById(user.id).composer;
    await act(async () => {
      editor.beginEdit();
      editor.setText("edited after error terminal");
      await editor.send();
    });
    await fireR("error", { threadId, runId: first.value.runId, message: "cancel drain closed" });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });

    expect(inputs.filter((item) => item.id === "test" && item.value.text === "edited after error terminal"))
      .toHaveLength(1);
    expect(JSON.stringify(messages(result))).toContain("edited after error terminal");
    expect(JSON.stringify(messages(result))).not.toContain("old partial");
    expect(JSON.stringify(messages(result))).not.toContain("cancel drain closed");
  });

  it("keeps a delayed cancelled-run edit bound to its original thread", async () => {
    const { result } = setup({ persistence: "server" });
    await act(async () => {
      result.current.runtime.thread.composer.setText("thread A cancel");
      await result.current.runtime.thread.composer.send();
    });
    const threadA = currentThreadId(result);
    const first = inputs.find((item) => item.id === "test" && item.value.text === "thread A cancel")!;
    const user = messages(result).find((message) => message.role === "user")!;
    await act(async () => result.current.cancelRun());
    const editor = result.current.runtime.thread.getMessageById(user.id).composer;
    await act(async () => {
      editor.beginEdit();
      editor.setText("thread A edited");
      await editor.send();
      result.current.switchToNewThread();
    });
    const threadB = currentThreadId(result);
    expect(threadB).not.toBe(threadA);
    await fireR("done", { threadId: threadA, runId: first.value.runId, cancelled: true });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });

    const edited = inputs.filter((item) => item.id === "test" && item.value.text === "thread A edited");
    expect(edited).toHaveLength(1);
    expect(edited[0].value.threadId).toBe(threadA);
    expect(currentThreadId(result)).toBe(threadB);
    expect(messages(result)).toHaveLength(0);
  });

  it("drops a queued cancelled-run edit when its thread is deleted", async () => {
    const { result } = setup({ persistence: "server" });
    await act(async () => {
      result.current.runtime.thread.composer.setText("delete cancelled thread");
      await result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(result);
    const first = inputs.find((item) => item.id === "test" && item.value.text === "delete cancelled thread")!;
    const user = messages(result).find((message) => message.role === "user")!;
    await act(async () => result.current.cancelRun());
    const editor = result.current.runtime.thread.getMessageById(user.id).composer;
    await act(async () => {
      editor.beginEdit();
      editor.setText("must not escape deleted thread");
      await editor.send();
      await result.current.runtime.threads.getItemById(threadId).delete();
    });
    await fireR("done", { threadId, runId: first.value.runId, cancelled: true });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
    expect(inputs.some((item) => item.id === "test" && item.value.text === "must not escape deleted thread"))
      .toBe(false);
  });

});


describe("useShinyRuntime — historical session lazy load state", () => {
  it("loads only after click, deduplicates while loading, and marks loaded on :load-thread", async () => {
    const { result } = setup();
    const initialThread = currentThreadId(result);
    const historicalThread = "session-history-1";

    await fireR("sessions", {
      sessions: [{ id: historicalThread, title: "History", createdAt: "2026-07-01T00:00:00Z" }],
    });
    const loadRequests = () => inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session",
    );
    expect(loadRequests()).toHaveLength(0);

    await act(async () => {
      result.current.runtime.threads.switchToThread(historicalThread);
      result.current.runtime.threads.switchToThread(historicalThread);
    });
    expect(loadRequests()).toHaveLength(1);
    expect(loadRequests()[0].value).toMatchObject({
      sessionId: historicalThread,
      threadId: historicalThread,
    });

    await fireR("load-thread", {
      threadId: historicalThread,
      messages: [{ id: "old-user", role: "user", content: [{ type: "text", text: "restored" }] }],
    });
    expect(messages(result).some((message) => message.id === "old-user")).toBe(true);
    await act(async () => {
      result.current.runtime.threads.switchToThread(initialThread);
    });
    await act(async () => {
      result.current.runtime.threads.switchToThread(historicalThread);
    });
    expect(loadRequests()).toHaveLength(2);
    expect(result.current.readingHistory).toBe(true);
    // Keep the previous snapshot visible while its authoritative refresh loads.
    expect(messages(result).some((message) => message.id === "old-user")).toBe(true);

    await fireR("load-thread", {
      threadId: historicalThread,
      messages: [
        { id: "old-user", role: "user", content: [{ type: "text", text: "restored" }] },
        {
          id: "late-read", role: "assistant", status: { type: "complete", reason: "stop" },
          content: [{
            type: "tool-call", toolCallId: "read-late", toolName: "Read",
            args: { file_path: "functions/process_sdtm_data.R" },
            argsText: "{\"file_path\":\"functions/process_sdtm_data.R\"}",
            result: "Session ended", isError: false,
          }],
        },
      ],
    });
    expect(result.current.readingHistory).toBe(false);
    expect(messages(result).some((message) => message.id === "late-read")).toBe(true);
  });

  it("does not let a late history refresh replace a newer live run", async () => {
    const { result } = setup();
    const initialThread = currentThreadId(result);
    const historicalThread = "session-history-race";
    await fireR("sessions", {
      sessions: [{ id: historicalThread, title: "Growing history", createdAt: "2026-07-03T00:00:00Z" }],
    });

    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    await fireR("load-thread", {
      threadId: historicalThread,
      messages: [{ id: "old-history", role: "user", content: [{ type: "text", text: "old" }] }],
    });
    await act(async () => result.current.runtime.threads.switchToThread(initialThread));
    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    const refreshRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session",
    ).at(-1)!.value;
    expect(result.current.readingHistory).toBe(true);

    await act(async () => {
      await result.current.runtime.thread.composer.setText("new live prompt");
      await result.current.runtime.thread.composer.send();
    });
    expect(messages(result).some((message) =>
      message.role === "user" && message.content.some((part) =>
        part.type === "text" && part.text === "new live prompt"))).toBe(true);

    await fireR("load-thread", {
      threadId: historicalThread,
      requestId: refreshRequest.requestId,
      messages: [{ id: "stale-refresh", role: "user", content: [{ type: "text", text: "stale" }] }],
    });

    expect(result.current.readingHistory).toBe(false);
    expect(messages(result).some((message) => message.id === "stale-refresh")).toBe(false);
    expect(messages(result).some((message) =>
      message.role === "user" && message.content.some((part) =>
        part.type === "text" && part.text === "new live prompt"))).toBe(true);
  });

  it("keeps older-page and replacement request guards isolated when responses interleave", async () => {
    const { result } = setup();
    const initialThread = currentThreadId(result);
    const historicalThread = "session-history-interleaved";
    await fireR("sessions", {
      sessions: [{ id: historicalThread, title: "Interleaved history", createdAt: "2026-07-04T00:00:00Z" }],
    });

    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    const firstRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session",
    ).at(-1)!.value;
    await fireR("load-thread", {
      threadId: historicalThread, requestId: firstRequest.requestId,
      messages: [{ id: "recent", role: "user", content: [{ type: "text", text: "recent" }] }],
      cursor: 1, hasMore: true,
    });

    await act(async () => result.current.loadOlderHistory());
    const olderRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session_page",
    ).at(-1)!.value;
    await act(async () => result.current.runtime.threads.switchToThread(initialThread));
    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    const refreshRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session",
    ).at(-1)!.value;

    await fireR("load-thread", {
      threadId: historicalThread, requestId: olderRequest.requestId, prepend: true,
      messages: [{ id: "older", role: "user", content: [{ type: "text", text: "older" }] }],
      cursor: null, hasMore: false,
    });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("live after older page");
      await result.current.runtime.thread.composer.send();
    });
    await fireR("load-thread", {
      threadId: historicalThread, requestId: refreshRequest.requestId,
      messages: [{ id: "stale-replace", role: "user", content: [{ type: "text", text: "stale" }] }],
    });

    expect(messages(result).some((message) => message.id === "older")).toBe(false);
    expect(messages(result).some((message) => message.id === "stale-replace")).toBe(false);
    expect(messages(result).some((message) => message.role === "user" &&
      message.content.some((part) => part.type === "text" && part.text === "live after older page"))).toBe(true);
  });

  it("ignores an older-page response that arrives after a replacement snapshot", async () => {
    const { result } = setup();
    const initialThread = currentThreadId(result);
    const historicalThread = "session-history-replace-first";
    await fireR("sessions", {
      sessions: [{ id: historicalThread, title: "Replace first", createdAt: "2026-07-05T00:00:00Z" }],
    });
    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    const firstRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session",
    ).at(-1)!.value;
    await fireR("load-thread", {
      threadId: historicalThread, requestId: firstRequest.requestId,
      messages: [{ id: "recent-old", role: "user", content: [{ type: "text", text: "old snapshot" }] }],
      cursor: 1, hasMore: true,
    });
    await act(async () => result.current.loadOlderHistory());
    const olderRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session_page",
    ).at(-1)!.value;
    await act(async () => result.current.runtime.threads.switchToThread(initialThread));
    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    const replaceRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session",
    ).at(-1)!.value;

    await fireR("load-thread", {
      threadId: historicalThread, requestId: replaceRequest.requestId,
      messages: [{ id: "new-snapshot", role: "user", content: [{ type: "text", text: "new snapshot" }] }],
      cursor: 7, hasMore: true,
    });
    await act(async () => result.current.loadOlderHistory());
    const newPageRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session_page",
    ).at(-1)!.value;
    expect(newPageRequest.requestId).not.toBe(olderRequest.requestId);

    // The invalidated old page had no correlation on legacy servers. It must not
    // consume the newly-created page request after replacement completed.
    await fireR("load-thread", {
      threadId: historicalThread, prepend: true,
      messages: [{ id: "obsolete-legacy-older", role: "user", content: [{ type: "text", text: "obsolete" }] }],
      cursor: null, hasMore: false,
    });
    expect(result.current.loadingOlder).toBe(true);
    await fireR("load-thread", {
      threadId: historicalThread, requestId: newPageRequest.requestId, prepend: true,
      messages: [{ id: "new-older", role: "user", content: [{ type: "text", text: "new older" }] }],
      cursor: null, hasMore: false,
    });
    // A correlated response from the invalidated request is stale too.
    await fireR("load-thread", {
      threadId: historicalThread, requestId: olderRequest.requestId, prepend: true,
      messages: [{ id: "obsolete-older", role: "user", content: [{ type: "text", text: "obsolete" }] }],
      cursor: null, hasMore: false,
    });

    expect(messages(result).map((message) => message.id)).toEqual(["new-older", "new-snapshot"]);
    expect(result.current.historyCursor).toBeNull();
    expect(result.current.historyHasMore).toBe(false);
  });

  it("keeps older pages reachable when a send supersedes a history refresh (OPT-054)", async () => {
    const { result } = setup();
    const initialThread = currentThreadId(result);
    const historicalThread = "session-history-send-during-refresh";
    await fireR("sessions", {
      sessions: [{ id: historicalThread, title: "Send during refresh", createdAt: "2026-07-05T00:00:00Z" }],
    });
    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    const firstRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session",
    ).at(-1)!.value;
    await fireR("load-thread", {
      threadId: historicalThread, requestId: firstRequest.requestId,
      messages: [{ id: "recent-1", role: "user", content: [{ type: "text", text: "recent" }] }],
      cursor: 1, hasMore: true,
    });
    expect(result.current.historyHasMore).toBe(true);
    // Switching back starts a refresh; the user sends before its reply arrives.
    await act(async () => result.current.runtime.threads.switchToThread(initialThread));
    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    const refreshRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session",
    ).at(-1)!.value;
    expect(refreshRequest.requestId).not.toBe(firstRequest.requestId);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("send during refresh");
      await result.current.runtime.thread.composer.send();
    });
    await fireR("load-thread", {
      threadId: historicalThread, requestId: refreshRequest.requestId,
      messages: [{ id: "recent-1", role: "user", content: [{ type: "text", text: "recent" }] }],
      cursor: 1, hasMore: true,
    });
    // The superseded snapshot is not applied, but the shown window still starts at
    // the same message, so "Load older messages" stays available during the run.
    expect(messages(result).some((message) => message.role === "user" &&
      message.content.some((part) => part.type === "text" && part.text === "send during refresh"))).toBe(true);
    expect(result.current.readingHistory).toBe(false);
    expect(result.current.historyHasMore).toBe(true);
    await act(async () => result.current.loadOlderHistory());
    const pageRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session_page",
    ).at(-1)?.value;
    expect(pageRequest?.cursor).toBe(1);
  });

  it("ignores timed-out history responses after a retry starts a newer live run", async () => {
    vi.useFakeTimers();
    try {
      const { result } = setup();
      const initialThread = currentThreadId(result);
      const historicalThread = "session-history-timeout";
      await fireR("sessions", {
        sessions: [{ id: historicalThread, title: "Timeout history", createdAt: "2026-07-05T00:00:00Z" }],
      });
      await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
      const firstRequest = inputs.filter(
        (input) => input.id === "test" && input.value?.type === "load_session",
      ).at(-1)!.value;

      await act(async () => { vi.advanceTimersByTime(15_001); });
      expect(result.current.readingHistory).toBe(false);
      await act(async () => result.current.runtime.threads.switchToThread(initialThread));
      await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
      const retryRequest = inputs.filter(
        (input) => input.id === "test" && input.value?.type === "load_session",
      ).at(-1)!.value;
      expect(retryRequest.requestId).not.toBe(firstRequest.requestId);

      await fireR("load-thread", {
        threadId: historicalThread,
        messages: [{ id: "legacy-timed-out-response", role: "user", content: [{ type: "text", text: "legacy old" }] }],
      });
      expect(result.current.readingHistory).toBe(true);
      expect(messages(result).some((message) => message.id === "legacy-timed-out-response")).toBe(false);

      await act(async () => {
        await result.current.runtime.thread.composer.setText("live after retry");
        await result.current.runtime.thread.composer.send();
      });
      await fireR("load-thread", {
        threadId: historicalThread, requestId: firstRequest.requestId,
        messages: [{ id: "timed-out-response", role: "user", content: [{ type: "text", text: "old" }] }],
      });
      expect(result.current.readingHistory).toBe(true);
      await fireR("load-thread", {
        threadId: historicalThread, requestId: retryRequest.requestId,
        messages: [{ id: "retry-stale-response", role: "user", content: [{ type: "text", text: "retry" }] }],
      });

      expect(result.current.readingHistory).toBe(false);
      expect(messages(result).some((message) => message.id === "timed-out-response")).toBe(false);
      expect(messages(result).some((message) => message.id === "retry-stale-response")).toBe(false);
      expect(messages(result).some((message) => message.role === "user" &&
        message.content.some((part) => part.type === "text" && part.text === "live after retry"))).toBe(true);
    } finally {
      vi.useRealTimers();
    }
  });

  it("requires request ids after an older-page timeout and retry", async () => {
    vi.useFakeTimers();
    try {
      const { result } = setup();
      const historicalThread = "session-history-page-timeout";
      await fireR("sessions", {
        sessions: [{ id: historicalThread, title: "Page timeout", createdAt: "2026-07-06T00:00:00Z" }],
      });
      await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
      const initialRequest = inputs.filter(
        (input) => input.id === "test" && input.value?.type === "load_session",
      ).at(-1)!.value;
      await fireR("load-thread", {
        threadId: historicalThread, requestId: initialRequest.requestId,
        messages: [{ id: "recent-page", role: "user", content: [{ type: "text", text: "recent" }] }],
        cursor: 10, hasMore: true,
      });

      await act(async () => result.current.loadOlderHistory());
      const firstPageRequest = inputs.filter(
        (input) => input.id === "test" && input.value?.type === "load_session_page",
      ).at(-1)!.value;
      await act(async () => { vi.advanceTimersByTime(15_001); });
      expect(result.current.loadingOlder).toBe(false);
      // 0.5.8.9036: after the wait only the explicit Retry asks again.
      expect(result.current.historyOlderStalled).toBe(true);
      await act(async () => result.current.retryOlderHistory());
      const retryPageRequest = inputs.filter(
        (input) => input.id === "test" && input.value?.type === "load_session_page",
      ).at(-1)!.value;
      expect(retryPageRequest.requestId).not.toBe(firstPageRequest.requestId);

      await fireR("load-thread", {
        threadId: historicalThread, prepend: true,
        messages: [{ id: "legacy-old-page", role: "user", content: [{ type: "text", text: "legacy" }] }],
        cursor: null, hasMore: false,
      });
      expect(result.current.loadingOlder).toBe(true);
      expect(messages(result).some((message) => message.id === "legacy-old-page")).toBe(false);

      await fireR("load-thread", {
        threadId: historicalThread, requestId: retryPageRequest.requestId, prepend: true,
        messages: [{ id: "retry-page", role: "user", content: [{ type: "text", text: "retry page" }] }],
        cursor: null, hasMore: false,
      });
      expect(result.current.loadingOlder).toBe(false);
      expect(messages(result).some((message) => message.id === "retry-page")).toBe(true);
    } finally {
      vi.useRealTimers();
    }
  });

  it("ignores history responses that arrive after the thread was deleted", async () => {
    const { result } = setup();
    const historicalThread = "session-history-deleted";
    await fireR("sessions", {
      sessions: [{ id: historicalThread, title: "Delete pending", createdAt: "2026-07-06T00:00:00Z" }],
    });
    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    const deletedRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session",
    ).at(-1)!.value;
    await act(async () => result.current.runtime.threads.getItemById(historicalThread).delete());

    await fireR("load-thread", {
      threadId: historicalThread,
      messages: [{ id: "legacy-after-delete", role: "user", content: [{ type: "text", text: "legacy" }] }],
    });
    await fireR("load-thread", {
      threadId: historicalThread, requestId: deletedRequest.requestId,
      messages: [{ id: "correlated-after-delete", role: "user", content: [{ type: "text", text: "correlated" }] }],
    });

    await fireR("sessions", {
      sessions: [{ id: historicalThread, title: "Reappeared", createdAt: "2026-07-06T00:00:00Z" }],
    });
    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    await fireR("load-thread", {
      threadId: historicalThread,
      messages: [{ id: "legacy-after-reappear", role: "user", content: [{ type: "text", text: "old legacy" }] }],
    });
    const ids = messages(result).map((message) => message.id);
    expect(ids).not.toContain("legacy-after-delete");
    expect(ids).not.toContain("correlated-after-delete");
    expect(ids).not.toContain("legacy-after-reappear");
  });

  it("hydrates cached history immediately and refreshes it when reopened", async () => {
    const historicalThread = "session-history-cached";
    localStorage.setItem(
      `shinyAssistantUI:test:msgs:${historicalThread}`,
      JSON.stringify([
        { id: "cached-user", role: "user", content: [{ type: "text", text: "cached" }] },
      ]),
    );
    const { result } = setup();
    const initialThread = currentThreadId(result);

    await fireR("sessions", {
      sessions: [{ id: historicalThread, title: "Cached history", createdAt: "2026-07-02T00:00:00Z" }],
    });
    const loadRequests = () => inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session",
    );
    expect(loadRequests()).toHaveLength(0);

    await act(async () => {
      result.current.runtime.threads.switchToThread(historicalThread);
      result.current.runtime.threads.switchToThread(historicalThread);
    });

    expect(messages(result).some((message) => message.id === "cached-user")).toBe(true);
    expect(loadRequests()).toHaveLength(1);
    expect(loadRequests()[0].value).toMatchObject({
      sessionId: historicalThread,
      threadId: historicalThread,
    });

    await fireR("load-thread", {
      threadId: historicalThread,
      messages: [{ id: "server-user", role: "user", content: [{ type: "text", text: "authoritative" }] }],
    });
    await act(async () => {
      result.current.runtime.threads.switchToThread(initialThread);
    });
    await act(async () => {
      result.current.runtime.threads.switchToThread(historicalThread);
    });
    expect(loadRequests()).toHaveLength(2);
    expect(result.current.readingHistory).toBe(true);
    expect(messages(result).some((message) => message.id === "server-user")).toBe(true);
  });
});


describe("useShinyRuntime — explicit persistence modes", () => {
  it.each(["server", "none"])(
    "%s mode does not read or write localStorage on the first render",
    async (persistence) => {
      localStorage.setItem(
        "shinyAssistantUI:test:threads",
        JSON.stringify([{ id: "persisted-thread", status: "regular", title: "Persisted" }]),
      );
      localStorage.setItem(
        "shinyAssistantUI:test:msgs:persisted-thread",
        JSON.stringify([{ id: "persisted-message", role: "user", content: [{ type: "text", text: "cached" }] }]),
      );
      const getItem = vi.spyOn(Storage.prototype, "getItem");
      const setItem = vi.spyOn(Storage.prototype, "setItem");
      const removeItem = vi.spyOn(Storage.prototype, "removeItem");

      const { result } = setup({ persistence });
      await act(async () => {});

      expect(currentThreadId(result)).not.toBe("persisted-thread");
      expect(getItem).not.toHaveBeenCalled();
      expect(setItem).not.toHaveBeenCalled();
      expect(removeItem).not.toHaveBeenCalled();
    },
  );

  it.each([undefined, "client"])(
    "%s persistence restores client threads and messages",
    async (persistence) => {
      localStorage.setItem(
        "shinyAssistantUI:test:threads",
        JSON.stringify([{ id: "persisted-thread", status: "regular", title: "Persisted" }]),
      );
      localStorage.setItem(
        "shinyAssistantUI:test:msgs:persisted-thread",
        JSON.stringify([{ id: "persisted-message", role: "user", content: [{ type: "text", text: "cached" }] }]),
      );

      const { result } = setup(persistence ? { persistence } : {});
      await act(async () => {});

      expect(currentThreadId(result)).toBe("persisted-thread");
      expect(messages(result).some((message) => message.id === "persisted-message")).toBe(true);
    },
  );

  it("server mode treats an empty sessions snapshot as authoritative", async () => {
    const { result } = setup({ persistence: "server" });

    await fireR("sessions", {
      sessions: [{ id: "server-history", title: "History", createdAt: "2026-07-01T00:00:00Z" }],
    });
    expect(result.current.runtime.threads.getState().threadIds).toContain("server-history");

    await fireR("sessions", { sessions: [] });
    const state = result.current.runtime.threads.getState();
    expect(state.threadIds).not.toContain("server-history");
    expect(state.mainThreadId).not.toBe("server-history");
  });

  it("an empty first sessions snapshot keeps a message sent before it arrived (OPT-054)", async () => {
    const { result } = setup({ persistence: "server" });
    const thread = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("sent before the catalog");
      await result.current.runtime.thread.composer.send();
    });
    const sent = inputs.filter((input) => input.id === "test" && input.value?.text === "sent before the catalog");
    expect(sent).toHaveLength(1);

    await fireR("sessions", { sessions: [] });

    expect(currentThreadId(result)).toBe(thread);
    expect(messages(result).some((message) => message.role === "user" &&
      message.content.some((part) => part.type === "text" && part.text === "sent before the catalog"))).toBe(true);
    await fireR("chunk", { text: "reply arrives", threadId: thread });
    expect(messages(result).some((message) => message.role === "assistant" &&
      message.content.some((part) => part.type === "text" && part.text.includes("reply arrives")))).toBe(true);
  });

  it("keeps large replayed session catalogs metadata-only without formatting unused dates", async () => {
    const { result } = setup({ persistence: "server" });
    const selected = currentThreadId(result);
    const formatDate = vi.spyOn(Date.prototype, "toLocaleDateString");
    const sessions = Array.from({ length: 2001 }, (_, index) => ({
      id: `catalog-${index}`,
      title: `Conversation ${index}`,
      preview: `Existing preview ${index}`,
      createdAt: "2026-09-01T00:00:00Z",
      archived: index === 2000,
    }));

    await fireR("sessions", { sessions });
    const firstCustom = result.current.runtime.threads.getItemById("catalog-1999").getState().custom;
    await fireR("sessions", { sessions });

    const state = result.current.runtime.threads.getState();
    expect(state.mainThreadId).toBe(selected);
    expect(state.threadIds).toHaveLength(2001);
    expect(new Set(state.threadIds).size).toBe(state.threadIds.length);
    expect(state.archivedThreadIds).toEqual(["catalog-2000"]);
    expect(result.current.runtime.threads.getItemById("catalog-1999").getState())
      .toMatchObject({
        title: "Conversation 1999",
        custom: { preview: "Existing preview 1999" },
      });
    expect(inputs.filter((item) => item.value?.type === "load_session")).toHaveLength(0);
    expect(formatDate.mock.calls.length).toBe(0);
    expect(result.current.runtime.threads.getItemById("catalog-1999").getState().custom).toBe(firstCustom);

    await act(async () => result.current.runtime.threads.switchToThread("catalog-1999"));
    const requests = inputs.filter((item) => item.value?.type === "load_session");
    expect(requests).toHaveLength(1);
    expect(requests[0].value).toMatchObject({
      sessionId: "catalog-1999", threadId: "catalog-1999",
    });
  });

  it("方案B：按 archived 标记把会话分流到 active / archived 区", async () => {
    const { result } = setup({ persistence: "server" });
    await fireR("sessions", {
      sessions: [
        { id: "active-1", title: "Active", createdAt: "2026-07-01T00:00:00Z" },
        { id: "arch-1", title: "Archived", createdAt: "2026-07-02T00:00:00Z", archived: true },
      ],
    });
    const state = result.current.runtime.threads.getState();
    expect(state.threadIds).toContain("active-1");
    expect(state.threadIds).not.toContain("arch-1");
    expect(state.archivedThreadIds).toContain("arch-1");
    expect(state.archivedThreadIds).not.toContain("active-1");
  });

  it("方案B：归档一个会话会通知后端持久化软隐藏", async () => {
    const { result } = setup({ persistence: "server" });
    await fireR("sessions", {
      sessions: [{ id: "active-1", title: "Active", createdAt: "2026-07-01T00:00:00Z" }],
    });
    inputs.length = 0;
    await act(async () => {
      await result.current.runtime.threads.getItemById("active-1").archive();
    });
    const arc = inputs.find((i) => i.id === "test_archive_session");
    expect(arc).toBeTruthy();
    expect(arc!.value).toMatchObject({ sessionId: "active-1", archived: true });
  });

  it("方案B：删除 server 会话会通知后端真删磁盘", async () => {
    const { result } = setup({ persistence: "server" });
    await fireR("sessions", {
      sessions: [
        { id: "active-1", title: "One", createdAt: "2026-07-01T00:00:00Z" },
        { id: "active-2", title: "Two", createdAt: "2026-07-02T00:00:00Z" },
      ],
    });
    inputs.length = 0;
    await act(async () => {
      await result.current.runtime.threads.getItemById("active-2").delete();
    });
    const del = inputs.find((i) => i.id === "test_delete_session");
    expect(del).toBeTruthy();
    expect(del!.value).toMatchObject({ sessionId: "active-2" });
  });

  it("0.5.8.9042: with the result protocol the row says Deleting… until R confirms", async () => {
    const { result } = setup({ persistence: "server", delete_session_protocol: 1 });
    await fireR("sessions", {
      sessions: [
        { id: "active-1", title: "One", createdAt: "2026-07-01T00:00:00Z" },
        { id: "active-2", title: "Two", createdAt: "2026-07-02T00:00:00Z" },
      ],
    });
    inputs.length = 0;
    await act(async () => {
      await result.current.runtime.threads.getItemById("active-2").delete();
    });
    const del = inputs.find((i) => i.id === "test_delete_session");
    const requestId = (del!.value as { requestId?: string }).requestId;
    expect(requestId).toMatch(/^delete-/);
    const item = () => result.current.runtime.threads.getItemById("active-2").getState();
    expect(result.current.runtime.threads.getState().threadIds).toContain("active-2");
    expect((item() as { custom?: { deleting?: string } }).custom?.deleting).toBe("deleting");
    // A second click while deleting sends nothing.
    inputs.length = 0;
    await act(async () => {
      await result.current.runtime.threads.getItemById("active-2").delete();
    });
    expect(inputs.filter((i) => i.id === "test_delete_session")).toHaveLength(0);
    await fireR("delete-session-result", { sessionId: "active-2", requestId, ok: true });
    expect(result.current.runtime.threads.getState().threadIds).not.toContain("active-2");
  });

  it("0.5.8.9042: a refused delete brings the row back and says it failed", async () => {
    const { result } = setup({ persistence: "server", delete_session_protocol: 1 });
    await fireR("sessions", {
      sessions: [{ id: "active-1", title: "One", createdAt: "2026-07-01T00:00:00Z" },
        { id: "active-2", title: "Two", createdAt: "2026-07-02T00:00:00Z" }],
    });
    inputs.length = 0;
    await act(async () => {
      await result.current.runtime.threads.getItemById("active-1").delete();
    });
    const requestId = (inputs.find((i) => i.id === "test_delete_session")!.value as { requestId: string }).requestId;
    await fireR("delete-session-result", { sessionId: "active-1", requestId: "other", ok: true });
    expect(result.current.runtime.threads.getState().threadIds).toContain("active-1");
    await fireR("delete-session-result", { sessionId: "active-1", requestId, ok: false });
    expect(result.current.runtime.threads.getState().threadIds).toContain("active-1");
    const custom = (result.current.runtime.threads.getItemById("active-1").getState() as { custom?: { deleting?: string } }).custom;
    expect(custom?.deleting).toBe("failed");
  });
});


describe("useShinyRuntime — paged historical sessions", () => {
  it("shows reading state, requests older pages, prepends with id dedupe, and keeps restore separate", async () => {
    const { result } = setup({ persistence: "server" });
    const historicalThread = "paged-history";
    await fireR("sessions", {
      sessions: [{ id: historicalThread, title: "Paged", createdAt: "2026-07-03T00:00:00Z" }],
    });

    await act(async () => {
      result.current.runtime.threads.switchToThread(historicalThread);
    });
    expect(result.current.readingHistory).toBe(true);
    expect(result.current.warming).toBe(false);

    const initial = Array.from({ length: 50 }, (_, index) => ({
      id: `m-${index + 51}`, role: "user",
      content: [{ type: "text", text: `message-${index + 51}` }],
    }));
    await fireR("load-thread", {
      threadId: historicalThread,
      messages: initial,
      cursor: 50,
      hasMore: true,
      prepend: false,
    });

    expect(result.current.readingHistory).toBe(false);
    expect(result.current.historyHasMore).toBe(true);
    expect(result.current.loadingOlder).toBe(false);
    expect(messages(result).map((message) => message.id)).toEqual(
      Array.from({ length: 50 }, (_, index) => `m-${index + 51}`),
    );

    await act(async () => result.current.loadOlderHistory());
    const pageRequest = inputs.filter(
      (input) => input.id === "test" && input.value?.type === "load_session_page",
    ).at(-1);
    expect(pageRequest?.value).toMatchObject({
      sessionId: historicalThread,
      threadId: historicalThread,
      cursor: 50,
      limit: 50,
    });
    expect(result.current.loadingOlder).toBe(true);

    const olderWithBoundaryDuplicate = [
      ...Array.from({ length: 50 }, (_, index) => ({
        id: `m-${index + 1}`, role: "user",
        content: [{ type: "text", text: `message-${index + 1}` }],
      })),
      initial[0],
    ];
    await fireR("load-thread", {
      threadId: historicalThread,
      messages: olderWithBoundaryDuplicate,
      cursor: null,
      hasMore: false,
      prepend: true,
    });

    expect(result.current.loadingOlder).toBe(false);
    expect(result.current.historyHasMore).toBe(false);
    const ids = messages(result).map((message) => message.id);
    expect(ids).toHaveLength(100);
    expect(ids[0]).toBe("m-1");
    expect(ids[99]).toBe("m-100");
    expect(new Set(ids).size).toBe(ids.length);

    await fireR("warming", { threadId: historicalThread, active: true });
    expect(result.current.readingHistory).toBe(false);
    expect(result.current.warming).toBe(true);
  });

  it("keeps backward-compatible unpaged load-thread payloads authoritative", async () => {
    const { result } = setup();
    const historicalThread = "legacy-loader";
    await fireR("sessions", {
      sessions: [{ id: historicalThread, title: "Legacy", createdAt: "2026-07-03T00:00:00Z" }],
    });
    await act(async () => result.current.runtime.threads.switchToThread(historicalThread));
    await fireR("load-thread", {
      threadId: historicalThread,
      messages: [{ id: "legacy-message", role: "user", content: [{ type: "text", text: "all" }] }],
    });
    expect(result.current.readingHistory).toBe(false);
    expect(result.current.historyHasMore).toBe(false);
    expect(messages(result).map((message) => message.id)).toEqual(["legacy-message"]);
  });
});


describe("useShinyRuntime — Claude checklist lifecycle", () => {
  async function emitTodoSnapshot(
    result: ReturnType<typeof setup>["result"],
    threadId: string,
    callId: string,
    todos: Array<{ content: string; status: string }>,
  ) {
    await fireR("tool-call", {
      toolCallId: callId,
      toolName: "TodoWrite",
      args: { todos },
      argsText: JSON.stringify({ todos }),
      threadId,
    });
  }

  it("dismisses only the exact completed revision and reopens for changed task state", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("make a checklist");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await emitTodoSnapshot(result, tid, "todo-complete", [
      { content: "finished", status: "completed" },
    ]);

    const completed = result.current.checklist;
    expect(completed?.allCompleted).toBe(true);
    expect(completed?.threadId).toBe(tid);
    await act(async () => result.current.dismissChecklist(tid, completed!.revision));
    expect(result.current.checklist).toBeUndefined();

    await emitTodoSnapshot(result, tid, "todo-next", [
      { content: "new work", status: "pending" },
    ]);
    expect(result.current.checklist?.allCompleted).toBe(false);
    expect(result.current.checklist?.visibleItems[0]?.content).toBe("new work");
  });

  it("automatically hides a completed checklist on the next real user turn and reopens if Claude uses tasks", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("first turn");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await emitTodoSnapshot(result, tid, "todo-first", [
      { content: "first done", status: "completed" },
    ]);
    await fireR("done", { threadId: tid });
    expect(result.current.checklist?.allCompleted).toBe(true);

    await act(async () => {
      await result.current.runtime.thread.composer.setText("just answer a follow-up");
      await result.current.runtime.thread.composer.send();
    });
    expect(result.current.checklist).toBeUndefined();

    await emitTodoSnapshot(result, tid, "todo-followup", [
      { content: "follow-up task", status: "in_progress" },
    ]);
    expect(result.current.checklist?.visibleItems[0]?.content).toBe("follow-up task");
  });

  it("keeps dismissed revisions isolated by thread", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("thread A");
      await result.current.runtime.thread.composer.send();
    });
    const threadA = currentThreadId(result);
    await emitTodoSnapshot(result, threadA, "todo-a", [
      { content: "A done", status: "completed" },
    ]);
    const revisionA = result.current.checklist!.revision;
    await act(async () => result.current.dismissChecklist(threadA, revisionA));
    expect(result.current.checklist).toBeUndefined();

    await act(async () => result.current.switchToNewThread());
    const threadB = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("thread B");
      await result.current.runtime.thread.composer.send();
    });
    await emitTodoSnapshot(result, threadB, "todo-b", [
      { content: "B done", status: "completed" },
    ]);
    expect(result.current.checklist?.threadId).toBe(threadB);

    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    expect(result.current.checklist).toBeUndefined();
  });
});


describe("useShinyRuntime — authoritative cross-thread run phases", () => {
  it("shows Stop only for server-confirmed running, not queued or connecting", async () => {
    const { result } = setup({ run_state_protocol: 1 });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("phase me");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = inputs.find((item) => item.id === "test")!.value;
    const threadId = outbound.threadId as string;
    const runId = outbound.runId as string;

    expect(result.current.runPhase).toBe("connecting");
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);

    await fireR("run-state", { threadId, runId, phase: "queued", queuePosition: 1 });
    expect(result.current.runPhase).toBe("queued");
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);

    await fireR("run-state", { threadId, runId, phase: "connecting" });
    expect(result.current.runPhase).toBe("connecting");
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);

    await fireR("run-state", { threadId, runId, phase: "running" });
    expect(result.current.runPhase).toBe("running");
    expect(result.current.runtime.thread.getState().isRunning).toBe(true);
  });

  it("stores phase badges and transient backend UI independently by thread", async () => {
    const { result } = setup({ run_state_protocol: 1 });
    const threadA = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("A run");
      await result.current.runtime.thread.composer.send();
    });
    const runA = inputs.find((item) => item.id === "test")!.value.runId as string;

    await act(async () => result.current.switchToNewThread());
    const threadB = currentThreadId(result);
    await fireR("run-state", { threadId: threadA, runId: runA, phase: "running" });
    await fireR("suggestions", { threadId: threadA, suggestions: ["Continue A"] });
    await fireR("status", { threadId: threadA, status: "working", text: "A working" });
    await fireR("rate-limit", { threadId: threadA, status: "limited", utilization: 0.9 });
    await fireR("artifact", {
      threadId: threadA, id: "artifact-A", title: "A report", type: "text", content: "A",
    });

    expect(result.current.runPhase).toBeUndefined();
    expect(result.current.statusText).toBeNull();
    expect(result.current.rateLimit).toBeNull();
    expect(result.current.artifacts).toEqual([]);

    await act(async () => result.current.runtime.threads.switchToThread(threadA));
    expect(result.current.runPhase).toBe("running");
    expect(result.current.statusText).toBe("A working");
    expect(result.current.rateLimit).toMatchObject({ status: "limited" });
    expect(result.current.artifacts.map((artifact) => artifact.id)).toEqual(["artifact-A"]);
    expect(result.current.runtime.thread.getState().suggestions)
      .toEqual([expect.objectContaining({ prompt: "Continue A" })]);

    expect(result.current.runPhases[threadA]).toBe("running");
    expect(result.current.runPhases[threadB]).toBeUndefined();
  });

  it("ignores a stale server phase for an older same-thread run", async () => {
    const { result } = setup({ run_state_protocol: 1 });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("current");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = inputs.find((item) => item.id === "test")!.value;
    await fireR("run-state", {
      threadId: outbound.threadId, runId: "older", phase: "complete",
    });
    expect(result.current.runPhase).toBe("connecting");
    expect(result.current.runtime.thread.composer.getState().canSend).toBe(false);
  });
});


it("stores additive run stage and queue position while accepting legacy payloads", async () => {
  const { result } = setup({ run_state_protocol: 1 });
  await act(async () => {
    await result.current.runtime.thread.composer.setText("stage me");
    await result.current.runtime.thread.composer.send();
  });
  const outbound = inputs.find((item) => item.id === "test")!.value;
  const threadId = outbound.threadId as string;
  const runId = outbound.runId as string;

  expect(result.current.runPhase).toBe("connecting");
  expect(result.current.runStage).toBe("submitting");

  await fireR("run-state", {
    threadId, runId, phase: "queued", queuePosition: 3,
  });
  expect(result.current.runStage).toBeUndefined();
  expect(result.current.runQueuePosition).toBe(3);

  await fireR("run-state", {
    threadId, runId, phase: "connecting", stage: "model-switch",
  });
  expect(result.current.runStage).toBe("model-switch");
  expect(result.current.runQueuePosition).toBeUndefined();

  await fireR("run-state", {
    threadId, runId, phase: "running", stage: "finalizing",
  });
  expect(result.current.runStage).toBe("finalizing");

  await fireR("run-state", { threadId, runId, phase: "complete" });
  expect(result.current.runStage).toBeUndefined();
  expect(result.current.runQueuePosition).toBeUndefined();
});

it("rejects same-run phase regression and late revival after local cancel", async () => {
  const { result } = setup({ run_state_protocol: 1 });
  await act(async () => {
    await result.current.runtime.thread.composer.setText("monotonic");
    await result.current.runtime.thread.composer.send();
  });
  const outbound = inputs.find((item) => item.id === "test")!.value;
  const threadId = outbound.threadId as string;
  const runId = outbound.runId as string;

  await fireR("run-state", { threadId, runId, phase: "running", stage: "finalizing" });
  await fireR("run-state", { threadId, runId, phase: "connecting", stage: "sending" });
  await fireR("run-state", { threadId, runId, phase: "running", stage: "streaming" });
  expect(result.current.runPhase).toBe("running");
  expect(result.current.runStage).toBe("finalizing");

  await act(async () => { await result.current.cancelRun(); });
  expect(inputs.find((item) => item.id === "test_cancel")?.value)
    .toMatchObject({ threadId, runId });
  expect(result.current.runPhase).toBe("cancelled");
  await fireR("run-state", { threadId, runId, phase: "running", stage: "streaming" });
  expect(result.current.runPhase).toBe("cancelled");
  expect(result.current.runStage).toBeUndefined();
});

  it("archives an active thread only after sending an isolated cancel", async () => {
    const { result } = setup({ persistence: "server", run_state_protocol: 1 });
    await fireR("sessions", {
      sessions: [{ id: "active-run", title: "Active run", createdAt: "2026-07-01T00:00:00Z" }],
    });
    await act(async () => result.current.runtime.threads.switchToThread("active-run"));
    await act(async () => {
      await result.current.runtime.thread.composer.setText("keep running");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = inputs.find((item) => item.id === "test")!.value;
    await fireR("run-state", {
      threadId: "active-run", runId: outbound.runId, phase: "running",
    });
    inputs.length = 0;

    await act(async () => {
      await result.current.runtime.threads.getItemById("active-run").archive();
    });
    expect(inputs.find((item) => item.id === "test_cancel")?.value)
      .toMatchObject({ threadId: "active-run" });
    expect(inputs.find((item) => item.id === "test_archive_session")?.value)
      .toMatchObject({ sessionId: "active-run", archived: true });
  });

  it("deleting a running thread clears its phase and rejects late phase recreation", async () => {
    const { result } = setup({ run_state_protocol: 1 });
    const threadId = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("delete while running");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = inputs.find((item) => item.id === "test")!.value;
    const runId = outbound.runId as string;
    await fireR("run-state", { threadId, runId, phase: "running" });
    expect(result.current.runPhases[threadId]).toBe("running");
    inputs.length = 0;

    await act(async () => {
      await result.current.runtime.threads.getItemById(threadId).delete();
    });
    expect(inputs.find((item) => item.id === "test_cancel")?.value)
      .toMatchObject({ threadId });
    expect(result.current.runPhases[threadId]).toBeUndefined();

    await fireR("run-state", { threadId, runId, phase: "running" });
    expect(result.current.runPhases[threadId]).toBeUndefined();
  });


it("cancelled backend settlement releases the same thread for another run", async () => {
  const { result } = setup({ run_state_protocol: 1 });
  await act(async () => {
    await result.current.runtime.thread.composer.setText("first cancellable");
    await result.current.runtime.thread.composer.send();
  });
  const first = inputs.find((item) => item.id === "test")!.value;
  await fireR("run-state", {
    threadId: first.threadId, runId: first.runId, phase: "cancelled",
  });
  await fireR("done", {
    threadId: first.threadId, runId: first.runId, suggestions: [], cancelled: true,
  });
  expect(result.current.runPhase).toBe("cancelled");

  inputs.length = 0;
  await act(async () => {
    await result.current.runtime.thread.composer.setText("second after cancel");
    await result.current.runtime.thread.composer.send();
  });
  expect(inputs.find((item) => item.id === "test")?.value.text)
    .toBe("second after cancel");
});


it("archiving drops readiness-deferred submissions before service recovery", async () => {
  const { result } = setupCopilot();
  const threadId = currentThreadId(result);
  await fireR("copilot-service-status", { status: "failed", autoStart: true });
  await act(async () => {
    await result.current.runtime.thread.composer.setText("must never dispatch");
    await result.current.runtime.thread.composer.send();
  });
  expect(result.current.pendingServiceSubmissions).toBe(1);
  inputs.length = 0;
  await act(async () => {
    await result.current.runtime.threads.getItemById(threadId).archive();
  });
  expect(result.current.pendingServiceSubmissions).toBe(0);
  await fireR("copilot-service-status", { status: "ready", autoStart: true });
  expect(inputs.filter((item) => item.id === "test")).toHaveLength(0);
  expect(inputs.some((item) => item.id === "test_cancel_reserved_submissions")).toBe(true);
});


describe("useShinyRuntime — Claude Workspace projects", () => {
  const workspaceConfig = {
    workspace_mode: true,
    persistence: "server",
    working_dir: "/work/a",
    run_state_protocol: 1,
  };

  it("preserves session project metadata in ExternalStore custom", async () => {
    const { result } = setup(workspaceConfig);
    await fireR("sessions", {
      sessions: [{
        id: "session-a", title: "A", preview: "", createdAt: "2026-08-01T00:00:00Z",
        project: "/work/a", projectLabel: "Project A",
      }],
    });

    expect(result.current.runtime.threads.getItemById("session-a").getState().custom)
      .toMatchObject({ project: "/work/a", projectLabel: "Project A" });
  });

  it("snapshots the selected project for new threads and immediate submissions", async () => {
    const { result } = setup(workspaceConfig);
    const firstThread = currentThreadId(result);
    expect(result.current.runtime.threads.getItemById(firstThread).getState().custom)
      .toMatchObject({ project: "/work/a" });

    await act(async () => {
      await result.current.runtime.thread.composer.setText("from A");
      await result.current.runtime.thread.composer.send();
    });
    expect(inputs.find((event) => event.id === "test")?.value)
      .toMatchObject({ threadId: firstThread, project: "/work/a" });

    await fireR("working-dir", { dir: "/work/b", recent: [] });
    await act(async () => result.current.switchToNewThread());
    const secondThread = currentThreadId(result);
    expect(result.current.runtime.threads.getItemById(secondThread).getState().custom)
      .toMatchObject({ project: "/work/b" });
  });

  it("keeps all project threads when the workspace selection changes", async () => {
    const { result } = setup(workspaceConfig);
    await fireR("sessions", {
      sessions: [
        { id: "a-1", title: "A", project: "/work/a", projectLabel: "A" },
        { id: "b-1", title: "B", project: "/work/b", projectLabel: "B" },
      ],
    });
    await fireR("working-dir", { dir: "/work/b", recent: [] });

    const state = result.current.runtime.threads.getState();
    expect(state.threadIds).toEqual(expect.arrayContaining(["a-1", "b-1"]));
  });

  it("keeps a deferred submission bound to its click-time project", async () => {
    const { result } = setup({
      ...workspaceConfig,
      addons: {
        copilotService: { version: 1, state: { status: "checking", autoStart: true } },
      },
    });
    await fireR("copilot-service-status", { status: "checking", autoStart: true });

    await act(async () => {
      await result.current.runtime.thread.composer.setText("queued in A");
      await result.current.runtime.thread.composer.send();
    });
    expect(inputs.filter((event) => event.id === "test")).toHaveLength(0);

    await fireR("working-dir", { dir: "/work/b", recent: [] });
    await fireR("copilot-service-status", { status: "ready", autoStart: true });

    expect(inputs.find((event) => event.id === "test")?.value)
      .toMatchObject({ text: "queued in A", project: "/work/a" });
  });

  it("projects active run and Task counts into thread custom metadata", async () => {
    const { result } = setup(workspaceConfig);
    const threadId = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("count work");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = inputs.find((event) => event.id === "test")!.value;
    await fireR("run-state", { threadId, runId: outbound.runId, phase: "running" });
    await fireR("task", {
      threadId, runId: outbound.runId, taskId: "task-1", kind: "task",
      description: "Work", status: "running",
    });

    expect(result.current.runtime.threads.getItemById(threadId).getState().custom)
      .toMatchObject({ project: "/work/a", runPhase: "running", activeTaskCount: 1 });
  });
});


describe("useShinyRuntime — Workspace routing regressions", () => {
  const config = {
    workspace_mode: true,
    persistence: "server",
    working_dir: "/work/a",
    run_state_protocol: 1,
    action_items: [{ id: "context", command: "context", label: "Context" }],
  };

  it("dispatches ready-gated submissions for different threads concurrently", async () => {
    const { result } = setup({
      ...config,
      addons: { copilotService: { version: 1, state: { status: "checking", autoStart: true } } },
    });
    await fireR("copilot-service-status", { status: "checking", autoStart: true });
    const threadA = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("queued A");
      await result.current.runtime.thread.composer.send();
      result.current.switchToNewThread();
    });
    const threadB = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("queued B");
      await result.current.runtime.thread.composer.send();
    });

    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    const outbound = inputs.filter((item) => item.id === "test");
    expect(outbound.map((item) => item.value.text)).toEqual(["queued A", "queued B"]);
    expect(new Set(outbound.map((item) => item.value.threadId)))
      .toEqual(new Set([threadA, threadB]));
  });

  it("keeps the queued project command expansion captured before project switching", async () => {
    const { result } = setup({
      ...config,
      commands: [{ name: "skill", prompt: "PROMPT_A", description: "A" }],
    });
    const threadA = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("running A");
      await result.current.runtime.thread.composer.send();
      result.current.enqueueMessage("/skill");
    });
    const first = inputs.find((item) => item.id === "test")!.value;
    await fireR("working-dir", { dir: "/work/b", recent: [] });
    await fireR("commands", {
      commands: [{ name: "skill", prompt: "PROMPT_B", description: "B" }],
    });
    await fireR("done", { threadId: threadA, runId: first.runId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 60)); });

    expect(inputs.filter((item) => item.id === "test").map((item) => item.value.text))
      .toEqual(["running A", "PROMPT_A"]);
  });

  it("forwards the owning project for warmup, action, open-file, and reload", async () => {
    const { result } = setup(config);
    const threadA = currentThreadId(result);
    expect(inputs.find((item) => item.id === "test_warmup")?.value)
      .toMatchObject({ threadId: threadA, project: "/work/a" });

    await act(async () => result.current.invokeAction({ id: "context", label: "Context" }));
    expect(inputs.find((item) => item.id === "test_action")?.value)
      .toMatchObject({ threadId: threadA, project: "/work/a" });

    await act(async () => result.current.openFile("R/app.R", 4));
    expect(inputs.find((item) => item.id === "test_open_file")?.value)
      .toMatchObject({ threadId: threadA, project: "/work/a" });

    await act(async () => {
      await result.current.runtime.thread.composer.setText("reload me");
      await result.current.runtime.thread.composer.send();
    });
    const sent = inputs.filter((item) => item.id === "test").at(-1)!.value;
    await fireR("chunk", { text: "answer", threadId: threadA });
    await fireR("done", { threadId: threadA, runId: sent.runId });
    const assistant = messages(result).find((message) => message.role === "assistant")!;
    await act(async () => result.current.runtime.thread.getMessageById(assistant.id).reload());
    expect(inputs.filter((item) => item.id === "test" && item.value.type === "reload").at(-1)?.value)
      .toMatchObject({ threadId: threadA, project: "/work/a" });
  });
});


describe("useShinyRuntime — Workspace folder-scoped new chat", () => {
  it("atomically creates a thread in the requested project without loading history", async () => {
    const { result } = setup({
      workspace_mode: true,
      persistence: "server",
      working_dir: "/work/a",
    });
    await fireR("sessions", {
      sessions: [
        { id: "a-history", title: "A", project: "/work/a" },
        { id: "b-history", title: "B", project: "/work/b" },
      ],
      projectOrder: ["/work/a", "/work/b"],
    });
    inputs.length = 0;

    await act(async () => result.current.newThreadInProject("/work/b"));

    const threadId = currentThreadId(result);
    expect(result.current.runtime.threads.getItemById(threadId).getState().custom)
      .toMatchObject({ project: "/work/b" });
    expect(result.current.workingDir).toBe("/work/b");
    expect(result.current.workspaceProjectOrder).toEqual(["/work/a", "/work/b"]);
    expect(inputs.filter((event) => event.id === "test_set_working_dir"))
      .toHaveLength(1);
    expect(inputs.find((event) => event.id === "test_set_working_dir")?.value)
      .toMatchObject({ path: "/work/b" });
    expect(inputs.some((event) =>
      event.id === "test" && event.value?.type === "load_session"
    )).toBe(false);
  });
});


describe("useShinyRuntime — assistant text size preference", () => {
  it("accepts the Medium preset and sends canonical optimistic changes", () => {
    const { result } = setup({ assistant_text_size: "compact" });
    expect(result.current.assistantTextSize).toBe("compact");

    act(() => result.current.setAssistantTextSize("small"));
    expect(result.current.assistantTextSize).toBe("small");
    expect(inputs.find((item) => item.id === "test_assistant_text_size")?.value)
      .toMatchObject({ value: "small" });
  });

  it("normalizes the legacy Large preset to Default", () => {
    const { result } = setup({ assistant_text_size: "large" });
    expect(result.current.assistantTextSize).toBe("medium");
  });

  it("ignores an unsupported initial value", () => {
    const { result } = setup({ assistant_text_size: "tiny" });
    expect(result.current.assistantTextSize).toBeUndefined();
  });
});


describe("useShinyRuntime — transparent auto-continuation", () => {
  it("keeps three visible continuation stages ahead of queued follow-ups", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("inspect with a tool");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    const firstRunId = inputs.find((item) => item.id === "test")!.value.runId;
    act(() => result.current.enqueueMessage("queued follow-up"));

    await fireR("auto-continue", {
      threadId: tid,
      runId: firstRunId,
      notice: "Claude completed the tool call but did not produce a final response. Continuing automatically…",
      prompt: "Please continue from the completed tool results and provide the final response. Do not repeat completed tool calls.",
      kind: "tool-postlude",
    });

    const beforeDone = messages(result);
    const noticeIndex = beforeDone.findIndex((message) =>
      message.role === "assistant" && JSON.stringify(message.content).includes("Continuing automatically"));
    expect(noticeIndex).toBeGreaterThanOrEqual(0);
    expect(inputs.filter((item) => item.id === "test")).toHaveLength(1);

    await fireR("done", { threadId: tid, runId: firstRunId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 70)); });

    const outbound = inputs.filter((item) => item.id === "test");
    expect(outbound).toHaveLength(2);
    expect(outbound[1].value.text).toBe(
      "Please continue from the completed tool results and provide the final response. Do not repeat completed tool calls.",
    );
    expect(outbound[1].value.continuationKind).toBe("tool-postlude");
    const afterDone = messages(result);
    const continuationIndex = afterDone.findIndex((message) =>
      message.role === "user" && JSON.stringify(message.content).includes("Please continue from the completed tool results"));
    expect(continuationIndex).toBeGreaterThan(noticeIndex);
    expect(afterDone.some((message) => JSON.stringify(message.content).includes("queued follow-up"))).toBe(false);

    const secondRunId = outbound[1].value.runId;
    await fireR("auto-continue", {
      threadId: tid,
      runId: secondRunId,
      notice: "Claude finished thinking without a visible response. Continuing automatically…",
      prompt: "Please provide the final user-visible response now.",
      kind: "generic",
    });
    expect(inputs.filter((item) => item.id === "test")).toHaveLength(2);

    await fireR("done", { threadId: tid, runId: secondRunId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 70)); });

    const twiceContinued = inputs.filter((item) => item.id === "test");
    expect(twiceContinued).toHaveLength(3);
    expect(twiceContinued[2].value.text).toBe("Please provide the final user-visible response now.");
    expect(twiceContinued[2].value.continuationKind).toBe("generic");
    const afterSecondDone = messages(result);
    const genericContinuationIndex = afterSecondDone.findIndex((message) =>
      message.role === "user" && JSON.stringify(message.content).includes("final user-visible response"));
    expect(genericContinuationIndex).toBeGreaterThan(continuationIndex);
    expect(afterSecondDone.filter((message) =>
      message.role === "assistant" && JSON.stringify(message.content).includes("Continuing automatically"))).toHaveLength(2);
    expect(afterSecondDone.some((message) => JSON.stringify(message.content).includes("queued follow-up"))).toBe(false);

    const thirdRunId = twiceContinued[2].value.runId;
    await fireR("auto-continue", {
      threadId: tid,
      runId: thirdRunId,
      notice: "Claude still did not produce a user-visible response. Retrying once with a minimal continuation…",
      prompt: "继续",
      kind: "minimal",
    });
    await fireR("done", { threadId: tid, runId: thirdRunId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 70)); });

    const minimallyContinued = inputs.filter((item) => item.id === "test");
    expect(minimallyContinued).toHaveLength(4);
    expect(minimallyContinued[3].value).toMatchObject({
      text: "继续",
      continuationKind: "minimal",
    });
    expect(messages(result).some((message) =>
      message.role === "user" && JSON.stringify(message.content).includes("queued follow-up"))).toBe(false);

    await fireR("done", { threadId: tid, runId: minimallyContinued[3].value.runId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 70)); });
    const afterRecovery = inputs.filter((item) => item.id === "test");
    expect(afterRecovery.map((item) => item.value.text)).toEqual([
      "inspect with a tool",
      "Please continue from the completed tool results and provide the final response. Do not repeat completed tool calls.",
      "Please provide the final user-visible response now.",
      "继续",
      "queued follow-up",
    ]);
    expect(afterRecovery[4].value.continuationKind).toBeUndefined();
  });

  it("preserves continuation metadata and priority across service blocking", async () => {
    const { result } = setupCopilot("ready");
    for (const text of ["original", "ordinary follow-up"]) {
      await act(async () => {
        await result.current.runtime.thread.composer.setText(text);
        await result.current.runtime.thread.composer.send();
      });
    }
    const outbound = () => inputs.filter((item) => item.id === "test");
    const tid = currentThreadId(result);
    const originalRunId = outbound()[0].value.runId;
    expect(outbound().map((item) => item.value.text)).toEqual(["original"]);
    expect(result.current.pendingServiceSubmissions).toBe(1);

    await fireR("auto-continue", {
      threadId: tid,
      runId: originalRunId,
      notice: "Retrying once with a minimal continuation…",
      prompt: "继续",
      kind: "minimal",
    });
    await fireR("copilot-service-status", { status: "starting", autoStart: true });
    await fireR("done", { threadId: tid, runId: originalRunId });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 70)); });
    expect(outbound().map((item) => item.value.text)).toEqual(["original"]);

    await fireR("copilot-service-status", { status: "ready", autoStart: true });
    expect(outbound().map((item) => item.value.text)).toEqual(["original", "继续"]);
    expect(outbound()[1].value.continuationKind).toBe("minimal");

    await fireR("done", { threadId: tid, runId: outbound()[1].value.runId });
    expect(outbound().map((item) => item.value.text)).toEqual([
      "original", "继续", "ordinary follow-up",
    ]);
    expect(outbound()[2].value.continuationKind).toBeUndefined();
  });
});


describe("useShinyRuntime — proactive authoritative replacements", () => {
  const textMessage = (
    id: string,
    text: string,
    role: "user" | "assistant" = "user",
  ) => ({
    id,
    role,
    ...(role === "assistant"
      ? { status: { type: "complete", reason: "stop" } }
      : {}),
    content: [{ type: "text", text }],
  });

  const proactive = (
    threadId: string,
    revision: number,
    nextMessages: ReturnType<typeof textMessage>[],
    afterRunId?: string,
  ) => ({
    version: 1,
    operation: "replace",
    threadId,
    revision,
    ...(afterRunId === undefined ? {} : { afterRunId }),
    messages: nextMessages,
  });

  const ids = (result: ReturnType<typeof setup>["result"]) =>
    messages(result).map((message) => message.id);

  it("atomically replaces a known inactive thread without switching or sending a user turn", async () => {
    localStorage.setItem("shinyAssistantUI:test:threads", JSON.stringify([
      { id: "selected", status: "regular", title: "Selected" },
      { id: "inactive", status: "regular", title: "Inactive" },
    ]));
    localStorage.setItem("shinyAssistantUI:test:msgs:inactive", JSON.stringify([
      textMessage("old-a", "old A"),
      textMessage("old-b", "old B", "assistant"),
    ]));
    const { result } = setup({ persistence: "client" });
    await act(async () => {});
    inputs.length = 0;

    await fireR("proactive-messages", proactive("inactive", 1, [
      textMessage("replacement-a", "replacement A"),
      textMessage("replacement-b", "replacement B", "assistant"),
    ]));

    expect(currentThreadId(result)).toBe("selected");
    expect(inputs.filter((item) => item.id === "test")).toHaveLength(0);
    expect(JSON.parse(localStorage.getItem("shinyAssistantUI:test:msgs:inactive") ?? "[]")
      .map((message: { id: string }) => message.id))
      .toEqual(["replacement-a", "replacement-b"]);
  });

  it("holds a pre-sessions payload and applies it once the target becomes known", async () => {
    const { result } = setup({ persistence: "server" });
    const selected = currentThreadId(result);

    await fireR("proactive-messages", proactive("early-session", 1, [
      textMessage("early-report", "scheduled report", "assistant"),
    ]));
    expect(result.current.runtime.threads.getState().threadIds)
      .not.toContain("early-session");

    await fireR("sessions", {
      sessions: [{ id: "early-session", title: "Early", createdAt: "2026-08-19T00:00:00Z" }],
    });

    expect(currentThreadId(result)).toBe(selected);
    await act(async () => result.current.runtime.threads.switchToThread("early-session"));
    expect(ids(result)).toEqual(["early-report"]);
    expect(inputs.filter((item) =>
      item.id === "test" && item.value?.type === "load_session"))
      .toHaveLength(0);
  });

  it("updates an archived thread without selecting it", async () => {
    const { result } = setup({ persistence: "client" });
    const selected = currentThreadId(result);
    await fireR("sessions", {
      sessions: [{ id: "archived-session", title: "Archived", archived: true }],
    });

    await fireR("proactive-messages", proactive("archived-session", 1, [
      textMessage("archived-report", "archived report", "assistant"),
    ]));

    expect(currentThreadId(result)).toBe(selected);
    expect(result.current.runtime.threads.getState().archivedThreadIds)
      .toContain("archived-session");
    expect(JSON.parse(localStorage.getItem("shinyAssistantUI:test:msgs:archived-session") ?? "[]")
      .map((message: { id: string }) => message.id))
      .toEqual(["archived-report"]);
  });

  it("does not create a true unknown or revive a deleted target from proactive or late sessions", async () => {
    const { result } = setup({ persistence: "server" });
    await fireR("sessions", {
      sessions: [{ id: "deleted-session", title: "Delete me" }],
    });

    await fireR("proactive-messages", proactive("never-known", 1, [
      textMessage("ghost-report", "ghost", "assistant"),
    ]));
    expect(result.current.runtime.threads.getState().threadIds).not.toContain("never-known");
    expect(result.current.runtime.threads.getState().archivedThreadIds).not.toContain("never-known");

    await act(async () => result.current.runtime.threads.getItemById("deleted-session").delete());
    await fireR("proactive-messages", proactive("deleted-session", 1, [
      textMessage("late-deleted-report", "must stay deleted", "assistant"),
    ]));
    await fireR("sessions", {
      sessions: [{ id: "deleted-session", title: "Late stale session" }],
    });

    expect(result.current.runtime.threads.getState().threadIds).not.toContain("deleted-session");
    expect(result.current.runtime.threads.getState().archivedThreadIds).not.toContain("deleted-session");
  });

  it("accepts only a strictly newer revision and ignores stale or replayed replacements", async () => {
    localStorage.setItem("shinyAssistantUI:test:threads", JSON.stringify([
      { id: "revision-thread", status: "regular", title: "Revision" },
    ]));
    const { result } = setup({ persistence: "client" });
    await act(async () => {});

    await fireR("proactive-messages", proactive("revision-thread", 2, [
      textMessage("revision-2", "newest", "assistant"),
    ]));
    await fireR("proactive-messages", proactive("revision-thread", 1, [
      textMessage("revision-1", "stale", "assistant"),
    ]));
    await fireR("proactive-messages", proactive("revision-thread", 2, [
      textMessage("revision-2-replay", "replay", "assistant"),
    ]));

    expect(ids(result)).toEqual(["revision-2"]);
  });

  it("never terminal-flushes a snapshot causally older than the active foreground run", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = currentThreadId(result);
    await fireR("proactive-messages", proactive(threadId, 1, [
      textMessage("baseline-report", "baseline scheduled result", "assistant"),
    ]));
    expect(ids(result)).toEqual(["baseline-report"]);

    await act(async () => {
      await result.current.runtime.thread.composer.setText("foreground question");
      await result.current.runtime.thread.composer.send();
    });
    const runId = inputs.find((item) =>
      item.id === "test" && item.value?.text === "foreground question")!.value.runId;

    await fireR("proactive-messages", proactive(threadId, 2, [
      textMessage("stale-snapshot", "older scheduled result", "assistant"),
    ], "previous-run"));
    await fireR("chunk", { threadId, runId, text: "foreground answer" });
    await fireR("done", { threadId, runId });

    const rendered = JSON.stringify(messages(result));
    expect(rendered).toContain("baseline scheduled result");
    expect(rendered).toContain("foreground question");
    expect(rendered).toContain("foreground answer");
    expect(rendered).not.toContain("older scheduled result");
  });

  it("flushes the newest current-run snapshot after done and preserves the completed turn", async () => {
    const { result } = setup({ persistence: "server" });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("fresh foreground question");
      await result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(result);
    const runId = inputs.find((item) =>
      item.id === "test" && item.value?.text === "fresh foreground question")!.value.runId;
    const reconciled = proactive(threadId, 3, [
      textMessage("server-user", "fresh foreground question"),
      textMessage("server-assistant", "fresh foreground answer", "assistant"),
      textMessage("scheduled-report", "new scheduled result", "assistant"),
    ], runId);

    await fireR("proactive-messages", reconciled);
    expect(ids(result)).not.toContain("scheduled-report");
    await fireR("chunk", { threadId, runId, text: "fresh foreground answer" });
    await fireR("done", { threadId, runId });

    expect(ids(result)).toEqual(["server-user", "server-assistant", "scheduled-report"]);
    await fireR("proactive-messages", proactive(threadId, 3, [
      textMessage("same-revision-replay", "must not replay", "assistant"),
    ], runId));
    expect(ids(result)).toEqual(["server-user", "server-assistant", "scheduled-report"]);
  });

  it("invalidates a pending initial-history replacement and permits a later explicit refresh", async () => {
    const { result } = setup({ persistence: "server" });
    const selected = currentThreadId(result);
    const threadId = "history-proactive-initial";
    await fireR("sessions", {
      sessions: [{ id: threadId, title: "Initial race" }],
    });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const pendingRequests = inputs.filter((item) =>
      item.id === "test" && item.value?.type === "load_session");
    const pending = pendingRequests[pendingRequests.length - 1]!.value;

    await fireR("proactive-messages", proactive(threadId, 1, [
      textMessage("proactive-initial", "authoritative proactive", "assistant"),
    ]));
    expect(result.current.readingHistory).toBe(false);
    expect(result.current.historyHasMore).toBe(false);
    expect(result.current.historyCursor).toBeNull();

    await fireR("load-thread", {
      threadId,
      requestId: pending.requestId,
      messages: [textMessage("late-initial", "late history")],
      cursor: 10,
      hasMore: true,
    });
    expect(ids(result)).toEqual(["proactive-initial"]);

    await act(async () => result.current.runtime.threads.switchToThread(selected));
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const refreshes = inputs.filter((item) =>
      item.id === "test" && item.value?.type === "load_session");
    expect(refreshes[refreshes.length - 1]?.value.requestId).not.toBe(pending.requestId);
  });

  it("invalidates a pending older-page response and resets its pagination state", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = "history-proactive-page";
    await fireR("sessions", {
      sessions: [{ id: threadId, title: "Page race" }],
    });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const initialRequests = inputs.filter((item) =>
      item.id === "test" && item.value?.type === "load_session");
    const initialRequest = initialRequests[initialRequests.length - 1]!.value;
    await fireR("load-thread", {
      threadId,
      requestId: initialRequest.requestId,
      messages: [textMessage("recent-history", "recent")],
      cursor: 50,
      hasMore: true,
    });
    await act(async () => result.current.loadOlderHistory());
    const pageRequests = inputs.filter((item) =>
      item.id === "test" && item.value?.type === "load_session_page");
    const pageRequest = pageRequests[pageRequests.length - 1]!.value;
    expect(result.current.loadingOlder).toBe(true);

    await fireR("proactive-messages", proactive(threadId, 1, [
      textMessage("proactive-page", "new full snapshot", "assistant"),
    ]));
    expect(result.current.loadingOlder).toBe(false);
    expect(result.current.historyHasMore).toBe(false);
    expect(result.current.historyCursor).toBeNull();

    await fireR("load-thread", {
      threadId,
      requestId: pageRequest.requestId,
      prepend: true,
      messages: [textMessage("late-older-page", "obsolete older")],
      cursor: null,
      hasMore: false,
    });
    expect(ids(result)).toEqual(["proactive-page"]);
  });

  it.each([
    ["client", true],
    ["server", false],
    ["none", false],
  ] as const)("%s persistence writes proactive replacements only when client-owned", async (
    persistence,
    shouldWrite,
  ) => {
    const setItem = vi.spyOn(Storage.prototype, "setItem");
    const { result } = setup({ persistence });
    const threadId = `persist-${persistence}`;
    await fireR("sessions", {
      sessions: [{ id: threadId, title: "Persistence target" }],
    });
    setItem.mockClear();

    await fireR("proactive-messages", proactive(threadId, 1, [
      textMessage("persisted-report", "persist me", "assistant"),
    ]));

    const writes = setItem.mock.calls.filter(([key]) =>
      key === `shinyAssistantUI:test:msgs:${threadId}`);
    expect(writes.length > 0).toBe(shouldWrite);
    expect(currentThreadId(result)).not.toBe(threadId);
  });
});


  it("does not revive wrapped requesting status after the run has completed", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("wrapped status");
      await result.current.runtime.thread.composer.send();
    });
    const outboundMessages = inputs.filter((item) => item.id === "test");
    const outbound = outboundMessages[outboundMessages.length - 1]!.value;
    const threadId = outbound.threadId as string;
    const runId = outbound.runId as string;

    await fireR("status", { threadId, status: "status", text: "requesting" });
    expect(result.current.statusText).toBe("requesting");

    await fireR("done", { threadId, runId });
    expect(result.current.statusText).toBeNull();

    await fireR("status", { threadId, status: "status", text: "requesting" });
    expect(result.current.statusText).toBeNull();

    await fireR("status", { threadId, status: "status", text: "Background task ready" });
    expect(result.current.statusText).toBe("Background task ready");
  });


describe("useShinyRuntime — Claude edit marker preference", () => {
  it("initializes from config and sends canonical optimistic changes", () => {
    const { result } = setup({ show_claude_edits_in_rstudio: true });
    expect(result.current.showClaudeEditsInRStudio).toBe(true);

    act(() => result.current.setShowClaudeEditsInRStudio(false));
    expect(result.current.showClaudeEditsInRStudio).toBe(false);
    expect(inputs.find(
      (item) => item.id === "test_show_claude_edits_in_rstudio",
    )?.value).toMatchObject({ value: false });
  });

  it("is absent when the host does not advertise RStudio capability", () => {
    const { result } = setup();
    expect(result.current.showClaudeEditsInRStudio).toBeUndefined();
  });
});


describe("useShinyRuntime — bounded browser repository", () => {
  it("evicts missing history ids from assistant-ui's internal repository", async () => {
    const { BROWSER_MESSAGE_WINDOW } = await import("./message-repository");
    const { result } = setup({ persistence: "server" });
    const threadId = "bounded-history-thread";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Bounded" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const request = [...inputs].reverse().find((item) =>
      item.id === "test" && item.value.type === "load_session" &&
      item.value.threadId === threadId,
    );
    const incoming = Array.from({ length: BROWSER_MESSAGE_WINDOW + 60 }, (_, index) => ({
      id: `history-${index}`,
      role: index % 2 === 0 ? "user" as const : "assistant" as const,
      content: [{ type: "text" as const, text: `message ${index}` }],
      ...(index % 2 === 1
        ? { status: { type: "complete" as const, reason: "stop" as const } }
        : {}),
    }));
    await fireR("load-thread", {
      threadId,
      requestId: request?.value.requestId,
      messages: incoming,
      cursor: "older-page",
      hasMore: true,
    });

    const visible = messages(result);
    expect(visible.length).toBeLessThanOrEqual(BROWSER_MESSAGE_WINDOW);
    expect(visible[visible.length - 1]?.id).toBe(`history-${incoming.length - 1}`);
    expect(visible.some((message) => message.id === "history-0")).toBe(false);
    expect(() => result.current.runtime.thread.getMessageById("history-0")).toThrow();
    expect(result.current.historyHasMore).toBe(false);
  });

  it("rewrites oversized client persistence with only the bounded window", async () => {
    const { BROWSER_MESSAGE_WINDOW } = await import("./message-repository");
    const threadId = "persisted-bounded-thread";
    localStorage.setItem("shinyAssistantUI:test:threads", JSON.stringify([
      { id: threadId, status: "regular", title: "Persisted" },
    ]));
    const stored = Array.from({ length: BROWSER_MESSAGE_WINDOW + 40 }, (_, index) => ({
      id: `stored-${index}`,
      role: index % 2 === 0 ? "user" : "assistant",
      content: [{ type: "text", text: `stored ${index}` }],
    }));
    localStorage.setItem(
      `shinyAssistantUI:test:msgs:${threadId}`,
      JSON.stringify(stored),
    );

    const { result } = setup();
    expect(messages(result).length).toBeLessThanOrEqual(BROWSER_MESSAGE_WINDOW);
    await act(async () => {
      result.current.runtime.thread.composer.setText("new bounded turn");
      await result.current.runtime.thread.composer.send();
    });

    const rewritten = JSON.parse(
      localStorage.getItem(`shinyAssistantUI:test:msgs:${threadId}`) ?? "[]",
    );
    expect(rewritten.length).toBeLessThanOrEqual(BROWSER_MESSAGE_WINDOW);
    expect(rewritten.some((message: { id?: string }) => message.id === "stored-0"))
      .toBe(false);
  });
});


describe("useShinyRuntime — diagnostics committed lifecycle", () => {
  const diagnostics = (overrides: Record<string, unknown> = {}) => ({
    version: 2,
    enabled: true,
    schema: 1,
    batchMax: 100,
    queueMax: 100,
    batchMaxBytes: 65536,
    eventMaxBytes: 8192,
    ...overrides,
  });
  const wrapper = ({ children }: { children: React.ReactNode }) => (
    <React.StrictMode>{children}</React.StrictMode>
  );
  const telemetry = () => inputs.filter((item) => item.id === "test_telemetry");

  it("records whether each history snapshot was shown, without ids or content", async () => {
    const { result } = setup({ diagnostics: diagnostics(), run_state_protocol: 1, persistence: "server" });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("start");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = inputs.find((item) => item.id === "test")!.value;
    const threadId = outbound.threadId as string;
    const runId = outbound.runId as string;
    const snap = (revision: number, afterRunId: string) => fireR("proactive-messages", {
      version: 1, operation: "replace", threadId, revision, afterRunId,
      messages: [{ id: `row-${revision}`, role: "assistant", content: [{ type: "text", text: "secret body" }] }],
    });
    await snap(1, runId);                       // the run is still active: queued
    await fireR("done", { threadId, runId, suggestions: [] });
    await snap(3, runId);
    await snap(2, runId);                       // older than the applied one
    await snap(4, "another-run");
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 600)); });
    const rows = telemetry().flatMap((item) => (item.value?.rows ?? []) as Array<{ event: string; metrics: Record<string, unknown> }>)
      .filter((row) => row.event === "history_snapshot");
    const outcomes = rows.map((row) => row.metrics.outcome);
    expect(outcomes).toEqual(expect.arrayContaining(["queued", "applied", "stale_revision", "after_run_mismatch"]));
    expect(rows.every((row) => row.metrics.origin === "proactive" && row.metrics.messageCount === 1)).toBe(true);
    expect(new Set(rows.map((row) => row.metrics.threadKey)).size).toBe(1);
    expect(JSON.stringify(rows)).not.toContain(threadId);
    expect(JSON.stringify(rows)).not.toContain("secret body");
  });

  it("hashes thread ids like R's .claude_short_key()", () => {
    expect(shortKey("thread-\u00e91")).toBe(1896620120);
  });

  it("keeps one live collector and a working Orb through StrictMode and config replacement", () => {
    vi.useFakeTimers();
    type Entries = { getEntries(): Array<{ duration: number; startTime: number }> };
    const observers: Observer[] = [];
    class Observer {
      active = false;
      constructor(readonly callback: (entries: Entries) => void) { observers.push(this); }
      observe() { this.active = true; }
      disconnect() { this.active = false; }
    }
    vi.stubGlobal("PerformanceObserver", Observer);
    const config = {
      diagnostics: diagnostics({ eventMaxBytes: 16384 }),
      addons: { diagnosticsSettings: {
        version: 2, kind: "settings_bind", ownerSeed: 61, ownerId: 61, fields: {
          autoStartCopilotApi: { value: true, revision: 0 },
          defaultPermissionMode: { value: "default", revision: 0 },
          modeVisibility: { value: { showBypass: true, showYolo: true }, revision: 0 },
          composerDensity: { value: "comfortable", revision: 0 },
          assistantTextSize: { value: "medium", revision: 0 },
          runREnabled: { value: true, revision: 0 },
          showClaudeEditsInRStudio: { value: true, revision: 0 },
          diagnosticsEnabled: { value: true, revision: 0 },
          showPerformanceOrb: { value: true, revision: 0 },
        },
      } },
    };
    const hook = renderHook(({ value }) => useShinyRuntime("test", value), {
      initialProps: { value: config }, reactStrictMode: true,
    });
    try {
      expect(observers.filter((observer) => observer.active)).toHaveLength(1);
      const controller = hook.result.current.performanceOrbController!;
      act(() => controller.setExpanded(true));
      expect(controller.snapshot().expanded).toBe(true);
      expect(controller.snapshot().longTaskState).toBe("supported");
      act(() => observers.find((observer) => observer.active)?.callback({
        getEntries: () => [{ startTime: 1, duration: 80 }],
      }));
      expect(controller.snapshot().longTaskCount).toBe(1);
      act(() => controller.setExpanded(false));
      act(() => vi.runOnlyPendingTimers());
      const longtasks = telemetry().flatMap((batch) => batch.value.rows as Array<{ event: string; metrics: { count: number } }>)
        .filter((row) => row.event === "longtask_summary");
      expect(longtasks.map((row) => row.metrics.count)).toEqual([1]);

      hook.rerender({ value: { ...config, diagnostics: diagnostics({ eventMaxBytes: 16384, batchMax: 50 }) } });
      expect(observers.filter((observer) => observer.active)).toHaveLength(1);
      const replacement = hook.result.current.performanceOrbController!;
      expect(replacement).not.toBe(controller);
      act(() => replacement.setExpanded(true));
      act(() => observers.find((observer) => observer.active)?.callback({
        getEntries: () => [{ startTime: 2, duration: 90 }],
      }));
      expect(replacement.snapshot().longTaskCount).toBe(1);
      act(() => controller.setExpanded(true));
      expect(controller.snapshot().expanded).toBe(false);
    } finally {
      hook.unmount();
      vi.runOnlyPendingTimers();
      vi.unstubAllGlobals();
    }
    expect(observers.every((observer) => !observer.active)).toBe(true);
  });

  it("does not create timers/listeners or send when config is absent/malformed", () => {
    vi.useFakeTimers();
    const absent = renderHook(() => useShinyRuntime("test", {}), { wrapper });
    absent.unmount();
    const malformed = renderHook(
      () => useShinyRuntime("test", { diagnostics: { ...diagnostics(), prompt: "secret" } }),
      { wrapper },
    );
    malformed.unmount();
    expect(telemetry()).toHaveLength(0);
    vi.useRealTimers();
  });

  it("uses committed StrictMode effects and recreates only for relevant primitive changes", () => {
    vi.useFakeTimers();
    const initial = { diagnostics: diagnostics(), unrelated: { identity: 1 } };
    const hook = renderHook(
      ({ value }) => useShinyRuntime("test", value),
      { initialProps: { value: initial }, wrapper, reactStrictMode: true },
    );
    // Development StrictMode performs setup -> cleanup -> setup. Neither the
    // cleanup nor the active mount may serialize/send on the React callback stack.
    expect(telemetry()).toHaveLength(0);
    act(() => { vi.runOnlyPendingTimers(); });
    expect(telemetry()).toHaveLength(2);

    hook.rerender({ value: { diagnostics: { ...diagnostics() }, unrelated: { identity: 2 } } });
    act(() => { vi.runOnlyPendingTimers(); });
    expect(telemetry()).toHaveLength(2);

    hook.rerender({ value: { diagnostics: diagnostics({ batchMax: 50 }), unrelated: { identity: 3 } } });
    expect(telemetry()).toHaveLength(2);
    act(() => { vi.runOnlyPendingTimers(); });
    expect(telemetry()).toHaveLength(4);

    hook.unmount();
    expect(telemetry()).toHaveLength(4);
    act(() => { vi.runOnlyPendingTimers(); });
    expect(telemetry()).toHaveLength(5);
    const rows = telemetry().flatMap((item) => item.value.rows as Array<{ event: string }>);
    expect(rows.filter((row) => row.event === "frontend_mount")).toHaveLength(3);
    expect(rows.filter((row) => row.event === "frontend_unmount")).toHaveLength(3);
    for (const item of telemetry()) {
      const json = JSON.stringify(item.value);
      expect(json).not.toMatch(/threadId|runId|prompt|response|toolCallId|path|stack/);
    }
    vi.useRealTimers();
  });
});


describe("useShinyRuntime — A2UI protocol integration", () => {
  const createSurface = (surfaceId: string, text: string) => [
    { version: "v0.9", createSurface: { surfaceId } },
    { version: "v0.9", updateComponents: {
      surfaceId,
      components: [{ id: "root", component: "Text", text }],
    } },
  ];
  const envelope = (threadId: string, runId: string, sequence: number, operations: unknown[]) => ({
    transportVersion: 1, threadId, runId,
    eventId: `a2ui-event-${sequence}`, sequence, operations,
  });
  const a2uiParts = (result: ReturnType<typeof setup>["result"]) =>
    messages(result).flatMap((message) => (message.content as any[]).filter(
      (part) => classifyCanonicalPart(part) === "valid",
    ));

  it("anchors create to the active assistant message and replaces updates without duplicates", async () => {
    const { result } = setup({ persistence: "server", a2ui: true });
    await act(async () => {
      result.current.runtime.thread.composer.setText("show surface");
      await result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(result);
    const runId = inputs.find((item) => item.id === "test" && item.value.text === "show surface")!.value.runId;
    await fireR("a2ui", envelope(threadId, runId, 1, createSurface("surface-1", "first")));
    expect(a2uiParts(result)).toHaveLength(1);
    expect(a2uiParts(result)[0]).toMatchObject({
      type: "tool-call", toolName: "present", toolCallId: "a2ui:surface-1",
      artifact: {
        a2ui: expect.any(Array),
        shinyA2ui: { surfaceId: "surface-1", epoch: 1, revision: 1, anchor: { runId } },
      },
    });

    await fireR("a2ui", envelope(threadId, runId, 2, [{
      version: "v0.9", updateComponents: {
        surfaceId: "surface-1",
        components: [{ id: "root", component: "Text", text: "second" }],
      },
    }]));
    expect(a2uiParts(result)).toHaveLength(1);
    expect(a2uiParts(result)[0]).toMatchObject({
      args: { $type: "Markdown", value: "second" },
      artifact: { shinyA2ui: { revision: 2, lastSequence: 2 } },
    });
    expect(result.current.dispatchA2uiAction(threadId, a2uiParts(result)[0], {
      type: "a2ui:action", name: "confirm", surfaceId: "surface-1",
      sourceComponentId: "root", context: { source: "test" }, $input: { accepted: true },
    })).toBe(true);
    expect(inputs.find((item) => item.id === "test_a2ui_action")?.value).toMatchObject({
      transportVersion: 1, threadId, surfaceId: "surface-1", sourceComponentId: "root",
      name: "confirm", epoch: 1, revision: 2, input: { accepted: true },
    });
    const currentPart = a2uiParts(result)[0];
    const currentMarker = getCanonicalA2uiMarker(currentPart)!;
    const stale = {
      ...currentPart,
      artifact: {
        ...currentPart.artifact,
        shinyA2ui: { ...currentMarker, revision: 1 },
      },
    };
    expect(result.current.dispatchA2uiAction(threadId, stale, {
      type: "a2ui:action", name: "confirm", surfaceId: "surface-1", sourceComponentId: "root",
    })).toBe(false);

    await fireR("a2ui", envelope(threadId, runId, 3, [{
      version: "v0.9", deleteSurface: { surfaceId: "surface-1" },
    }]));
    expect(a2uiParts(result)).toHaveLength(0);
  });

  it("requests the complete rejected range on a sequence gap without applying it", async () => {
    const { result } = setup({ persistence: "server", a2ui: true });
    await act(async () => {
      result.current.runtime.thread.composer.setText("gap surface");
      await result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(result);
    const runId = inputs.find((item) => item.id === "test" && item.value.text === "gap surface")!.value.runId;
    await fireR("a2ui", envelope(threadId, runId, 2, createSurface("surface-gap", "late")));
    expect(a2uiParts(result)).toHaveLength(0);
    expect(inputs.find((item) => item.id === "test_a2ui_recovery")?.value).toMatchObject({
      transportVersion: 1, threadId, expectedSequence: 1,
      receivedSequence: 2, eventId: "a2ui-event-2",
    });
  });
});


describe("useShinyRuntime — A2UI history authority", () => {
  const canonicalFixture = () => {
    const controller = new A2uiProtocolController();
    controller.activateRun("history-a2ui", "history-run", "history-message");
    const accepted = controller.acceptEnvelope({
      transportVersion: 1, threadId: "history-a2ui", runId: "history-run",
      eventId: "history-event-1", sequence: 1,
      operations: [
        { version: "v0.9", createSurface: { surfaceId: "history-surface" } },
        { version: "v0.9", updateComponents: { surfaceId: "history-surface", components: [
          { id: "root", component: "Text", text: "authoritative history" },
        ] } },
      ],
    });
    expect(accepted.status).toBe("accepted");
    return {
      part: controller.canonicalParts("history-a2ui")[0]!,
      checkpoint: controller.exportCheckpoint("history-a2ui")!,
    };
  };

  it("hydrates server history from snapshot+checkpoint and enables current actions", async () => {
    const fixture = canonicalFixture();
    const { result } = setup({ persistence: "server", a2ui: true });
    await fireR("sessions", { sessions: [{ id: "history-a2ui", title: "A2UI history" }] });
    await act(async () => result.current.runtime.threads.switchToThread("history-a2ui"));
    const request = inputs.filter((item) => item.value?.type === "load_session").at(-1)!.value;
    await fireR("load-thread", {
      threadId: "history-a2ui", requestId: request.requestId,
      messages: [{ id: "history-message", role: "assistant", content: [
        { ...fixture.part, spec: { $type: "Image", src: "javascript:alert(1)" } },
      ] }],
      a2uiCheckpoint: fixture.checkpoint,
    });
    const restored = messages(result)[0].content[0] as any;
    expect(restored).toMatchObject({
      type: "tool-call", toolName: "present", toolCallId: "a2ui:history-surface",
      args: { $type: "Markdown", value: "authoritative history" },
    });
    expect(result.current.dispatchA2uiAction("history-a2ui", restored, {
      type: "a2ui:action", name: "open", surfaceId: "history-surface", sourceComponentId: "root",
    })).toBe(true);
  });

  it("keeps server history without a checkpoint unconfirmed and read-only", async () => {
    const fixture = canonicalFixture();
    const { result } = setup({ persistence: "server", a2ui: true });
    await fireR("sessions", { sessions: [{ id: "history-a2ui", title: "A2UI history" }] });
    await act(async () => result.current.runtime.threads.switchToThread("history-a2ui"));
    const request = inputs.filter((item) => item.value?.type === "load_session").at(-1)!.value;
    await fireR("load-thread", {
      threadId: "history-a2ui", requestId: request.requestId,
      messages: [{ id: "history-message", role: "assistant", content: [
        toPresentA2uiPart(fixture.part),
      ] }],
      a2uiCheckpoint: null,
    });
    const restored = messages(result)[0].content[0] as any;
    expect(result.current.dispatchA2uiAction("history-a2ui", restored, {
      type: "a2ui:action", name: "open", surfaceId: "history-surface", sourceComponentId: "root",
    })).toBe(false);
  });

  it("rebuilds older-page present args from the authoritative snapshot", async () => {
    const fixture = canonicalFixture();
    const { result } = setup({ persistence: "server", a2ui: true });
    await fireR("sessions", { sessions: [{ id: "history-a2ui", title: "A2UI history" }] });
    await act(async () => result.current.runtime.threads.switchToThread("history-a2ui"));
    await fireR("load-thread", {
      threadId: "history-a2ui",
      messages: [{ id: "newer-message", role: "user", content: [{ type: "text", text: "newer" }] }],
      cursor: 1, hasMore: true, prepend: false,
    });
    await act(async () => result.current.loadOlderHistory());
    const poisoned = {
      ...toPresentA2uiPart(fixture.part),
      args: { $type: "Markdown", value: "POISONED OLDER PAGE ARGS" },
    };
    await fireR("load-thread", {
      threadId: "history-a2ui",
      messages: [{ id: "history-message", role: "assistant", content: [poisoned] }],
      cursor: null, hasMore: false, prepend: true,
    });
    const restored = messages(result)[0].content[0] as any;
    expect(restored).toMatchObject({
      type: "tool-call", toolName: "present",
      args: { $type: "Markdown", value: "authoritative history" },
    });
  });
});


describe("useShinyRuntime — A2UI client checkpoint persistence", () => {
  const createOps = [
    { version: "v0.9", createSurface: { surfaceId: "client-surface" } },
    { version: "v0.9", updateComponents: {
      surfaceId: "client-surface",
      components: [{ id: "root", component: "Text", text: "client snapshot" }],
    } },
  ];

  it("stores a separate checkpoint and restores local surfaces read-only", async () => {
    const first = setup({ persistence: "client", a2ui: true });
    await act(async () => {
      first.result.current.runtime.thread.composer.setText("client a2ui");
      await first.result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(first.result);
    const run = inputs.find((item) => item.id === "test" && item.value.text === "client a2ui")!.value.runId;
    await fireR("a2ui", {
      transportVersion: 1, threadId, runId: run, eventId: "client-event-1",
      sequence: 1, operations: createOps,
    });
    const checkpointKey = `shinyAssistantUI:test:a2ui-checkpoint:${threadId}`;
    expect(localStorage.getItem(checkpointKey)).toContain('"lastAcceptedSequence":1');
    first.unmount();

    const second = setup({ persistence: "client", a2ui: true });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
    const part = second.result.current.runtime.thread.getState().messages
      .flatMap((message) => message.content as any[])
      .find((item) => classifyCanonicalPart(item) === "valid");
    expect(part).toMatchObject({
      type: "tool-call", toolName: "present",
      args: { $type: "Markdown", value: "client snapshot" },
    });
    expect(second.result.current.dispatchA2uiAction(threadId, part, {
      type: "a2ui:action", name: "open", surfaceId: "client-surface", sourceComponentId: "root",
    })).toBe(false);
    expect(inputs.some((item) => item.id === "test_a2ui_restore")).toBe(true);
  });

  it("restores a tombstone-only checkpoint after the last surface is deleted", async () => {
    const first = setup({ persistence: "client", a2ui: true });
    await act(async () => {
      first.result.current.runtime.thread.composer.setText("client tombstone");
      await first.result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(first.result);
    const runId = inputs.find((item) => item.id === "test" && item.value.text === "client tombstone")!.value.runId;
    await fireR("a2ui", {
      transportVersion: 1, threadId, runId, eventId: "client-create",
      sequence: 1, operations: createOps,
    });
    await fireR("a2ui", {
      transportVersion: 1, threadId, runId, eventId: "client-delete",
      sequence: 2, operations: [
        { version: "v0.9", deleteSurface: { surfaceId: "client-surface" } },
      ],
    });
    expect(messages(first.result).flatMap((message) => message.content as any[])
      .some((part) => classifyCanonicalPart(part) === "valid")).toBe(false);
    first.unmount();
    inputs.length = 0;

    setup({ persistence: "client", a2ui: true });
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
    expect(inputs.find((item) => item.id === "test_a2ui_restore")?.value).toMatchObject({
      threadId,
      checkpoint: {
        lastAcceptedSequence: 2,
        lineage: [{
          surfaceId: "client-surface", epoch: 1, revision: 2, deletedAtSequence: 2,
        }],
      },
      surfaces: [],
    });
  });

  it("does not persist A2UI checkpoints in none mode", async () => {
    const { result } = setup({ persistence: "none", a2ui: true });
    await act(async () => {
      result.current.runtime.thread.composer.setText("none a2ui");
      await result.current.runtime.thread.composer.send();
    });
    const threadId = currentThreadId(result);
    const run = inputs.find((item) => item.id === "test" && item.value.text === "none a2ui")!.value.runId;
    await fireR("a2ui", {
      transportVersion: 1, threadId, runId: run, eventId: "none-event-1",
      sequence: 1, operations: createOps,
    });
    expect(Object.keys(localStorage).some((key) => key.includes("a2ui-checkpoint"))).toBe(false);
  });
});


describe("useShinyRuntime — OPT-012 large-session history follow-ups", () => {
  const text = (id: string, body: string, role: "user" | "assistant" = "user") => ({
    id,
    role,
    ...(role === "assistant" ? { status: { type: "complete", reason: "stop" } } : {}),
    content: [{ type: "text", text: body }],
  });
  const ids = (result: ReturnType<typeof setup>["result"]) =>
    messages(result).map((message) => message.id);
  const lastRequest = (type: string) => {
    const matching = inputs.filter(
      (input) => input.id === "test" && input.value?.type === type,
    );
    return matching[matching.length - 1]!.value;
  };

  async function openHistory(threadId: string, otherIds: string[] = []) {
    const hook = setup({ persistence: "server" });
    await fireR("sessions", {
      sessions: [threadId, ...otherIds].map((id) => ({ id, title: id })),
    });
    await act(async () => hook.result.current.runtime.threads.switchToThread(threadId));
    return hook;
  }

  it("keeps paging available after a bounded tail replacement and dedupes the older page", async () => {
    const threadId = "huge-tail";
    const { result } = await openHistory(threadId);
    await fireR("load-thread", {
      threadId, requestId: lastRequest("load_session").requestId,
      messages: [text("h-u10", "q10"), text("h-b10", "a10", "assistant")],
      cursor: "initial-cursor", hasMore: true,
    });
    expect(result.current.historyHasMore).toBe(true);

    await fireR("proactive-messages", {
      version: 1, operation: "replace", threadId, revision: 1,
      messages: [
        text("h-u10", "q10"), text("h-b10", "a10", "assistant"),
        text("h-u11", "q11"), text("h-b11", "a11", "assistant"),
      ],
      cursor: "tail-cursor", hasMore: true,
    });
    expect(ids(result)).toEqual(["h-u10", "h-b10", "h-u11", "h-b11"]);
    expect(result.current.historyHasMore).toBe(true);
    expect(result.current.historyCursor).toBe("tail-cursor");

    await act(async () => result.current.loadOlderHistory());
    const page = lastRequest("load_session_page");
    expect(page.cursor).toBe("tail-cursor");
    await fireR("load-thread", {
      threadId, requestId: page.requestId, prepend: true,
      messages: [text("h-u9", "q9"), text("h-b9", "a9", "assistant"), text("h-u10", "q10")],
      cursor: null, hasMore: false,
    });
    expect(ids(result)).toEqual(["h-u9", "h-b9", "h-u10", "h-b10", "h-u11", "h-b11"]);
    expect(result.current.historyHasMore).toBe(false);
  });

  it("does not offer a tail cursor when the replacement overflows the browser window", async () => {
    const threadId = "huge-overflow";
    const { result } = await openHistory(threadId);
    await fireR("load-thread", {
      threadId, requestId: lastRequest("load_session").requestId, messages: [],
    });
    const many = Array.from({ length: 300 }, (_, index) =>
      text(`m-${index}`, `m${index}`, index % 2 ? "assistant" : "user"));
    await fireR("proactive-messages", {
      version: 1, operation: "replace", threadId, revision: 1,
      messages: many, cursor: "tail-cursor", hasMore: true,
    });
    expect(result.current.historyHasMore).toBe(false);
    expect(result.current.historyCursor).toBeNull();
  });

  it("shows an indexing placeholder, outlives the 15 s timeout and accepts the late history", async () => {
    vi.useFakeTimers();
    const threadId = "huge-indexing";
    const { result } = await openHistory(threadId);
    const request = lastRequest("load_session");
    await fireR("status", {
      threadId, status: "history-indexing", text: "Indexing large conversation history…",
    });
    expect(result.current.readingHistory).toBe(true);
    expect(result.current.historyIndexing).toBe(true);
    expect(result.current.statusText).toBeNull();

    await act(async () => { vi.advanceTimersByTime(30_000); });
    expect(result.current.readingHistory).toBe(true);
    expect(result.current.historyIndexing).toBe(true);

    await fireR("load-thread", {
      threadId, requestId: request.requestId,
      messages: [text("h-u1", "late question"), text("h-b1", "late answer", "assistant")],
      cursor: "c1", hasMore: true,
    });
    expect(ids(result)).toEqual(["h-u1", "h-b1"]);
    expect(result.current.readingHistory).toBe(false);
    expect(result.current.historyIndexing).toBe(false);
    expect(result.current.historyHasMore).toBe(true);
  });

  // Plan 193: R was busy (large transcript, another reply streaming) and both the
  // indexing status and the page arrived after the 15 s initial wait. The thread
  // must not stay blank: the wait shows a retry and the late reply is accepted.
  it("accepts a page that arrives after the 15 s wait expired, and offers Retry meanwhile", async () => {
    vi.useFakeTimers();
    const threadId = "slow-history";
    const { result } = await openHistory(threadId);
    const request = lastRequest("load_session");
    await act(async () => { vi.advanceTimersByTime(16_000); });
    expect(result.current.readingHistory).toBe(false);
    expect(result.current.historyStalled).toBe(true);
    await fireR("load-thread", {
      threadId, requestId: request.requestId,
      messages: [text("h-u1", "slow question"), text("h-b1", "slow answer", "assistant")],
    });
    expect(ids(result)).toEqual(["h-u1", "h-b1"]);
    expect(result.current.historyStalled).toBe(false);
  });

  it("resumes waiting when the indexing status arrives after the 15 s wait", async () => {
    vi.useFakeTimers();
    const threadId = "slow-indexing";
    const { result } = await openHistory(threadId);
    const request = lastRequest("load_session");
    await act(async () => { vi.advanceTimersByTime(16_000); });
    expect(result.current.historyStalled).toBe(true);
    await fireR("status", { threadId, status: "history-indexing" });
    expect(result.current.readingHistory).toBe(true);
    expect(result.current.historyIndexing).toBe(true);
    expect(result.current.historyStalled).toBe(false);
    await act(async () => { vi.advanceTimersByTime(60_000); });
    await fireR("load-thread", { threadId, requestId: request.requestId, messages: [text("h-u2", "indexed")] });
    expect(ids(result)).toEqual(["h-u2"]);
  });

  it("a history-reading status extends the wait without the indexing placeholder", async () => {
    vi.useFakeTimers();
    const threadId = "slow-reading";
    const { result } = await openHistory(threadId);
    const request = lastRequest("load_session");
    await fireR("status", { threadId, status: "history-reading", text: "Reading a large conversation history…" });
    await act(async () => { vi.advanceTimersByTime(40_000); });
    expect(result.current.readingHistory).toBe(true);
    expect(result.current.historyIndexing).toBe(false);
    expect(result.current.historyStalled).toBe(false);
    expect(result.current.statusText).toBeNull();
    await fireR("load-thread", { threadId, requestId: request.requestId, messages: [text("h-r1", "read")] });
    expect(ids(result)).toEqual(["h-r1"]);
  });

  it("Retry after a stalled wait sends a new request and ignores the old one", async () => {
    vi.useFakeTimers();
    const threadId = "slow-retry";
    const { result } = await openHistory(threadId);
    const first = lastRequest("load_session");
    await act(async () => { vi.advanceTimersByTime(16_000); });
    await act(async () => result.current.retryHistory());
    const retry = lastRequest("load_session");
    expect(retry.requestId).not.toBe(first.requestId);
    expect(result.current.readingHistory).toBe(true);
    expect(result.current.historyStalled).toBe(false);
    await fireR("load-thread", { threadId, requestId: first.requestId, messages: [text("old", "old")] });
    expect(ids(result)).not.toContain("old");
    await fireR("load-thread", { threadId, requestId: retry.requestId, messages: [text("new", "new")] });
    expect(ids(result)).toEqual(["new"]);
  });

  it("keeps a late indexed history in its own thread after the user switched away", async () => {
    vi.useFakeTimers();
    const threadId = "huge-switch";
    const otherId = "small-other";
    const { result } = await openHistory(threadId, [otherId]);
    const request = lastRequest("load_session");
    await fireR("status", { threadId, status: "history-indexing" });

    await act(async () => result.current.runtime.threads.switchToThread(otherId));
    await fireR("load-thread", {
      threadId: otherId, requestId: lastRequest("load_session").requestId,
      messages: [text("other-1", "other history")],
    });
    expect(result.current.historyIndexing).toBe(false);
    await act(async () => { vi.advanceTimersByTime(20_000); });

    await fireR("load-thread", {
      threadId, requestId: request.requestId,
      messages: [text("h-u1", "indexed question")],
    });
    expect(ids(result)).toEqual(["other-1"]);

    const before = inputs.length;
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    expect(ids(result)).toContain("h-u1");
    // The explicit revisit may refresh, but the delivered page is already present.
    expect(inputs.length).toBeGreaterThanOrEqual(before);
  });

  it("ignores a superseded indexing reply after its long wait expired and a retry started", async () => {
    vi.useFakeTimers();
    const threadId = "huge-superseded";
    const otherId = "small-superseded";
    const { result } = await openHistory(threadId, [otherId]);
    const first = lastRequest("load_session");
    await fireR("status", { threadId, status: "history-indexing" });
    await act(async () => { vi.advanceTimersByTime(11 * 60_000); });
    expect(result.current.readingHistory).toBe(false);
    expect(result.current.historyIndexing).toBe(false);

    await act(async () => result.current.runtime.threads.switchToThread(otherId));
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const retry = lastRequest("load_session");
    expect(retry.requestId).not.toBe(first.requestId);
    await fireR("load-thread", {
      threadId, requestId: first.requestId, messages: [text("stale", "stale")],
    });
    expect(ids(result)).not.toContain("stale");
    expect(result.current.readingHistory).toBe(true);
  });

  it("ends the indexing state on an index timeout status and ignores indexing without a request", async () => {
    const threadId = "huge-timeout";
    const otherId = "small-timeout";
    const { result } = await openHistory(threadId, [otherId]);
    await fireR("status", { threadId, status: "history-indexing" });
    expect(result.current.historyIndexing).toBe(true);
    await fireR("status", {
      threadId, status: "history-index-timeout",
      text: "Indexing is taking longer than expected. Reopen the conversation to retry.",
    });
    expect(result.current.readingHistory).toBe(false);
    expect(result.current.historyIndexing).toBe(false);

    await fireR("status", { threadId: otherId, status: "history-indexing" });
    await act(async () => result.current.runtime.threads.switchToThread(otherId));
    expect(result.current.historyIndexing).toBe(false);
  });

  // 0.5.8.9036: Load older never stays on "Loading…".
  async function openPaged(threadId: string) {
    const hook = await openHistory(threadId);
    await fireR("load-thread", {
      threadId, requestId: lastRequest("load_session").requestId,
      messages: [text("h-u5", "q5"), text("h-b5", "a5", "assistant")],
      cursor: "c5", hasMore: true,
    });
    return hook;
  }

  it("an older page that outlives its wait shows stalled + Retry and still takes the late page", async () => {
    vi.useFakeTimers();
    const threadId = "older-stalled";
    const { result } = await openPaged(threadId);
    await act(async () => result.current.loadOlderHistory());
    const page = lastRequest("load_session_page");
    expect(result.current.loadingOlder).toBe(true);
    await act(async () => { vi.advanceTimersByTime(16_000); });
    expect(result.current.loadingOlder).toBe(false);
    expect(result.current.historyOlderStalled).toBe(true);
    // Scrolling to the top does not ask again by itself.
    const before = inputs.length;
    await act(async () => result.current.loadOlderHistory());
    expect(inputs.length).toBe(before);
    await fireR("load-thread", {
      threadId, requestId: page.requestId, prepend: true,
      messages: [text("h-u4", "q4")], cursor: "c4", hasMore: true,
    });
    expect(ids(result)).toEqual(["h-u4", "h-u5", "h-b5"]);
    expect(result.current.historyOlderStalled).toBe(false);
    expect(result.current.historyCursor).toBe("c4");
  });

  it("Retry after a stalled older page sends the same cursor with a new request id", async () => {
    vi.useFakeTimers();
    const threadId = "older-retry";
    const { result } = await openPaged(threadId);
    await act(async () => result.current.loadOlderHistory());
    const first = lastRequest("load_session_page");
    await act(async () => { vi.advanceTimersByTime(16_000); });
    await act(async () => result.current.retryOlderHistory());
    const retry = lastRequest("load_session_page");
    expect(retry.requestId).not.toBe(first.requestId);
    expect(retry.cursor).toBe("c5");
    expect(result.current.loadingOlder).toBe(true);
    await fireR("load-thread", {
      threadId, requestId: first.requestId, prepend: true, messages: [text("old", "old")],
    });
    expect(ids(result)).not.toContain("old");
    await fireR("load-thread", {
      threadId, requestId: retry.requestId, prepend: true,
      messages: [text("h-u4", "q4")], cursor: null, hasMore: false,
    });
    expect(ids(result)[0]).toBe("h-u4");
    expect(result.current.loadingOlder).toBe(false);
  });

  it("an error from R ends the older page, keeps the messages and the cursor for Retry", async () => {
    const threadId = "older-error";
    const { result } = await openPaged(threadId);
    await act(async () => result.current.loadOlderHistory());
    const page = lastRequest("load_session_page");
    await fireR("load-thread", {
      threadId, requestId: page.requestId, prepend: true, messages: [],
      cursor: "c5", hasMore: true, error: "index-failed",
    });
    expect(result.current.loadingOlder).toBe(false);
    expect(result.current.historyOlderError).toBe("index-failed");
    expect(ids(result)).toEqual(["h-u5", "h-b5"]);
    await act(async () => result.current.retryOlderHistory());
    expect(lastRequest("load_session_page").cursor).toBe("c5");
    expect(result.current.historyOlderError).toBeUndefined();
  });

  it("a stale older page offers Reload, which reloads the conversation", async () => {
    const threadId = "older-stale";
    const { result } = await openPaged(threadId);
    await act(async () => result.current.loadOlderHistory());
    await fireR("load-thread", {
      threadId, requestId: lastRequest("load_session_page").requestId, prepend: true,
      messages: [], cursor: null, hasMore: false, error: "stale",
    });
    expect(result.current.historyOlderError).toBe("stale");
    const loads = inputs.filter((input) => input.value?.type === "load_session").length;
    await act(async () => result.current.retryOlderHistory());
    expect(inputs.filter((input) => input.value?.type === "load_session").length).toBe(loads + 1);
  });
});

describe("Plan 207: a reply kept running in the background", () => {
  const openHistory = async (result: ReturnType<typeof setup>["result"], threadId: string) => {
    await fireR("sessions", { sessions: [{ id: threadId, title: "Kept" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const request = inputs.filter((item) => item.value?.type === "load_session").at(-1)!.value;
    await fireR("load-thread", {
      threadId, requestId: request.requestId,
      messages: [
        { id: "u1", role: "user", content: [{ type: "text", text: "Write a long report" }] },
        { id: "a1", role: "assistant", content: [{ type: "text", text: "Part one." }] },
      ],
    });
  };

  it("shows the thread running and streams the rest in without sending anything", async () => {
    const { result } = setup({ persistence: "server" });
    await openHistory(result, "kept-thread");
    const sentBefore = inputs.filter((item) => item.id === "test").length;
    await fireR("background-run", { threadId: "kept-thread", running: true });
    expect(result.current.runtime.thread.getState().isRunning).toBe(true);
    expect(inputs.filter((item) => item.id === "test").length).toBe(sentBefore);   // no message sent
    await fireR("chunk", { threadId: "kept-thread", text: "Part two" });
    await fireR("chunk", { threadId: "kept-thread", text: " continues." });
    const texts = () => result.current.runtime.thread.getState().messages
      .flatMap((m) => m.content).filter((p) => p.type === "text").map((p) => (p as { text: string }).text);
    expect(texts()).toEqual(["Write a long report", "Part one.", "Part two continues."]);
    await fireR("done", { threadId: "kept-thread", suggestions: [] });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
  });

  it("Stop on the reopened page cancels the background reply", async () => {
    const { result } = setup({ persistence: "server" });
    await openHistory(result, "kept-stop");
    await fireR("background-run", { threadId: "kept-stop", running: true });
    await act(async () => { await result.current.cancelRun(); });
    expect(inputs.filter((item) => item.id === "test_cancel").at(-1)?.value)
      .toMatchObject({ threadId: "kept-stop" });
  });

  it("ignores the notice when a run is already active or running is false", async () => {
    const { result } = setup({ persistence: "server" });
    await openHistory(result, "kept-idle");
    await fireR("background-run", { threadId: "kept-idle", running: false });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
    await fireR("background-run", { threadId: "kept-idle", running: true });
    await fireR("background-run", { threadId: "kept-idle", running: true });   // second notice: no second run
    await fireR("done", { threadId: "kept-idle", suggestions: [] });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);
  });
});

describe("0.5.9.9009: a turn the CLI starts by itself", () => {
  const history = [
    { id: "u1", role: "user", content: [{ type: "text", text: "Start an agent" }] },
    { id: "a1", role: "assistant", content: [{ type: "text", text: "Agent started." }] },
  ];
  const open = async (result: ReturnType<typeof setup>["result"], threadId: string) => {
    await fireR("sessions", { sessions: [{ id: threadId, title: "CLI turn" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const request = inputs.filter((item) => item.value?.type === "load_session").at(-1)!.value;
    await fireR("load-thread", { threadId, requestId: request.requestId, messages: history });
  };
  const running = (result: ReturnType<typeof setup>["result"]) =>
    result.current.runtime.thread.getState().isRunning;
  const sends = () => inputs.filter((item) => item.id === "test" && item.value?.text);
  const snapshot = (threadId: string, revision: number, still: boolean, extra = "Working on it") => ({
    version: 1, operation: "replace", threadId, revision, afterRunId: null,
    messages: [...history, {
      id: `a-${revision}`, role: "assistant", content: [{ type: "text", text: extra }],
      ...(still && { metadata: { custom: { stillRunning: true } } }),
    }],
  });

  it("runs from the start signal to the end signal and applies its snapshots meanwhile", async () => {
    const { result } = setup({ persistence: "server" });
    await open(result, "cli-1");
    await fireR("background-run", { threadId: "cli-1", running: true, source: "cli" });
    expect(running(result)).toBe(true);
    expect(sends()).toHaveLength(0);
    // Snapshots of the CLI turn are not held back by its own run.
    await fireR("proactive-messages", snapshot("cli-1", 1, true, "Agent finished; summarising"));
    expect(JSON.stringify(messages(result))).toContain("Agent finished; summarising");
    expect(running(result)).toBe(true);
    await fireR("background-run", { threadId: "cli-1", running: false, source: "cli" });
    expect(running(result)).toBe(false);
  });

  it("ends when a snapshot of the thread is no longer marked still running", async () => {
    const { result } = setup({ persistence: "server" });
    await open(result, "cli-2");
    await fireR("background-run", { threadId: "cli-2", running: true, source: "cli" });
    await fireR("proactive-messages", snapshot("cli-2", 1, false, "Final summary"));
    expect(JSON.stringify(messages(result))).toContain("Final summary");
    expect(running(result)).toBe(false);
  });

  it("queues a message sent during the turn and sends it after the turn ends", async () => {
    const { result } = setup({ persistence: "server" });
    await open(result, "cli-3");
    await fireR("background-run", { threadId: "cli-3", running: true, source: "cli" });
    await act(async () => {
      result.current.runtime.thread.composer.setText("Next question");
      await result.current.runtime.thread.composer.send();
    });
    expect(sends()).toHaveLength(0);
    expect(result.current.pendingServiceSubmissions).toBe(1);
    await fireR("proactive-messages", snapshot("cli-3", 1, true));
    expect(JSON.stringify(messages(result))).toContain("Next question");
    await fireR("background-run", { threadId: "cli-3", running: false, source: "cli" });
    expect(sends().map((item) => item.value.text)).toEqual(["Next question"]);
    expect(result.current.pendingServiceSubmissions).toBe(0);
    expect(running(result)).toBe(true);   // the user's own run now
  });

  it("the Queue button's message is sent after the turn ends", async () => {
    const { result } = setup({ persistence: "server" });
    await open(result, "cli-q");
    await fireR("background-run", { threadId: "cli-q", running: true, source: "cli" });
    await act(async () => result.current.enqueueMessage("Queued question"));
    await fireR("proactive-messages", snapshot("cli-q", 1, false, "Final"));
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 80)); });
    expect(sends().map((item) => item.value.text)).toEqual(["Queued question"]);
  });

  it("Cancel waiting drops the queued message", async () => {
    const { result } = setup({ persistence: "server" });
    await open(result, "cli-4");
    await fireR("background-run", { threadId: "cli-4", running: true, source: "cli" });
    await act(async () => {
      result.current.runtime.thread.composer.setText("Never mind");
      await result.current.runtime.thread.composer.send();
    });
    expect(result.current.pendingServiceSubmissions).toBe(1);
    await act(async () => result.current.cancelPendingSubmissions());
    expect(result.current.pendingServiceSubmissions).toBe(0);
    await fireR("background-run", { threadId: "cli-4", running: false, source: "cli" });
    expect(sends()).toHaveLength(0);
  });

  it("Stop asks R to stop the thread and ends at the end signal", async () => {
    const { result } = setup({ persistence: "server" });
    await open(result, "cli-5");
    await fireR("background-run", { threadId: "cli-5", running: true, source: "cli" });
    await act(async () => { await result.current.cancelRun(); });
    expect(inputs.filter((item) => item.id === "test_cancel").at(-1)?.value)
      .toMatchObject({ threadId: "cli-5" });
    await fireR("background-run", { threadId: "cli-5", running: false, source: "cli" });
    expect(running(result)).toBe(false);
  });

  it("an end signal never ends the user's own run", async () => {
    const { result } = setup({ persistence: "server" });
    await open(result, "cli-6");
    await act(async () => {
      result.current.runtime.thread.composer.setText("Own question");
      await result.current.runtime.thread.composer.send();
    });
    expect(running(result)).toBe(true);
    await fireR("background-run", { threadId: "cli-6", running: true, source: "cli" });
    await fireR("background-run", { threadId: "cli-6", running: false, source: "cli" });
    expect(running(result)).toBe(true);
  });
});

describe("Plan 208: a new chat and its catalog session stay one thread", () => {
  const loadRequests = () => inputs.filter((item) => item.value?.type === "load_session").length;
  const threadState = (result: ReturnType<typeof setup>["result"]) =>
    result.current.runtime.threads.getState();

  it("lists the session under the local id, keeps the current thread and loads nothing", async () => {
    const { result } = setup({ persistence: "server" });
    await fireR("sessions", { sessions: [{ id: "other-session", title: "Other" }] });
    await act(async () => result.current.switchToNewThread());
    const local = currentThreadId(result);
    const before = loadRequests();
    await fireR("sessions", { sessions: [
      { id: "11111111-2222-4333-8444-555555555555", title: "Summarised title", aliases: [local] },
      { id: "other-session", title: "Other" },
    ] });
    const state = threadState(result);
    expect(state.threadIds).toContain(local);
    expect(state.threadIds).not.toContain("11111111-2222-4333-8444-555555555555");
    expect(state.threadIds.filter((id) => id === local)).toHaveLength(1);
    expect(currentThreadId(result)).toBe(local);
    expect(result.current.runtime.threads.getItemById(local).getState().title).toBe("Summarised title");
    expect(loadRequests()).toBe(before);
    // A later snapshot keeps it single as well.
    await fireR("sessions", { sessions: [
      { id: "11111111-2222-4333-8444-555555555555", title: "Renamed", aliases: [local] },
      { id: "other-session", title: "Other" },
    ] });
    expect(threadState(result).threadIds.filter((id) => id === local || id.startsWith("11111111"))).toEqual([local]);
    expect(result.current.runtime.threads.getItemById(local).getState().title).toBe("Renamed");
  });

  it("places an archived session in the archive under the local id", async () => {
    const { result } = setup({ persistence: "server" });
    await fireR("sessions", { sessions: [{ id: "other-session", title: "Other" }] });
    await act(async () => result.current.switchToNewThread());
    const local = currentThreadId(result);
    await act(async () => result.current.switchToNewThread());
    await fireR("sessions", { sessions: [
      { id: "aaaaaaaa-2222-4333-8444-555555555555", title: "Archived one", aliases: [local], archived: true },
      { id: "other-session", title: "Other" },
    ] });
    const state = threadState(result);
    expect(state.archivedThreadIds).toContain(local);
    expect(state.archivedThreadIds).not.toContain("aaaaaaaa-2222-4333-8444-555555555555");
    expect(state.threadIds).not.toContain(local);
  });

  it("keeps a deleted local thread and its session out of the list", async () => {
    const { result } = setup({ persistence: "server" });
    await fireR("sessions", { sessions: [{ id: "other-session", title: "Other" }] });
    await act(async () => result.current.switchToNewThread());
    const local = currentThreadId(result);
    // Plan 209: only a chat that got a message is kept when it is left.
    await act(async () => {
      await result.current.runtime.thread.composer.setText("hello");
      await result.current.runtime.thread.composer.send();
    });
    await act(async () => result.current.runtime.threads.switchToThread("other-session"));
    await act(async () => result.current.runtime.threads.getItemById(local).delete());
    await fireR("sessions", { sessions: [
      { id: "bbbbbbbb-2222-4333-8444-555555555555", title: "Deleted one", aliases: [local] },
      { id: "other-session", title: "Other" },
    ] });
    const state = threadState(result);
    expect(state.threadIds).not.toContain(local);
    expect(state.threadIds).not.toContain("bbbbbbbb-2222-4333-8444-555555555555");
  });

  it("deleting an adopted chat asks R to delete it; a blank new chat stays local", async () => {
    const { result } = setup({ persistence: "server" });
    await fireR("sessions", { sessions: [{ id: "other-session", title: "Other" }] });
    await act(async () => result.current.switchToNewThread());
    const adopted = currentThreadId(result);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("hello");
      await result.current.runtime.thread.composer.send();
    });
    await act(async () => result.current.switchToNewThread());
    const blank = currentThreadId(result);
    expect(blank).not.toBe(adopted);
    await fireR("sessions", { sessions: [
      { id: "dddddddd-2222-4333-8444-555555555555", title: "Adopted", aliases: [adopted] },
      { id: "other-session", title: "Other" },
    ] });
    const deletes = () => inputs.filter((item) => item.id.endsWith("_delete_session"))
      .map((item) => item.value?.sessionId);
    // The blank chat is deleted while open: local only.
    await act(async () => result.current.runtime.threads.getItemById(blank).delete());
    expect(deletes()).toEqual([]);
    await act(async () => result.current.runtime.threads.switchToThread("other-session"));
    await act(async () => result.current.runtime.threads.getItemById(adopted).delete());
    expect(deletes()).toEqual([adopted]);
  });

  it("without aliases a session from another page is listed by its own id", async () => {
    const { result } = setup({ persistence: "server" });
    await fireR("sessions", { sessions: [{ id: "other-session", title: "Other" }] });
    await act(async () => result.current.switchToNewThread());
    const local = currentThreadId(result);
    await fireR("sessions", { sessions: [
      { id: "cccccccc-2222-4333-8444-555555555555", title: "Elsewhere" },
      { id: "other-session", title: "Other" },
    ] });
    const state = threadState(result);
    expect(state.threadIds).toContain(local);
    expect(state.threadIds).toContain("cccccccc-2222-4333-8444-555555555555");
  });
});

describe("Plan 209: a blank new chat is reused, not stacked", () => {
  const ws = () => setup({ workspace_mode: true, persistence: "server", working_dir: "/work/a" });
  const listed = (result: ReturnType<typeof setup>["result"]) =>
    result.current.runtime.threads.getState().threadIds;
  const blankRows = (result: ReturnType<typeof setup>["result"]) =>
    listed(result).filter((id) => result.current.runtime.threads.getItemById(id).getState().title === "New chat");
  const catalog = {
    sessions: [
      { id: "a-history", title: "A", project: "/work/a" },
      { id: "b-history", title: "B", project: "/work/b" },
    ],
    projectOrder: ["/work/a", "/work/b"],
  };

  it("New chat in the same project while the current chat is blank keeps one blank row", async () => {
    const { result } = ws();
    await fireR("sessions", catalog);
    const first = currentThreadId(result);
    await act(async () => result.current.newThreadInProject("/work/a"));
    expect(currentThreadId(result)).toBe(first);
    expect(blankRows(result)).toEqual([first]);
  });

  it("New chat in another project drops the blank row left behind", async () => {
    const { result } = ws();
    await fireR("sessions", catalog);
    const first = currentThreadId(result);
    await act(async () => result.current.newThreadInProject("/work/b"));
    const second = currentThreadId(result);
    expect(second).not.toBe(first);
    expect(listed(result)).not.toContain(first);
    expect(blankRows(result)).toEqual([second]);
    expect(result.current.runtime.threads.getItemById(second).getState().custom)
      .toMatchObject({ project: "/work/b" });
  });

  it("switching to a history chat drops the blank row; switching back to it is not needed", async () => {
    const { result } = ws();
    await fireR("sessions", catalog);
    const first = currentThreadId(result);
    await act(async () => result.current.runtime.threads.switchToThread("b-history"));
    expect(listed(result)).not.toContain(first);
    expect(blankRows(result)).toEqual([]);
    // Project switches and catalog pushes add no blank rows either.
    await fireR("working-dir", { dir: "/work/b", recent: [] });
    await fireR("sessions", catalog);
    await fireR("working-dir", { dir: "/work/a", recent: [] });
    await fireR("sessions", catalog);
    expect(blankRows(result)).toEqual([]);
  });

  it("keeps a new chat that has a draft, a message or a manual title", async () => {
    const { result } = ws();
    await fireR("sessions", catalog);
    const drafted = currentThreadId(result);
    await act(async () => {
      result.current.runtime.thread.composer.setText("unsent words");
      result.current.newThreadInProject("/work/a");
    });
    const sent = currentThreadId(result);
    expect(sent).not.toBe(drafted);
    await act(async () => {
      await result.current.runtime.thread.composer.setText("hello");
      await result.current.runtime.thread.composer.send();
    });
    await act(async () => result.current.runtime.threads.switchToThread("a-history"));
    expect(listed(result)).toEqual(expect.arrayContaining([drafted, sent]));
    await act(async () => result.current.runtime.threads.switchToThread(drafted));
    expect(result.current.runtime.thread.composer.getState().text).toBe("unsent words");
  });

  it("ordinary Chat: New chat on a blank chat stays on it", async () => {
    const { result } = setup();
    const first = currentThreadId(result);
    await act(async () => result.current.switchToNewThread());
    expect(currentThreadId(result)).toBe(first);
    expect(listed(result).filter((id) => id === first)).toHaveLength(1);
    expect(blankRows(result)).toHaveLength(1);
  });
});

describe("useShinyRuntime — Bash result shapes (0.5.8.9034)", () => {
  const bash = { stdout: "out", stderr: "err", interrupted: false, isImage: false };

  it("live tool-result keeps the structured Bash result as an object", async () => {
    const { result } = setup();
    await act(async () => {
      await result.current.runtime.thread.composer.setText("run it");
      await result.current.runtime.thread.composer.send();
    });
    const tid = currentThreadId(result);
    await fireR("tool-call", { toolCallId: "live-bash", toolName: "Bash", args: { command: "x" },
      argsText: "{\"command\":\"x\"}", threadId: tid });
    await fireR("tool-result", { toolCallId: "live-bash", result: bash, isError: false, threadId: tid });
    const tc = messages(result).flatMap((m) => (m.content as any[]) ?? [])
      .find((p) => p.type === "tool-call" && p.toolCallId === "live-bash");
    expect(tc.result).toEqual(bash);
  });

  it("history load keeps string, text-block and structured Bash results unchanged", async () => {
    const { result } = setup({ persistence: "server" });
    await fireR("sessions", { sessions: [{ id: "bash-history", title: "Bash history" }] });
    await act(async () => result.current.runtime.threads.switchToThread("bash-history"));
    const request = inputs.filter((item) => item.value?.type === "load_session").at(-1)!.value;
    const shapes: Record<string, unknown> = {
      "h-str": "plain output", "h-arr": [{ type: "text", text: "block" }], "h-obj": bash,
    };
    await fireR("load-thread", {
      threadId: "bash-history", requestId: request.requestId,
      messages: Object.entries(shapes).map(([id, value]) => ({
        id: `m-${id}`, role: "assistant",
        content: [{ type: "tool-call", toolCallId: id, toolName: "Bash", args: { command: "x" }, result: value }],
      })),
    });
    const parts = messages(result).flatMap((m) => (m.content as any[]) ?? [])
      .filter((p) => p.type === "tool-call");
    for (const [id, value] of Object.entries(shapes)) {
      expect(parts.find((p) => p.toolCallId === id)?.result).toEqual(value);
    }
  });
});
describe("useShinyRuntime — AskUserQuestion in a CLI-initiated turn", () => {
  it("shows the turn's later previews after the question is answered", async () => {
    const { result } = setup({ run_state_protocol: 1, persistence: "server" });
    await act(async () => {
      await result.current.runtime.thread.composer.setText("start");
      await result.current.runtime.thread.composer.send();
    });
    const outbound = inputs.find((item) => item.id === "test")!.value;
    const threadId = outbound.threadId as string;
    const runId = outbound.runId as string;
    await fireR("run-state", { threadId, runId, phase: "running", stage: "streaming" });
    await fireR("chunk", { threadId, runId, text: "ok" });
    await fireR("done", { threadId, runId, suggestions: [] });
    const many = Number(process.env.AUI_PROBE_N ?? 0);
    const base = Array.from({ length: many }, (_, k) => ({
      id: `old-${k}`, role: k % 2 ? "assistant" : "user", content: [{ type: "text", text: `m${k}` }],
    }));
    const ask = { id: "row-ask", role: "assistant", content: [{ type: "tool-call", toolCallId: "ask-1",
      toolName: "AskUserQuestion", args: { questions: [] } }], metadata: { custom: { stillRunning: true } } };
    await fireR("proactive-messages", { version: 1, operation: "replace", threadId, revision: 1,
      afterRunId: runId, messages: [...base, ask] });
    await fireR("tool-call", { threadId, toolCallId: "ask-1", toolName: "AskUserQuestion",
      args: { questions: [] }, annotations: { requiresApproval: true, inputId: "test" } });
    await act(async () => result.current.sendToolApproval("ask-1", true, { answers: { Pick: "A" } }));
    const bash = { id: "row-bash", role: "assistant", content: [{ type: "tool-call", toolCallId: "bash-1",
      toolName: "Bash", args: { command: "true" } }], metadata: { custom: { stillRunning: true } } };
    await fireR("proactive-messages", { version: 1, operation: "replace", threadId, revision: 2,
      afterRunId: runId, messages: [...base, ask, bash] });
    expect(JSON.stringify(messages(result))).toContain("bash-1");
  });
});

describe("useShinyRuntime — waiting submissions after a turn ends without :done (0.5.9.9004)", () => {
  function setupReady() {
    return setup({
      run_state_protocol: 1,
      addons: { copilotService: { version: 1, state: { status: "ready", autoStart: true } } },
    });
  }
  const sentTexts = () => inputs.filter((item) => item.id === "test").map((item) => item.value.text);
  async function send(result: ReturnType<typeof setup>["result"], text: string) {
    await act(async () => {
      await result.current.runtime.thread.composer.setText(text);
      await result.current.runtime.thread.composer.send();
    });
  }

  it("Cancel waiting clears every waiting submission even when called with a click event", async () => {
    const { result } = setupCopilot("checking");
    await send(result, "first");
    await send(result, "second");
    expect(result.current.pendingServiceSubmissions).toBe(2);
    await act(async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      (result.current.cancelPendingSubmissions as any)({ type: "click", target: {} });
    });
    expect(result.current.pendingServiceSubmissions).toBe(0);
    expect(messages(result).filter((message) => message.role === "user")).toHaveLength(0);
  });

  it("drains waiting sends once the backend reports the run complete but :done never arrives", async () => {
    vi.useFakeTimers();
    const { result } = setupReady();
    await send(result, "first");
    const outbound = inputs.find((item) => item.id === "test")!.value;
    const threadId = outbound.threadId as string;
    const runId = outbound.runId as string;
    await fireR("run-state", { threadId, runId, phase: "running" });
    await fireR("run-state", { threadId, runId, phase: "complete" });
    expect(result.current.runtime.thread.getState().isRunning).toBe(false);

    await send(result, "继续");
    await send(result, "继续啊");
    expect(result.current.pendingServiceSubmissions).toBe(2);
    expect(sentTexts()).toEqual(["first"]);

    await act(async () => { await vi.advanceTimersByTimeAsync(3_001); });
    // FIFO: the first waiting send starts; the second waits behind that real run.
    expect(sentTexts()).toEqual(["first", "继续"]);
    expect(result.current.pendingServiceSubmissions).toBe(1);
    const second = inputs.filter((item) => item.id === "test")[1].value;
    await fireR("done", { threadId, runId: second.runId });
    await act(async () => { await vi.advanceTimersByTimeAsync(100); });
    expect(sentTexts()).toEqual(["first", "继续", "继续啊"]);
    expect(result.current.pendingServiceSubmissions).toBe(0);

    // The late :done of the first run is ignored and does not end the third.
    await fireR("done", { threadId, runId });
    expect(result.current.pendingServiceSubmissions).toBe(0);
  });

  it("keeps sends waiting while a run is really active and when :done follows the terminal state", async () => {
    vi.useFakeTimers();
    const { result } = setupReady();
    await send(result, "first");
    const outbound = inputs.find((item) => item.id === "test")!.value;
    const threadId = outbound.threadId as string;
    const runId = outbound.runId as string;
    await fireR("run-state", { threadId, runId, phase: "running" });
    await send(result, "queued while running");
    await act(async () => { await vi.advanceTimersByTimeAsync(10_000); });
    expect(sentTexts()).toEqual(["first"]);
    expect(result.current.pendingServiceSubmissions).toBe(1);

    await fireR("run-state", { threadId, runId, phase: "complete" });
    await fireR("done", { threadId, runId });
    await act(async () => { await vi.advanceTimersByTimeAsync(10); });
    expect(sentTexts()).toEqual(["first", "queued while running"]);
    // The armed fallback for the finished run must not end the new run.
    await act(async () => { await vi.advanceTimersByTimeAsync(5_000); });
    expect(result.current.runPhase).not.toBe("complete");
    expect(sentTexts()).toHaveLength(2);
  });

  it("waits for the drain after Stop, then releases if the cancelled :done never arrives", async () => {
    vi.useFakeTimers();
    const { result } = setupReady();
    await send(result, "first");
    const outbound = inputs.find((item) => item.id === "test")!.value;
    const threadId = outbound.threadId as string;
    const runId = outbound.runId as string;
    await fireR("run-state", { threadId, runId, phase: "running" });
    await act(async () => { await result.current.cancelRun(); });
    await fireR("run-state", { threadId, runId, phase: "cancelled" });
    await send(result, "after stop");
    await act(async () => { await vi.advanceTimersByTimeAsync(5_000); });
    expect(sentTexts()).toEqual(["first"]);
    await act(async () => { await vi.advanceTimersByTimeAsync(10_001); });
    expect(sentTexts()).toEqual(["first", "after stop"]);
    expect(result.current.pendingServiceSubmissions).toBe(0);
  });
});

describe("queued messages list (0.5.9.9011)", () => {
  const outbound = () => inputs.filter((item) => item.id === "test");
  const startRun = async (result: ReturnType<typeof setup>["result"], text: string) => {
    await act(async () => {
      await result.current.runtime.thread.composer.setText(text);
      await result.current.runtime.thread.composer.send();
    });
    return outbound().find((item) => item.value.text === text)!.value.runId as string;
  };
  const wait = (ms: number) => act(async () => { await new Promise((resolve) => setTimeout(resolve, ms)); });

  it("lists queued messages per thread and sends only what is left", async () => {
    const { result } = setup();
    const tid = currentThreadId(result);
    const runId = await startRun(result, "first");
    await act(async () => {
      result.current.enqueueMessage("drop me");
      result.current.enqueueMessage("keep me");
    });
    const store = result.current.messageQueue;
    expect(store.get(tid).map((item) => item.text)).toEqual(["drop me", "keep me"]);
    await act(async () => result.current.removeQueuedMessage(store.get(tid)[0].id));
    expect(store.get(tid).map((item) => item.text)).toEqual(["keep me"]);
    await fireR("done", { threadId: tid, runId });
    await wait(60);
    expect(outbound().map((item) => item.value.text)).toEqual(["first", "keep me"]);
    expect(store.get(tid)).toHaveLength(0);
  });

  it("edit moves the text back into the composer and appends to existing text", async () => {
    const { result } = setup();
    const tid = currentThreadId(result);
    const runId = await startRun(result, "first");
    await act(async () => {
      result.current.enqueueMessage("queued A");
      result.current.enqueueMessage("queued B");
    });
    const store = result.current.messageQueue;
    await act(async () => result.current.editQueuedMessage(store.get(tid)[0].id));
    expect(result.current.runtime.thread.composer.getState().text).toBe("queued A");
    await act(async () => result.current.editQueuedMessage(store.get(tid)[0].id));
    expect(result.current.runtime.thread.composer.getState().text).toBe("queued A\nqueued B");
    expect(store.get(tid)).toHaveLength(0);
    await fireR("done", { threadId: tid, runId });
    await wait(60);
    expect(outbound().map((item) => item.value.text)).toEqual(["first"]);
  });

  it("Cancel all clears only the current thread's queue", async () => {
    const { result } = setup();
    const threadA = currentThreadId(result);
    await startRun(result, "A run");
    await act(async () => {
      result.current.enqueueMessage("A1");
      result.current.enqueueMessage("A2");
    });
    await act(async () => result.current.switchToNewThread());
    const threadB = currentThreadId(result);
    await startRun(result, "B run");
    await act(async () => result.current.enqueueMessage("B1"));
    const store = result.current.messageQueue;
    expect(store.get(threadB).map((item) => item.text)).toEqual(["B1"]);
    await act(async () => result.current.clearQueuedMessages());
    expect(store.get(threadB)).toHaveLength(0);
    expect(store.get(threadA).map((item) => item.text)).toEqual(["A1", "A2"]);
  });

  it("a recovery continuation can be deleted but not edited", async () => {
    const { result } = setup();
    const tid = currentThreadId(result);
    const runId = await startRun(result, "first");
    await fireR("auto-continue", {
      threadId: tid, runId, kind: "generic", prompt: "continue please", notice: "Recovering",
    });
    const store = result.current.messageQueue;
    const item = store.get(tid)[0];
    expect(item.continuationKind).toBe("generic");
    await act(async () => result.current.editQueuedMessage(item.id));
    expect(store.get(tid)).toHaveLength(1);
    expect(result.current.runtime.thread.composer.getState().text).toBe("");
    await act(async () => result.current.removeQueuedMessage(item.id));
    expect(store.get(tid)).toHaveLength(0);
    await fireR("done", { threadId: tid, runId });
    await wait(60);
    expect(outbound().map((item) => item.value.text)).toEqual(["first"]);
  });
});

describe("0.5.9.9015 composer prewarm", () => {
  it("sends one prewarm for a loaded history conversation, not on opening", async () => {
    const { result } = setup({ persistence: "server" });
    const threadId = "prewarm-history";
    await fireR("sessions", { sessions: [{ id: threadId, title: "Prewarm history" }] });
    await act(async () => result.current.runtime.threads.switchToThread(threadId));
    const prewarms = () => inputs.filter((item) => item.id === "test_prewarm");
    // Still loading: not eligible yet.
    await act(async () => result.current.prewarmComposer());
    expect(prewarms()).toHaveLength(0);
    const requests = inputs.filter((item) => item.value?.type === "load_session");
    await fireR("load-thread", {
      threadId, requestId: requests[requests.length - 1].value.requestId,
      messages: [{ id: "old", role: "assistant", content: [{ type: "text", text: "Old" }] }],
    });
    expect(prewarms()).toHaveLength(0);
    await act(async () => {
      result.current.prewarmComposer();
      result.current.prewarmComposer();
      result.current.prewarmComposer();
    });
    expect(prewarms()).toHaveLength(1);
    expect(prewarms()[0].value.threadId).toBe(threadId);
  });

  it("does not prewarm a new blank conversation", async () => {
    const { result } = setup({ persistence: "server" });
    await act(async () => result.current.prewarmComposer());
    expect(inputs.filter((item) => item.id === "test_prewarm")).toHaveLength(0);
  });
});
