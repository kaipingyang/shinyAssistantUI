// @vitest-environment jsdom
// LOCAL-011 (0.5.7.9055): the addin shows which shinyAssistantUI it runs — a muted line
// with a copy button at the bottom of Settings, and the same text in the Quit
// confirmation. Data: config.addons.addinVersion {version: 1, package, mode, library}.
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { addinVersionText, parseAddinVersionAddon } from "./addin-version-addon";
import { AddinVersionLine } from "./components/assistant-ui/addin-version-line";
import { QuitAddinButton } from "./components/assistant-ui/quit-addin-button";
import { ShinyConfigContext, type ShinyConfigCtx } from "./shiny-config-context";

afterEach(() => cleanup());

const addon = { version: 1, package: "0.5.7.9055", mode: "Claude Code Workspace", library: "Home library" };

describe("LOCAL-011 addinVersion addon", () => {
  it("parses the addon and ignores anything malformed", () => {
    expect(parseAddinVersionAddon({ addons: { addinVersion: addon } }))
      .toEqual({ package: "0.5.7.9055", mode: "Claude Code Workspace", library: "Home library" });
    expect(parseAddinVersionAddon({ addons: { addinVersion: { ...addon, version: 2 } } })).toBeUndefined();
    expect(parseAddinVersionAddon({ addons: { addinVersion: { version: 1 } } })).toBeUndefined();
    expect(parseAddinVersionAddon({ addons: {} })).toBeUndefined();
    expect(parseAddinVersionAddon(undefined)).toBeUndefined();
  });

  it("formats the text without the mode when it is empty", () => {
    expect(addinVersionText({ package: "1.0", mode: "Kiro Chat", library: "other library" }))
      .toBe("shinyAssistantUI 1.0 · Kiro Chat · other library");
    expect(addinVersionText({ package: "1.0", mode: "", library: "Home library" }))
      .toBe("shinyAssistantUI 1.0 · Home library");
  });

  it("the Settings line shows the text and copies it", async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    render(<AddinVersionLine info={{ package: "0.5.7.9055", mode: "Claude Code Chat", library: "Home library" }} />);
    const line = document.querySelector('[data-slot="aui_addin_version"]')!;
    expect(line.textContent).toContain("shinyAssistantUI 0.5.7.9055 · Claude Code Chat · Home library");
    fireEvent.click(screen.getByRole("button", { name: "Copy version" }));
    expect(writeText).toHaveBeenCalledWith("shinyAssistantUI 0.5.7.9055 · Claude Code Chat · Home library");
  });

  it("renders nothing without version info", () => {
    const { container } = render(<AddinVersionLine info={undefined} />);
    expect(container.innerHTML).toBe("");
  });

  it("the Quit confirmation names the running version", () => {
    const ctx = { addinVersion: { package: "0.5.7.9055", mode: "Kiro Workspace", library: "Dev shared" } } as unknown as ShinyConfigCtx;
    render(
      <ShinyConfigContext.Provider value={ctx}>
        <QuitAddinButton view={{ phase: "idle", quit: vi.fn() }} activeReplies={0} backgroundTasks={0} />
      </ShinyConfigContext.Provider>,
    );
    fireEvent.click(screen.getByRole("button", { name: "Quit addin" }));
    const version = document.querySelector('[data-slot="aui_addin_quit_version"]');
    expect(version?.textContent).toBe("shinyAssistantUI 0.5.7.9055 · Kiro Workspace · Dev shared");
  });
});
