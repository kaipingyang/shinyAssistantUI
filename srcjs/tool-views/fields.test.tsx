/** @vitest-environment jsdom */
import { cleanup, fireEvent, render } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import {
  fieldEntry, fieldsFromObject, resultObject, sendMessageResultSummary, taskIdFromResult, textNeedsCollapse,
} from "./fields";
import { hasDedicatedToolView, resolveToolView } from "./resolve";
import { ToolArgsView } from "./ToolArgsView";
import { ShinyToolResult } from "@/shiny-tool-result";
import { toolCallSummary } from "@/helpers";
import { toolResultSummary } from "@/tool-ui/tool-header";
import { findActivityTask } from "./TaskRefView";

afterEach(cleanup);
const at = (v: unknown) => JSON.stringify(v);

describe("generic field entries", () => {
  it("classifies scalars, long text and nested values", () => {
    expect(fieldEntry("a", "short")).toEqual({ key: "a", type: "scalar", value: "short" });
    expect(fieldEntry("n", 3)).toEqual({ key: "n", type: "scalar", value: "3" });
    expect(fieldEntry("b", false)).toEqual({ key: "b", type: "scalar", value: "false" });
    expect(fieldEntry("z", null)).toEqual({ key: "z", type: "scalar", value: "null" });
    expect(fieldEntry("e", [])).toEqual({ key: "e", type: "scalar", value: "[]" });
    expect(fieldEntry("t", "two\nlines").type).toBe("text");
    expect(fieldEntry("t", "x".repeat(121)).type).toBe("text");
    expect(fieldEntry("t", "x".repeat(120)).type).toBe("scalar");
    expect(fieldEntry("o", { a: 1, b: 2 })).toMatchObject({ type: "json", size: "2 keys" });
    expect(fieldEntry("l", [1])).toMatchObject({ type: "json", size: "1 item" });
  });

  it("keeps key order and skips listed keys", () => {
    expect(fieldsFromObject({ b: 1, a: 2, c: 3 }, new Set(["a"])).map((e) => e.key)).toEqual(["b", "c"]);
  });

  it("collapses long text by lines or characters", () => {
    expect(textNeedsCollapse("a\nb\nc\nd\ne\nf")).toBe(false);
    expect(textNeedsCollapse("a\nb\nc\nd\ne\nf\ng")).toBe(true);
    expect(textNeedsCollapse("x".repeat(481))).toBe(true);
  });

  it("parses object results only", () => {
    expect(resultObject('{"ok":true}')).toEqual({ ok: true });
    expect(resultObject("[1,2]")).toBeNull();
    expect(resultObject("plain text")).toBeNull();
    expect(resultObject("{broken")).toBeNull();
  });
});

describe("resolveToolView generic fallback", () => {
  it("unknown and MCP tools get fields with raw JSON", () => {
    const args = { query: "x", options: { depth: 2, tags: ["a"] }, note: "line1\nline2" };
    const v = resolveToolView("mcp__docs__search", args, at(args));
    expect(v.kind).toBe("fields");
    if (v.kind !== "fields") return;
    expect(v.entries.map((e) => [e.key, e.type])).toEqual([["query", "scalar"], ["options", "json"], ["note", "text"]]);
    expect(JSON.parse(v.raw)).toEqual(args);
  });

  it("dedicated tools and kept-as-is tools keep their JSON fallback", () => {
    expect(resolveToolView("Bash", { command: 42 }, at({ command: 42 })).kind).toBe("json");
    expect(resolveToolView("ToolSearch", { query: "x" }, at({ query: "x" })).kind).toBe("json");
    expect(resolveToolView("ListAgents", {}, "{}").kind).toBe("json");
    expect(hasDedicatedToolView("Bash")).toBe(true);
    expect(hasDedicatedToolView("mcp__r_session__run_r")).toBe(true);
    expect(hasDedicatedToolView("mcp__x__y")).toBe(false);
    expect(hasDedicatedToolView("mcp__x__y", { argsView: { kind: "code" } })).toBe(true);
  });

  it("renders scalars in a table, nested JSON collapsed and Raw on demand", () => {
    const args = { query: "x", options: { depth: 2 } };
    const { container, getByText } = render(<ToolArgsView view={resolveToolView("mcp__a__b", args, at(args))} />);
    expect(container.querySelector('[data-arg-view="fields"]')).not.toBeNull();
    expect(container.querySelector('[data-slot="aui_fields_table"] [data-field-key="query"]')?.textContent).toContain("x");
    const nested = container.querySelector('[data-field-key="options"]') as HTMLElement;
    expect(nested.dataset.jsonOpen).toBe("false");
    fireEvent.click(nested.querySelector("button")!);
    expect(nested.dataset.jsonOpen).toBe("true");
    fireEvent.click(getByText("Raw"));
    expect(container.querySelector('[data-slot="aui_fields_raw"]')?.textContent).toContain('"depth": 2');
  });

  it("long text starts collapsed with Show more", () => {
    const args = { body: Array.from({ length: 12 }, (_, i) => `line ${i}`).join("\n") };
    const { container, getByText } = render(<ToolArgsView view={resolveToolView("Other", args, at(args))} />);
    const text = container.querySelector('[data-slot="aui_field_text"]') as HTMLElement;
    expect(text.dataset.collapsed).toBe("true");
    fireEvent.click(getByText("Show more"));
    expect(text.dataset.collapsed).toBe("false");
  });

  it("object results of tools without a dedicated view render as fields", () => {
    const r = render(<ShinyToolResult result='{"status":"ok","items":[1,2]}' resultType="auto" resultLang="text" isError={false} objectFields />);
    expect(r.container.querySelector('[data-result-view="fields"]')).not.toBeNull();
    r.unmount();
    const plain = render(<ShinyToolResult result="just text" resultType="auto" resultLang="text" isError={false} objectFields />);
    expect(plain.container.querySelector('[data-result-view="console"]')).not.toBeNull();
    plain.unmount();
    const off = render(<ShinyToolResult result='{"status":"ok"}' resultType="auto" resultLang="text" isError={false} />);
    expect(off.container.querySelector('[data-result-view="json"]')).not.toBeNull();
  });
});

