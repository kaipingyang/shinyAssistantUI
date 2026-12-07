/** @vitest-environment jsdom */
import { act, cleanup, fireEvent, render, renderHook, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  packageWatchText, parsePackageWatchAddon, parsePackageWatchStatus, usePackageWatch,
} from "./package-watch-addon";
import { PackageChangedBanner } from "./components/assistant-ui/package-changed-banner";
import type { AddinQuitView } from "./addin-quit-addon";

const handlers = new Map<string, (data: unknown) => void>();
beforeEach(() => {
  handlers.clear();
  (globalThis as unknown as { Shiny: unknown }).Shiny = {
    addCustomMessageHandler: (type: string, fn: (data: unknown) => void) => handlers.set(type, fn),
    setInputValue: vi.fn(),
  };
});
afterEach(() => cleanup());

const updated = { version: 1, state: "updated", running: "0.5.7.9051", installed: "0.5.7.9052" };

describe("package watch addon (Plan 210)", () => {
  it("is declared only by the addin and starts from its status", () => {
    expect(parsePackageWatchAddon({})).toBeUndefined();
    expect(parsePackageWatchAddon({ addons: { packageWatch: { version: 2 } } })).toBeUndefined();
    expect(parsePackageWatchAddon({ addons: { packageWatch: { version: 1 } } })).toEqual({ state: "unchanged" });
    expect(parsePackageWatchAddon({ addons: { packageWatch: { version: 1, status: updated } } }))
      .toEqual({ state: "updated", running: "0.5.7.9051", installed: "0.5.7.9052" });
  });

  it("rejects malformed messages", () => {
    expect(parsePackageWatchStatus({ version: 1, state: "exploded" })).toBeNull();
    expect(parsePackageWatchStatus({ state: "updated" })).toBeNull();
    expect(parsePackageWatchStatus({ version: 1, state: "updated", installed: 5 })).toEqual({ state: "updated", running: undefined, installed: undefined });
  });

  it("says what happened and how to get the new version", () => {
    expect(packageWatchText({ state: "unchanged" }, true)).toBeNull();
    expect(packageWatchText(undefined, true)).toBeNull();
    expect(packageWatchText({ state: "updated", running: "1.0", installed: "1.1" }, true))
      .toBe("shinyAssistantUI was updated to 1.1; this window still runs 1.0. Quit and reopen it from the Addins menu.");
    expect(packageWatchText({ state: "reinstalling", running: "1.0" }, true))
      .toBe("shinyAssistantUI is being reinstalled; this window still runs 1.0. When it finishes, quit and reopen it from the Addins menu.");
    expect(packageWatchText({ state: "updated", running: "1.0", installed: "1.1" }, false)).toMatch(/^.*Stop and reopen/);
    expect(packageWatchText({ state: "updated" }, true)).not.toMatch(/Claude/);
  });

  it("follows the change message from R", () => {
    const config = { addons: { packageWatch: { version: 1, status: { version: 1, state: "unchanged", running: "1.0" } } } };
    const { result } = renderHook(() => usePackageWatch("chat_input", config));
    expect(result.current?.state).toBe("unchanged");
    act(() => handlers.get("chat_input:package-changed")?.({ version: 1, state: "reinstalling", running: "1.0" }));
    expect(result.current?.state).toBe("reinstalling");
    act(() => handlers.get("chat_input:package-changed")?.({ version: 1, state: "updated", running: "1.0", installed: "1.1" }));
    expect(result.current).toEqual({ state: "updated", running: "1.0", installed: "1.1" });
  });

  it("does nothing when the addon is not declared", () => {
    const { result } = renderHook(() => usePackageWatch("chat_input", {}));
    expect(result.current).toBeUndefined();
    expect(handlers.has("chat_input:package-changed")).toBe(false);
  });
});

describe("package changed banner", () => {
  const quitView = (): AddinQuitView => ({ phase: "idle", quit: vi.fn() });

  it("is hidden while nothing changed", () => {
    const { container } = render(<PackageChangedBanner status={{ state: "unchanged" }} quit={quitView()} activeReplies={0} backgroundTasks={0} />);
    expect(container.querySelector("[data-slot=aui_package_changed]")).toBeNull();
  });

  it("shows the text and quits through the usual confirmation", () => {
    const view = quitView();
    const { container } = render(<PackageChangedBanner status={{ state: "updated", running: "1.0", installed: "1.1" }}
      quit={view} activeReplies={1} backgroundTasks={0} />);
    const banner = container.querySelector("[data-slot=aui_package_changed]");
    expect(banner?.getAttribute("data-state")).toBe("updated");
    expect(banner?.textContent).toContain("updated to 1.1");
    const button = container.querySelector("[data-slot=aui_package_changed_quit]") as HTMLButtonElement;
    expect(button.textContent).toContain("Quit");
    fireEvent.click(button);
    expect(screen.getByText(/1 reply is in progress/)).toBeTruthy();
    fireEvent.click(document.querySelector("[data-slot=aui_addin_quit_confirm_button]") as HTMLButtonElement);
    expect(view.quit).toHaveBeenCalledTimes(1);
  });

  it("shows only text without the Quit addon", () => {
    const { container } = render(<PackageChangedBanner status={{ state: "reinstalling", running: "1.0" }}
      quit={undefined} activeReplies={0} backgroundTasks={0} />);
    expect(container.querySelector("[data-slot=aui_package_changed_quit]")).toBeNull();
    expect(container.textContent).toContain("being reinstalled");
    expect(container.textContent).toContain("stop and reopen");
  });
});
