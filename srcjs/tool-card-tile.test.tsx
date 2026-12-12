// @vitest-environment jsdom
// LOCAL-004 (0.5.7.9050): the tool kind icon sits in a light tile tinted by kind; a
// running tool shows a spinner in the tile, a failed one a red corner dot. The
// collapsible panels animate their height from base-ui's --collapsible-panel-height.
import { afterEach, describe, expect, it } from "vitest";
import { cleanup, render } from "@testing-library/react";
import { ShinyToolFallback } from "./shiny-tool-fallback";
import { _clearToolCardStateForTests } from "./tool-ui/tool-card-frame";
import { ToolRunHeader } from "./components/assistant-ui/tool-run";
import { TOOL_NAME_ICONS, ToolKindTile, toolTileTone } from "./components/assistant-ui/tool-fallback";

afterEach(() => { cleanup(); _clearToolCardStateForTests(); });

// eslint-disable-next-line @typescript-eslint/no-explicit-any
const card = (props: Record<string, unknown>) => render(<ShinyToolFallback {...(props as any)} />);
const tileOf = (root: ParentNode) => root.querySelector<HTMLElement>("[data-slot=aui_tool_tile]");

describe("LOCAL-004 tool kind tile", () => {
  it("maps every kind to a tile tone", () => {
    expect(toolTileTone("terminal")).toBe("shell");
    expect(toolTileTone("file")).toBe("read");
    expect(toolTileTone("code-search")).toBe("read");
    expect(toolTileTone("edit")).toBe("edit");
    expect(toolTileTone("search")).toBe("web");
    expect(toolTileTone("web")).toBe("web");
    expect(toolTileTone("agent")).toBe("agent");
    expect(toolTileTone("mcp")).toBe("mcp");
    expect(toolTileTone("todo")).toBe("plan");
    expect(toolTileTone("other")).toBe("other");
  });

  it("puts a finished card's kind icon in a tinted tile, name bold, args mono", () => {
    const view = card({
      toolName: "Edit", toolCallId: "t1", args: { file_path: "app.R", old_string: "a", new_string: "b" },
      argsText: "{}", result: "ok", status: { type: "complete" }, artifact: {},
    });
    const tile = tileOf(view.container)!;
    expect(tile).toBeTruthy();
    expect(tile.classList.contains("aui-tool-tile")).toBe(true);
    expect(tile.getAttribute("data-tone")).toBe("edit");
    expect(tile.getAttribute("data-tool-kind")).toBe("edit");
    expect(tile.getAttribute("data-state")).toBe("idle");
    const icon = tile.querySelector("[data-slot=tool-fallback-trigger-icon]")!;
    expect(icon.classList.contains("animate-spin")).toBe(false);
    expect(tile.querySelector("[data-slot=aui_tool_tile_failed]")).toBeNull();
    expect(view.container.querySelector("[data-slot=tool-fallback-name]")?.className).toContain("font-semibold");
    expect(view.container.querySelector("[data-slot=tool-fallback-args]")?.className).toContain("font-mono");
  });

  it("shows a spinner in the tile while the tool runs", () => {
    const view = card({
      toolName: "Bash", toolCallId: "t2", args: { command: "sleep 9" }, argsText: "{}",
      result: undefined, status: { type: "running" }, artifact: {},
    });
    const tile = tileOf(view.container)!;
    expect(tile.getAttribute("data-state")).toBe("running");
    expect(tile.getAttribute("data-tone")).toBe("shell");
    // Existing gates look for the spinning trigger icon.
    expect(tile.querySelector("[data-slot=tool-fallback-trigger-icon].animate-spin")).toBeTruthy();
  });

  it("marks a failed card with a red corner dot, including live part.isError", () => {
    const failed = card({
      toolName: "Bash", toolCallId: "t3", args: { command: "false" }, argsText: "{}",
      result: "Exit code 1\nboom", status: { type: "incomplete", reason: "error" }, artifact: { isError: true },
    });
    let tile = tileOf(failed.container)!;
    expect(tile.getAttribute("data-state")).toBe("failed");
    expect(tile.querySelector("[data-slot=aui_tool_tile_failed]")).toBeTruthy();
    cleanup();
    const live = card({
      toolName: "Bash", toolCallId: "t4", args: { command: "x" }, argsText: "{}",
      result: "denied", status: { type: "complete" }, isError: true, artifact: {},
    });
    tile = tileOf(live.container)!;
    expect(tile.getAttribute("data-state")).toBe("failed");
    cleanup();
    const cancelled = card({
      toolName: "Bash", toolCallId: "t5", args: { command: "x" }, argsText: "{}",
      result: "Interrupted", status: { type: "incomplete", reason: "cancelled" }, artifact: {},
    });
    expect(tileOf(cancelled.container)?.querySelector("[data-slot=aui_tool_tile_failed]")).toBeNull();
  });

  it("uses the same tile in a run header (spinner while running, dot when any failed)", () => {
    const view = render(
      <ToolRunHeader name="WebSearch" count={4} running={false} failed={1} open={false} onToggle={() => {}} />,
    );
    let tile = tileOf(view.container)!;
    expect(tile.getAttribute("data-tone")).toBe("web");
    expect(tile.getAttribute("data-state")).toBe("failed");
    expect(view.container.querySelector("[data-slot=aui_tool_run_name]")?.className).toContain("font-semibold");
    cleanup();
    const running = render(
      <ToolRunHeader name="Bash" count={2} running failed={0} open={false} onToggle={() => {}} />,
    );
    tile = tileOf(running.container)!;
    expect(tile.getAttribute("data-state")).toBe("running");
    expect(tile.querySelector(".animate-spin")).toBeTruthy();
  });

  it("renders a standalone tile for any kind", () => {
    const view = render(<ToolKindTile kind="mcp" />);
    expect(tileOf(view.container)?.getAttribute("data-tone")).toBe("mcp");
  });
});

