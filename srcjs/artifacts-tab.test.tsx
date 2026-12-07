// @vitest-environment jsdom
import { describe, expect, it, vi } from "vitest";
import { fireEvent, render } from "@testing-library/react";
import { ArtifactsStatusEntry, ArtifactsTab } from "./components/assistant-ui/artifacts-tab";
import { InspectorDrawer, ARTIFACTS_WIDTH, INSPECTOR_WIDTH, type InspectorApi } from "./inspector";

const artifacts = [
  { id: "a", title: "Plan", type: "text", content: "Phase 1" },
  { id: "b", title: "Report", type: "text", content: "Findings" },
];

describe("artifacts in the inspector (Plan 200)", () => {
  it("shows the active artifact with a switcher when there are several", () => {
    const onOpen = vi.fn();
    const onClose = vi.fn();
    const { container } = render(<ArtifactsTab artifacts={artifacts} activeId="a" onOpen={onOpen} onClose={onClose} />);
    expect(container.querySelector(".aui-artifact-title")?.textContent).toBe("Plan");
    const items = container.querySelectorAll("[data-slot=aui_artifact_item]");
    expect(items).toHaveLength(2);
    expect(items[0].getAttribute("aria-current")).toBe("true");
    fireEvent.click(items[1]);
    expect(onOpen).toHaveBeenCalledWith("b");
    fireEvent.click(container.querySelector(".aui-artifact-close")!);
    expect(onClose).toHaveBeenCalled();
  });

  it("a single artifact needs no switcher; none active lists them", () => {
    const single = render(<ArtifactsTab artifacts={[artifacts[0]]} activeId="a" onOpen={vi.fn()} onClose={vi.fn()} />);
    expect(single.container.querySelector("[data-slot=aui_artifact_list]")).toBeNull();
    single.unmount();
    const none = render(<ArtifactsTab artifacts={artifacts} activeId={null} onOpen={vi.fn()} onClose={vi.fn()} />);
    expect(none.container.querySelectorAll("[data-slot=aui_artifact_item]")).toHaveLength(2);
    expect(none.container.textContent).toContain("Choose an artifact");
  });

  it("status entry counts artifacts and opens the tab", () => {
    const onOpen = vi.fn();
    const { container, rerender } = render(<ArtifactsStatusEntry count={2} onOpen={onOpen} />);
    expect(container.textContent).toBe("2 artifacts");
    fireEvent.click(container.querySelector("button")!);
    expect(onOpen).toHaveBeenCalled();
    rerender(<ArtifactsStatusEntry count={0} onOpen={onOpen} />);
    expect(container.querySelector("button")).toBeNull();
  });

  it("the drawer is wider on the artifacts tab", () => {
    const api = (tab: InspectorApi["tab"]): InspectorApi => ({
      open: true, tab, available: ["activity", "artifacts"], openTab: vi.fn(), close: vi.fn(),
    });
    const { container, rerender } = render(<InspectorDrawer api={api("activity")} mode="push" render={() => null} />);
    expect((container.querySelector("[data-slot=aui_inspector]") as HTMLElement).style.width).toBe(`${INSPECTOR_WIDTH}px`);
    rerender(<InspectorDrawer api={api("artifacts")} mode="push" render={() => null} />);
    // jsdom drops clamp(); the browser gate checks the real width.
    expect(container.querySelector("[data-slot=aui_inspector]")!.getAttribute("data-width")).toBe("wide");
    expect(ARTIFACTS_WIDTH).toContain("45%");
    rerender(<InspectorDrawer api={api("artifacts")} mode="full" render={() => null} />);
    expect((container.querySelector("[data-slot=aui_inspector]") as HTMLElement).style.width).toBe("");
  });
});
