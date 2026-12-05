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
    const r = render(<ProjectPathFooter path="/mnt/usrfiles/bgcrh/support/sp_app/project/ERP_TEST/" />);
    const button = r.container.querySelector('[data-slot="aui_project_path"]') as HTMLButtonElement;
    expect(button.getAttribute("data-path")).toBe("/mnt/usrfiles/bgcrh/support/sp_app/project/ERP_TEST");
    expect(button.getAttribute("title")).toContain("/mnt/usrfiles/bgcrh/support/sp_app/project/ERP_TEST");
    const spans = button.querySelectorAll("span > span");
    expect(spans[0].textContent).toBe("/mnt/usrfiles/bgcrh/support/sp_app/project/");
    expect(spans[0].className).toContain("truncate");
    expect(spans[1].textContent).toBe("ERP_TEST");
    expect(spans[1].className).toContain("shrink-0");
    await act(async () => { button.click(); });
    expect(writeText).toHaveBeenCalledWith("/mnt/usrfiles/bgcrh/support/sp_app/project/ERP_TEST");
    expect(r.container.querySelector('[data-slot="aui_project_path_copied"]')).not.toBeNull();
  });

  it("renders nothing without a project", () => {
    expect(render(<ProjectPathFooter />).container.innerHTML).toBe("");
  });
});