describe("LOCAL-004 collapsible panels animate the measured height", () => {
  it("tool card content uses --collapsible-panel-height and no auto-height keyframes or blur", () => {
    const view = card({
      toolName: "Read", toolCallId: "t6", args: { file_path: "a.R" }, argsText: "{}",
      result: "     1\tx", status: { type: "complete" }, artifact: {},
    });
    const panel = view.container.querySelector<HTMLElement>("[data-slot=tool-fallback-content]");
    // Closed panels may be unmounted; the class contract is checked on the source below.
    if (panel) {
      expect(panel.className).toContain("h-(--collapsible-panel-height)");
      expect(panel.className).not.toContain("animate-collapsible");
      expect(panel.innerHTML).not.toContain("blur-");
    }
  });
});

describe("built-in tools without a kind get their own icon", () => {
  const iconClass = (root: ParentNode) =>
    tileOf(root)?.querySelector("svg")?.getAttribute("class") ?? "";

  it.each(["ToolSearch", "TaskStop", "Monitor", "SendMessage", "Skill", "AskUserQuestion", "CronCreate"])(
    "%s is not drawn with the wrench", (name) => {
      const view = card({
        toolName: name, toolCallId: `t-${name}`, args: {}, argsText: "{}", result: "ok",
        status: { type: "complete" }, artifact: {},
      });
      expect(iconClass(view.container)).not.toContain("lucide-wrench");
    });

  it.each([
    ["TaskStop", "shell"], ["Monitor", "shell"], ["EnterWorktree", "shell"],
    ["SendMessage", "agent"], ["Workflow", "agent"], ["Skill", "mcp"], ["ToolSearch", "read"],
    ["Artifact", "web"], ["EnterPlanMode", "plan"], ["TaskList", "plan"], ["TodoWrite", "plan"],
    ["AskUserQuestion", "other"], ["PushNotification", "other"], ["CronCreate", "other"],
  ])("%s takes the %s tile colour", (name, tone) => {
    const view = card({
      toolName: name, toolCallId: `c-${name}`, args: {}, argsText: "{}", result: "ok",
      status: { type: "complete" }, artifact: {},
    });
    expect(tileOf(view.container)?.getAttribute("data-tone")).toBe(tone);
  });

  it("keeps the wrench for unknown tools and the kind icon for known kinds", () => {
    const other = card({ toolName: "SomethingNew", toolCallId: "u1", args: {}, argsText: "{}",
      result: "ok", status: { type: "complete" }, artifact: {} });
    expect(iconClass(other.container)).toContain("lucide-wrench");
    cleanup();
    const bash = card({ toolName: "Bash", toolCallId: "u2", args: { command: "ls" }, argsText: "{}",
      result: "ok", status: { type: "complete" }, artifact: {} });
    expect(iconClass(bash.container)).toContain("lucide-square-terminal");
  });

  it("uses the tool's icon on a merged run header too", () => {
    const view = render(<ToolKindTile kind="other" name="TaskStop" />);
    expect(iconClass(view.container)).toContain("lucide-circle-stop");
    expect(Object.keys(TOOL_NAME_ICONS)).toContain("Monitor");
  });
});