describe("SendMessage view", () => {
  const args = {
    to: "researcher", message: "Please **check** the logs", summary: "check logs",
    content: "Please **check** the logs", recipient: "researcher", recipient_kind: "agent", type: "message",
  };

  it("shows the recipient, the message as Markdown and the summary as subtitle", () => {
    const v = resolveToolView("SendMessage", args, at(args));
    expect(v).toMatchObject({ kind: "message", to: "researcher", subtitle: "check logs", entries: [] });
    const { container } = render(<ToolArgsView view={v} />);
    expect(container.querySelector('[data-slot="aui_message_to"]')?.textContent).toBe("→ researcher");
    expect(container.querySelector('[data-slot="aui_message_body"] strong')?.textContent).toBe("check");
    expect(container.textContent).not.toContain("recipient_kind");
  });

  it("header summary names the recipient", () => {
    expect(toolCallSummary("SendMessage", args)).toBe("→ researcher");
  });

  it("summarises the result in one line", () => {
    expect(sendMessageResultSummary('{"success":true,"message":"Message sent to researcher"}')).toBe("delivered");
    expect(sendMessageResultSummary("Agent researcher resumed with your message")).toBe("resumed agent");
    expect(sendMessageResultSummary('{"success":false}')).toBeNull();
    expect(sendMessageResultSummary("something else")).toBeNull();
    expect(toolResultSummary("SendMessage", args, '{"success":true}', false, false)).toEqual({ text: "delivered", tone: "default" });
  });
});

describe("task, skill, cron and notification views", () => {
  it("task tools show the target id", () => {
    const v = resolveToolView("TaskStop", { task_id: "t-123" }, at({ task_id: "t-123" }));
    expect(v).toMatchObject({ kind: "task", taskId: "t-123", entries: [] });
    const m = resolveToolView("Monitor", { description: "watch build", command: "tail -f log" }, "{}");
    expect(m).toMatchObject({ kind: "task", description: "watch build", command: "tail -f log" });
    expect(taskIdFromResult("Monitor started (task_id: bg_42)")).toBe("bg_42");
  });

  it("finds a task in the activity store", () => {
    const task = { taskId: "t1", status: "running" } as never;
    const activity = { agents: [], shells: [task], recent: [], counts: {} as never, visible: true };
    expect(findActivityTask(activity, "t1")).toBe(task);
    expect(findActivityTask(activity, "t2")).toBeUndefined();
  });

  it("Skill shows name and args", () => {
    expect(resolveToolView("Skill", { skill: "verify", args: "--quick" }, "{}")).toEqual({
      kind: "query", fields: [{ label: "skill", value: "verify" }, { label: "args", value: "--quick" }],
    });
  });

  it("Cron and PushNotification put schedule/title first", () => {
    const c = resolveToolView("CronCreate", { prompt: "run checks", cron: "0 9 * * 1", recurring: true }, "{}");
    expect(c.kind === "fields" && c.entries.map((e) => e.key)).toEqual(["schedule", "recurring", "prompt"]);
    const p = resolveToolView("PushNotification", { message: "Build done", title: "CI" }, "{}");
    expect(p.kind === "fields" && p.entries.map((e) => [e.key, e.value])).toEqual([["title", "CI"], ["body", "Build done"]]);
  });
});
