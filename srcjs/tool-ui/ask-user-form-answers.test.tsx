/** @vitest-environment jsdom */
// 0.5.9.9006: a settled AskUserForm card shows the questions and answers itself (live
// and from history), like AskUserQuestion; the separate A2UI read-only summary is
// hidden when such a card shows the same form.
import { cleanup, render } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import { ShinyToolFallback } from "@/shiny-tool-fallback";
import { _clearToolCardStateForTests } from "./tool-card-frame";
import {
  askFormSummaryInfo,
  askFormSummaryShownByCard,
  askUserFormRows,
  parseAskUserFormResult,
} from "./ask-user-form-result";

const FORM = "mcp__ui__AskUserForm";
const FIELDS = [
  { name: "who", type: "text", label: "Name" },
  { name: "notes", type: "textarea", label: "Notes" },
  { name: "lang", type: "select", label: "Language", choices: ["R", "Python"] },
  { name: "pkgs", type: "multiselect", label: "Packages", choices: ["dplyr", "tidyr", "purrr"] },
  { name: "tests", type: "checkbox", label: "Add tests" },
  { name: "cores", type: "number", label: "Cores" },
  { name: "skip", type: "text", label: "Optional" },
];
const ARGS = { title: "Setup", fields: FIELDS };
const wrap = (body: unknown) => [{ type: "text", text: JSON.stringify(body) }];

afterEach(() => {
  cleanup();
  _clearToolCardStateForTests();
});

function props(id: string, result?: unknown, args: unknown = ARGS) {
  return {
    type: "tool-call",
    toolName: FORM,
    toolCallId: id,
    args,
    argsText: JSON.stringify(args),
    result,
    status: result === undefined ? { type: "running" } : { type: "complete" },
    artifact: { inputId: "chat-a" },
  } as never;
}
const rowText = (c: HTMLElement, name: string) =>
  c.querySelector(`[data-form-answer="${name}"]`)?.textContent ?? null;

describe("AskUserForm result parsing", () => {
  it("reads submitted and cancelled results", () => {
    expect(parseAskUserFormResult(wrap({ submitted: true, values: { a: 1 } })))
      .toEqual({ kind: "submitted", values: { a: 1 } });
    expect(parseAskUserFormResult('{"submitted":false,"values":{},"reason":"timeout"}'))
      .toEqual({ kind: "cancelled", reason: "timeout" });
    expect(parseAskUserFormResult(wrap({ submitted: false, values: {}, reason: "unavailable" }))).toBeNull();
    expect(parseAskUserFormResult("Session ended")).toBeNull();
  });

  it("builds one row per field and keeps values the args do not list", () => {
    const rows = askUserFormRows(ARGS, {
      who: "Ann", notes: "a\nb", lang: "R", pkgs: "dplyr, purrr", tests: false, cores: 4, extra: "x",
    });
    expect(rows.map((r) => r.name)).toEqual(["who", "notes", "lang", "pkgs", "tests", "cores", "skip", "extra"]);
    const by = Object.fromEntries(rows.map((r) => [r.name, r.answer]));
    expect(by.who).toEqual({ kind: "text", text: "Ann" });
    expect(by.notes).toEqual({ kind: "text", text: "a\nb" });
    expect(by.lang).toEqual({ kind: "options", items: ["R"] });
    expect(by.pkgs).toEqual({ kind: "options", items: ["dplyr", "purrr"] });
    expect(by.tests).toEqual({ kind: "text", text: "No" });
    expect(by.cores).toEqual({ kind: "text", text: "4" });
    expect(by.skip).toEqual({ kind: "none" });
    expect(by.extra).toEqual({ kind: "text", text: "x" });
    expect(askUserFormRows(ARGS, { pkgs: ["tidyr"] }).find((r) => r.name === "pkgs")!.answer)
      .toEqual({ kind: "options", items: ["tidyr"] });
  });
});

