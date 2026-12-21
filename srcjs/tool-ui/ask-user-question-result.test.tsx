/** @vitest-environment jsdom */
import { cleanup, fireEvent, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { registerApprovalHandler, _clearApprovalHandlers } from "@/approval-registry";
import { AskUserQuestionToolUI } from "./ask-user-question-tool";
import { _clearToolCardStateForTests } from "./tool-card-frame";
import { askUserQuestionCardResult, parseAskUserQuestionResult } from "./ask-user-question-result";
import { toolRunKeys } from "./tool-header";

afterEach(() => {
  cleanup();
  _clearApprovalHandlers();
  _clearToolCardStateForTests();
});

const COLOR = { question: "Which color?", header: "Color", multiSelect: false, options: [{ label: "Blue" }, { label: "Red" }] };
const LANGS = { question: "Which langs?", header: "Langs", multiSelect: true, options: [{ label: "R" }, { label: "Python" }, { label: "Go" }] };
const QS = [COLOR, LANGS];
const NAMES = QS.map((q) => q.question);

describe("parseAskUserQuestionResult", () => {
  it("reads the structured live result", () => {
    expect(parseAskUserQuestionResult({
      questions: QS,
      answers: { "Which color?": "Blue", "Which langs?": "R, Go", "Unknown?": "x" },
      annotations: { "Which color?": { notes: "darker please", preview: "" } },
    }, NAMES)).toEqual({
      answers: { "Which color?": "Blue", "Which langs?": "R, Go", "Unknown?": "x" },
      annotations: { "Which color?": { notes: "darker please" } },
    });
  });

  it.each([
    'Your questions have been answered: "Which color?"="Blue", "Which langs?"="R, Go". You can now continue with these answers in mind.',
    'The user answered: "Which color?"="Blue", "Which langs?"="R, Go". Read the answers carefully \u2014 they may request clarification.',
    'User has answered your questions: "Which color?"="Blue", "Which langs?"="R, Go". You can now continue with the user\'s answers in mind.',
  ])("reads the history text %#", (text) => {
    expect(parseAskUserQuestionResult(text, NAMES)).toEqual({
      answers: { "Which color?": "Blue", "Which langs?": "R, Go" },
      annotations: {},
    });
  });

  it("keeps quotes and commas inside answers and reads notes and previews", () => {
    const text = 'The user answered: "Which color?"="A \\"deep\\", blue" selected preview:\nline 1\nline 2 user notes: go darker, "Which langs?"="R". Read the answers carefully.';
    const parsed = parseAskUserQuestionResult(text, NAMES);
    expect(parsed?.answers["Which langs?"]).toBe("R");
    expect(parsed?.answers["Which color?"]).toBe('A \\"deep\\", blue');
    expect(parsed?.annotations["Which color?"]).toEqual({ preview: "line 1\nline 2", notes: "go darker" });
  });

  it("returns null for unknown shapes", () => {
    expect(parseAskUserQuestionResult("Answers submitted", NAMES)).toBeNull();
    expect(parseAskUserQuestionResult({ ok: true }, NAMES)).toBeNull();
    expect(parseAskUserQuestionResult(42, NAMES)).toBeNull();
  });
});

describe("askUserQuestionCardResult", () => {
  const base = { questions: QS, shownAnswers: { "Which color?": "Blue" }, isError: false, denied: false };
  it("needs no note when the result matches the shown answers", () => {
    const r = askUserQuestionCardResult({ ...base, result: { answers: { "Which color?": "Blue", "Which langs?": ["R"] } } });
    expect(r).toMatchObject({ note: null, fallback: false, answers: { "Which color?": "Blue", "Which langs?": ["R"] } });
  });
  it("treats a multi-select string and list as the same answer", () => {
    const r = askUserQuestionCardResult({ ...base, shownAnswers: { "Which langs?": ["R", "Go"] }, result: { answers: { "Which langs?": "R, Go" } } });
    expect(r.note).toBeNull();
  });
  it("notes a recorded answer that differs, keeping the shown one", () => {
    const r = askUserQuestionCardResult({ ...base, result: { answers: { "Which color?": "Red" } } });
    expect(r.noteKind).toBe("differs");
    expect(r.note).toBe("Recorded answer differs \u2014 Color: Red");
    expect(r.answers["Which color?"]).toBe("Blue");
  });
  it("says Declined for a denied call or the CLI rejection text", () => {
    expect(askUserQuestionCardResult({ ...base, denied: true, result: "Skipped", isError: true }).note).toBe("Declined");
    expect(askUserQuestionCardResult({
      ...base, shownAnswers: undefined, isError: true,
      result: "The user doesn't want to proceed with this tool use. The tool use was rejected.",
    }).note).toBe("Declined");
  });
  it("shows the first line of an error", () => {
    const r = askUserQuestionCardResult({ ...base, isError: true, result: "<tool_use_error>InputValidationError: bad\nmore" });
    expect(r).toMatchObject({ note: "<tool_use_error>InputValidationError: bad", noteKind: "error" });
  });
  it("keeps the ordinary result block for an unknown result", () => {
    expect(askUserQuestionCardResult({ ...base, result: "Answers submitted" }).fallback).toBe(true);
  });
});

function renderCard(opts: { result?: unknown; args?: Record<string, unknown>; artifact?: Record<string, unknown>; id?: string; isError?: boolean }) {
  const args = opts.args ?? { questions: QS };
  const pending = opts.result === undefined;
  const props = {
    type: "tool-call",
    toolName: "AskUserQuestion",
    toolCallId: opts.id ?? "ask-1",
    args,
    argsText: JSON.stringify(args),
    result: opts.result,
    isError: opts.isError,
    status: pending ? { type: "requires-action", reason: "tool-calls" } : { type: "complete" },
    artifact: { requiresApproval: pending, inputId: "chat-r", ...(opts.artifact ?? {}) },
  } as never;
  return { props, view: render(<AskUserQuestionToolUI {...props} />) };
}
const trigger = (c: HTMLElement) => c.querySelector('[data-slot="tool-fallback-trigger"]')!;
const option = (c: HTMLElement, label: string) => c.querySelector(`[data-question-option="${label}"]`);

describe("AskUserQuestion answered card", () => {
  it("live: stays open after Submit and when the result arrives, with a check and no raw result", () => {
    registerApprovalHandler("chat-r", vi.fn());
    const { props, view } = renderCard({ id: "ask-live" });
    expect(trigger(view.container).getAttribute("aria-expanded")).toBe("false");
    fireEvent.click(view.getByLabelText("Blue"));
    fireEvent.click(view.getByLabelText("R"));
    fireEvent.click(view.getByLabelText("Go"));
    fireEvent.click(view.getByText("Submit answers"));
    expect(trigger(view.container).getAttribute("aria-expanded")).toBe("true");
    expect(option(view.container, "Blue")?.querySelector("[data-question-check]")).not.toBeNull();
    expect(option(view.container, "Red")?.querySelector("[data-question-check]")).toBeNull();
    expect(view.container.querySelector("[data-approval-result]")).toBeNull();

    view.rerender(<AskUserQuestionToolUI {...{
      ...(props as object),
      result: { questions: QS, answers: { "Which color?": "Blue", "Which langs?": "R, Go" } },
      status: { type: "complete" },
      artifact: { requiresApproval: true, inputId: "chat-r" },
    } as never} />);
    expect(trigger(view.container).getAttribute("aria-expanded")).toBe("true");
    expect(view.container.querySelector(".aui-shiny-tool-result")).toBeNull();
    expect(view.container.querySelector("[data-ask-result-note]")).toBeNull();
    expect(option(view.container, "Go")?.getAttribute("data-question-selected")).toBe("true");
    expect(option(view.container, "Python")?.getAttribute("data-question-selected")).toBe("false");
    expect(view.container.querySelectorAll("[data-question-check]")).toHaveLength(3);
  });

  it("history: opens by default and fills answers from the result text", () => {
    const { view } = renderCard({
      id: "ask-hist",
      result: 'Your questions have been answered: "Which color?"="Red", "Which langs?"="Python". You can now continue with these answers in mind.',
      artifact: { approvalResult: "approved" },
    });
    expect(trigger(view.container).getAttribute("aria-expanded")).toBe("true");
    expect(option(view.container, "Red")?.getAttribute("data-question-selected")).toBe("true");
    expect(option(view.container, "Python")?.querySelector("[data-question-check]")).not.toBeNull();
    expect(view.container.querySelector(".aui-shiny-tool-result")).toBeNull();
    expect(view.container.querySelector("[data-ask-result-note]")).toBeNull();
    expect(view.container.querySelector("[data-approval-result]")).toBeNull();
  });

  it("history: notes a result that differs from the stored answers", () => {
    const { view } = renderCard({
      id: "ask-diff",
      args: { questions: QS, answers: { "Which color?": "Blue" } },
      result: 'Your questions have been answered: "Which color?"="Red". You can now continue with these answers in mind.',
      artifact: { approvalResult: "approved" },
    });
    const note = view.container.querySelector("[data-ask-result-note]");
    expect(note?.getAttribute("data-ask-result-note")).toBe("differs");
    expect(note?.textContent).toContain("Color: Red");
    expect(option(view.container, "Blue")?.getAttribute("data-question-selected")).toBe("true");
  });

  it("declined: open, no answers, one Declined line and no raw result", () => {
    const { view } = renderCard({
      id: "ask-declined",
      result: "The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). STOP what you are doing.",
      isError: true,
      artifact: { approvalResult: "denied", isError: true },
    });
    expect(trigger(view.container).getAttribute("aria-expanded")).toBe("true");
    expect(view.container.querySelector("[data-ask-result-note]")?.textContent).toBe("Declined");
    expect(view.container.querySelector(".aui-shiny-tool-result")).toBeNull();
    expect(view.container.querySelector("[data-approval-result]")).toBeNull();
    expect(view.container.querySelectorAll("[data-question-check]")).toHaveLength(0);
  });

  it("Other text and notes from a structured result are shown in the card", () => {
    const { view } = renderCard({
      id: "ask-other",
      result: {
        questions: QS,
        answers: { "Which color?": "Teal", "Which langs?": "R, Rust" },
        annotations: { "Which color?": { notes: "match the logo" } },
      },
      artifact: { approvalResult: "approved" },
    });
    const others = view.container.querySelectorAll("[data-question-option-other]");
    expect(Array.from(others).map((o) => o.textContent)).toEqual(["\u25C9Other: Teal\u2713", "\u2611Other: Rust\u2713"]);
    expect(option(view.container, "R")?.getAttribute("data-question-selected")).toBe("true");
    expect(view.container.querySelector("[data-question-notes]")?.textContent).toContain("match the logo");
    expect(view.container.querySelector("[data-ask-result-note]")).toBeNull();
  });

  it("an unknown result keeps the ordinary result block", () => {
    const { view } = renderCard({ id: "ask-unknown", result: "Answers submitted", artifact: { approvalResult: "approved" } });
    expect(view.container.querySelector(".aui-shiny-tool-result")).not.toBeNull();
  });

  it("consecutive AskUserQuestion calls are not merged into a collapsed run", () => {
    const part = { type: "tool-call", toolName: "AskUserQuestion" };
    expect(toolRunKeys([part, part])).toEqual([null, null]);
  });
});
