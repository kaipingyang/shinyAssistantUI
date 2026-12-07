// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render } from "@testing-library/react";
import {
  createClaudeKiroBridge,
  parseClaudeKiroAddon,
  parseClaudeKiroState,
} from "./claude-kiro-addon";
import { ClaudeKiroNotice, resetClaudeKiroInstallerPending } from "./components/assistant-ui/claude-kiro-notice";

afterEach(() => { cleanup(); resetClaudeKiroInstallerPending(); });

describe("claude-kiro addon parsing", () => {
  it("accepts only known states and http(s) URLs", () => {
    expect(parseClaudeKiroAddon({})).toBeUndefined();
    expect(parseClaudeKiroAddon({ addons: { claudeKiro: { version: 2, state: { status: "outdated" } } } }))
      .toBeUndefined();
    expect(parseClaudeKiroAddon({ addons: { claudeKiro: { version: 1, state: { status: "outdated" } } } }))
      .toEqual({ status: "outdated" });
    expect(parseClaudeKiroState({ status: "bogus" })).toBeUndefined();
    expect(parseClaudeKiroState({ status: "installer", url: "javascript:alert(1)" }))
      .toEqual({ status: "installer" });
    expect(parseClaudeKiroState({ status: "installer", url: "https://h/p/1/", requestId: "r" }))
      .toEqual({ status: "installer", url: "https://h/p/1/", requestId: "r" });
  });

  it("buffers a status until subscribed and sends actions as events", () => {
    const handlers = new Map<string, (d: unknown) => void>();
    const inputs: Array<{ id: string; value: any }> = [];
    (globalThis as any).Shiny = {
      addCustomMessageHandler: (t: string, h: (d: unknown) => void) => handlers.set(t, h),
      setInputValue: (id: string, value: unknown) => inputs.push({ id, value }),
    };
    const bridge = createClaudeKiroBridge("chat");
    handlers.get("chat:claude-kiro-status")!({ status: "outdated" });
    const seen: unknown[] = [];
    bridge.onStatus((s) => seen.push(s));
    expect(seen).toEqual([{ status: "outdated" }]);
    bridge.act("upgrade", { requestId: "x" });
    expect(inputs[0].id).toBe("chat_claude_kiro_action");
    expect(inputs[0].value).toMatchObject({ action: "upgrade", requestId: "x" });
  });
});

describe("ClaudeKiroNotice", () => {
  it("offers Install when claude-kiro is not installed", () => {
    const act = vi.fn();
    const win = { closed: false, location: { href: "" }, close: vi.fn() } as unknown as Window;
    const { container } = render(
      <ClaudeKiroNotice state={{ status: "missing" }} act={act} openWindow={() => win} />,
    );
    expect(container.textContent).toContain("claude-kiro is not installed");
    const button = container.querySelector("[data-slot=aui_claude_kiro_upgrade]")!;
    expect(button.textContent).toBe("Install");
    fireEvent.click(button);
    expect(act.mock.calls[0][0]).toBe("upgrade");
    expect(parseClaudeKiroState({ status: "missing" })).toEqual({ status: "missing" });
  });

  it("renders nothing when hidden or without a bridge", () => {
    const { container, rerender } = render(<ClaudeKiroNotice state={{ status: "hidden" }} act={() => {}} />);
    expect(container.innerHTML).toBe("");
    rerender(<ClaudeKiroNotice state={{ status: "outdated" }} />);
    expect(container.innerHTML).toBe("");
  });

  it("opens a tab on click and points it at the installer when the URL arrives", () => {
    const win = { closed: false, location: { href: "" }, close: vi.fn() } as unknown as Window;
    const act = vi.fn();
    const { container, rerender } = render(
      <ClaudeKiroNotice state={{ status: "outdated" }} act={act} openWindow={() => win} />,
    );
    (win as any).opener = window;
    fireEvent.click(container.querySelector("[data-slot=aui_claude_kiro_upgrade]")!);
    expect((win as any).opener).toBeNull();
    expect(act).toHaveBeenCalledTimes(1);
    const id = act.mock.calls[0][1].requestId as string;
    expect(act.mock.calls[0][0]).toBe("upgrade");
    rerender(<ClaudeKiroNotice state={{ status: "opening", requestId: id }} act={act} openWindow={() => win} />);
    expect(container.querySelector("[data-slot=aui_claude_kiro_upgrade]")).toBeNull();
    rerender(<ClaudeKiroNotice state={{ status: "installer", url: "https://h/p/1/", requestId: id }}
      act={act} openWindow={() => win} />);
    expect(win.location.href).toBe("https://h/p/1/");
    expect(container.querySelector("[data-slot=aui_claude_kiro_link]")!.getAttribute("href"))
      .toBe("https://h/p/1/");
    fireEvent.click(container.querySelector("[data-slot=aui_claude_kiro_recheck]")!);
    expect(act).toHaveBeenLastCalledWith("recheck");
  });

  it("closes the pre-opened tab when the installer fails, and offers Try again", () => {
    const win = { closed: false, location: { href: "" }, close: vi.fn() } as unknown as Window;
    const act = vi.fn();
    const { container, rerender } = render(
      <ClaudeKiroNotice state={{ status: "outdated" }} act={act} openWindow={() => win} />,
    );
    fireEvent.click(container.querySelector("[data-slot=aui_claude_kiro_upgrade]")!);
    const id = act.mock.calls[0][1].requestId as string;
    rerender(<ClaudeKiroNotice state={{ status: "failed", message: "boom", requestId: id }}
      act={act} openWindow={() => win} />);
    expect(win.close).toHaveBeenCalled();
    expect(container.textContent).toContain("boom");
    expect(container.querySelector("[data-slot=aui_claude_kiro_upgrade]")!.textContent).toBe("Try again");
    fireEvent.click(container.querySelector("[data-slot=aui_claude_kiro_dismiss]")!);
    expect(act).toHaveBeenLastCalledWith("dismiss");
  });
});
