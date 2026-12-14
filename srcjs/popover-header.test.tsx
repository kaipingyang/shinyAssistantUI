// @vitest-environment jsdom
// LOCAL-013 (0.5.7.9055): every quick popover (Background activity, MCP servers,
// Context usage, Performance) has the same fixed header: title on the left and
// "Open in panel →" on the right as a blue pill chip; the body scrolls below it.
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { EMPTY_MCP_STATE, summarizeMcp, type McpApi } from "./mcp-status";
import { McpStatusChip } from "./components/assistant-ui/mcp-status";
import { EMPTY_CONTEXT_STATE, type ContextViewApi } from "./context-view";
import { ContextEntry } from "./components/assistant-ui/context-view";
import { BackgroundActivityBar } from "./components/assistant-ui/background-activity";
import { createTaskMonitorState, reduceTaskMonitorEvent, selectBackgroundActivity } from "./task-monitor";
import { createPerformanceOrbController, PerformanceOrb } from "./performance-orb";
import { PopoverHeader } from "./components/assistant-ui/popover-header";

afterEach(() => cleanup());

function expectHeaderChip(panel: Element, title: string, chipSlot: string) {
  const header = panel.querySelector('[data-slot="aui_popover_header"]');
  expect(header, `${title}: header`).not.toBeNull();
  expect(header!.textContent).toContain(title);
  const chip = header!.querySelector(`[data-slot="${chipSlot}"]`);
  expect(chip, `${title}: chip in header`).not.toBeNull();
  expect(chip!.classList.contains("aui-open-panel-chip")).toBe(true);
  expect(chip!.textContent).toContain("Open in panel");
  // Header first, body after; nothing (the old bottom row) follows the body.
  const body = panel.querySelector('[data-slot="aui_popover_body"]');
  expect(body, `${title}: body`).not.toBeNull();
  expect(header!.compareDocumentPosition(body!) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  expect(panel.querySelectorAll(`[data-slot="${chipSlot}"]`).length).toBe(1);
  return chip as HTMLButtonElement;
}

describe("LOCAL-013 popover header", () => {
  it("renders the title and a pill chip that calls onOpenPanel", () => {
    const onOpen = vi.fn();
    render(<PopoverHeader title="MCP servers" chipSlot="x_open" onOpenPanel={onOpen} />);
    const chip = screen.getByRole("button", { name: /Open in panel/ });
    expect(chip.getAttribute("data-slot")).toBe("x_open");
    expect(chip.className).toContain("aui-open-panel-chip");
    expect(chip.className).toContain("rounded-full");
    fireEvent.click(chip);
    expect(onOpen).toHaveBeenCalledTimes(1);
  });

  it("has no chip without onOpenPanel", () => {
    const { container } = render(<PopoverHeader title="Context usage" chipSlot="y" />);
    expect(container.querySelector('[data-slot="y"]')).toBeNull();
    expect(container.textContent).toContain("Context usage");
  });

  it("Background activity", () => {
    let s = createTaskMonitorState();
    s = reduceTaskMonitorEvent(s, { taskId: "a", kind: "started", taskType: "local_bash", description: "job", threadId: "t" } as never, 1);
    const onOpen = vi.fn();
    const view = render(<BackgroundActivityBar activity={selectBackgroundActivity(s, "t", 2)} now={2} defaultOpen onOpenPanel={onOpen} />);
    const panel = view.container.querySelector('[data-slot="aui_background_panel"]')!;
    fireEvent.click(expectHeaderChip(panel, "Background activity", "aui_background_open_panel"));
    expect(onOpen).toHaveBeenCalled();
  });

  it("MCP servers", () => {
    const api: McpApi = {
      state: EMPTY_MCP_STATE, summary: summarizeMcp(EMPTY_MCP_STATE),
      refresh: vi.fn(), reconnect: vi.fn(), setEnabled: vi.fn(), canToggle: true,
    } as McpApi;
    const onOpen = vi.fn();
    const { container } = render(<McpStatusChip api={api} onOpenPanel={onOpen} />);
    fireEvent.click(container.querySelector("[data-slot=aui_mcp_status]")!);
    const panel = container.querySelector("[data-slot=aui_mcp_panel]")!;
    fireEvent.click(expectHeaderChip(panel, "MCP servers", "aui_mcp_open_panel"));
    expect(onOpen).toHaveBeenCalled();
  });

  it("Context usage", () => {
    // 0.5.8.9021 (approved prototype): title + status in the header, "Open in panel →" in the footer.
    const api: ContextViewApi = { state: EMPTY_CONTEXT_STATE, refresh: vi.fn() };
    const onOpen = vi.fn();
    const { container } = render(<ContextEntry api={api} onOpenPanel={onOpen} />);
    fireEvent.click(container.querySelector("[data-context-entry]")!);
    const panel = container.querySelector("[data-slot=aui_context_panel]")!;
    expect(panel.querySelector('[data-slot="aui_popover_header"]')!.textContent).toContain("Context");
    const chip = panel.querySelector<HTMLElement>('[data-slot="aui_context_open_panel"]')!;
    expect(chip.textContent).toBe("Open in panel →");
    fireEvent.click(chip);
    expect(onOpen).toHaveBeenCalled();
  });

  it("Performance", () => {
    const controller = createPerformanceOrbController({
      document, requestAnimationFrame: () => 1, cancelAnimationFrame: vi.fn(),
    });
    try {
      const onOpen = vi.fn();
      const { container } = render(<PerformanceOrb controller={controller} onOpenPanel={onOpen} />);
      fireEvent.click(screen.getByRole("button", { name: "Performance diagnostics" }));
      const panel = container.querySelector('[data-slot="aui_performance_panel"]')!;
      expect(panel).not.toBeNull();
      // 0.5.8.9014 (approved prototype): title + status in the header, "Open in panel →" in the footer.
      const header = panel.querySelector('[data-slot="aui_popover_header"]')!;
      expect(header.textContent).toContain("Performance");
      const chip = panel.querySelector<HTMLElement>('[data-slot="aui_performance_open_panel"]')!;
      expect(chip.textContent).toBe("Open in panel →");
      fireEvent.click(chip);
      expect(onOpen).toHaveBeenCalled();
    } finally {
      controller.dispose();
    }
  });
});
