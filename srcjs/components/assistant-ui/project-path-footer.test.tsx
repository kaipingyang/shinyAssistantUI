/** @vitest-environment jsdom */
import { act, cleanup, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("@/shiny-config-context", () => ({ useShinyConfig: () => ({}), useAgentLabel: () => "Claude" }));
import { ProjectPathFooter } from "./thread";

afterEach(() => cleanup());

describe("ProjectPathFooter (Plan 192)", () => {
  it("keeps the folder name visible, shows the full path on hover and copies it", async () => {
    const writeText = vi.fn(() => Promise.resolve());
    Object.assign(navigator, { clipboard: { writeText } });
    const r = render(<ProjectPathFooter path="/data/shared/projects/demo_app/" />);
    const button = r.container.querySelector('[data-slot="aui_project_path"]') as HTMLButtonElement;
    expect(button.getAttribute("data-path")).toBe("/data/shared/projects/demo_app");
    expect(button.getAttribute("title")).toContain("/data/shared/projects/demo_app");
    const spans = button.querySelectorAll("span > span");
    expect(spans[0].textContent).toBe("/data/shared/projects/");
    expect(spans[0].className).toContain("truncate");
    expect(spans[1].textContent).toBe("demo_app");
    // 0.5.8.9022: the parent gives way first; the name truncates only when
    // it alone is wider than the button, so it never spills onto the status entries.
    expect(spans[1].className).toContain("shrink-0");
    expect(spans[1].className).toContain("max-w-full");
    expect(spans[1].className).toContain("truncate");
    await act(async () => { button.click(); });
    expect(writeText).toHaveBeenCalledWith("/data/shared/projects/demo_app");
    expect(r.container.querySelector('[data-slot="aui_project_path_copied"]')).not.toBeNull();
  });

  it("renders nothing without a project", () => {
    expect(render(<ProjectPathFooter />).container.innerHTML).toBe("");
  });
});