describe("AskUserForm card answers", () => {
  it("shows each field's answer once submitted", () => {
    const view = render(<ShinyToolFallback {...props("q1", wrap({
      submitted: true,
      values: { who: "Ann", notes: "line 1\nline 2", lang: "Python", pkgs: ["dplyr", "purrr"], tests: true, cores: 8, skip: "" },
    }))} />);
    const c = view.container;
    expect(c.querySelector('[data-arg-view="form-answers"]')).not.toBeNull();
    expect(c.querySelector("[data-form-title]")?.textContent).toBe("Setup");
    expect(rowText(c, "who")).toContain("Name");
    expect(rowText(c, "who")).toContain("Ann");
    const notes = c.querySelector('[data-form-answer="notes"] [data-form-answer-text]')!;
    expect(notes.textContent).toBe("line 1\nline 2");
    expect(notes.className).toContain("whitespace-pre-wrap");
    const picked = [...c.querySelectorAll('[data-form-answer="pkgs"] [data-form-option]')]
      .map((el) => el.getAttribute("data-form-option"));
    expect(picked).toEqual(["dplyr", "purrr"]);
    expect(c.querySelectorAll('[data-form-answer="pkgs"] [data-question-check]').length).toBe(2);
    expect(rowText(c, "lang")).toContain("Python");
    expect(rowText(c, "tests")).toContain("Yes");
    expect(rowText(c, "cores")).toContain("8");
    expect(rowText(c, "skip")).toContain("\u2014");
    expect(c.querySelector(".aui-shiny-tool-result")).toBeNull();
  });

  it("shows the answers from history text too", () => {
    const view = render(<ShinyToolFallback {...props("q2", '{"submitted":true,"values":{"who":"Bo"}}')} />);
    expect(rowText(view.container, "who")).toContain("Bo");
  });

  it("shows one Cancelled line for a cancelled form", () => {
    const view = render(<ShinyToolFallback {...props("q3", wrap({ submitted: false, values: {}, reason: "user" }))} />);
    expect(view.container.querySelector("[data-form-cancelled]")?.textContent).toBe("Cancelled");
    expect(view.container.querySelector("[data-form-answer]")).toBeNull();
    cleanup();
    const late = render(<ShinyToolFallback {...props("q4", wrap({ submitted: false, values: {}, reason: "timeout" }))} />);
    expect(late.container.querySelector("[data-form-cancelled]")?.textContent).toBe("Cancelled (timed out)");
  });

  it("keeps the raw result for unavailable and unknown results", () => {
    const view = render(<ShinyToolFallback {...props("q5", wrap({ submitted: false, values: {}, reason: "unavailable" }))} />);
    expect(view.container.querySelector('[data-arg-view="form-answers"]')).toBeNull();
    expect(view.container.querySelector(".aui-shiny-tool-result")).not.toBeNull();
  });
});

describe("A2UI summary next to the card", () => {
  const ops = (children: string[], extra: unknown[] = []) => [
    { version: "v0.9", createSurface: { surfaceId: "ask-form-1" } },
    { version: "v0.9", updateComponents: { surfaceId: "ask-form-1", components: [
      { id: "root", component: "Column", children },
      { id: "title", component: "Text", text: "Setup", variant: "h3" },
      { id: "actions", component: "Row", children: ["submit", "cancel"] },
      ...extra,
    ] } },
  ];
  const msg = (result: unknown, toolName = FORM, args: unknown = ARGS) => ({
    role: "assistant",
    content: [{ type: "tool-call", toolName, toolCallId: "t", args, result }],
  });

  it("reads only settled ask-form summaries", () => {
    expect(askFormSummaryInfo("ask-form-1", ops(["title", "f-who", "actions"]))).toBeNull();
    expect(askFormSummaryInfo("other-1", ops(["title", "status", "summary-who"]))).toBeNull();
    expect(askFormSummaryInfo("ask-form-1", ops(["title", "status", "summary-who", "summary-lang"])))
      .toEqual({ title: "Setup", names: ["who", "lang"] });
    expect(askFormSummaryInfo("ask-form-1", ops(["title", "status"])))
      .toEqual({ title: "Setup", names: [] });
  });

  it("is shown by a settled card with the same title and fields", () => {
    const info = { title: "Setup", names: ["who", "lang"] };
    const done = wrap({ submitted: true, values: { who: "A", lang: "R" } });
    expect(askFormSummaryShownByCard(info, [msg(done)])).toBe(true);
    expect(askFormSummaryShownByCard(info, [msg(done, "Kiro AskUserForm")])).toBe(false);
    expect(askFormSummaryShownByCard(info, [msg(done, FORM, { title: "Other", fields: FIELDS })])).toBe(false);
    expect(askFormSummaryShownByCard(info, [msg(wrap({ submitted: true, values: { who: "A" } }))])).toBe(false);
    expect(askFormSummaryShownByCard(info, [msg(undefined)])).toBe(false);
    const cancelled = { title: "Setup", names: [] };
    expect(askFormSummaryShownByCard(cancelled, [msg(wrap({ submitted: false, values: {}, reason: "user" }))])).toBe(true);
    expect(askFormSummaryShownByCard(cancelled, [msg(wrap({ submitted: false, values: {}, reason: "ended" }))])).toBe(false);
    const errored = { ...msg(done), content: [{ ...msg(done).content[0], isError: true }] };
    expect(askFormSummaryShownByCard(info, [errored])).toBe(false);
  });
});
