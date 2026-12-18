/** @vitest-environment jsdom */
import { cleanup, fireEvent, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { useEffect, useState } from "react";
import type { ToolCallMessagePartProps } from "@assistant-ui/react";
import { registerApprovalHandler, unregisterApprovalHandler, _clearApprovalHandlers } from "@/approval-registry";
import { AskUserQuestionToolUI } from "./ask-user-question-tool";
import { _clearToolCardStateForTests } from "./tool-card-frame";

afterEach(() => {
  cleanup();
  _clearApprovalHandlers();
  _clearToolCardStateForTests();
});

function renderTool(args: unknown, result?: unknown, toolCallId = "ask-malformed", inputId = "chat-ask") {
  const props = {
    toolName: "AskUserQuestion",
    toolCallId,
    args,
    argsText: JSON.stringify(args),
    result,
    status: result === undefined ? { type: "requires-action" } : { type: "complete" },
    artifact: {
      requiresApproval: result === undefined,
      inputId,
      defaultOpen: true,
      ...(result === undefined ? {} : { approvalResult: "approved" }),
    },
  } as never;
  return render(<AskUserQuestionToolUI {...props} />);
}

describe("AskUserQuestionToolUI runtime validation", () => {
  it("rejects two header-only questions without silently treating headers as question bodies", () => {
    const decide = vi.fn();
    registerApprovalHandler("chat-header-only", decide);
    const questions = [
      { header: "Color", multiSelect: false, options: [{ label: "Blue" }, { label: "Red" }] },
      { header: "Mode", multiSelect: false, options: [{ label: "Fast" }, { label: "Safe" }] },
    ];
    const view = renderTool({ questions }, undefined, "ask-header-only", "chat-header-only");
    expect(view.container.querySelector("[data-ask-questions-invalid]")).not.toBeNull();
    expect(view.queryByRole("button", { name: "Submit answer" })).toBeNull();
    expect(view.queryAllByRole("radio")).toHaveLength(0);
    fireEvent.click(view.getByText("Skip"));
    expect(decide).toHaveBeenCalledExactlyOnceWith("ask-header-only", false, {
      customMessage: "Skipped invalid AskUserQuestion payload",
    });
    expect(questions.every((question) => !("question" in question))).toBe(true);
  });

  it("submits both answers once the original input includes both required question bodies", () => {
    const decide = vi.fn();
    registerApprovalHandler("chat-two-questions", decide);
    const args = {
      questions: [
        { question: "Which color?", header: "Color", multiSelect: false, options: [{ label: "Blue" }, { label: "Red" }] },
        { question: "Which mode?", header: "Mode", multiSelect: false, options: [{ label: "Fast" }, { label: "Safe" }] },
      ],
    };
    const original = JSON.stringify(args);
    const view = renderTool(args, undefined, "ask-two-questions", "chat-two-questions");
    expect(view.container.querySelector("[data-ask-questions-invalid]")).toBeNull();
    fireEvent.click(view.getByLabelText("Blue"));
    fireEvent.click(view.getByLabelText("Safe"));
    fireEvent.click(view.getByText("Submit answers"));
    expect(decide).toHaveBeenCalledExactlyOnceWith("ask-two-questions", true, {
      answers: { "Which color?": "Blue", "Which mode?": "Safe" },
    });
    expect(JSON.stringify(args)).toBe(original);
  });

  it("falls back safely for malformed questions and still lets the user skip", () => {
    const decide = vi.fn();
    registerApprovalHandler("chat-ask", decide);

    const { container, getByText } = renderTool({ questions: "bad" });

    const trigger = container.querySelector('[data-slot="tool-fallback-trigger"]')!;
    expect(trigger.getAttribute("aria-expanded")).toBe("false");
    expect(container.querySelector('[data-args-format="json"]')).toBeNull();
    expect(container.querySelector('[data-ask-questions-invalid]')).not.toBeNull();
    expect(getByText(/Unable to display these questions/)).toBeTruthy();
    fireEvent.click(trigger);
    expect(container.querySelector('[data-args-format="json"]')).not.toBeNull();
    fireEvent.click(getByText("Skip"));
    expect(decide).toHaveBeenCalledWith("ask-malformed", false, {
      customMessage: "Skipped invalid AskUserQuestion payload",
    });
  });

  it("accepts and renders an option preview without weakening the strict payload", () => {
    const decide = vi.fn();
    registerApprovalHandler("chat-preview", decide);
    const args = {
      questions: [{
        question: "这个 Shiny 插件式封装，你想给谁用？",
        header: "使用范围",
        options: [{
          label: "只给我自己用(Recommended)",
          description: "在你自己的 Workbench session 里使用。",
          preview: "Shiny app(你一人用)\n├─ [启动 DSH] 按钮\n└─ <iframe src=当前 session 的 /p/3080/ 路径>",
        }],
        multiSelect: false,
      }],
    };
    const view = renderTool(args, undefined, "ask-preview", "chat-preview");
    expect(view.container.querySelector("[data-ask-questions-invalid]")).toBeNull();
    const preview = view.container.querySelector('[data-ask-option-preview="只给我自己用(Recommended)"]');
    expect(preview?.textContent).toContain("[启动 DSH] 按钮");
    expect(preview?.textContent).toContain("<iframe src=当前 session");
    fireEvent.click(view.getByRole("radio", { name: /^只给我自己用\(Recommended\)/ }));
    fireEvent.click(view.getByText("Submit answer"));
    expect(decide).toHaveBeenCalledWith("ask-preview", true, {
      answers: { "这个 Shiny 插件式封装，你想给谁用？": "只给我自己用(Recommended)" },
    });
    view.unmount();

    const hostile = renderTool({
      questions: [{
        question: "Unsafe?",
        options: [{ label: "No", preview: "safe text", path: "/PRIVATE" }],
      }],
    }, undefined, "ask-preview-hostile", "chat-preview");
    expect(hostile.container.querySelector("[data-ask-questions-invalid]")).not.toBeNull();
  });

  it("renders historical answers open, without restoring the interactive form", () => {
    const args = {
      questions: [{ question: "Fav color?", options: [{ label: "Blue" }] }],
      answers: { "Fav color?": "Teal" },
    };
    const { container, getByText } = renderTool(args, "Answers submitted");

    const trigger = container.querySelector('[data-slot="tool-fallback-trigger"]')!;
    // 0.5.8.9059: answered AskUserQuestion cards open by default in history.
    expect(trigger.getAttribute("aria-expanded")).toBe("true");
    expect(container.querySelector('[data-arg-view="questions"]')).not.toBeNull();
    expect(container.querySelector('[data-slot="ask-user-question"]')).toBeNull();
    expect(container.querySelector("[data-question-option-other]")?.textContent).toContain("Teal");
    expect(container.querySelector("[data-question-answer]")).toBeNull();
  });

  it("keeps the pending card collapsed while choices remain operable, then opens it on submit", () => {
    const decide = vi.fn();
    registerApprovalHandler("chat-settle", decide);
    const args = {
      questions: [{ question: "Continue?", options: [{ label: "Yes" }] }],
    };
    const view = renderTool(args, undefined, "ask-settle", "chat-settle");
    const trigger = view.container.querySelector('[data-slot="tool-fallback-trigger"]')!;

    expect(trigger.getAttribute("aria-expanded")).toBe("false");
    expect(view.container.querySelector('[data-slot="ask-user-question"]')).not.toBeNull();
    fireEvent.click(trigger);
    expect(trigger.getAttribute("aria-expanded")).toBe("true");
    fireEvent.click(view.getByLabelText("Yes"));
    fireEvent.click(view.getByText("Submit answer"));
    expect(trigger.getAttribute("aria-expanded")).toBe("true");
    expect(view.container.querySelector('[data-question-option="Yes"]')?.getAttribute("data-question-selected"))
      .toBe("true");
    fireEvent.click(trigger);
    expect(trigger.getAttribute("aria-expanded")).toBe("false");
  });

  it("opens once after skip and can be closed", () => {
    const decide = vi.fn();
    registerApprovalHandler("chat-skip", decide);
    const args = {
      questions: [{ question: "Continue?", options: [{ label: "Yes" }] }],
    };
    const view = renderTool(args, undefined, "ask-skip", "chat-skip");
    const trigger = view.container.querySelector('[data-slot="tool-fallback-trigger"]')!;
    fireEvent.click(view.getByText("Skip"));
    expect(trigger.getAttribute("aria-expanded")).toBe("true");
    fireEvent.click(trigger);
    expect(trigger.getAttribute("aria-expanded")).toBe("false");
  });

  it.each(["approve", "skip"])("persists settlement before a %s remount and still permits closing", (action) => {
    const inputId = `chat-remount-${action}`;
    const args = {
      questions: [{ question: "Continue?", options: [{ label: "Yes" }] }],
    };
    const props: ToolCallMessagePartProps = {
      type: "tool-call",
      toolName: "AskUserQuestion",
      toolCallId: `ask-remount-${action}`,
      args,
      argsText: JSON.stringify(args),
      status: { type: "requires-action", reason: "tool-calls" },
      artifact: { requiresApproval: true, inputId },
      addResult: vi.fn(),
      resume: vi.fn(),
      respondToApproval: vi.fn(),
    };
    const decide = vi.fn();
    function Harness() {
      const [revision, setRevision] = useState(0);
      useEffect(() => {
        registerApprovalHandler(inputId, (...decision) => {
          decide(...decision);
          setRevision((previous) => previous + 1);
        });
        return () => unregisterApprovalHandler(inputId);
      }, []);
      return <AskUserQuestionToolUI key={revision} {...props} />;
    }
    const view = render(<Harness />);
    const trigger = view.container.querySelector('[data-slot="tool-fallback-trigger"]')!;
    fireEvent.click(trigger);
    if (action === "approve") fireEvent.click(view.getByLabelText("Yes"));
    fireEvent.click(view.getByText(action === "approve" ? "Submit answer" : "Skip"));

    expect(decide).toHaveBeenCalledOnce();
    const remountedTrigger = view.container.querySelector('[data-slot="tool-fallback-trigger"]')!;
    expect(remountedTrigger).not.toBe(trigger);
    expect(remountedTrigger.getAttribute("aria-expanded")).toBe("true");
    expect(view.container.querySelector('[data-slot="ask-user-question"]')).toBeNull();
    expect(props.addResult).not.toHaveBeenCalled();

    fireEvent.click(remountedTrigger);
    view.rerender(<Harness />);
    expect(remountedTrigger.getAttribute("aria-expanded")).toBe("false");
  });

  it("keeps submitted options visibly selected in the tool record and across remount", () => {
    const decide = vi.fn();
    registerApprovalHandler("chat-live", decide);
    const args = {
      questions: [{
        question: "Which langs?",
        multiSelect: true,
        options: [{ label: "R" }, { label: "Python" }],
      }],
    };

    const first = renderTool(args, undefined, "ask-live-selection", "chat-live");
    fireEvent.click(first.getByLabelText("R"));
    fireEvent.click(first.getByText("Submit answer"));

    expect(decide).toHaveBeenCalledWith("ask-live-selection", true, {
      answers: { "Which langs?": ["R"] },
    });
    expect(first.container.querySelector('[data-slot="ask-user-question"]')).toBeNull();
    const firstTrigger = first.container.querySelector('[data-slot="tool-fallback-trigger"]')!;
    expect(firstTrigger.getAttribute("aria-expanded")).toBe("true");
    const selected = first.container.querySelector('[data-question-option="R"]');
    expect(selected?.getAttribute("data-question-selected")).toBe("true");
    expect(selected?.textContent).toContain("☑");
    first.unmount();

    const restored = renderTool(args, "Answers submitted", "ask-live-selection", "chat-live");
    expect(restored.container.querySelector('[data-question-option="R"]')?.getAttribute("data-question-selected")).toBe("true");
    restored.unmount();

    const isolated = renderTool(args, "Answers submitted", "ask-other", "chat-live");
    const isolatedTrigger = isolated.container.querySelector('[data-slot="tool-fallback-trigger"]')!;
    expect(isolatedTrigger.getAttribute("aria-expanded")).toBe("true");
    expect(isolated.container.querySelector('[data-question-option="R"]')?.getAttribute("data-question-selected")).toBe("false");
  });

});
