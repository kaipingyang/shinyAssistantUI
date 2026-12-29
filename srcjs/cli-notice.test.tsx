/** @vitest-environment jsdom */
import { cleanup, render } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import { cliNoticeLabel, cliNoticeLabelOf, formatNoticeTime, hasCliNotice, readCliNotice } from "./cli-notice";
import { CliNoticeDivider } from "./components/assistant-ui/cli-notice-divider";
import { computeMessageRuns } from "./tool-ui/tool-runs";

afterEach(cleanup);

const at = "2026-12-29T08:05:00Z";
const localTime = (() => {
  const d = new Date(at);
  return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
})();
const withNotice = (notice: unknown) => ({ id: "m", role: "assistant", metadata: { custom: { cliNotice: notice } } });

describe("cli notice parse", () => {
  it("reads summary, status, time and count", () => {
    expect(readCliNotice(withNotice({ summary: 'Agent "X" finished', status: "completed", at, count: 2 })))
      .toEqual({ summary: 'Agent "X" finished', status: "completed", at, count: 2 });
    expect(readCliNotice({ id: "m", role: "assistant" })).toBeNull();
    expect(readCliNotice(withNotice("text"))).toBeNull();
    expect(readCliNotice(withNotice([1]))).toBeNull();
    expect(hasCliNotice(withNotice({}))).toBe(true);
  });

  it("truncates a long summary to 80 characters", () => {
    const notice = readCliNotice(withNotice({ summary: "x".repeat(200) }))!;
    expect(notice.summary).toHaveLength(80);
    expect(notice.summary!.endsWith("\u2026")).toBe(true);
  });

  it("formats the label with the local time", () => {
    expect(formatNoticeTime(at)).toBe(localTime);
    expect(formatNoticeTime("not a time")).toBe("");
    expect(cliNoticeLabel({ summary: 'Agent "X" finished', status: "completed", at }))
      .toBe(`Background task finished \u00b7 Agent "X" finished \u00b7 ${localTime}`);
    expect(cliNoticeLabel({ status: "event", at })).toBe(`Background update \u00b7 ${localTime}`);
    expect(cliNoticeLabel({})).toBe("Background update");
    expect(cliNoticeLabel({ summary: "s", status: "failed" })).toBe("Background task failed \u00b7 s");
    expect(cliNoticeLabel({ summary: "s", count: 3 })).toBe("Background task finished \u00b7 s (+2 more)");
    expect(cliNoticeLabelOf({ id: "m", role: "assistant" })).toBe("");
  });
});

describe("cli notice divider", () => {
  it("renders a separator, not a user bubble", () => {
    const { container } = render(<CliNoticeDivider label="Background update · 08:05" />);
    const divider = container.querySelector("[data-slot=aui_cli_notice]")!;
    expect(divider.getAttribute("role")).toBe("separator");
    expect(divider.textContent).toBe("Background update · 08:05");
    expect(container.querySelector("[data-role=user]")).toBeNull();
  });

  it("starts a new tool run at a CLI turn", () => {
    const tool = (id: string, extra: Record<string, unknown> = {}) => ({
      id, role: "assistant", ...extra,
      content: [{ type: "tool-call", toolName: "Bash", toolCallId: `tc-${id}`, result: "ok", status: { type: "complete" } }],
    });
    const runs = computeMessageRuns([
      tool("a"), tool("b"),
      tool("c", { metadata: { custom: { cliNotice: { status: "event" } } } }), tool("d"),
    ]);
    expect(runs.get("a")).toMatchObject({ role: "head", count: 2 });
    expect(runs.get("c")).toMatchObject({ role: "head", count: 2 });
    expect(runs.get("d")).toEqual({ role: "member", run: "tc-c" });
  });
});
